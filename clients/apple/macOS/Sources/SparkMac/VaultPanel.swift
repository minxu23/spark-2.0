import AppKit
import PDFKit
import SparkMobile
import SwiftUI

/// Reads the vault of Spark 1.0 after the password is entered. It never changes the vault. The page can be left and found
/// again while the vault stays open; `VaultGuard` locks it.
struct VaultPanel: View {
    /// The page behind the entry in the sidebar. Can't be the id of a project.
    static let route = "#vault"
    let library: URL?
    @State private var session: VaultSession
    @State private var password = ""
    @State private var isShown = false
    @State private var selection: String?
    @State private var showsPDF = false
    @State private var exported: URL?
    @State private var monitor: Any?
    @State private var host = HostWindow()
    @State private var picker: NSOpenPanel?
    @State private var focus: VaultPasswordField.Focus? = .end
    @AppStorage("spark2.vault.list.width") private var listWidth = 270.0
    /// The width while the line is dragged, kept when it is let go.
    @State private var dragged: Double?
    @Environment(ReaderPreferences.self) private var prefs

    init(library: URL?, session: VaultSession) {
        self.library = library
        _session = State(initialValue: session)
        _selection = State(initialValue: session.item?.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("保险箱").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if session.unlocked { Text("\(session.items.count) 篇 · 只读").foregroundStyle(Theme.muted) }
                Spacer()
                if session.unlocked {
                    Button("锁定", systemImage: "lock") { session.lock() }.accessibilityIdentifier("vault.lock")
                }
            }.padding(18)
            Divider()
            if session.unlocked { reading } else { door }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.paper).foregroundStyle(Theme.ink).tint(prefs.control)
        .background(host)
        .onAppear {
            session.look(near: library)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { event in
                // Work in another window is no use of the vault.
                MainActor.assumeIsolated { if let window = host.window, event.window === window { session.touch() } }
                return event
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            password = ""
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                session.lockIfIdle()
                // One that can be read on the screen goes sooner.
                if !password.isEmpty, session.isQuiet(for: isShown ? .seconds(60) : VaultSession.idle) {
                    password = ""
                    isShown = false
                    session.message = "一段时间没有操作，已清空输入的密码。"
                }
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in close() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in close() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in close() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked"))) { _ in close() }
        .onChange(of: session.unlocked) {
            // Gone as soon as it was right, also when the vault is locked again while the titles still load.
            if session.unlocked { password = ""; isShown = false }
            // A folder panel left open must not outlive the lock.
            picker?.cancel(nil)
            selection = nil
            exported = nil
            showsPDF = false
        }
        .onChange(of: selection) { _, id in
            exported = nil
            showsPDF = false
            if let id { Task { await session.open(id) } }
        }
    }

    private var door: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock").font(.system(size: 34)).foregroundStyle(prefs.signal).accessibilityHidden(true)
            if let box = session.box {
                Text("输入在 Spark 1.0 设置的保险箱密码").font(.headline)
                Text(verbatim: box.folder.path).font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle)
                HStack(spacing: 8) {
                    VaultPasswordField(text: $password, focus: $focus, isShown: isShown, submit: unlock) {
                        session.message = "刚才的字符不是英文键盘能打出的，没有收进去。密码里确实有的话，点眼睛图标后粘贴进来。"
                    }
                    .id(isShown)
                        .frame(width: 280).disabled(session.busy)
                    Button(isShown ? "隐藏密码" : "显示密码", systemImage: isShown ? "eye.slash" : "eye") {
                        isShown.toggle()
                        focus = .end
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(isShown ? "隐藏密码" : "显示密码")
                    .accessibilityIdentifier("vault.reveal")
                }
                if !password.isEmpty {
                    Text(VaultSession.describe(password)).font(.caption).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center).accessibilityIdentifier("vault.count")
                }
                HStack {
                    Button("换一个资料库…", action: choose).disabled(session.busy)
                    Button("解锁", action: unlock).buttonStyle(.borderedProminent)
                        .disabled(password.isEmpty || session.busy).accessibilityIdentifier("vault.unlock")
                }
                if session.busy { ProgressView().controlSize(.small) }
            } else {
                Text("当前资料库里没有保险箱").font(.headline)
                Text("迁移资料库时不会复制保险箱。请选择 1.0 正在使用的资料库文件夹，Spark 2.0 只读取，不会改动。")
                    .foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                Button("选择 1.0 的资料库…", action: choose).buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("vault.choose")
            }
            if !session.message.isEmpty { Text(session.message).foregroundStyle(Theme.gold) }
            Text("解开的内容只留在内存里，不进入搜索、备份、同步，也不会发给模型。忘记密码无法找回。")
                .font(.caption).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 460, maxHeight: .infinity)
        .onAppear { focus = .end }
    }

    private var reading: some View {
        GeometryReader { space in
            let widest = max(180, min(480, space.size.width - 300))
            let width = min(max(dragged ?? listWidth, 180), widest)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    List(session.items, selection: $selection) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.title).lineLimit(2)
                            Text(verbatim: [item.kind, item.source, item.date].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                        }.padding(.vertical, 3).tag(item.id)
                    }
                    .scrollContentBackground(.hidden)
                    VStack(alignment: .leading, spacing: 4) {
                        if session.busy { Label("正在读取标题…", systemImage: "ellipsis") }
                        if session.damaged > 0 { Text("\(session.damaged) 篇打不开，文件可能已损坏或来自更新版本。") }
                        if session.waiting > 0 { Text("\(session.waiting) 篇还没从 iCloud 下载到这台 Mac。") }
                    }.font(.caption).foregroundStyle(Theme.muted).padding(10)
                }
                .frame(width: width).background(Theme.sidebar)
                Divider()
                    .overlay {
                        Color.clear.frame(width: 9).contentShape(Rectangle())
                            .onHover { ($0 ? NSCursor.resizeLeftRight : .arrow).set() }
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("vault.reading"))
                                .onChanged { dragged = min(max($0.location.x, 180), widest) }
                                .onEnded { _ in
                                    if let dragged { listWidth = dragged }
                                    dragged = nil
                                })
                            .accessibilityElement()
                            .accessibilityLabel("列表宽度")
                            .accessibilityValue("\(Int(width))")
                            .accessibilityAdjustableAction { listWidth = min(max(width + ($0 == .increment ? 20 : -20), 180), widest) }
                    }
                    .zIndex(1)
                if let item = session.item, item.id == selection { article(item) } else {
                    Text(session.message.isEmpty ? (session.items.isEmpty && !session.busy ? "保险箱是空的" : "选择一篇阅读") : session.message)
                        .foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .coordinateSpace(.named("vault.reading"))
        }
    }

    private func article(_ item: VaultItem) -> some View {
        let pdf = item.files.dropFirst().first { $0.path.lowercased().hasSuffix(".pdf") }
        return VStack(spacing: 0) {
            HStack {
                if pdf != nil {
                    Picker("显示", selection: $showsPDF) {
                        Text("正文").tag(false)
                        Text("PDF 原件").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Spacer()
                if let exported {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([exported]) }.buttonStyle(.link)
                }
                Button("导出原件…") { export(item) }.accessibilityIdentifier("vault.export")
            }.padding(.horizontal, 18).padding(.vertical, 10)
            if !session.message.isEmpty { Text(session.message).foregroundStyle(Theme.gold).padding(.bottom, 6) }
            Divider()
            if showsPDF, let pdf { VaultPDF(bytes: pdf.bytes) } else { VaultArticle(item: item).id(item.id) }
        }
    }

    private func unlock() {
        guard !password.isEmpty, !session.busy else { return }
        Task {
            await session.unlock(password)
            // A wrong one stays, so that it can be shown and corrected. It is selected, and typing replaces it.
            if !session.unlocked { focus = .all }
        }
    }

    private func close() {
        password = ""
        isShown = false
        session.lock()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "选择"
        panel.message = "选择 Spark 1.0 的资料库文件夹。"
        if panel.runModal() == .OK, let url = panel.url { session.choose(url) }
    }

    private func export(_ item: VaultItem) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出到这里"
        panel.message = "导出的正文、附件、备注和摘录没有加密。保险箱里的原件保留不动。"
        picker = panel
        let answer = panel.runModal()
        picker = nil
        guard answer == .OK, let url = panel.url else { return }
        // The vault may have locked while the panel was open.
        guard session.unlocked, session.item?.id == item.id else {
            session.message = "保险箱已锁定，没有导出。"
            return
        }
        session.message = ""
        do { exported = try item.export(to: url, outside: [library].compactMap { $0 } + (session.box?.surroundings ?? [])) } catch { session.message = error.localizedDescription }
    }
}

