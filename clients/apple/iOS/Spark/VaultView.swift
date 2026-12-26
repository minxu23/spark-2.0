import SparkCore
import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

/// 「保险箱」 of Spark 1.0 on this device, for reading only: bringing it here, the password, and the titles.
struct VaultPage: View {
    @Environment(Vault.self) private var vault
    @Environment(Place.self) private var place
    @Environment(\.scenePhase) private var phase
    @State private var password = ""
    @State private var isShown = false
    @State private var words = ""
    @State private var picking = false
    @State private var removing = false
    @State private var changing = false
    /// 「面容 ID」 or what else this device has.
    @State private var quick: String?
    @State private var isKept = false
    @State private var note: String?

    var body: some View {
        @Bindable var place = place
        List {
            if let problem = vault.problem ?? note { Note(text: problem).plainRow() }
            if !vault.isLoaded { working("正在读取…") } else if vault.isBringing { bringing } else if vault.isOpen { titles } else if let count = vault.count { door(count) } else {
                line("可以把 Spark 1.0 的保险箱放一份到这台设备，用原来的密码打开，只能阅读。")
                bring
            }
        }
        .pageList().centred().solidTop()
        .smallTitle("保险箱")
        .toolbar {
            if vault.isOpen { ToolbarItem(placement: .topBarTrailing) { Button("锁上保险箱", systemImage: "lock.open", action: vault.lock).tint(Color.tone(.ink)) } }
        }
        .subPage()
        .navigationDestination(item: $place.vaultItem) { VaultReader(item: $0).id($0.id) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            note = nil
            Task {
                guard await vault.bring(PickedVault(folder)) else { return }
                // It may be another vault, with another key.
                VaultKey.forget()
                (isKept, changing) = (false, false)
            }
        }
        .confirmationDialog("从这台设备上移除保险箱？", isPresented: $removing, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                VaultKey.forget()
                (isKept, changing) = (false, false)
                Task { await vault.remove() }
            }
        } message: { Text("只删除这台设备上的一份。1.0 资料库里的原件不受影响。") }
        .veiled()
        .task {
            await vault.look()
            // What the keychain kept from before Spark was deleted fits nothing here.
            if vault.count == nil { VaultKey.forget() }
            (quick, isKept) = (VaultKey.name, VaultKey.isKept)
        }
        .onChange(of: vault.isOpen) {
            (password, isShown, words, note) = ("", false, "", nil)
            if !vault.isOpen { place.vaultItem = nil }
        }
        // Not on the way to the face, which only puts Spark behind for a moment.
        .onChange(of: phase) { if phase == .background { (password, isShown) = ("", false) } }
    }

    private func line(_ text: String) -> some View { Text(simplified: text).lettered(.summary).foregroundStyle(Color.tone(.muted)).fixedSize(horizontal: false, vertical: true).plainRow() }
    private func working(_ text: String) -> some View { HStack(spacing: 10) { ProgressView(); Text(simplified: text).monospacedDigit() }.foregroundStyle(Color.tone(.muted)).plainRow() }

    // MARK: Bringing it here

    @ViewBuilder private var bring: some View {
        Button("选择「保险箱」文件夹") { picking = true }.buttonStyle(PrimaryButton()).plainRow()
        line("先在电脑上把 1.0 资料库里的「保险箱」文件夹传到这台设备的「文件」App，再在这里选它。放进来的仍是加密文件，原来的保险箱不会改动。")
    }

    @ViewBuilder private var bringing: some View {
        working(vault.progress.all == 0 ? "正在放进来…" : "正在放进来，\(vault.progress.done.words) / \(vault.progress.all.words)")
        Button("停止", action: vault.stopBringing).buttonStyle(RoomyButton()).plainRow()
    }

    // MARK: Locked

    @ViewBuilder private func door(_ count: Int) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "lock").accessibilityHidden(true)
            Text("\(count.words) 篇")
        }
        .lettered(.shelf).foregroundStyle(Color.tone(.ink)).accessibilityElement(children: .combine).accessibilityLabel("已锁上，\(count.words) 篇").plainRow()
        HStack(spacing: 4) {
            Group {
                // The plain field takes an English keyboard only: another one would change quotes and dashes without a word. Other signs can be pasted.
                if isShown { TextField("1.0 里设的密码", text: $password).keyboardType(.asciiCapable) } else { SecureField("1.0 里设的密码", text: $password) }
            }
            .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.go).onSubmit(unlock)
            .foregroundStyle(Color.tone(.ink)).frame(minHeight: 48)
            Button(isShown ? "隐藏密码" : "显示密码", systemImage: isShown ? "eye.slash" : "eye") { isShown.toggle() }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.tone(.muted)).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .padding(.leading, 16).padding(.trailing, 4).background(Color.tone(.side), in: .rect(cornerRadius: 24, style: .continuous)).plainRow()
        Button(vault.isUnlocking ? "正在解锁…" : "解锁", action: unlock).buttonStyle(PrimaryButton()).disabled(vault.isBusy || password.isEmpty).plainRow()
        if isKept, let quick { Button("用\(quick)解锁", action: unlockQuickly).buttonStyle(RoomyButton()).disabled(vault.isBusy).plainRow() }
        line("只能阅读。解密后的内容只在内存里，不进搜索、同步和模型。离开 Spark 一分钟后会自动锁上。")
        if changing {
            line("重新选择会换掉这台设备上的一份。")
            bring
        } else { Button("更换保险箱") { changing = true }.buttonStyle(RoomyButton()).disabled(vault.isBusy).plainRow() }
        Button("从这台设备上移除", role: .destructive) { removing = true }.buttonStyle(RoomyButton()).disabled(vault.isBusy).plainRow()
    }

    private func unlock() {
        note = nil
        Task { await vault.unlock(password) }
    }

    private func unlockQuickly() {
        note = nil
        Task {
            if let key = await VaultKey.read() {
                switch await vault.unlock(key: key) {
                case .opened: break
                case .wrong:
                    VaultKey.forget()
                    note = "\(quick ?? "")对不上这个保险箱，请用密码。"
                case .untried: if !vault.isOpen { note = "没有解锁，请再试一次。" }
                }
            }
            isKept = VaultKey.isKept
        }
    }

    // MARK: Open

    @ViewBuilder private var titles: some View {
        if let items = vault.items {
            let wanted = words.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = wanted.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(wanted) || $0.source.localizedCaseInsensitiveContains(wanted) }
            HStack(spacing: 10) {
                Image(.search).accessibilityHidden(true)
                TextField("搜索标题和来源", text: $words).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search).foregroundStyle(Color.tone(.ink)).frame(minHeight: 46)
            }
            .foregroundStyle(Color.tone(.muted)).padding(.horizontal, 16).background(Color.tone(.side), in: .rect(cornerRadius: 23, style: .continuous)).plainRow()
            line("\(found.count.words) 篇")
            ForEach(found) { item in
                let detail = item.problem ?? [item.source, item.date, item.kind, item.isCopy ? "另一份副本" : ""].filter { !$0.isEmpty }.joined(separator: "，")
                Group {
                    if item.problem == nil { Button { place.vaultItem = item } label: { PlainRow(item.title, detail) }.buttonStyle(.plain) } else { PlainRow(item.title, detail, tone: .warm) }
                }
                .linedRow(isLast: item == found.last)
            }
            if let quick {
                Toggle("用\(quick)解锁", isOn: Binding(get: { isKept }, set: keep)).toggleStyle(.palette).foregroundStyle(Color.tone(.ink)).padding(.top, 14).plainRow()
                line("密码仍然可用。这台设备上登记过的面容或指纹都能打开；登记有变化后，要重新打开这一项。")
            }
        } else { working("正在读取标题，\(vault.progress.done.words) / \(vault.progress.all.words)") }
    }

    private func keep(_ on: Bool) {
        guard on else {
            VaultKey.forget()
            isKept = false
            return
        }
        Task {
            // Only the key of what is open after the question. Another window may have locked or changed it meanwhile.
            guard await VaultKey.confirm(), let key = vault.copyOfKey else { return }
            isKept = VaultKey.keep(key)
        }
    }
}

