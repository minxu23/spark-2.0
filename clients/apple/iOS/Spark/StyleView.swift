import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

/// The type, the space and the colours of articles. The page behind it changes at once.
struct StyleView: View {
    /// The settings page has no article behind it.
    var sample = false
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var bodyScale: CGFloat = 1
    @ScaledMetric(relativeTo: .title2) private var headingScale: CGFloat = 1
    @State private var removing: String?
    @State private var importing = false
    @State private var importProblem: String?

    private var fonts: FontShelf { .shared }
    private var device: Appearance { appearance }

    var body: some View {
        @Bindable var appearance = device
        Form {
            if sample {
                Section {
                    preview(appearance.style)
                }
                .listRowBackground(appearance.style.sheet.color ?? Color.tone(.paper))
            }
            Section {
                picker("正文", $appearance.style.body)
                picker("标题", $appearance.style.heading)
                ForEach(fonts.added) { face in
                    LabeledContent(face.title) {
                        Button("删除", role: .destructive) { removing = face.id }.buttonStyle(RoomyButton())
                            .confirmationDialog("删除字体「\(face.title)」？", isPresented: Binding(get: { removing == face.id }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                                Button("删除", role: .destructive) { fonts.remove(face) }
                            } message: { Text("以后要用，需要重新加入。") }
                    }
                }
                Button("从「文件」加入字体") {
                    importProblem = nil
                    importing = true
                }
                .tint(Color.tone(.accent))
                if let problem = importProblem ?? fonts.problem {
                    Text(simplified: problem).foregroundStyle(Color.tone(.warm))
                }
            } header: {
                FormWords("字体")
            }
            .tint(Color.tone(.muted))
            .listRowBackground(Color.tone(.soft))
            Section {
                if appearance.style.size > ReadingStyle.sizes.upperBound {
                    LabeledContent("保留的旧版字号", value: "\(Int(appearance.style.size)) 点")
                    Button("改用 \(Int(ReadingStyle.sizes.upperBound)) 点并调整字号") {
                        appearance.style.size = ReadingStyle.sizes.upperBound
                    }
                } else {
                    slider("字号", $appearance.style.size, ReadingStyle.sizes, step: 1) { "\(Int($0)) 点" }
                }
                slider("行距", $appearance.style.line, ReadingStyle.lines, step: 0.05) { $0.formatted(.number.precision(.fractionLength(2))) }
                slider("页边距", $appearance.style.margin, ReadingStyle.margins, step: 1) { "\(Int($0))点" }
                if appearance.style.width != ReadingStyle().width {
                    Button("恢复跟随书架的栏宽") { appearance.style.width = ReadingStyle().width }
                }
                levels("标题大小", $appearance.style.headings)
                slider("段落间距", Binding(get: { appearance.style.paragraphGap }, set: { appearance.style.customGap = $0 }),
                       0.25...2, step: 0.05) { ($0 * 1.2).formatted(.number.precision(.fractionLength(2))) + " 字" }
                Toggle("两端对齐", isOn: $appearance.style.justified).toggleStyle(.palette)
                Toggle("标题用主题色", isOn: $appearance.style.tinted).toggleStyle(.palette)
            } header: {
                FormWords("排版")
            }
            .tint(Color.tone(.muted))
            .listRowBackground(Color.tone(.soft))
            Section {
                Picker("外观", selection: $appearance.shade) {
                    Text("跟随系统").tag(Appearance.Shade.system)
                    Text("云淡风轻").tag(Appearance.Shade.light)
                    Text("夜黑风高").tag(Appearance.Shade.dark)
                }
                .id("外观" + appearance.palette.rawValue)
                Picker("文章底色", selection: $appearance.style.sheet) {
                    ForEach(ReadingStyle.Sheet.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .id("文章底色" + appearance.palette.rawValue)
            } header: {
                FormWords("颜色")
            }
            .tint(Color.tone(.muted))
            .listRowBackground(Color.tone(.soft))
            IconChoice()
            Section {
                Button("恢复默认版式") { appearance.style = ReadingStyle() }
            } footer: {
                FormWords("版式只存在这台设备上。文字大小还会跟随系统设置。")
            }
            .listRowBackground(Color.tone(.soft))
        }
        .labeledContentStyle(QuietContent())
        .formPage(appearance.palette)
        .sparkDetailColumn(.form)
        .centred()
        .smallTitle("阅读与外观")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.font]) { result in
            switch result {
            case .success(let url):
                if let name = fonts.add(url) { appearance.style.body = name }
            case .failure(let error):
                let failure = error as NSError
                if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError {
                    importProblem = "没能打开字体文件，请从「文件」重新选择。"
                }
            }
        }
    }

    private func preview(_ style: ReadingStyle) -> some View {
        let size = style.size * Double(bodyScale)
        let text = fonts.font(style.body, size: size, weight: .regular)
        let heading = fonts.font(style.heading, size: 24 * style.headings.scale * Double(headingScale), weight: .semibold)
        let readingScheme = style.sheet.scheme(scheme)
        let ink: Color = style.sheet == .theme ? .tone(.ink)
            : Color(uiColor: UIColor(hex: readingScheme == .dark ? 0xE5E5E5 : 0x202227))
        return VStack(alignment: .leading, spacing: size * 0.85) {
            Text("海边书房").font(Font(heading))
                .foregroundStyle(style.tinted ? Color.tone(.accent) : ink)
            VStack(alignment: .leading, spacing: size * 1.2 * style.paragraphGap) {
                Text("窗外是海，桌上是昨天没读完的那一页。")
                Text("风翻过几页，又翻回来。")
            }
            .font(Font(text))
            .lineSpacing(max(0, size * style.line - Double(text.lineHeight)))
            .foregroundStyle(ink)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine).accessibilityLabel("版式示例")
    }

    // A menu keeps the colour that it was made with, so another palette makes new ones.

    @ViewBuilder private func picker(_ title: String, _ choice: Binding<String>) -> some View {
        Picker(selection: Binding(get: { choice.wrappedValue }, set: {
            importProblem = nil
            choice.wrappedValue = $0
            fonts.prepare($0)
        })) {
            ForEach(fonts.faces) { Text(verbatim: $0.title).tag($0.id) }
            if !fonts.faces.contains(where: { $0.id == choice.wrappedValue }) { Text("缺少的字体").tag(choice.wrappedValue) }
        } label: {
            Text(title)
            if fonts.loading.contains(choice.wrappedValue) { FormWords("正在下载…") }
            else if !fonts.has(choice.wrappedValue) { FormWords("这台设备上没有，先用系统字体显示") }
        }
        .id(title + appearance.palette.rawValue + appearance.shade.rawValue)
        if FontShelf.downloads.contains(where: { $0.id == choice.wrappedValue }),
           !fonts.has(choice.wrappedValue), !fonts.loading.contains(choice.wrappedValue) {
            Button("重试下载「\(title)」字体") { fonts.prepare(choice.wrappedValue) }
        }
    }

    private func levels(_ title: String, _ choice: Binding<ReadingStyle.Level>) -> some View {
        Picker(title, selection: choice) {
            Text("小").tag(ReadingStyle.Level.small)
            Text("标准").tag(ReadingStyle.Level.normal)
            Text("大").tag(ReadingStyle.Level.large)
        }
        .id(title + appearance.palette.rawValue)
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double,
                        _ text: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value.wrappedValue)).foregroundStyle(Color.tone(.muted)).monospacedDigit()
            }
            .accessibilityHidden(true)
            // Use a continuous system slider to keep tick marks off the track.
            Slider(value: Binding(get: { value.wrappedValue }, set: { raw in
                let snapped = range.lowerBound + ((raw - range.lowerBound) / step).rounded() * step
                value.wrappedValue = min(range.upperBound, max(range.lowerBound, snapped))
            }), in: range) { Text(title) }
                .tint(Color.tone(.signal)).frame(minHeight: 44)
                .accessibilityValue(text(value.wrappedValue))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
                    case .decrement: value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
                    @unknown default: break
                    }
                }
        }
    }
}

extension ReadingStyle.Sheet {
    var title: String {
        switch self {
        case .theme: "跟随主题"
        case .cloud: "云舞白"
        case .white: "纯白"
        case .warm: "暖纸"
        case .night: "深色"
        }
    }

    /// The page colour, or nil when it is the colour of the theme.
    var color: Color? {
        switch self {
        case .theme: nil
        case .cloud: Color(uiColor: UIColor(hex: 0xF0EEE9))
        case .white: .white
        case .warm: Color(uiColor: UIColor(hex: 0xF5E8CF))
        case .night: Color(uiColor: UIColor(hex: 0x202227))
        }
    }

    /// A page with its own colour needs words that can be read on it, whatever the system shows.
    func scheme(_ system: ColorScheme) -> ColorScheme {
        switch self {
        case .theme: system
        case .night: .dark
        case .cloud, .white, .warm: .light
        }
    }
}
