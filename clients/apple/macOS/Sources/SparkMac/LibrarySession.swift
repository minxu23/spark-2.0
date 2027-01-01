import SwiftUI
import AppKit

@MainActor @Observable
final class LibrarySession {
    static let key = "localLibrary.location.v1"
    enum Phase {
        case scanning, confirm(LibraryPreview), loading, stopping, failure(String)
    }
    private let defaults: UserDefaults?
    private(set) var workspace = Workspace()
    private(set) var phase: Phase?
    private(set) var choosing = false
    private(set) var welcome = !ReaderPreferences.preview
    private var started = false
    @ObservationIgnored var searchRoot: URL?
    private(set) var opening: [Article]?
    var openingSelection: String? {
        didSet { if openingSelection != oldValue { openingParagraph = nil } }
    }
    // Keep the welcome artwork visible until the reader picks an article.
    var showsWelcomePage: Bool { welcome && openingSelection == nil }
    var openingParagraph: Int?
    private func clearOpening() {
        opening = nil
        openingSelection = nil
    }
    /// Asked before a workspace closes whose drafts exist only in memory.
    @ObservationIgnored var confirmLoss: @MainActor ([String]) -> Bool = ServiceExit.confirmLoss
    private var task: Task<Void, Never>?
    @ObservationIgnored private(set) var catchingUp: Task<Void, Never>?
    /// Something changed while the folder was being read, or while it could not be read yet.
    @ObservationIgnored private var changedAgain = false
    @ObservationIgnored private var watch: LibraryWatch?
    var busy: Bool { choosing || phase != nil }
    var stopping: Bool { if case .stopping = phase { true } else { false } }

    /// Where the list of a migration lies, and what the phones have.
    private let moves: PersonalStore

