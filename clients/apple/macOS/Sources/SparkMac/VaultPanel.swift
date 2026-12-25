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
    @State private var position: String?
    @State private var showsPDF = false
    /// The one a link in the text means. Without it, the first.
    @State private var pdfPath: String?
    @State private var exported: URL?
    @State private var monitor: Any?
    @State private var host = HostWindow()
    @State private var picker: NSOpenPanel?
    @State private var focus: VaultPasswordField.Focus? = .end
    @Environment(ReaderPreferences.self) private var prefs

    init(library: URL?, session: VaultSession) {
        self.library = library
        _session = State(initialValue: session)
    }

    var body: some View {
        Group {
            if !session.unlocked { door } else if let item = session.item { article(item) } else { list }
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
            exported = nil
            showsPDF = false
        }
        .onChange(of: session.item?.id) {
            exported = nil
            showsPDF = false
            pdfPath = nil
        }
    }

    private var door: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock").font(.system(size: 34)).foregroundStyle(prefs.signal).accessibilityHidden(true)
            if let box = session.box {
                Text("保险箱已锁定").font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("输入在 Spark 1.0 设置的保险箱密码").foregroundStyle(Theme.muted)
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
                    PageButton("解锁", action: unlock)
                        .disabled(password.isEmpty || session.busy).accessibilityIdentifier("vault.unlock")
                }
                if session.busy { ProgressView().controlSize(.small) }
            } else {
                Text("当前资料库里没有保险箱").font(.headline)
                Text("迁移资料库时不会复制保险箱。请选择 1.0 正在使用的资料库文件夹，Spark 2.0 只读取，不会改动。")
                    .foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                PageButton("选择 1.0 的资料库…", action: choose)
                    .accessibilityIdentifier("vault.choose")
            }
            if !session.message.isEmpty { Text(session.message).foregroundStyle(Theme.gold) }
            Text("解开的内容只留在内存里，不进入搜索、备份、同步，也不会发给模型。忘记密码无法找回。")
                .font(.caption).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 460, maxHeight: .infinity)
        .onAppear { focus = .end }
    }

    private var list: some View {
        PageFrame(column: false, position: $position) { _ in
            PageTitle("保险箱")
            PageStatus(text: "\(session.items.count) 篇，只读，10 分钟无操作后自动锁定") {
                if session.busy { ProgressView().controlSize(.small).accessibilityLabel("正在读取标题") }
                PageLink("锁定") { session.lock() }.accessibilityIdentifier("vault.lock")
            }.padding(.bottom, 8)
            if !session.message.isEmpty { Text(session.message).foregroundStyle(Theme.gold).padding(.vertical, 6) }
            if session.damaged > 0 { Text("\(session.damaged) 篇打不开，文件可能已损坏或来自更新版本。").foregroundStyle(Theme.muted).padding(.vertical, 4) }
            if session.waiting > 0 { Text("\(session.waiting) 篇还没从 iCloud 下载到这台 Mac。").foregroundStyle(Theme.muted).padding(.vertical, 4) }
            ForEach(session.items) { item in
                Button { Task { await session.open(item.id) } } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: item.title).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: [item.kind, item.source, item.date].filter { !$0.isEmpty }.joined(separator: "，"))
                            .font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain).overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
                .id(item.id)
            }
            if session.items.isEmpty && !session.busy { Text("保险箱是空的").foregroundStyle(Theme.muted).padding(.vertical, 18) }
        } side: { EmptyView() }
    }

    private func article(_ item: VaultItem) -> some View {
        let pdfs = item.files.dropFirst().filter { $0.path.lowercased().hasSuffix(".pdf") }
        let pdf = pdfs.first { $0.path == pdfPath } ?? pdfs.first
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { session.close() } label: { Label("保险箱", systemImage: "chevron.left") }
                    .buttonStyle(.plain).foregroundStyle(prefs.accent).accessibilityLabel("返回保险箱").accessibilityIdentifier("vault.back")
                if pdf != nil {
                    Picker("显示", selection: $showsPDF) {
                        Text("正文").tag(false)
                        Text("PDF 原件").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Spacer()
                if let url = item.url { Link("查看原文", destination: url) }
                if let exported {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([exported]) }.buttonStyle(.link)
                }
                Button("导出原件…") { export(item) }.accessibilityIdentifier("vault.export")
                Button("锁定", systemImage: "lock") { session.lock() }.accessibilityIdentifier("vault.lock")
            }.padding(.horizontal, 18).padding(.vertical, 10)
            if !session.message.isEmpty { Text(session.message).foregroundStyle(Theme.gold).padding(.bottom, 6) }
            Divider()
            if showsPDF, let pdf { VaultPDF(bytes: pdf.bytes).id(pdf.path) } else {
                VaultArticle(item: item) {
                    pdfPath = $0.path
                    showsPDF = true
                }.id(item.id)
            }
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
