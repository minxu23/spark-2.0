import SwiftUI

/// The colours of the share sheet, from the palette that the person chose in Spark.
public struct ShareColours {
    public let paper, soft, ink, muted, rule, accent, onAccent, warm, segment: Color

    public init(paper: Color, soft: Color, ink: Color, muted: Color, rule: Color, accent: Color, onAccent: Color, warm: Color, segment: Color) {
        (self.paper, self.soft, self.ink, self.muted, self.rule) = (paper, soft, ink, muted, rule)
        (self.accent, self.onAccent, self.warm, self.segment) = (accent, onAccent, warm, segment)
    }
}

/// How the sheet stands on the screen. The numbers are those of the design.
public enum ShareLayout: Equatable, Sendable {
    /// At the bottom of a phone.
    case phone
    /// A card in the middle of an iPad.
    case pad
    /// The window of the Mac, with its buttons at the lower right.
    case mac
}

/// What the person decided on the sheet.
public struct ShareChoice: Sendable {
    public let title, remark: String
    public let staysHere, later: Bool
}

/// The page that another app shares to. It shows what the other app handed over and never uses the network.
public struct ShareSheet<Later: View>: View {
    private let items: [NSExtensionItem]
    private let layout: ShareLayout
    private let colours: ShareColours
    private let goesToLibrary: Bool
    private let later: (Binding<Bool>) -> Later
    private let save: (ShareIntake, ShareChoice) throws -> Void
    private let message: (Error) -> String
    private let done: (Bool) -> Void
    private let keeps: (String) -> Bool

    @State private var shared: ShareIntake?
    @State private var title = ""
    @State private var remark = ""
    @State private var staysHere = false
    @State private var isLater = false
    @State private var problem: String?
    @State private var saving = false
    @State private var saved = false
    @State private var cancelled = false
    @State private var confirmedPartial = false
    @State private var height: CGFloat = 0
    /// The Mac would put the cursor into the title and select all of it.
    @FocusState private var writingNote: Bool

    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var still

    public init(items: [NSExtensionItem], layout: ShareLayout, colours: ShareColours, goesToLibrary: Bool, keeps: @escaping (String) -> Bool = { _ in true }, message: @escaping (Error) -> String, save: @escaping (ShareIntake, ShareChoice) throws -> Void,
                done: @escaping (Bool) -> Void, @ViewBuilder later: @escaping (Binding<Bool>) -> Later) {
        (self.items, self.layout, self.colours, self.goesToLibrary) = (items, layout, colours, goesToLibrary)
        (self.message, self.save, self.done, self.later) = (message, save, done, later)
        self.keeps = keeps
    }

    public var body: some View {
        placed
            .foregroundStyle(colours.ink)
            .tint(colours.accent)
            .typesettingLanguage(.init(languageCode: .chinese, script: .hanSimplified))
            .task {
                guard shared == nil, !cancelled else { return }
                let new = await ShareIntake.read(items, readsVisiblePage: layout != .mac, keeps: keeps)
                guard !Task.isCancelled, shared == nil, !cancelled else { return }
                title = new.title
                if remark.isEmpty { remark = new.remark }
                shared = new
            }
            .onDisappear {
                if saving, !saved { cancelled = true }
            }
    }

    /// The rest of the page: a tap there closes it. The system already darkens the other app, and a second
    /// shade here would only show the outline of the system's sheet. Not quite clear, or no tap arrives.
    private var outside: some View {
        Color.black.opacity(0.01).ignoresSafeArea().onTapGesture { cancel() }.accessibilityHidden(true)
    }