    init(defaults: UserDefaults? = .standard, moves: PersonalStore = .own) { (self.defaults, self.moves) = (defaults, moves) }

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
        guard !choosing, !stopping else { return }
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
        guard !stopping else { return }
        cancel()
        if expected != nil, welcome, workspace.local == nil { opening = [] }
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
        guard workspace.local?.location == preview.location || mayClose() else { return }
        phase = .loading
        task = Task {
            do { try await activate(preview) }
            catch { fail(error) }
        }
    }

    private func mayClose() -> Bool {
        let unsent = workspace.unsent()
        return unsent.isEmpty || confirmLoss(unsent)
    }

    private func activate(_ preview: LibraryPreview) async throws {
        try Task.checkCancellation()
        phase = .loading
        let index = workspace.local?.location == preview.location ? workspace.local?.index : nil
        var prior = workspace.local
        if welcome, prior == nil {
            opening = []
            if preview.files.count > 40 {
                let journal = ReadingJournal(preview.location, defaults: defaults)
                let ordered = await journal.openingOrder.ordered(preview)
                for limit in [40, 80, 160] {
                    try Task.checkCancellation()
                    var page = ordered
                    page.files = Array(ordered.files.prefix(limit))
                    do {
                        let first = try await LocalLibrary.load(page, replacing: prior, indexing: false)
                        try Task.checkCancellation()
                        guard try LibraryLocation(preview.location.folder) == preview.location else { throw LibraryIssue.changed }
                        if openingSelection == nil { opening = Array(first.articles.prefix(40)) }
                        prior = first
                        if first.articles.count >= 40 || limit >= ordered.files.count || openingSelection != nil { break }
                    } catch LibraryIssue.noReadableFiles {
                        if limit >= ordered.files.count { break }
                    }
                }
            }
        }
        try Task.checkCancellation()
        var listing = preview
        var library = try await LocalLibrary.load(listing, replacing: prior, indexing: false)
        if opening != nil {
            for attempt in 0...2 {
                let current = try await LocalLibrary.scan(preview.location)
                if current.stamp == listing.stamp { break }
                guard attempt < 2 else { throw LibraryIssue.changed }
                listing = current
                library = try await LocalLibrary.load(listing, replacing: library, indexing: false)
            }
        }
        try Task.checkCancellation()
        guard try LibraryLocation(preview.location.folder) == preview.location else { throw LibraryIssue.changed }
        let selected = opening?.first { $0.id == openingSelection }
        let picked = selected?.documents.first?.path
        guard !ServiceExit.isQuitting else { return }
        let saved = try JSONEncoder().encode(library.location)
        if workspace.local?.location == library.location {
            workspace.reload(library)
        } else {
            if !workspace.research.runs.isEmpty {
                phase = .stopping
                await workspace.research.pauseAll("切换资料库时暂停。")
            }
            if let jobs = workspace.jobs {
                jobs.stopService()
                if jobs.hasServiceWork {
                    phase = .stopping
                    await jobs.waitForServiceStop()
                    guard !ServiceExit.isQuitting else { return }
                    guard (try? LibraryLocation(library.location.folder)) == library.location else {
                        jobs.service.resume()
                        throw LibraryIssue.changed
                    }
                }
            }
            // Before the library is read for the first time, or its marks would seem to be gone.
            if let defaults, !MediaWindowCheck.requested {
                do { try LibraryMove.carry(to: library, from: workspace.local?.location, defaults: defaults, store: moves) } catch {
                    workspace.jobs?.service.resume()
                    throw error
                }
            }
            workspace.services = []
            workspace = Workspace(local: library, defaults: defaults)
            if !MediaWindowCheck.requested { workspace.jobs?.installModelDefaultsIfNeeded() }
        }
        watchFolder(library.location.folder)
        if welcome { workspace.go(.today) }
        if let picked, let original = prior?.records[picked],
           let current = library.records[picked], original.digest == current.digest, original.inode == current.inode,
           let item = workspace.local?.articles.first(where: { $0.documents.contains { $0.path == picked } }) {
            let paragraph = selected?.sections == item.sections ? openingParagraph : nil
            workspace.open(item, paragraph: paragraph)
        }
        clearOpening()
        welcome = false
        defaults?.set(saved, forKey: Self.key)
        phase = nil
        workspace.indexText(previous: index, root: searchRoot)
        workspace.recordMaterial()
        if defaults === UserDefaults.standard, !ReaderPreferences.preview { Self.removeOldCache() }
    }

    /// Up to build 54 parsed articles were kept on the disk, 2 GB of them. Reading the files again is faster.
    private static func removeOldCache() {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        Task.detached(priority: .background) {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("Spark2/Index", isDirectory: true))
        }
    }

    func refresh() {
        guard workspace.jobs?.busy != true else {return}
        guard let current = workspace.local, !busy else { return }
        inspect(current.location.folder, expected: current.location)
    }

    /// Spark 1.0 and other programs write into the same folder. Reads what is new without covering the window,
    /// and leaves the window as it is when nothing changed. While an article is open (a reload would draw it anew),
    /// a task runs or the task panel shows, it waits.
    func catchUp() {
        guard catchingUp == nil else { changedAgain = true; return }
        guard workspace.local != nil else { return }
        catchingUp = Task {
            defer { catchingUp = nil }
            repeat {
                changedAgain = false
                if await !readNewFiles() { changedAgain = true }
                // Spark 1.0 can write for many minutes. The folder is looked through at most this often.
                if changedAgain { try? await Task.sleep(for: .seconds(15)) }
            } while changedAgain && !Task.isCancelled
        }
    }

    /// False when it has to be tried again later.
    private func readNewFiles() async -> Bool {
        let target = workspace
        guard let library = target.local else { return true }
        guard !busy, target.jobs?.busy != true, !target.showTools, target.route.articleID == nil else { return false }
        // A folder that cannot be read is reported by the window, not from here.
        guard let preview = try? await LocalLibrary.scan(library.location), preview.stamp != library.stamp,
              let fresh = try? await LocalLibrary.load(preview, replacing: library) else { return true }
        // Spark may have saved, switched libraries or started a task in the meantime.
        guard workspace === target, target.local?.generation == library.generation, !busy,
              target.jobs?.busy != true, !target.showTools, target.route.articleID == nil else { return false }
        target.reload(fresh)
        return true
    }

    private func watchFolder(_ folder: URL) {
        // Delivered on the main queue.
        watch = LibraryWatch(folder) { [weak self] in MainActor.assumeIsolated { self?.catchUp() } }
    }

    func cancel() {
        guard !stopping else { return }
        task?.cancel()
        task = nil
        clearOpening()
        phase = nil
    }

    func resumeLibrary() { welcome = false }

    func returnToStart() {
        guard !stopping else { return }
        cancel()
        workspace.vault?.lock()
        welcome = true
    }

    func showDemo() {
        guard !stopping, mayClose() else { return }
        cancel()
        workspace.jobs?.stopService()
        let jobs = workspace.jobs, research = workspace.research
        if jobs?.hasServiceWork == true || !research.runs.isEmpty {
            phase = .stopping
            task = Task {
                await research.pauseAll("切换资料库时暂停。")
                await jobs?.waitForServiceStop()
                guard !ServiceExit.isQuitting else { return }
                finishDemo()
            }
        } else {
            finishDemo()
        }
    }

    private func finishDemo() {
        defaults?.removeObject(forKey: Self.key)
        welcome = false
        workspace.services = []
        workspace = Workspace()
        watch = nil
        phase = nil
    }

    private func fail(_ error: Error) {
        if !Task.isCancelled {
            clearOpening()
            phase = .failure(error.localizedDescription)
        }
    }
}