/// One article of the vault, in the type of all others. Nothing can be marked in it, and nothing about the reading is kept.
private struct VaultReader: View {
    let item: Vault.Item
    @Environment(Vault.self) private var vault
    @Environment(Place.self) private var place
    @State private var opened: Opened?
    @State private var problem: String?
    @State private var isStyling = false
    /// The same for every article that has translations.
    @AppStorage("reading.language") private var language = Bilingual.Language.both
    @Environment(\.colorScheme) private var system
    @Environment(\.legibilityWeight) private var weight
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken
    /// Percent, because the metric rounds to parts of a point.
    @ScaledMetric(relativeTo: .body) private var percent = 100.0

    private struct Opened {
        let texts: [VaultText]
        let marking: [Marking]
        let others: [String]

        init(_ found: VaultItem) {
            texts = found.texts
            marking = texts.map { _ in Marking() }
            others = found.others(than: texts)
        }

        /// The text in which a footnote or a file was tapped.
        func tapped(_ has: (Marking) -> Bool) -> (page: ReaderPage, marking: Marking)? { marking.firstIndex(where: has).map { (texts[$0].page, marking[$0]) } }
    }

    private var paper: Color { appearance.style.sheet.color ?? Color.tone(.paper) }

    var body: some View {
        let scheme = appearance.style.sheet.scheme(system)
        let look = Look(style: appearance.style, size: appearance.style.size * percent / 100, dark: scheme == .dark, palette: appearance.palette, fonts: FontShelf.shared.version, bold: weight == .bold)
        let isTranslated = opened?.texts.first?.page.bilingual(in: .body) != nil
        // Not a group: an empty one never appears.
        ZStack {
            // Locked, the page goes at once, and not only when it has slid away.
            if vault.isOpen, let opened { text(opened, isTranslated ? language : .both) } else if let problem { ScrollView { Note(text: problem).padding(21) } } else { ProgressView("正在解密…") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.look, look).environment(\.colorScheme, scheme)
        .background(paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(paper, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.style.sheet == .theme ? nil : scheme, for: .navigationBar)
        .toolbar {
            if isTranslated { ToolbarItem(placement: .principal) { LanguageCapsule(choice: $language) } }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { isStyling = true } label: { Text(verbatim: "Aa").font(.system(size: 18, weight: .semibold)) }.accessibilityLabel("阅读与外观")
                Button("锁上保险箱", systemImage: "lock.open", action: vault.lock)
            }
        }
        .countsAsReading()
        .sheet(isPresented: $isStyling) {
            NavigationStack { StyleView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { isStyling = false } } } }
                .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(item: Binding(get: { opened?.tapped { $0.footnote != nil }?.marking.footnote }, set: { _ in opened?.marking.forEach { $0.footnote = nil } })) { note in
            FootnoteView(label: note.label, text: opened?.tapped { $0.footnote != nil }?.page.footnote(note.label, in: note.section)).veiled(whenLocked: true)
        }
        .fullScreenCover(item: Binding(get: { opened?.tapped { $0.file != nil }?.marking.file }, set: { _ in opened?.marking.forEach { $0.file = nil } })) { file in
            if let page = opened?.tapped({ $0.file != nil })?.page { FileCover(page: page, name: file.name).veiled(whenLocked: true) }
        }
        .veiled()
        .task {
            FontShelf.shared.prepare(appearance.style.body)
            FontShelf.shared.prepare(appearance.style.heading)
        }
        // Only one sheet can be there, so the text under this one is for looking.
        .onChange(of: isStyling) { opened?.marking.forEach { $0.isStyling = isStyling } }
        // Locked, the text goes, and what lies over it.
        .onChange(of: vault.isOpen) { if !vault.isOpen { (opened, isStyling, place.vaultItem) = (nil, false, nil) } }
        .task {
            guard opened == nil else { return }
            do {
                opened = try await vault.article(item.id).map(Opened.init)
                if opened == nil { problem = "保险箱已锁上。" }
            } catch { problem = error.localizedDescription }
        }
    }

