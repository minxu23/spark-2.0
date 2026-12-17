import SwiftUI
import AppKit

@MainActor @Observable
final class LibrarySession {
    static let key = "localLibrary.location.v1"
    enum Phase {
        case scanning, confirm(LibraryPreview), loading, failure(String)
    }
    private let defaults: UserDefaults?
    private(set) var workspace = Workspace()
    private(set) var phase: Phase?
    private(set) var choosing = false
    private(set) var welcome = !ReaderPreferences.preview
    private var started = false
    private var task: Task<Void, Never>?
    var busy: Bool { choosing || phase != nil }

    init(defaults: UserDefaults? = .standard) { self.defaults = defaults }

    func restore() {
        guard !started else { return }
        started = true
        #if DEBUG
        if ReaderPreferences.preview,CommandLine.arguments.contains("--sample-shelves") {
            workspace.go(.library)
            if let kind=CommandLine.arguments.last,ShelfCatalog.kinds.contains(kind) {
                workspace.libraryScope=kind
            }
            return
        }
        #endif
        guard !ReaderPreferences.preview, let data = defaults?.data(forKey: Self.key),
              let location = try? JSONDecoder().decode(LibraryLocation.self, from: data) else { return }
        inspect(location.folder, expected: location)
    }

    func choose() {
        guard !choosing else { return }
        cancel()
        choosing = true
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.directoryURL = workspace.local?.location.folder
        panel.message = "选择本机资料库文件夹。确认打开前只统计文件。"
        panel.prompt = "检查文件夹"
        panel.begin { [weak self] response in
            guard let self else { return }
            self.choosing = false
            if response == .OK, let url = panel.url { self.inspect(url.resolvingSymlinksInPath()) }
        }
    }

    func inspect(_ folder: URL, expected: LibraryLocation? = nil) {
        cancel()
        phase = .scanning
        task = Task {
            do {
                let location = try LibraryLocation(folder)
                if let expected, expected != location { throw LibraryIssue.changed }
                let preview = try await LocalLibrary.scan(location)
                try Task.checkCancellation()
                if expected == nil { phase = .confirm(preview) }
                else { try await activate(preview) }
            } catch { fail(error) }
        }
    }

    func confirm() {
        guard case .confirm(let preview) = phase else { return }
        phase = .loading
        task = Task {
            do { try await activate(preview) }
            catch { fail(error) }
        }
    }

    private func activate(_ preview: LibraryPreview) async throws {
        try Task.checkCancellation()
        phase = .loading
        let cache = defaults === UserDefaults.standard && !ReaderPreferences.preview
            ? FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?.appendingPathComponent("Spark2/Index") : nil
        let library = try await LocalLibrary.load(preview,replacing:workspace.local,cacheDirectory:cache)
        try Task.checkCancellation()
        let saved = try JSONEncoder().encode(library.location)
        if workspace.local?.location == library.location {
            workspace.reload(library)
        } else {
            workspace.jobs?.stopService()
            workspace = Workspace(local: library, defaults: defaults)
        }
        if welcome { workspace.go(.today) }
        welcome = false
        defaults?.set(saved, forKey: Self.key)
        phase = nil
    }

    func refresh() {
        guard workspace.jobs?.busy != true else {return}
        guard let current = workspace.local, !busy else { return }
        inspect(current.location.folder, expected: current.location)
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = nil
    }

    func resumeLibrary() { welcome = false }

    func returnToStart() {
        cancel()
        welcome = true
    }

    func showDemo() {
        cancel()
        defaults?.removeObject(forKey: Self.key)
        welcome = false
        workspace.jobs?.stopService()
        workspace = Workspace()
    }

    private func fail(_ error: Error) {
        if !Task.isCancelled { phase = .failure(error.localizedDescription) }
    }
}

extension FocusedValues {
    @Entry var librarySession: LibrarySession?
}

struct LibraryCommands: Commands {
    @FocusedValue(\.librarySession) private var session
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("新建随手记"){session?.workspace.tools("收录")}
                .keyboardShortcut("n",modifiers:[.command,.shift]).disabled(session?.workspace.local==nil)
            Button("管理订阅"){session?.workspace.tools("订阅")}
                .keyboardShortcut("u",modifiers:[.command,.shift]).disabled(session?.workspace.local==nil)
            Button("资料库起始页") { session?.returnToStart() }.disabled(session?.busy != false)
            Button("打开资料库…") { session?.choose() }
                .keyboardShortcut("o").disabled(session?.busy != false)
            Button("刷新资料库") { session?.refresh() }
                .keyboardShortcut("r").disabled(session?.workspace.local == nil || session?.workspace.jobs?.busy == true || session?.busy != false)
        }
    }
}