struct ConfigurationAction: Equatable {
    let workspace: ObjectIdentifier
    let perform: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.workspace == rhs.workspace }
}

extension FocusedValues {
    @Entry var librarySession: LibrarySession?
    @Entry var openConfiguration: ConfigurationAction?
}

struct LibraryCommands: Commands {
    @FocusedValue(\.librarySession) private var session
    @FocusedValue(\.openConfiguration) private var openConfiguration

    /// A page above the window may hold unfinished text, and it would close together with the library.
    private static var idle: Bool {
        if NSApp.keyWindow?.sheetParent == nil { return true }
        NSSound.beep()
        return false
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("配置…") { openConfiguration?.perform() }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(openConfiguration == nil)
        }
        CommandGroup(after: .newItem) {
            Button("新建随手记"){session?.workspace.tools("随手记")}
                .keyboardShortcut("n",modifiers:[.command,.shift]).disabled(session?.workspace.local==nil)
            Button("新建研究项目…") { session?.workspace.research.creating = true }
                .disabled(session?.workspace.local == nil || session?.welcome != false)
            Button("批量新建研究项目…") { session?.workspace.research.listing = true }
                .disabled(session?.workspace.local == nil || session?.welcome != false)
            Button("从文件夹导入研究材料…") { session?.workspace.research.intaking = true }
                .disabled(session?.workspace.local == nil || session?.welcome != false)
            Button("管理订阅"){session?.workspace.tools("订阅")}
                .keyboardShortcut("u",modifiers:[.command,.shift]).disabled(session?.workspace.local==nil)
            Button("资料库起始页") { if Self.idle { session?.returnToStart() } }.disabled(session?.busy != false)
            Button("打开资料库…") { if Self.idle { session?.choose() } }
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
                LibraryDialog(session: session).interactiveDismissDisabled(session.stopping)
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
            case .stopping:
                HStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    Text("正在等待当前资料库的任务停止…")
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
                        .buttonStyle(.borderedProminent).tint(Theme.controlBlue)
                }
            case .failure(let message):
                Label("无法打开资料库", systemImage: "folder.badge.questionmark").font(.title2.bold())
                Text(message).foregroundStyle(Theme.muted).lineSpacing(4)
                HStack {
                    if session.workspace.local == nil { Button("使用示例库") { session.showDemo() } }
                    Spacer()
                    Button("取消") { session.cancel() }.keyboardShortcut(.cancelAction)
                    Button("选择文件夹…") { session.choose() }.keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent).tint(Theme.controlBlue)
                }
            case nil: EmptyView()
            }
        }
        .padding(26).frame(width: 480).background(Theme.paper).foregroundStyle(Theme.ink).tint(nil)
    }
}

struct LibraryActions: View {
    let session: LibrarySession
    var body: some View {
        if let local = session.workspace.local {
            Text(local.location.folder.path).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
            Text("本机 · \(local.articles.count) 篇资料 · 跳过 \(local.skipped) 项").foregroundStyle(Theme.muted)
            Text("新笔记与阅读进度保存在本机，返回示例库后仍保留。").font(.caption).foregroundStyle(.secondary)
            Button("刷新资料库") { session.refresh() }.tint(nil)
        }
        Button("打开资料库…") { session.choose() }
            .buttonStyle(.borderedProminent).tint(Theme.controlBlue)
        if session.workspace.local != nil {
            Button("返回示例库") { session.showDemo() }.tint(nil).help("忘记当前文件夹位置。原文件不会改变。")
        }
    }
}