    private func text(_ opened: Opened, _ language: Bilingual.Language) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    ArticleTitle(text: item.title)
                    Text(simplified: [item.kind, item.source, item.date].filter { !$0.isEmpty }.joined(separator: "，")).font(.meta).foregroundStyle(Color.tone(.muted))
                }
                .padding(.vertical, 24).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
                .padding(.bottom, 20)
                ForEach(opened.texts) { one in
                    if let heading = one.heading { SectionTitle(heading).padding(.top, 24).padding(.bottom, 12) }
                    VaultWords(page: one.page, language: one.id == 0 ? language : .both, spoken: spoken).environment(opened.marking[one.id])
                }
                if !opened.others.isEmpty {
                    SectionTitle("附件").padding(.top, 24)
                    ForEach(opened.others, id: \.self) { name in
                        Button { opened.marking[0].file = .init(name: name) } label: { Label { Text(verbatim: name).multilineTextAlignment(.leading) } icon: { Image(systemName: "paperclip") } }.buttonStyle(RoomyButton())
                    }
                }
            }
            .frame(maxWidth: appearance.style.width)
            .padding(.horizontal, appearance.style.margin).padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
    }
}

/// The rows of one text. Its body is only rows, so that the page makes them as they come into sight.
private struct VaultWords: View {
    let page: ReaderPage
    let language: Bilingual.Language
    let spoken: Bool

    var body: some View {
        // VoiceOver reads one paragraph after the other.
        let shown = page.shown(asSummary: false, in: language), rows = spoken ? shown.map(ReadingRow.block) : ReadingRow.rows(shown, start: nil)
        ForEach(rows) { row in
            switch row {
            case .block(let block): BlockView(block: block, page: page, section: .body)
            case .run(let pieces): RunView(pieces: pieces, page: page, section: .body) { _ in }
            }
        }
    }
}

/// Hides a page of the vault while Spark is not in front, also in the last picture that the system takes of it.
private struct Veil: ViewModifier {
    /// What lies over an article slides away after the vault was locked, and shows nothing on its way.
    let whenLocked: Bool
    @Environment(Vault.self) private var vault
    @State private var name = UUID()
    @State private var isUp = false
    /// Of this window. Another one may still be in front.
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.overlay {
            if vault.isCovered || phase != .active || whenLocked && !vault.isOpen {
                Color.tone(.paper).overlay { Image(systemName: "lock").font(.largeTitle).foregroundStyle(Color.tone(.muted)) }.ignoresSafeArea().accessibilityHidden(true)
                    // The way out of what lies over a locked article stays open.
                    .allowsHitTesting(!whenLocked || vault.isOpen)
            }
        }
        // Every layer says so, because an article may lie over the titles and a file over the article.
        .onAppear { isUp = true }
        .onDisappear {
            isUp = false
            vault.show(name, false)
        }
        // A window behind others shows nothing, although its pages never disappear.
        .onChange(of: isUp && phase != .background, initial: true) { vault.show(name, $1) }
    }
}

private extension View {
    func veiled(whenLocked: Bool = false) -> some View { modifier(Veil(whenLocked: whenLocked)) }
}