struct LibraryWindow: View {
    @State private var session = LibrarySession()
    var body: some View {
        Group {
            if session.welcome { WelcomeView(session:session) }
            else {
                WorkspaceView(workspace: session.workspace, session: session)
                    .id(ObjectIdentifier(session.workspace))
            }
        }
            .focusedSceneValue(\.librarySession, session)
            .onAppear { session.restore() }
            .onDisappear { session.cancel() }
            .sheet(isPresented: Binding(get: { session.phase != nil }, set: { if !$0 { session.cancel() } })) {
                LibraryDialog(session: session)
            }
    }
}

struct LibraryDialog: View {
    let session: LibrarySession
    @Environment(ReaderPreferences.self) private var prefs
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch session.phase {
            case .scanning, .loading:
                HStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    if case .loading = session.phase { Text("正在核对资料库变动…") }
                    else { Text("正在检查文件夹…") }
                    Spacer()
                    Button("取消") { session.cancel() }.keyboardShortcut(.cancelAction)
                }
            case .confirm(let preview):
                Label("确认打开资料库", systemImage: "folder").font(.title2.bold())
                VStack(alignment: .leading, spacing: 8) {
                    Text(preview.location.folder.path).textSelection(.enabled).lineLimit(4).truncationMode(.middle)
                    Text("\(preview.files.count) 篇 Markdown　·　\(preview.attachments) 个其他文件")
                        .font(.headline)
                    if let prefix = preview.sparkPrefix {
                        Text(prefix.isEmpty ? "已识别 Spark 内容目录" : "已识别 Spark 库，仅打开 Spark 和 output 两个目录。")
                            .foregroundStyle(prefs.accent)
                    }
                    if preview.skipped > 0 { Text("已排除 \(preview.skipped) 项").foregroundStyle(Theme.muted) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(Theme.sidebar, in: .rect(cornerRadius: 10))
                if preview.files.isEmpty {
                    Text("文件夹中暂无可索引的 Markdown。可以打开空库，添加文件后按 ⌘R 刷新。")
                }
                Text("打开只读取资料。保存、确认编辑或更新订阅时才写入文件。新划线、批注、收藏及进度单独保存在本机。下次启动会重新打开此位置。")
                    .foregroundStyle(Theme.muted).lineSpacing(4)
                HStack {
                    Button("重新选择…") { session.choose() }
                    Spacer()
                    Button("取消") { session.cancel() }.keyboardShortcut(.cancelAction)
                    Button("打开资料库") { session.confirm() }.keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
            case .failure(let message):
                Label("无法打开资料库", systemImage: "folder.badge.questionmark").font(.title2.bold())
                Text(message).foregroundStyle(Theme.muted).lineSpacing(4)
                HStack {
                    if session.workspace.local == nil { Button("使用示例库") { session.showDemo() } }
                    Spacer()
                    Button("取消") { session.cancel() }.keyboardShortcut(.cancelAction)
                    Button("选择文件夹…") { session.choose() }.keyboardShortcut(.defaultAction)
                }
            case nil: EmptyView()
            }
        }
        .padding(26).frame(width: 480).background(Theme.paper).foregroundStyle(Theme.ink).tint(prefs.control)
    }
}

struct LibraryActions: View {
    let session: LibrarySession
    var body: some View {
        if let local = session.workspace.local {
            Text(local.location.folder.path).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
            Text("本机 · \(local.articles.count) 篇资料 · 跳过 \(local.skipped) 项").foregroundStyle(Theme.muted)
            Text("新笔记与阅读进度保存在本机，返回示例库后仍保留。").font(.caption).foregroundStyle(.secondary)
            Button("刷新资料库") { session.refresh() }
        }
        Button("打开资料库…") { session.choose() }
        if session.workspace.local != nil {
            Button("返回示例库") { session.showDemo() }.help("忘记当前文件夹位置。原文件不会改变。")
        }
    }
}