    @ViewBuilder private var placed: some View {
        switch layout {
        case .phone:
            VStack(spacing: 0) {
                // The other app stays in sight above the sheet.
                outside
                // First in line for the height, or the stack would give it only half.
                sheet.background {
                    UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous).fill(colours.paper).ignoresSafeArea(edges: .bottom)
                }
                .layoutPriority(1)
            }
            .background(alignment: .bottom) { colours.paper.frame(height: 1).ignoresSafeArea() }
        case .pad:
            ZStack {
                outside
                sheet.frame(maxWidth: 480).background(colours.paper, in: RoundedRectangle(cornerRadius: 26, style: .continuous)).padding(20)
            }
        case .mac:
            sheet.frame(width: 520).frame(maxHeight: .infinity).background(colours.paper)
        }
    }

    private var inset: EdgeInsets {
        switch layout {
        case .phone: EdgeInsets(top: 8, leading: 20, bottom: 26, trailing: 20)
        case .pad: EdgeInsets(top: 18, leading: 24, bottom: 24, trailing: 24)
        case .mac: EdgeInsets(top: 18, leading: 22, bottom: 18, trailing: 22)
        }
    }

    private var sheet: some View {
        Group {
            if saved {
                receipt
            } else if layout == .mac {
                // The window keeps the height it opened with, so the buttons stay put and what was shared scrolls.
                VStack(spacing: 12) {
                    header
                    ScrollView { VStack(spacing: 12) { content } }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: .infinity)
                    buttons
                }
                .padding(inset)
            } else {
                // As high as what it holds. When there is less room, with the keyboard up or large text, what was
                // shared scrolls and 取消 and 保存 stay where they are.
                VStack(spacing: 12) {
                    if layout == .phone { grab }
                    header
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(spacing: 12) { content }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: height == 0 ? nil : height)
                        // The note must stay in sight while it is written, also when the keyboard takes the room.
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                            if writingNote { scroll.scrollTo("note") }
                        }
                    }
                    saveAndFootnote
                }
                .padding(inset)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size * unit, weight: weight) }

    /// The button of the phone and the iPad, and where what is saved goes.
    @ViewBuilder private var saveAndFootnote: some View {
        Button(action: store) { Text(saving ? "正在保存…" : "保存").font(font(17, .semibold)) }
            .buttonStyle(ShareSaveStyle(colours: colours))
            .disabled(!canSave)
        if shared?.isEmpty == false {
            Text(goesToLibrary ? "只存在这台设备上，不上传。下次打开 Spark 时放进本机资料库。" : "现在只存在这台设备上，不上传。下次打开 Spark 时，核对内容和目标后再提交。")
                .font(font(12.5)).foregroundStyle(colours.muted).multilineTextAlignment(.center)
        }
    }

    /// What was shared, and what the person can add to it.
    @ViewBuilder private var content: some View {
        if let shared, !shared.isEmpty || shared.missed + shared.tooLarge + shared.tooMany + shared.refused > 0 {
            card(shared)
            note.id("note")
            later($isLater)
                .font(font(16))
                .padding(.horizontal, 16).frame(minHeight: 52)
                .background(colours.soft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if !goesToLibrary { places }
            if let problem { words(problem, colour: colours.warm) }
        } else if shared != nil {
            waiting { Text("没有可以收录的内容。") }
        } else {
            waiting { Text("正在读取…") }
        }
    }

    /// The two of the Mac, at the lower right.
    private var buttons: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("取消") { cancel() }.keyboardShortcut(.cancelAction).buttonStyle(ShareSmallStyle(colours: colours, filled: false))
            Button(saving ? "正在保存…" : "保存", action: store).keyboardShortcut(.defaultAction).buttonStyle(ShareSmallStyle(colours: colours, filled: true))
                .disabled(!canSave)
        }
    }

    private var grab: some View { Capsule().fill(colours.rule).frame(width: 36, height: 5).accessibilityHidden(true) }

    @ViewBuilder private var header: some View {
        let name = Text("Spark").font(font(17, .semibold)).accessibilityAddTraits(.isHeader)
        if layout == .mac {
            name.font(font(16, .bold)).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ZStack {
                name.padding(.horizontal, 56).multilineTextAlignment(.center)
                HStack {
                    Button { cancel() } label: { Text("取消").font(font(17)).frame(minHeight: 44).contentShape(.rect) }
                        .buttonStyle(.plain).foregroundStyle(colours.accent)
                    Spacer()
                }
            }
            .frame(minHeight: 36).padding(.vertical, -4)
        }
    }

    private func card(_ shared: ShareIntake) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(shared.isPaper && goesToLibrary ? "论文" : "剪藏").font(font(13, .semibold)).foregroundStyle(colours.accent)
            TextField("标题", text: $title, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...4).font(font(layout == .mac ? 17 : 19, .semibold)).lineSpacing(3)
            if let address = shared.address { origin(address, showsAddress: shared.visiblePage != nil) }
            if let page = shared.visiblePage {
                switch page.kind {
                case .article: words(shared.sharedByApp ? "已收到分享的正文，保存后可离线阅读。" : "来自当前页面，保存后可离线阅读。", colour: colours.muted)
                case .selection: words("保存选文", colour: colours.muted)
                case .partial: words("仅保存已显示部分", colour: colours.warm)
                case .link: words("仅收到链接，未收到正文。", colour: colours.warm)
                }
                if page.kind != .link, !page.text.isEmpty {
                    Text(verbatim: page.text).font(font(16)).lineSpacing(7).lineLimit(4)
                }
                if page.imageCount > 0 {
                    words("页面图片 \(page.imageCount) 张。未存下的图片可在阅读页手动补取。", colour: colours.muted)
                }
                if page.kind == .partial {
                    Toggle("确认保存已显示部分", isOn: $confirmedPartial).font(font(14))
                }
            } else if layout != .mac, shared.address != nil, shared.text.isEmpty {
                words("仅收到链接，未收到正文。", colour: colours.warm)
            }
            if goesToLibrary || staysHere, shared.text.isEmpty, shared.visiblePage == nil || shared.visiblePage?.kind == .link,
               let notice = SitePages.notice(for: shared.address) { words(notice, colour: colours.muted) }
            if !shared.text.isEmpty {
                Text(verbatim: shared.text).font(font(16)).lineSpacing(7).lineLimit(4)
            }
            files(shared)
            if shared.tooLarge > 0 { words("合计超过10 MB，\(shared.tooLarge)个文件未收录", colour: colours.warm) }
            if shared.tooMany > 0 { words("超过32个，\(shared.tooMany)个文件未收录", colour: colours.warm) }
            if shared.refused > 0 { words("\(shared.refused)个文件类型不支持，未收录", colour: colours.warm) }
            if shared.missed > 0 { words("\(shared.missed)项没读到，未收录", colour: colours.warm) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(colours.soft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func words(_ text: String, colour: Color) -> some View {
        Text(text).font(font(13)).foregroundStyle(colour).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The first letter of the site and its name or address. The whole address is read aloud.
    private func origin(_ address: String, showsAddress: Bool) -> some View {
        var host = URL(string: address)?.host() ?? address
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return HStack(spacing: 8) {
            Text(verbatim: String(host.prefix(1)).uppercased()).font(font(12, .bold)).foregroundStyle(colours.onAccent)
                .frame(width: 22 * unit, height: 22 * unit).background(colours.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            Text(verbatim: showsAddress ? address : host).font(font(13)).foregroundStyle(colours.muted)
                .lineLimit(showsAddress ? 2 : 1).truncationMode(.middle)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: address))
    }

    @ViewBuilder private func files(_ shared: ShareIntake) -> some View {
        let pictures = shared.files.filter { ShareIntake.isPicture($0.name) }
        if pictures.count == shared.files.count, !pictures.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                // Two rows. The last place says how many more there are.
                let shown = pictures.count > 8 ? 7 : pictures.count
                ForEach(0..<shown, id: \.self) { Thumbnail(data: pictures[$0].data, fill: colours.segment).accessibilityLabel(Text(verbatim: pictures[$0].name)) }
                if pictures.count > shown {
                    Color.clear.aspectRatio(1, contentMode: .fit).overlay { Text(verbatim: "+\(pictures.count - shown)").font(font(15, .semibold)).foregroundStyle(colours.muted) }
                }
            }
            words("\(pictures.count)张图片，合计\(Self.size(pictures.reduce(0) { $0 + $1.data.count }))", colour: colours.muted)
        } else {
            ForEach(Array(shared.files.enumerated()), id: \.offset) { _, file in
                HStack(spacing: 12) {
                    Text(verbatim: String(URL(filePath: file.name).pathExtension.uppercased().prefix(4))).font(font(11, .bold)).foregroundStyle(colours.accent)
                        .frame(width: 44 * unit, height: 56 * unit).background(colours.paper, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(colours.rule) }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: file.name).font(font(16)).lineLimit(2).truncationMode(.middle)
                        Text(verbatim: Self.size(file.data.count)).font(font(13)).foregroundStyle(colours.muted)
                    }
                }
            }
            if shared.isPaper && goesToLibrary { words("会取出文字，记成论文。", colour: colours.muted) }
        }
    }

    private static func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

    private var note: some View {
        TextField("备注（可选）", text: $remark, prompt: Text("备注（可选）").foregroundStyle(colours.muted), axis: .vertical)
            .textFieldStyle(.plain).labelsHidden().lineLimit(1...6).font(font(16))
            .focused($writingNote)
            .onAppear {
                // After the window has made its own choice of the first field.
                if layout == .mac { Task { writingNote = true } }
            }
            .frame(maxWidth: .infinity, minHeight: layout == .mac ? 30 : 50, alignment: .topLeading)
            .padding(.horizontal, 16).padding(.vertical, 13)
            .background(colours.soft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var places: some View {
        HStack(spacing: 0) {
            place("打开 Spark 后确认提交", false)
            place("只存在这台设备", true)
        }
        .padding(3)
        .background(colours.segment, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("想放到哪里")
    }

    private func place(_ name: String, _ here: Bool) -> some View {
        Button { staysHere = here } label: {
            Text(name).font(font(14, staysHere == here ? .semibold : .regular)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 38, maxHeight: .infinity).padding(.horizontal, 4)
                .background(staysHere == here ? colours.soft : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                // As high as a finger needs, though it looks lower.
                .padding(.vertical, 3).contentShape(.rect).padding(.vertical, -3)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(staysHere == here ? .isSelected : [])
    }

    private func waiting(@ViewBuilder _ content: () -> Text) -> some View {
        content().font(font(16)).foregroundStyle(colours.muted).frame(maxWidth: .infinity, minHeight: layout == .mac ? 120 : 190)
    }

    private var receipt: some View {
        VStack(spacing: 10) {
            if layout == .phone { grab }
            Image(systemName: "checkmark").font(.system(size: 28, weight: .semibold)).foregroundStyle(colours.onAccent)
                .frame(width: 64, height: 64).background(colours.accent, in: Circle()).padding(.top, 12).accessibilityHidden(true)
            Text(layout == .mac ? "已保存" : "已保存到这台设备").font(font(16, .semibold))
            Text(layout == .mac ? "Spark 会把它放进资料库。" : goesToLibrary ? "下次打开 Spark 时放进本机资料库。" : staysHere ? "只留在这台设备上。" : "下次打开 Spark 时，核对内容和目标后再提交。")
                .font(font(12.5)).foregroundStyle(colours.muted).multilineTextAlignment(.center)
        }
        .padding(EdgeInsets(top: 8, leading: 20, bottom: 46, trailing: 20))
        .accessibilityElement(children: .combine)
    }

    private func cancel() {
        guard !saved, !cancelled else { return }
        cancelled = true
        done(false)
    }

    private var canSave: Bool {
        shared?.isEmpty == false && !saving && !saved && !cancelled
            && (shared?.visiblePage?.kind != .partial || confirmedPartial)
    }

    private func store() {
        guard let shared, canSave else { return }
        // Stays set while the sheet closes, so a second tap cannot store it twice.
        saving = true
        Task {
            // The words on the button are drawn before the files are written.
            await Task.yield()
            guard !Task.isCancelled, !cancelled, shared.visiblePage?.kind != .partial || confirmedPartial else {
                saving = false
                return
            }
            write(shared)
        }
    }

    private func write(_ shared: ShareIntake) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try save(shared, ShareChoice(title: title.isEmpty ? shared.title : title, remark: remark.trimmingCharacters(in: .whitespacesAndNewlines),
                                         staysHere: staysHere, later: isLater))
        } catch {
            problem = message(error)
            saving = false
            return
        }
        withAnimation(still ? nil : .easeOut(duration: 0.2)) { saved = true }
        AccessibilityNotification.Announcement("已保存").post()
        Task {
            try? await Task.sleep(for: .seconds(1))
            done(true)
        }
    }
}

/// The one button that is filled. Its look may change, so it stands here alone.
private struct ShareSaveStyle: ButtonStyle {
    let colours: ShareColours
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(colours.onAccent)
            .background(colours.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
    }
}

/// The two buttons at the lower right of the Mac's window.
private struct ShareSmallStyle: ButtonStyle {
    let colours: ShareColours
    let filled: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14)).padding(.horizontal, 18).padding(.vertical, 6)
            .foregroundStyle(filled ? colours.onAccent : colours.ink)
            .background(filled ? colours.accent : colours.soft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(filled ? colours.accent : colours.rule) }
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
            .contentShape(.rect)
    }
}

private struct Thumbnail: View {
    let data: Data
    let fill: Color
    @State private var picture: CGImage?

    var body: some View {
        fill.aspectRatio(1, contentMode: .fit)
            .overlay { if let picture { Image(decorative: picture, scale: 1).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .task { picture = ShareIntake.thumbnail(data) }
    }
}