private struct VaultPDF: NSViewRepresentable {
    let bytes: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: bytes)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}

/// The text with its own pictures. Pictures on the web stay unloaded.
private struct VaultArticle: View {
    let item: VaultItem
    @Environment(ReaderPreferences.self) private var prefs
    @State private var blocks = [ArticleBlock]()
    @State private var excerpts = [[ArticleBlock]]()
    private var size: Double { prefs.layout.size }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text(verbatim: item.summary.title).font(.system(size: size * 1.5, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(verbatim: [item.summary.source, item.summary.date].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: size * 0.75)).foregroundStyle(Theme.muted)
                if let url = item.url { Link("查看原文", destination: url) }
                ForEach(blocks) { VaultBlock(block: $0, item: item) }
                if let remark = item.remark {
                    Text("备注").font(.system(size: size * 1.1, weight: .bold)).padding(.top, 10)
                    LongText(text: remark)
                }
                if !item.excerpts.isEmpty {
                    Text("摘录").font(.system(size: size * 1.1, weight: .bold)).padding(.top, 10)
                    ForEach(Array(excerpts.enumerated()), id: \.offset) { _, excerpt in
                        VStack(alignment: .leading, spacing: 12) { ForEach(excerpt) { VaultBlock(block: $0, item: item) } }
                    }
                }
            }
            // Size, spacing, width and font as set for other articles.
            .font(prefs.layout.body == "system" ? .system(size: prefs.layout.size) : .custom(prefs.layout.body, size: prefs.layout.size))
            .lineSpacing(max(0, (prefs.layout.line - 1.4) * prefs.layout.size))
            .frame(maxWidth: prefs.layout.width, alignment: .leading).frame(maxWidth: .infinity).padding(24)
        }
        .textSelection(.enabled)
        .task {
            blocks = ArticleBlock.parse(item.body, title: item.summary.title)
            excerpts = item.excerpts.map { ArticleBlock.parse($0) }
        }
    }
}

private struct VaultBlock: View {
    let block: ArticleBlock
    let item: VaultItem
    @Environment(ReaderPreferences.self) private var prefs
    private var size: Double { prefs.layout.size }

    var body: some View {
        switch block.kind {
        case .heading(let level, let text): Text(ArticleText.inline(text)).font(.system(size: size * (level <= 2 ? 1.3 : 1.1), weight: .bold))
        case .paragraph(let text): Text(ArticleText.inline(text))
        case .item(let text, let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker).foregroundStyle(Theme.muted)
                Text(ArticleText.inline(text))
            }.padding(.leading, Double(depth) * 18)
        case .quote(let blocks):
            VStack(alignment: .leading, spacing: 8) { ForEach(blocks) { AnyView(VaultBlock(block: $0, item: item)) } }
                .foregroundStyle(Theme.muted).padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.rule).frame(width: 2) }
        case .code(let text), .formula(let text):
            Text(verbatim: text).font(.system(size: size * 0.8, design: .monospaced)).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading).background(Theme.sidebar, in: .rect(cornerRadius: 6))
        case .table(let header, let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
                ForEach(Array(([header] + rows).enumerated()), id: \.offset) { row, cells in
                    GridRow {
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                            Text(ArticleText.inline(cell)).fontWeight(row == 0 ? .semibold : nil)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }.font(.system(size: size * 0.85)).padding(10).background(Theme.sidebar, in: .rect(cornerRadius: 6))
        case .image(let alt, let source):
            if let file = item.attachment(source), let image = NSImage(data: file.bytes) {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: min(image.size.width, 920), maxHeight: 560, alignment: .leading)
                    .accessibilityLabel(alt.isEmpty ? "图片" : alt)
            } else {
                Text(verbatim: "［图片：\(alt.isEmpty ? "未随文章保存" : alt)］").foregroundStyle(Theme.muted)
            }
        case .rule: Divider()
        case .footnote(let label, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: label).font(.system(size: size * 0.7)).foregroundStyle(Theme.accent)
                Text(ArticleText.inline(text)).font(.system(size: size * 0.85))
            }
        }
    }
}

/// Knows the window it is in.
private struct HostWindow: NSViewRepresentable {
    private let view = NSView()
    var window: NSWindow? { view.window }
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// One field for the hidden and the shown password. macOS would put other quotes and dashes into a plain text field,
/// and would select the whole text whenever it takes the focus. A Chinese input method can also slip a character into a
/// hidden field that nobody sees, which 1.0 found out with SwiftUI's field. So, as there, only Roman keyboards may type.
struct VaultPasswordField: NSViewRepresentable {
    enum Focus { case end, all }

    @Binding var text: String
    @Binding var focus: Focus?
    let isShown: Bool
    let submit: () -> Void
    var refused: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = isShown ? RomanTextField() : RomanSecureField()
        field.placeholderString = "保险箱密码"
        field.bezelStyle = .roundedBezel
        field.isBezeled = true
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.isAutomaticTextCompletionEnabled = false
        field.delegate = context.coordinator
        field.setAccessibilityLabel("保险箱密码")
        field.setAccessibilityIdentifier("vault.password")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = context.environment.isEnabled
        // While an input method is composing, the field is ahead of the text.
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { field.stringValue = text }
        (field as? VaultField)?.arrived = { [weak field] in if let field { takeFocus(field) } }
        takeFocus(field)
    }

    /// Without a window yet, the field asks again when it gets one.
    private func takeFocus(_ field: NSTextField) {
        guard focus != nil, field.isEnabled else { return }
        DispatchQueue.main.async {
            guard let place = focus, let window = field.window, field.isEnabled, window.makeFirstResponder(field) else { return }
            focus = nil
            guard let editor = field.currentEditor() as? NSTextView else { return }
            Self.quiet(editor)
            let length = (editor.string as NSString).length
            editor.setSelectedRange(place == .all ? NSRange(location: 0, length: length) : NSRange(location: length, length: 0))
        }
    }

    static func quiet(_ editor: NSTextView) {
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.inputContext?.allowedInputSourceLocales = [NSAllRomanInputSourcesLocaleIdentifier]
    }

    /// The system resets the limit whenever the field takes the focus, also by a click.
    private final class RomanSecureField: NSSecureTextField, VaultField {
        var arrived: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { arrived?() }
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted, let editor = currentEditor() as? NSTextView { VaultPasswordField.quiet(editor) }
            return accepted
        }
    }

    private final class RomanTextField: NSTextField, VaultField {
        var arrived: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { arrived?() }
        }

        override class var cellClass: AnyClass? {
            get { OwnEditorCell.self }
            set {}
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted, let editor = currentEditor() as? NSTextView { VaultPasswordField.quiet(editor) }
            return accepted
        }
    }

    /// All plain fields of a window share one editor. With the limits left on it, the search field would refuse Chinese.
    private final class OwnEditorCell: NSTextFieldCell {
        private lazy var editor: NSTextView = {
            let view = NSTextView()
            view.isFieldEditor = true
            return view
        }()

        override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: VaultPasswordField
        init(_ parent: VaultPasswordField) { self.parent = parent }

        func controlTextDidBeginEditing(_ note: Notification) {
            if let editor = note.userInfo?["NSFieldEditor"] as? NSTextView { VaultPasswordField.quiet(editor) }
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            // An older password with other characters can be pasted while it is shown, and corrected when hidden again.
            guard parent.isShown || VaultSession.foreign(field.stringValue) <= VaultSession.foreign(parent.text) else {
                // What stands behind the insertion point was there before.
                let editor = field.currentEditor()
                let behind = (field.stringValue as NSString).length - (editor?.selectedRange.location ?? 0)
                field.stringValue = parent.text
                editor?.selectedRange = NSRange(location: max(0, (parent.text as NSString).length - behind), length: 0)
                NSSound.beep()
                parent.refused()
                return
            }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.submit()
            return true
        }
    }
}

@MainActor private protocol VaultField: NSTextField {
    var arrived: (() -> Void)? { get set }
}
