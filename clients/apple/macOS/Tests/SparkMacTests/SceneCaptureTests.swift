import AppKit
import SwiftUI
import Testing
import Vision
import WebKit
@testable import SparkMac

/// Run separately from NativeMatrixTests. An empty SPARK_SCENE_DIR uses the system temp directory.
/// SPARK_SCENE_IDS selects prototype IDs. SPARK_SCENE_QUICK=1 uses six native entry pages by default.
/// SPARK_SCENE_SIZES and SPARK_SCENE_THEMES override the quick or standard presentation lists.
@Suite(.serialized)
@MainActor struct SceneCaptureTests {
    private enum Frame: String, CaseIterable {
        case narrow = "1024x768", standard = "1260x820", wide = "1440x900"

        var size: CGSize {
            switch self {
            case .narrow: CGSize(width: 1024, height: 768)
            case .standard: CGSize(width: 1260, height: 820)
            case .wide: CGSize(width: 1440, height: 900)
            }
        }
    }

    private enum Palette: String, CaseIterable {
        case blueLight = "blue-light", blueDark = "blue-dark", greenLight = "green-light", greenDark = "green-dark"

        var green: Bool { self == .greenLight || self == .greenDark }
        var dark: Bool { self == .blueDark || self == .greenDark }
    }

    private struct Presentation {
        let frame: Frame
        let palette: Palette
        var label: String { frame.rawValue + "-" + palette.rawValue }
    }

    private var presentation = Presentation(frame: .standard, palette: .blueLight)
    private static let quickIDs = ["library", "meetingShelf", "start", "home", "sources", "team"]
    private static let ids = """
    library search appearance meetingShelf filters joint review ai answer localOnly solo team members invite guest member0
    access shared permission limited dispatch start scan migration missing empty pair login home brief briefRead quiet
    sources server cloud split article notes assistant capture desk transfer mine connect sync devices conflict offline
    session disconnect public square share highlights storage backup jobs model privacy account export closing typeset fonts
    """.split(whereSeparator: \.isWhitespace).map(String.init)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SCENE_DIR"] != nil))
    func capturePrototypeScenes() async throws {
        let env = ProcessInfo.processInfo.environment
        try #require(env["SPARK_NO_BROWSER"] == "1", "请设置 SPARK_NO_BROWSER=1")
        try #require(env["SPARK_NATIVE_MATRIX"] == nil, "请与 NativeMatrixTests 分开运行")
        try #require(!ReaderPreferences.preview)
        let quick = env["SPARK_SCENE_QUICK"] == "1"
        let ids = try Self.selection(env["SPARK_SCENE_IDS"], name: "SPARK_SCENE_IDS",
                                     allowed: Self.ids, fallback: quick ? Self.quickIDs : Self.ids)
        let sizes = try Self.selection(env["SPARK_SCENE_SIZES"], name: "SPARK_SCENE_SIZES",
                                       allowed: Frame.allCases.map(\.rawValue),
                                       fallback: (quick ? [Frame.narrow, .standard] : [.standard]).map(\.rawValue))
        let themes = try Self.selection(env["SPARK_SCENE_THEMES"], name: "SPARK_SCENE_THEMES",
                                        allowed: Palette.allCases.map(\.rawValue),
                                        fallback: (quick ? [Palette.blueLight, .greenDark] : [.blueLight]).map(\.rawValue))
        let frames = sizes.compactMap(Frame.init(rawValue:))
        let palettes = themes.compactMap(Palette.init(rawValue:))
        let combinations = frames.flatMap { frame in palettes.map { Presentation(frame: frame, palette: $0) } }
        let groupByPresentation = quick || env["SPARK_SCENE_SIZES"] != nil || env["SPARK_SCENE_THEMES"] != nil
        let parent = try #require(env["SPARK_SCENE_DIR"])
        let run = try SceneRun(parent: parent, ids: ids, presentations: combinations.map(\.label),
                               groupByPresentation: groupByPresentation)
        _ = NSApplication.shared
        print("原生场景取证目录 \(run.folder.path)")

        var failed = Set<String>()
        for combination in combinations {
            try run.begin(combination)
            var suite = self
            suite.presentation = combination
            let failedHere = try await suite.runScenes(ids, in: run)
            if !failedHere.isEmpty {
                let retryIDs = failedHere.joined(separator: ",")
                print("重跑 \(combination.label)：SPARK_SCENE_SIZES=\(combination.frame.rawValue) SPARK_SCENE_THEMES=\(combination.palette.rawValue) SPARK_SCENE_IDS=\(retryIDs)")
                failed.formUnion(failedHere)
            }
        }
        if !failed.isEmpty {
            print("只重跑失败场景：SPARK_SCENE_IDS=" + ids.filter { failed.contains($0) }.joined(separator: ","))
        }
        print("原生场景取证结束 \(run.folder.lastPathComponent)")
    }

    private func runScenes(_ ids: [String], in run: SceneRun) async throws -> [String] {
        var failed = [String]()
        for id in ids {
            try Task.checkCancellation()
            do {
                // Conflict and write flows can change the source files as well as the index.
                let fixtures = try Fixtures()
                let defaults = try #require(UserDefaults(suiteName: testSuite("SparkSceneCapture-\(UUID())")))
                switch id {
                case "server", "cloud":
                    try await captureSourceFilter(id, fixtures, run)
                case "limited":
                    try await captureLimitedScope(fixtures, run)
                case "conflict":
                    try await captureConflict(fixtures, run)
                case "start", "login", "scan", "migration", "missing", "empty", "localOnly":
                    try await openLibrary(id, in: run, fixtures: fixtures)
                case "shared":
                    try await captureSharedShelf(fixtures, run, defaults: defaults)
                case "search":
                    try await captureShelfSearch(fixtures, run, defaults: defaults)
                    try await service(id, in: run, fixtures: fixtures, defaults: defaults)
                case "sources", "pair", "solo", "team", "members", "invite", "guest", "member0", "devices", "permission",
                     "access", "transfer", "sync", "dispatch", "offline", "session", "jobs":
                    try await service(id, in: run, fixtures: fixtures, defaults: defaults)
                case "review", "answer", "ai", "assistant", "model":
                    try await review(id, in: run, fixtures: fixtures, defaults: defaults)
                case "mine", "appearance", "privacy", "storage", "backup", "export":
                    try await profile(id, in: run, fixtures: fixtures, defaults: defaults)
                case "home", "brief", "briefRead", "quiet", "library", "filters", "joint", "meetingShelf", "capture",
                     "article", "split", "notes", "typeset", "fonts":
                    try await reading(id, in: run, fixtures: fixtures, defaults: defaults)
                default:
                    run.status(id, "未取证", Self.gap(id))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failed.append(id)
                run.status(id, "失败", "请查看本 ID 对应的测试断言。已保存的中间图保留。")
                Issue.record("场景 \(id)（\(presentation.label)）未完成：\(error)")
            }
            try run.writeStatus()
        }
        return failed
    }

    private static func selection(_ value: String?, name: String, allowed: [String],
                                  fallback: [String]) throws -> [String] {
        guard let value else { return fallback }
        let requested = Set(value.split { $0 == "," || $0.isWhitespace }.map(String.init))
        try #require(!requested.isEmpty, "\(name) 为空。请填写选项或取消设置")
        let unknown = requested.subtracting(allowed).sorted()
        try #require(unknown.isEmpty, "\(name) 包含未知选项：\(unknown.joined(separator: ", "))")
        return allowed.filter { requested.contains($0) }
    }

    private static func gap(_ id: String) -> String {
        switch id {
        case "desk", "account", "closing":
            "由 ProfileMatrixTests 单独验收。"
        case "connect", "disconnect", "share", "highlights", "public", "square":
            "由 PublicSubscriptionSnapshotTests 单独验收。"
        default:
            "未安排本场景的截图步骤。"
        }
    }

    private func makePreferences() -> ReaderPreferences {
        let prefs = ReaderPreferences(defaults: nil)
        prefs.green = presentation.palette.green
        return prefs
    }

    private func hosted<V: View>(_ view: V, defaults: UserDefaults, prefs: ReaderPreferences) -> NSWindow {
        let size = presentation.frame.size
        let root = view.environment(prefs).defaultAppStorage(defaults)
            .environment(\.colorScheme, presentation.palette.dark ? .dark : .light)
            .transformEnvironment(\.accessibilityEnabled) { $0 = true }
            .frame(width: size.width, height: size.height)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: presentation.palette.dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: root)
        window.center()
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func workspace(_ fixtures: Fixtures, defaults: UserDefaults, quiet: Bool = false) async throws -> Workspace {
        let folder = quiet ? fixtures.quiet : fixtures.legacy
        return Workspace(quietDay: false, local: try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(folder))),
                         defaults: defaults)
    }

    private func openLibrary(_ id: String, in run: SceneRun, fixtures: Fixtures) async throws {
        let isolated = try #require(UserDefaults(suiteName: testSuite("SparkSceneStartup-\(UUID())")))
        let prefs = makePreferences()
        switch id {
        case "start", "login":
            let window = hosted(MacLibraryWindow(defaults: isolated), defaults: isolated, prefs: prefs)
            defer { window.close() }
            if id == "start" {
                try await run.capture(id, window, "把资料加入书架", "首启原生欢迎页，本机、Team 和 Cloud 三个入口。")
                try await press("连接 Spark Team", in: window)
                let panel = try await sheet(of: window)
                try await run.capture(id, panel, "设备配对码", "首启 Team 配对。未填写凭据。", variant: "team")
                try await press("关闭", in: panel)
            } else {
                try await press("连接 Spark Cloud", in: window)
                let panel = try await sheet(of: window)
                try await run.capture(id, panel, "访问令牌", "首启 Cloud 连接。未填写凭据。")
                try await press("关闭", in: panel)
            }
            try await eventually("关闭连接页后应返回首启") { window.attachedSheet == nil ? true : nil }
        case "missing", "empty", "localOnly":
            let location = switch id {
            case "empty": try LibraryLocation(fixtures.empty)
            case "missing": try fixtures.moveLibrary()
            default: try LibraryLocation(fixtures.legacy)
            }
            isolated.set(try JSONEncoder().encode(location), forKey: LibrarySession.key)
            let window = hosted(MacLibraryWindow(defaults: isolated), defaults: isolated, prefs: prefs)
            defer { window.close() }
            switch id {
            case "empty":
                try await run.capture(id, window, "这里还没有资料", "恢复打开空库后的起步界面。未打开系统选择器。")
            case "missing":
                try #require(!FileManager.default.fileExists(atPath: location.folder.path))
                try await requireVisible("无法访问笔记库", in: window)
                // The recovery message wraps across multiple OCR observations.
                for fragment in ["保留旧索引", "草稿", "阅读记录"] {
                    try await requireVisible(fragment, in: window, scrollIfNeeded: true)
                }
                try await requireVisible("重新选择原文件夹", in: window)
                try await run.capture(id, window, "当前已暂停", "恢复时发现合成库路径失联，显示暂停与重新选择入口。")
                let saved = try #require(isolated.data(forKey: LibrarySession.key))
                try #require(try JSONDecoder().decode(LibraryLocation.self, from: saved) == location)
            default:
                try await run.capture(id, window, "最近收录", "恢复打开本机合成库后的今天，无账号与连接。", variant: "today")
                let switched = try await shortcut("2", code: 19, in: window) {
                    Self.element("library.search", in: window, searchScrollContents: true) != nil
                }
                try #require(switched, "⌘2 应从今天切换至书架")
                try await run.capture(id, window, "电力观测记录", "从恢复打开后的今天切换至本机书架。")
            }
        default:
            let session = LibrarySession(defaults: isolated)
            // Start at the return from the folder picker to keep it out of the test.
            session.inspect(id == "migration" ? fixtures.legacy : fixtures.plain)
            defer { session.cancel() }
            try await eventually("等待资料库预检结果") {
                if case .confirm = session.phase { return true }
                return nil
            }
            let root = ZStack {
                WelcomeView(session: session).disabled(true).accessibilityHidden(true)
                if let phase = session.phase {
                    Color.black.opacity(0.24).ignoresSafeArea()
                    MacLibraryCheck(session: session, phase: phase, cancel: session.cancel).padding(24)
                }
            }
            let window = hosted(root, defaults: isolated, prefs: prefs)
            defer { window.close() }
            if id == "migration" {
                guard case .confirm(let preview) = session.phase else {
                    throw LibraryWriter.Failure("旧库预检未进入确认")
                }
                let audit = try await LibraryMigrationAudit.check(preview)
                try #require(audit.missing.map(\.target) == ["output/复盘/缺失图.png"])
                try await requireVisible("需要核对", in: window)
                try await run.capture(id, window, "检查已有笔记库",
                                      "旧库预检显示缺失引用，内存审计核对到单个合成附件。未确认建立索引。")
                try await press("返回", in: window)
            } else {
                try await run.capture(id, window, "确认打开", "普通 Markdown 文件夹扫描与本机索引位置提示。")
                try await cancelIn(window)
            }
            try #require(!session.workspace.isLocal && session.phase == nil)
        }
    }

    private func review(_ id: String, in run: SceneRun, fixtures: Fixtures, defaults: UserDefaults) async throws {
        let ws = try await workspace(fixtures, defaults: defaults)
        let jobs = try #require(ws.jobs)
        let articles = ws.articles.filter { $0.kind == "信息" || $0.kind == "随手记" }
        let materialIDs = Set(articles.map(\.id))
        try #require(articles.map(\.title).sorted() == ["电力观测记录", "负载复核笔记"])
        let note = try #require(articles.first { $0.kind == "随手记" })
        let prefs = makePreferences()
        jobs.provider = id == "ai" || id == "model" ? .router : .local
        jobs.model = "fixture/review"
        jobs.planner = ""
        jobs.episodeProvider = .claude
        jobs.episodeCloudModels["Anthropic"] = "fixture-episode"
        ws.go(.review)
        ws.selection = materialIDs
        jobs.question = "如何核对两个时段的用电？"

        if id == "model" {
            let form = ProfileModelPanel(jobs: jobs)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.paper)
            let window = hosted(form, defaults: defaults, prefs: prefs)
            defer { window.close() }
            try await run.capture(id, window, "节目整理", "独立节目模型与复盘模型。密钥字段空白。")
            try await requireVisible(ModelService.claude.rawValue, in: window, scrollIfNeeded: true,
                                     identifier: "model.episode.provider")
            try await chooseMenuItem("沿用复盘问答模型", from: ModelService.claude.rawValue,
                                     identifier: "model.episode.provider", in: window)
            try await eventually("节目整理应切换为沿用复盘问答模型") {
                jobs.episodeProvider == nil ? true : nil
            }
            try #require(jobs.episodeTarget.provider == jobs.provider && jobs.episodeTarget.model == jobs.model)
            try await requireVisible("沿用复盘问答模型", in: window, scrollIfNeeded: true)
            try await run.capture(id, window, "沿用复盘问答模型", "沿用问答模型。", variant: "inherited")
            // Isolate the real button from the settings form's other connection actions.
            let button = hosted(ConnectionButton(target: .init(provider: .router, model: "fixture/review")),
                                defaults: defaults, prefs: prefs)
            defer { button.close() }
            try await press("测试连接", in: button)
            let dialog = try await sheet(of: button)
            try await run.capture(id, dialog, "发送测试", "连接确认。未按发送测试。", variant: "confirm", verifyPixels: true)
            try await cancelSheet(dialog, of: button)
            return
        }

        if id == "answer" {
            jobs.answer = "样本只列出两个时段，比较之前先核对统计口径。[1]"
            jobs.sources = [note]
            let turn = ReviewTurn(text: jobs.answer, sources: [note.id, "missing-fixture"])
            jobs.turns = [turn]
            jobs.activeTurn = turn.id
        }
        if id == "assistant" {
            ws.selection = Set(articles.filter { $0.id != note.id }.map(\.id))
            ws.go(.library)
            ws.open(note)
        }
        let window = hosted(WorkspaceView(workspace: ws), defaults: defaults, prefs: prefs)
        defer { window.close() }
        switch id {
        case "ai":
            try await press("云端提问", in: window)
            let panel = try await sheet(of: window)
            try await eventually("云端提问应挂载确认复盘范围，不能只出现空面板") {
                panel.displayIfNeeded()
                return (panel.contentView?.bounds.width ?? 0) >= 350 ? true : nil
            }
            try await requireVisible("确认复盘范围", in: panel)
            try await requireVisible("处理位置", in: panel, scrollIfNeeded: true)
            // The button asks the cloud model, so the sheet starts there. Only 发送并问答 sends.
            try await requireVisible("确认模型与发送范围", in: panel, scrollIfNeeded: true)
            try await requireVisible("发送并问答", in: panel)
            try #require(try !visible("在本机检索", in: panel))
            try await run.capture(id, panel, "确认模型与发送范围", "云端提问直接核对两篇合成资料的发送范围和费用。只取消。")
            // Text recognition drops 的 from the full title.
            try await chooseMenuItem("本机检索", from: "使用已配置", identifier: "处理位置", in: panel)
            try await requireVisible("在本机检索", in: panel)
            try #require(try !visible("发送并问答", in: panel))
            try await run.capture(id, panel, "确认复盘范围", "也可改为本机检索。", variant: "local")
            // The menu uses a nested tracking loop. Cancel through the sheet's
            // bound Escape shortcut after that loop returns.
            let escape = try keyEvent("\u{1b}", code: 53, modifiers: [], in: panel)
            if !panel.performKeyEquivalent(with: escape) { panel.sendEvent(escape) }
            try await eventually("取消后应关闭复盘范围") { window.attachedSheet == nil ? true : nil }
            try #require(jobs.answer.isEmpty && jobs.question == "如何核对两个时段的用电？")
            try #require(ws.selection == Set(articles.map(\.id)))
        case "answer":
            try await requireVisible("原资料已不在当前库中", in: window)
            try await run.capture(id, window, "引用资料", "注入合成回答，展示正常引用和缺失来源。")
            try await press("[1]  " + note.title + "　·　本机", in: window, matchingText: "打开原文核验")
            try #require(ws.selected?.id == note.id)
            try await run.capture(id, window, "核对两个负载时段", "从回答打开原文。没有预置段落锚点。", variant: "source", web: true)
            try await press("返回", in: window)
            try #require(ws.route.space == .review && ws.selected == nil)
            try #require(jobs.question == "如何核对两个时段的用电？" && ws.selection == Set(articles.map(\.id)))
            try await run.capture(id, window, "引用资料", "从原文返回后保留问题、回答和选材。", variant: "return")
        case "assistant":
            let selectedBefore = ws.selection
            let keyboardOpened = try await shortcut("j", code: 38, in: window) { ws.route.inspector == .assistant }
            if !keyboardOpened { try await press("Spark", in: window) }
            try await eventually("阅读助手应打开当前文章旁栏") {
                ws.route.inspector == .assistant && ws.selected?.id == note.id ? true : nil
            }
            try #require(ws.selection == selectedBefore)
            try await requireVisible("只查看当前文章", in: window)
            try await run.capture(id, window, "当前文章", "正文同窗的本机助手，其他选材保留在复盘。", web: true)
            try #require(keyboardOpened, "⌘J 应打开当前文章助手")
        default:
            try #require(ws.selectedMaterials.count == 2)
            try #require(jobs.question == "如何核对两个时段的用电？")
            try await run.capture(id, window, "从这里开始", "两篇同库材料的原生复盘问答。")
            try await requireVisible("复盘材料", in: window, scrollIfNeeded: true)
            try await requireVisible(note.title, in: window, scrollIfNeeded: true)
            try await run.capture(id, window, "复盘材料", "滚动到新版复盘材料区。", variant: "materials")
            try await press("阅读摘录", in: window)
            try await run.capture(id, window, "复制 Markdown", "切换到阅读摘录，合成材料保留。", variant: "excerpts")
            try #require(ws.selection == materialIDs && ws.selectedMaterials.count == 2)
            try await press("整理资料", in: window)
            let panel = try await sheet(of: window)
            try await run.capture(id, panel, "全选结果", "整理资料预览。未应用更改。", variant: "organize")
            try await press("关闭", in: panel)
        }
    }

    private func profile(_ id: String, in run: SceneRun, fixtures: Fixtures, defaults: UserDefaults) async throws {
        let session = LibrarySession(defaults: defaults)
        session.inspect(fixtures.legacy)
        try await eventually("等待合成库预检") { if case .confirm = session.phase { return true }; return nil }
        session.confirm()
        try await eventually("等待合成库打开") { session.workspace.isLocal && !session.busy ? true : nil }
        defer { session.cancel() }
        let ws = session.workspace
        ws.go(.profile)
        let prefs = makePreferences()
        let window = hosted(WorkspaceView(workspace: ws, session: session), defaults: defaults, prefs: prefs)
        defer { window.close() }
        switch id {
        case "privacy":
            try await press("查看隐私与数据…", in: window, identifier: "privacy.open")
            let panel = try await sheet(of: window)
            try await run.capture(id, panel, "隐私与数据", "当前库的隐私说明。保险箱与废纸篓操作未取证。")
            try await press("完成", in: panel, identifier: "privacy.close")
            try await eventually("关闭后应回到我的") { window.attachedSheet == nil ? true : nil }
        case "storage", "backup", "export":
            func pressControl(_ identifier: String, label: String? = nil, in host: NSWindow) async throws {
                if let label {
                    try await pressSceneControl([identifier, label], in: host)
                    return
                }
                let control = try await eventually("应显示无障碍控件「\(identifier)」") {
                    host.displayIfNeeded()
                    host.contentView?.layoutSubtreeIfNeeded()
                    return Self.element(identifier, in: host, searchScrollContents: true)
                }
                try #require(control.isAccessibilityEnabled?() != false, "控件「\(identifier)」应可用")
                try #require(control.accessibilityPerformPress?() == true, "控件「\(identifier)」应响应点击")
            }
            try await pressControl("privacy.open", in: window)
            let panel = try await sheet(of: window)
            let title = id == "storage" ? "存储与缓存" : (id == "backup" ? "备份与恢复" : "导出资料")
            try await pressSceneControl(["privacy.open." + id, title], in: panel)
            try await eventually("应进入独立的「\(title)」") {
                guard let heading = element("privacy.title", in: panel),
                      Self.accessibilityText(NSSelectorFromString("accessibilityLabel"), from: heading) == title else {
                    return nil as Bool?
                }
                return true
            }
            if id == "export" {
                let library = try #require(ws.local)
                let expected = try await LibraryExport.preview(library.location)
                try #require(expected.markdownCount == 5 && expected.entries.count == 5)
                try await run.capture(id, panel, "将正文、随手记文稿", "隐私与数据内的原生导出页。", variant: "entry")
                try await pressControl("export.preview", label: "预览导出…", in: panel)
                let preview = try await sheet(of: panel)
                try await eventually("准备后应显示合成 Markdown 的数量和本机目标入口") {
                    guard try visible("5 份 Markdown", in: preview),
                          try visible("选择本机位置", in: preview) else { return nil as Bool? }
                    return true
                }
                // AppKit caches this sheet without its window material. Flatten its actual content
                // against Spark's resolved paper color so the preview is legible in PNG viewers.
                let view = try #require(preview.contentView)
                let pixels = try #require(Self.bitmap(view).cgImage)
                let context = try #require(CGContext(data: nil, width: pixels.width, height: pixels.height,
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                let bounds = CGRect(x: 0, y: 0, width: CGFloat(pixels.width), height: CGFloat(pixels.height))
                preview.effectiveAppearance.performAsCurrentDrawingAppearance {
                    context.setFillColor(NSColor(Theme.paper).cgColor)
                    context.fill(bounds)
                }
                context.draw(pixels, in: bounds)
                let image = try #require(context.makeImage())
                try #require(try Self.recognizedText(image, matching: "选择本机位置") != nil)
                let bytes = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                let path = presentation.label + "/export.png"
                let folder = run.folder.appendingPathComponent(presentation.label, isDirectory: true)
                let grouped = FileManager.default.fileExists(atPath: folder.path)
                try bytes.write(to: run.folder.appendingPathComponent(grouped ? path : "export.png"), options: .withoutOverwriting)
                run.status(id, "已取图", "从隐私页进入本机 Markdown ZIP 预览。图像已铺实底色并核对文字，未选择位置或写出 ZIP。",
                           file: grouped ? path : "export.png")
                try await cancelSheet(preview, of: panel)
            } else if id == "storage" {
                let original = try #require(ws.local)
                let contents = try original.records.keys.sorted().map {
                    try Data(contentsOf: original.location.folder.appendingPathComponent($0))
                }
                try await run.capture(id, panel, "个人笔记库", "从隐私与数据进入独立存储页，显示合成库的位置和索引重建入口。")
                try await requireVisible("重新建立本机搜索索引", in: panel, scrollIfNeeded: true,
                                         identifier: "storage.rebuild")
                let rebuildPoint = try #require(try Self.renderedPosition("建立本机搜索", in: panel))
                try click(rebuildPoint, in: panel)
                try await requireVisible("确认重建当前资料库", in: panel, scrollIfNeeded: true)
                try await run.capture(id, panel, "确认重建当前资料库", "重建前确认，取消后仍使用原索引。", variant: "confirm")
                try await pressSceneControl(["storage.cancel-rebuild", "取消"], in: panel)
                try await requireVisible("重新建立本机搜索索引", in: panel)
                try #require(ws.local?.generation == original.generation)
                try await requireVisible("重新建立本机搜索索引", in: panel, scrollIfNeeded: true,
                                         identifier: "storage.rebuild")
                try click(try #require(try Self.renderedPosition("建立本机搜索", in: panel)), in: panel)
                try await requireVisible("确认重建当前资料库", in: panel, scrollIfNeeded: true)
                try await pressSceneControl(["storage.confirm-rebuild", "确认重建"], in: panel)
                try await eventually("确认后应重新加载实际索引") {
                    ws.local?.generation != original.generation ? true : nil
                }
                let rebuilt = try #require(ws.local)
                try #require(rebuilt.records.keys.sorted() == original.records.keys.sorted())
                let after = try rebuilt.records.keys.sorted().map {
                    try Data(contentsOf: rebuilt.location.folder.appendingPathComponent($0))
                }
                try #require(after == contents)
                try #require(try await rebuilt.matching("千瓦时").count == 1)
                try await run.capture(id, panel, "全文索引已重建", "重建完成，合成关键词可检索，原文清单和字节逐项相同。", variant: "rebuilt")
            } else {
                try await run.capture(id, panel, "安全恢复", "从隐私与数据进入独立备份页，显示本机备份与恢复范围。")
                try await press("创建备份…", in: panel, identifier: "backup.create")
                try await run.capture(id, panel, "选择新副本的存放位置", "创建前核对来源和目标，未选择位置或写入。", variant: "create")
                try await press("取消", in: panel, identifier: "backup.cancel")
                try await press("恢复到新目录…", in: panel, identifier: "backup.restore")
                try await run.capture(id, panel, "选择 Spark 备份", "恢复前要求选择待校验的备份及新副本位置，未写入。", variant: "restore")
                try await press("取消", in: panel, identifier: "backup.cancel")
            }
            try await pressControl("privacy.back", in: panel)
            try await eventually("应返回隐私与数据") {
                guard let heading = element("privacy.title", in: panel),
                      Self.accessibilityText(NSSelectorFromString("accessibilityLabel"), from: heading) == "隐私与数据" else {
                    return nil as Bool?
                }
                return true
            }
            try await pressControl("privacy.close", in: panel)
            try await eventually("关闭后应回到我的") { window.attachedSheet == nil ? true : nil }
        case "appearance":
            try await press("阅读与外观", in: window, identifier: "profile.appearance")
            let panel = try await sheet(of: window)
            try await run.capture(id, panel, "主题色", "我的 → 阅读与外观。")
            let green = !prefs.green
            try await press(green ? "松风白露" : "云卷天青", in: panel,
                            identifier: green ? "profile.appearance.green" : "profile.appearance.blue")
            try #require(prefs.green == green)
            try await run.capture(id, panel, "阅读纸色", green ? "通过设置按钮切换到松风白露。" : "通过设置按钮切换到云卷天青。",
                                  variant: green ? "green" : "blue")
            try await press("关闭", in: panel, identifier: "profile.panel.close")
            try await eventually("关闭后应返回我的") { window.attachedSheet == nil ? true : nil }
        default:
            try await run.capture(id, window, "我的", "资料与设备、工作台、偏好以及账号与服务。")
            try await pressSceneControl(["profile.export", "备份与导出"], in: window)
            try await run.capture(id, window, "备份、恢复与导出", "从我的进入本机资料的备份、恢复与导出。", variant: "backup")
        }
        try #require(ws.route.space == .profile)
    }

    private func reading(_ id: String, in run: SceneRun, fixtures: Fixtures, defaults: UserDefaults) async throws {
        let ws = try await workspace(fixtures, defaults: defaults, quiet: id == "quiet")
        let prefs = makePreferences()
        let note = try #require(ws.articles.first { $0.kind == "随手记" } ?? ws.articles.first)
        switch id {
        case "home", "quiet", "brief", "briefRead", "capture": ws.go(.today)
        case "meetingShelf": ws.libraryScope = "会议"
        case "joint":
            ws.selection = Set(ws.articles.filter { $0.kind == "信息" || $0.kind == "随手记" }.map(\.id))
        case "article", "notes", "split", "typeset", "fonts":
            prefs.layout.split = id == "split"
            ws.open(note)
            if id == "notes" { ws.toggleInspector(.notes) }
        default: break
        }

        let window = hosted(WorkspaceView(workspace: ws, editingLayout: id == "typeset" || id == "fonts"),
                            defaults: defaults, prefs: prefs)
        defer { window.close() }
        switch id {
        case "home", "brief", "briefRead":
            let brief = try #require(ws.articles.first { $0.kind == "简报" })
            let edition = TodayEdition(ws)
            try #require(edition.lead?.id == brief.id && !edition.leadRead)
            try #require(brief.briefHeadings == ["负载对照", "统一统计口径", "补齐复核证据"])
            try await requireVisible("打开全文", in: window)
            try await requireVisible("标为已读", in: window)
            func readerShowing(_ title: String) async throws -> WKWebView {
                var loadedReader: WKWebView?
                for _ in 0..<50 {
                    if let view = window.contentView,
                       let web = Self.views(in: view).compactMap({ $0 as? WKWebView }).first(where: {
                           !$0.isLoading && $0.url != nil && !$0.bounds.isEmpty
                       }),
                       try await web.callAsyncJavaScript("""
                           return typeof ready !== 'undefined' && ready
                               && document.querySelector('header h1')?.textContent === title;
                           """, arguments: ["title": title], in: nil, contentWorld: .page) as? Bool == true {
                        loadedReader = web
                        break
                    }
                    try await Task.sleep(for: .milliseconds(80))
                }
                return try #require(loadedReader, "等待阅读器显示「\(title)」正文")
            }

            if id == "home" {
                try await requireVisible("最近收录", in: window)
                try await run.capture(id, window, "负载对照", "本机今天显示当天合成简报与分节入口。")
            } else if id == "brief" {
                try await run.capture(id, window, "负载对照", "当天合成简报与今天入口。", variant: "entry")
                try await press("负载对照", in: window)
                try await eventually("短标题应打开本期简报") { ws.selected?.id == brief.id ? true : nil }
                try #require(!ws.hasReadBrief(brief))
                let web = try await readerShowing(brief.title)
                let jumped = try await web.callAsyncJavaScript("""
                    for (let n = 0; n < 30; n++) {
                      if (active?.tagName === 'H2' && active.textContent === '负载对照') {
                        const heading = active.getBoundingClientRect();
                        if (heading.height > 0 && heading.top >= 0 && heading.bottom <= innerHeight) return true;
                      }
                      await new Promise(resolve => setTimeout(resolve, 40));
                    }
                    return false;
                    """, arguments: [:], in: nil, contentWorld: .page) as? Bool
                try #require(jumped == true, "今天的小节入口应把「负载对照」定位到正文可视区")
                try await run.capture(id, window, "比较两个负载时段", "从今天的小节入口定位到「负载对照」。", web: true)

                let origin = try await web.callAsyncJavaScript("""
                    const section = [...document.querySelectorAll('article h2')].find(h => h.textContent === '负载对照');
                    const paragraph = section?.nextElementSibling;
                    if (!paragraph?.textContent.includes('比较两个负载时段')) return null;
                    paragraph.scrollIntoView({block: 'start'});
                    const position = spot();
                    const anchor = parts[position.part]?.blocks[position.block];
                    if (!anchor) return null;
                    // Align to a real block when the viewport clamps the requested paragraph near the end.
                    scrollBy(0, anchor.getBoundingClientRect().top);
                    const aligned = spot();
                    const rect = paragraph.getBoundingClientRect();
                    if (scrollY <= 0 || rect.top < -1 || rect.bottom > innerHeight) return null;
                    return {part: aligned.part, block: aligned.block, y: scrollY, paragraphTop: rect.top};
                    """, arguments: [:], in: nil, contentWorld: .page) as? [String: Double]
                let part = try #require(origin?["part"])
                let block = try #require(origin?["block"], "离开简报前应定位到「负载对照」的原文要点段")
                let y = try #require(origin?["y"])
                let paragraphTop = try #require(origin?["paragraphTop"])
                let source = try #require(ws.articles.first { $0.title == "电力观测记录" })
                let clicked = try await web.evaluateJavaScript("""
                    (() => {
                      const link = [...document.querySelectorAll('article a')].find(a => a.textContent === '电力观测记录');
                      const rect = link?.getBoundingClientRect();
                      if (!rect || rect.top < 0 || rect.bottom > innerHeight) return false;
                      link.click();
                      return true;
                    })()
                    """) as? Bool
                try #require(clicked == true, "原文要点所在小节应显示可点击的来源")
                try await eventually("来源链接应打开对应的本机原文") { ws.selected?.id == source.id ? true : nil }
                _ = try await readerShowing(source.title)
                let saved = try #require(ws.savedSpots[brief.id])
                try #require(saved.part == Int(part) && saved.block == Int(block))
                try #require(!ws.hasReadBrief(brief))
                try await run.capture(id, window, "两个时段分别记录", "从「负载对照」链接打开对应的本机来源。", variant: "source", web: true)

                let returned = try await shortcut("[", code: 33, in: window) { ws.selected?.id == brief.id }
                try #require(returned, "从来源返回应重新打开同一期简报")
                let returnedWeb = try await readerShowing(brief.title)
                let restored = try await returnedWeb.callAsyncJavaScript("""
                    const position = spot();
                    const heading = [...document.querySelectorAll('article h2')].find(h => h.textContent === '负载对照');
                    const paragraph = heading?.nextElementSibling;
                    return position.part === part && position.block === block && Math.abs(scrollY - y) <= 3
                        && paragraph?.textContent.includes('比较两个负载时段')
                        && Math.abs(paragraph.getBoundingClientRect().top - paragraphTop) <= 3;
                    """, arguments: ["part": part, "block": block, "y": y, "paragraphTop": paragraphTop],
                    in: nil, contentWorld: .page) as? Bool
                try #require(restored == true, "返回时应恢复原文要点段及滚动位置")
                try #require(!ws.hasReadBrief(brief))
                try await run.capture(id, window, "比较两个负载时段", "从来源返回，恢复原文要点段及滚动位置。", variant: "return", web: true)
            } else {
                try await press("打开全文", in: window)
                try await eventually("全文按钮应打开本期正文") { ws.selected?.id == brief.id ? true : nil }
                try #require(!ws.hasReadBrief(brief))
                let web = try await readerShowing(brief.title)
                let finishLabel = try await web.evaluateJavaScript("""
                    (() => {
                      const finish = document.querySelector('#reader-brief-end button');
                      if (!finish || document.scrollingElement.scrollHeight <= innerHeight || scrollY !== 0) return null;
                      scrollTo(0, document.scrollingElement.scrollHeight);
                      return finish.textContent;
                    })()
                    """) as? String
                try #require(finishLabel == "读完，返回今天 →", "应能从正文开头滚到阅读器末尾")
                try await eventually("仅滚动应报告 100% 的阅读位置") {
                    ws.savedSpots[brief.id]?.percent == 100 ? true : nil
                }
                try #require(ws.selected?.id == brief.id && !ws.hasReadBrief(brief))
                let back = try await shortcut("[", code: 33, in: window) { ws.route.space == .today && ws.selected == nil }
                try #require(back && TodayEdition(ws).lead?.id == brief.id && !TodayEdition(ws).leadRead)
                try await requireVisible("标为已读", in: window)

                try await press("打开全文", in: window)
                try await eventually("再次打开应恢复同一期未读简报") { ws.selected?.id == brief.id ? true : nil }
                let resumedWeb = try await readerShowing(brief.title)
                try #require(!ws.hasReadBrief(brief))
                let finished = try await resumedWeb.evaluateJavaScript("""
                    (() => {
                      const finish = document.querySelector('#reader-brief-end button');
                      if (!finish || finish.textContent !== '读完，返回今天 →') return false;
                      finish.scrollIntoView();
                      finish.click();
                      return true;
                    })()
                    """) as? Bool
                try #require(finished == true, "应能显式点击阅读器末尾的读完按钮")
                try await eventually("读完后应返回今天") {
                    ws.route.space == .today && ws.selected == nil && ws.hasReadBrief(brief) ? true : nil
                }
                try #require(TodayEdition(ws).leadRead)
                try await requireVisible(brief.title, in: window)
                try await requireVisible("重读", in: window)
                try await run.capture(id, window, "已读", "从正文读完后返回今天，已读简报折叠为一行。")
                try await press("重读", in: window)
                try await eventually("已读行应重开正文") { ws.selected?.id == brief.id ? true : nil }
                let rereadWeb = try await readerShowing(brief.title)
                let atStart = try await rereadWeb.evaluateJavaScript("scrollY === 0") as? Bool
                try #require(atStart == true && ws.hasReadBrief(brief))

                let markDefaults = try #require(UserDefaults(suiteName: testSuite("SparkSceneBriefMark-\(UUID())")))
                let markWorkspace = try await workspace(fixtures, defaults: markDefaults)
                let markBrief = try #require(markWorkspace.articles.first { $0.title == brief.title })
                markWorkspace.go(.today)
                try #require(TodayEdition(markWorkspace).lead?.id == markBrief.id && !markWorkspace.hasReadBrief(markBrief))
                let markWindow = hosted(WorkspaceView(workspace: markWorkspace), defaults: markDefaults, prefs: prefs)
                defer { markWindow.close() }
                try await requireVisible("标为已读", in: markWindow)
                try await press("补齐复核证据", in: markWindow)
                try await eventually("跳末节应打开本期简报") {
                    markWorkspace.selected?.id == markBrief.id ? true : nil
                }
                try await run.capture(id, markWindow, "补齐复核证据", "从今天直接跳到末节，未点击读完。", variant: "last", web: true)
                try #require(!markWorkspace.hasReadBrief(markBrief))
                let wentBack = try await shortcut("[", code: 33, in: markWindow) { markWorkspace.selected == nil }
                try #require(wentBack && !markWorkspace.hasReadBrief(markBrief))
                try await requireVisible("标为已读", in: markWindow)
                try await press("标为已读", in: markWindow)
                try await eventually("在今天标为已读后应就地折叠") {
                    markWorkspace.route.space == .today && markWorkspace.selected == nil
                        && TodayEdition(markWorkspace).leadRead ? true : nil
                }
                try await requireVisible("重读", in: markWindow)
                try await run.capture(id, markWindow, "已读", "在新的隔离阅读记录中，从今天直接标为已读并就地折叠。", variant: "marked")
            }
        case "quiet":
            let edition = TodayEdition(ws)
            try #require(edition.lead == nil && edition.freshCount == 0 && edition.resume == nil)
            try await run.capture(id, window, "今天暂无更新", "本机库只有旧日期资料，无续读或当日简报。")
            try #require(try !visible("今日简报", in: window))
        case "meetingShelf":
            let talk = try #require(ws.categoryItems.first { $0.kind == "会议" })
            try #require(talk.seriesName == "合成电力论坛" && talk.eventYear == "2026")
            try await requireVisible("2026 年", in: window)
            try await run.capture(id, window, "1 场", "会议书架封面与 2026 年单场会议。")
            try await pressSceneControl(["meeting.mode.目录", "目录"], in: window)
            for _ in 0..<10 where ws.catalog.view.mode != "目录" {
                try await Task.sleep(for: .milliseconds(50))
            }
            if ws.catalog.view.mode != "目录", let point = try Self.renderedPosition("目录", in: window) {
                try click(point, in: window)
            }
            try await eventually("切换后应进入会议目录") { ws.catalog.view.mode == "目录" ? true : nil }
            try await run.capture(id, window, talk.seriesName, "会议目录显示合成会议。", variant: "directory")
            try await press(talk.seriesName, in: window)
            try await eventually("应进入对应年份的单场会议") { ws.catalog.view.source == talk.edition ? true : nil }
            try await run.capture(id, window, talk.title, "单场会议的演讲目录。", variant: "session")
        case "filters":
            try await press("筛选", in: window)
            let popup = try await surface("筛选资料", near: window)
            try await run.capture(id, popup, "筛选资料", "全部书架的位置与归属筛选。合成库只有本机位置。")
        case "capture":
            ws.tools("收录")
            let panel = try await sheet(of: window)
            try await run.capture(id, panel, "保存到资料库", "本机收录原生表单。未读取网页或选择文件。")
        case "article":
            try await run.capture(id, window, "核对两个负载时段", "本机 Markdown 正文。相关阅读轨道未取证。", web: true)
        case "notes":
            try await run.capture(id, window, "合成批注", "本机正文与原文中的合成批注。未验证重复段落跳转。", web: true)
        case "split":
            try await run.capture(id, window, "核对两个负载时段", "原生分栏，左栏资料列表与本机正文。", web: true)
        case "typeset":
            try await run.capture(id, window, "正文字号", "阅读版式与正文预览。未验证滑块和锚点保持。", web: true)
        case "fonts":
            try await requireVisible("更多字体与下载", in: window, scrollIfNeeded: true)
            try await pressSceneControl(["reading.fonts.open", "更多字体与下载"], in: window)
            try await run.capture(id, window, "选择字体文件", "更多字体面板。未打开选择器、下载或安装字体。", web: true)
            try await pressSceneControl(["reading.fonts.back", "返回"], in: window)
            try await requireVisible("更多字体与下载", in: window, scrollIfNeeded: true)
        case "joint":
            try await run.capture(id, window, "本次复盘", "同一本机库跨分类选材。未覆盖跨位置授权。")
        default:
            try await run.capture(id, window, note.title, "全部资料与合成 Markdown 条目。")
        }
    }

    private func captureShelfSearch(_ fixtures: Fixtures, _ run: SceneRun, defaults: UserDefaults) async throws {
        let ws = try await workspace(fixtures, defaults: defaults)
        ws.go(.library)
        let window = hosted(WorkspaceView(workspace: ws), defaults: defaults, prefs: makePreferences())
        defer { window.close() }

        try await requireVisible("电力观测记录", in: window)
        let focused = try await shortcut("k", code: 40, in: window) { window.firstResponder is NSTextView }
        try #require(focused, "⌘K 应聚焦书架搜索")
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("电力", replacementRange: NSRange(location: 0, length: 0))
        try await eventually("书架搜索框应收到「电力」") { ws.shelfQuery == "电力" ? true : nil }
        try await requireVisible("篇匹配资料", in: window)
        try await requireVisible("电力论坛开场", in: window)
        try #require(ws.services.isEmpty && ws.shelfServiceLocation == .local)
        try await run.capture("search", window, "电力观测记录", "在本机书架按 ⌘K 搜索电力，显示实际索引命中。")
    }

    private func captureSharedShelf(_ fixtures: Fixtures, _ run: SceneRun, defaults: UserDefaults) async throws {
        let ws = try await workspace(fixtures, defaults: defaults)
        ws.services = [try Replay.link(mode: "search")]
        ws.go(.library)
        ws.shelfQuery = "电力"
        // This scene starts on the Team shelf with both owned and shared results available.
        ws.shelfServiceLocation = .team
        let window = hosted(WorkspaceView(workspace: ws), defaults: defaults, prefs: makePreferences())
        defer { window.close() }

        try await requireVisible("搜索此位置", in: window)
        try await press("搜索此位置", in: window)
        try await requireVisible(Replay.ownedTitle, in: window)
        try await requireVisible(Replay.sharedTitle, in: window)
        try await pressSceneControl(["与我共享"], in: window)
        try await eventually("与我共享应保留共享命中并排除自己的正文") {
            try visible(Replay.sharedTitle, in: window) && !visible(Replay.ownedTitle, in: window) ? true : nil
        }
        try await requireVisible("与我共享", in: window)
        try await requireVisible("仅阅读", in: window)
        try await run.capture("shared", window, Replay.sharedTitle, "Team 书架按归属筛选「与我共享」，列表显示分享者与阅读权限。")
    }

    private func service(_ id: String, in run: SceneRun, fixtures: Fixtures, defaults: UserDefaults) async throws {
        let ws = try await workspace(fixtures, defaults: defaults)
        let prefs = makePreferences()
        let tab: String
        switch id {
        case "solo", "members", "invite", "guest", "member0", "devices": tab = "成员与设备"
        case "dispatch", "offline", "session", "jobs": tab = "远端任务"
        case "search", "access", "permission", "sync", "transfer": tab = "统一搜索"
        default: tab = "连接"
        }
        if id != "pair" && id != "sources" {
            ws.services = [try Replay.link(mode: id)]
        }
        if ["team", "sync", "jobs"].contains(id) {
            let link = try #require(ws.services.first)
            let route: ManagementRoute = id == "team" ? .team(link.id) : id == "sync" ? .sync : .jobs
            ws.go(.profile)
            let page = hosted(WorkspaceView(workspace: ws, initialManagement: route), defaults: defaults, prefs: prefs)
            defer { page.close() }
            let marker = id == "team" ? "团队书架" : id == "sync" ? "存储位置" : "任务分配"
            try await run.capture(id, page, marker, "主窗口管理页，使用隔离资料库与内存连接。")
        }
        let window: NSWindow
        if id == "members" {
            let link = try #require(ws.services.first)
            window = hosted(ServiceMembers(link: link).padding(24).frame(maxWidth: 860, maxHeight: 680).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.paper),
                            defaults: defaults, prefs: prefs)
        } else {
            window = hosted(ServicePanel(workspace: ws, initialTab: tab, initialVideo: Replay.video),
                            defaults: defaults, prefs: prefs)
        }
        defer { window.close() }

        switch id {
        case "sources":
            try await run.capture(id, window, "连接 Spark Team 或 Spark Cloud", "资料与服务的连接页，未连接任何服务。")
        case "pair":
            try await press("设备配对码", in: window)
            try await run.capture(id, window, "HTTPS 服务地址", "配对码输入入口。未生成、输入或兑换配对码。")
        case "team":
            try await run.capture(id, window, "Spark Team", "内存替身提供已连接的 Team 行。", variant: "connection")
        case "solo":
            try await run.capture(id, window, "当前仅所有者使用", "单人团队标记。成员管理与邀请入口仍可见。")
        case "members":
            try await run.capture(id, window, "合成成员", "所有者和团队成员角色、待接受邀请。")
            try await press("查看审计", in: window)
            try await requireVisible("成功", in: window)
            try await requireVisible("拒绝", in: window)
            try await run.capture(id, window, "访客到期", "审计首屏显示访客到期成功与撤销请求拒绝。", variant: "audit")
            try await requireVisible("未记录（旧版）", in: window, scrollIfNeeded: true)
            try await requireVisible("查看成员", in: window)
            try await run.capture(id, window, "未记录（旧版）", "审计记录显示查看成员及旧版缺少结果标记。", variant: "audit-legacy")
            try await press("返回成员与设备", in: window)
            try await eventually("审计返回后应重新显示成员列表") {
                try visible("待接受邀请", in: window) ? true : nil
            }
        case "invite":
            try await eventually("等待成员列表") { try visible("待接受邀请", in: window) ? true : nil }
            try await press("邀请成员", in: window)
            let dialog = try await sheet(of: window)
            try await run.capture(id, dialog, "选择邀请身份", "团队成员与访客权限预览。")
            try await press("访客", in: dialog)
            try await run.capture(id, dialog, "访客访问也在同一时刻到期", "访客权限及有效期确认。未生成凭据。", variant: "guest")
            try await cancelSheet(dialog, of: window)
            try await press("撤回…", in: window)
            let withdrawal = try await sheet(of: window)
            try await run.capture(id, withdrawal, "撤回后，尚未接受的邀请无法再兑换", "已有待接受邀请的撤回确认。未执行撤回。", variant: "withdraw")
            try await cancelSheet(withdrawal, of: window)
        case "guest":
            try await requireVisible("合成有效访客", in: window)
            try await press("访问详情…", in: window)
            let dialog = try await sheet(of: window)
            try await run.capture(id, dialog, "访客访问期限", "有效访客的到期时间与提前结束访问确认。未执行撤销。", variant: "details")
            try await cancelSheet(dialog, of: window)
            try await requireVisible("已到期", in: window, scrollIfNeeded: true)
            try await run.capture(id, window, "合成过期访客", "滚动后显示合成访客已到期。")
        case "member0":
            try await eventually("等待合成成员") { try visible("合成成员", in: window) ? true : nil }
            try await press("移除…", in: window)
            let dialog = try await sheet(of: window)
            try await run.capture(id, dialog, "保留该成员的私人空间", "移除团队成员确认，显示私人空间保留和访问撤销。")
            try await cancelSheet(dialog, of: window)
        case "devices":
            try await requireVisible("我的已配对设备", in: window, scrollIfNeeded: true)
            try await requireVisible("合成测试设备", in: window, scrollIfNeeded: true)
            try await press("设备详情…", in: window)
            let dialog = try await sheet(of: window)
            for text in ["设备同步与授权", "合成测试设备", "当前服务提供设备授权信息", "解除配对只影响这台设备", "取消"] {
                try await requireVisible(text, in: dialog)
            }
            try await run.capture(id, dialog, "设备同步与授权", "内存回放设备授权详情、设备名称和解除配对影响。",
                                  pixelDetails: ["合成测试设备", "设备授权信息", "解除配对只影响这台设备"])
            try await cancelSheet(dialog, of: window)
        case "dispatch":
            try await press("预览", in: window)
            try await run.capture(id, window, "私人结果", "内存回放远端任务预览。仅视频编号与字幕/转写选项，未提交。")
        case "jobs", "offline", "session":
            try await press("刷新任务", in: window)
            switch id {
            case "offline":
                try await run.capture(id, window, "连接中断", "内存回放网络中断后的任务错误提示。未验证离线缓存。")
            case "session":
                try await run.capture(id, window, "凭据已失效或权限不足", "任务列表返回 401。未验证重新登录。")
            default:
                try await run.capture(id, window, "合成字幕失败", "内存回放失败任务、原因和重试入口。未执行重试。", variant: "failure")
            }
        case "transfer":
            let library = try #require(ws.local)
            let matches = try await library.matching("千瓦时")
            try #require(matches.map(\.title) == ["电力观测记录"])
            try await enter("千瓦时", into: "搜索资料", in: window)
            try await press("搜索本机", in: window)
            try await requireVisible("电力观测记录", in: window)
            try await requireVisible("发送副本", in: window, scrollIfNeeded: true)
            try await pressSceneControl(["service.search.send-copy", "发送副本…"], in: window)
            try await requireVisible("添加其他文件", in: window)
            try await requireVisible(matches[0].title, in: window)
            try await run.capture(id, window, "发送预览", "本机正文发送预览。没有选附件或发送。")
            try await press("返回", in: window)
            try await requireVisible("发送副本", in: window, scrollIfNeeded: true)
        case "search", "access", "permission", "sync":
            try await enter("电力", into: "搜索资料", in: window)
            try await press("搜索所有空间", in: window)
            let shared = id == "permission"
            let remote = shared ? Replay.sharedTitle : Replay.ownedTitle
            try await requireVisible(remote, in: window)
            if id == "search" {
                try await run.capture(id, window, remote, "服务管理中的电力搜索，由内存替身返回远端命中。", variant: "services")
            } else {
                let result = "Spark Team · scene.invalid · sceneown　" + remote
                try await press(result, in: window, matchingText: remote)
                try await requireVisible(shared ? "仅允许阅读" : "我的正文", in: window)
                if id == "access" {
                    try await press("共享…", in: window)
                    let dialog = try await sheet(of: window)
                    try await run.capture(id, dialog, "确认共享", "团队共享确认。未提交共享或修改权限。", verifyPixels: true)
                    try await cancelSheet(dialog, of: window)
                    try await requireVisible("我的正文", in: window)
                } else if id == "sync" {
                    try await press("预览下载…", in: window)
                    let panel = try await sheet(of: window)
                    try await requireVisible(Replay.ownedTitle, in: panel)
                    try await run.capture(id, panel, "确认下载", "显示远端版本和附件范围，仅预览下载。", variant: "download")
                    try await cancelSheet(panel, of: window)
                } else {
                    try await requireVisible("scenecolleague", in: window)
                    try await requireVisible("此面板提供只读正文", in: window)
                    try await run.capture(id, window, "仅允许阅读", "打开共享正文的详情，显示分享者和只读说明。")
                    try #require(element("保存到原空间", in: window, role: .button) == nil)
                }
            }
        default: break
        }
    }

    /// Every operation returns bytes from memory. Writes and unexpected requests have no implementation.
    private enum Replay {
        static let video = "V0000000000"
        static let ownedTitle = "合成电力资料"
        static let sharedTitle = "共享电力笔记"
        static let futureTimestamp = 4_102_444_800

        static func link(mode: String) throws -> ServiceLink {
            let info = ServiceConnection.Info(version: 1, workspace: "scene-team", service: "team",
                                              member: "sceneowner", role: "owner", paired: false, episode: true, remaining: 3)
            let api = try ServiceConnection(address: "https://scene.invalid", token: String(repeating: "0", count: 32)) {
                try respond(to: $0, mode: mode)
            }
            return ServiceLink(api: api, info: info)
        }

        private static func respond(to request: URLRequest, mode: String) throws -> (Data, URLResponse) {
            guard let url = request.url, url.host == "scene.invalid", request.httpMethod == "POST" else {
                throw URLError(.unsupportedURL)
            }
            let payload = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            let owned = ["id": "scene-owned", "owner": "sceneowner", "title": ownedTitle, "body": "合成远端正文。",
                         "rev": 1, "archived": false] as [String: Any]
            let shared = ["id": "scene-shared", "owner": "scenecolleague", "title": sharedTitle, "body": "仅用于原生只读界面取证。",
                          "rev": 2, "archived": false] as [String: Any]
            let json: [String: Any]
            var code = 200
            switch url.path {
            case "/v1/devices":
                json = ["items": [["id": "scene-device", "label": "合成测试设备"]]]
            case "/v1/members":
                let owner: [String: Any] = ["id": "sceneowner", "role": "owner", "active": 1, "expires": 0]
                let member: [String: Any] = ["id": "合成成员", "role": "member", "active": 1, "expires": 0]
                let guests: [[String: Any]] = [
                    ["id": "合成有效访客", "role": "guest", "active": 1, "expires": futureTimestamp],
                    ["id": "合成过期访客", "role": "guest", "active": 1, "expires": 1_600_000_000],
                ]
                let people = switch mode {
                case "solo", "devices", "invite": [owner]
                case "guest": [owner] + guests
                default: [owner, member]
                }
                json = ["items": people]
            case "/v1/invitations":
                let invitation: [String: Any] = ["id": "fixture-invitation", "role": "guest", "expires": futureTimestamp]
                json = ["items": ["invite", "members"].contains(mode) ? [invitation] : []]
            case "/v1/audit":
                json = ["events": [
                    ["seq": 1, "actor": "owner", "action": "members", "target": "owner", "at": 1_600_000_000],
                    ["seq": 2, "actor": "owner", "action": "revoke", "target": String(repeating: "a", count: 32),
                     "at": 1_600_000_001, "result": "denied"],
                    ["seq": 3, "actor": "owner", "action": "guest_expired", "target": String(repeating: "b", count: 32),
                     "at": 1_600_000_002, "result": "success"],
                ]]
            case "/v1/search" where payload["query"] as? String == "电力":
                let docs = switch mode {
                case "shared", "permission": [shared]
                case "access", "sync": [owned]
                default: [owned, shared]
                }
                json = ["items": docs]
            case "/v1/versions":
                json = ["scene-owned": 1, "scene-shared": 2]
            case "/v1/read" where payload["id"] as? String == "scene-owned":
                json = owned
            case "/v1/read" where payload["id"] as? String == "scene-shared":
                json = shared
            case "/v1/preview" where payload["video"] as? String == video:
                json = ["service": "team", "video": video, "result": "private", "policy": "fixture", "remaining": 3,
                        "paidModel": false, "allowAudio": payload["allowAudio"] as? Bool ?? false]
            case "/v1/jobs":
                if mode == "offline" { throw URLError(.notConnectedToInternet) }
                if mode == "session" { code = 401 }
                json = ["items": [["id": "scene-job", "state": "failed", "stage": "collect",
                                   "video": video, "error": "合成字幕失败"]]]
            case "/v1/capabilities":
                json = ["version": 1, "workspace": "scene-team", "service": "team", "member": "sceneowner",
                        "role": "owner", "paired": false, "episode": true, "remaining": 3]
            default:
                throw URLError(.unsupportedURL)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: json), response)
        }
    }

    private struct Fixtures {
        let plain: URL
        let empty: URL
        let legacy: URL
        let quiet: URL
        private let movableLibrary: URL

        init() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("SparkSceneFixtures-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            plain = try Self.directory("Markdown", under: root)
            empty = try Self.directory("空资料库", under: root)
            legacy = try Self.directory("合成研究资料", under: root)
            quiet = try Self.directory("旧日期资料", under: root)
            movableLibrary = root.appendingPathComponent("原资料库位置", isDirectory: true)
            try Self.document(in: plain, "电力.md", "普通 Markdown 样本", "信息", "用于开库确认。")
            try Self.document(in: legacy, "Spark/信息/电力记录.md", "电力观测记录", "信息", "两个时段分别记录 8 和 12 千瓦时。")
            try Self.document(in: legacy, "Spark/笔记/复核.md", "负载复核笔记", "随手记",
                              "核对两个负载时段，再比较测量单位。\n\n==比较前先统一口径==[^note-1]\n\n[^note-1]: 合成批注：单位须保持一致。")
            try Self.document(in: legacy, "Spark/会议/合成电力论坛/2026/发言.md", "电力论坛开场", "会议", "本场只讨论统计口径。", published: "2026-01-02")
            try Self.document(in: legacy, "output/复盘/负载复盘.md", "合成负载复盘", "报告", "下一步是复核采样范围。\n\n![待核对图](缺失图.png)")
            let issue = Calendar.current.startOfDay(for: .now)
            let stamp = DateFormatter()
            stamp.locale = Locale(identifier: "zh_CN")
            stamp.calendar = Calendar.current
            stamp.dateFormat = "yyyy年MM月dd日 HH:mm"
            try Self.document(in: legacy, "Spark/信息跟进/简报/今日简报.md", "两个时段的用电差异从哪里来", "简报", """
                生成时间：\(stamp.string(from: issue))

                本期围绕合成电力观测，先对照负载变化，再检查统计口径，最后列出复核所需的证据。

                ## 负载对照

                **原文要点：** 比较两个负载时段，第二个时段的电表读数高于第一个时段。

                **判断：** 在确认两个窗口等长前，不能把总耗电差额直接当作平均负载的增幅。

                - 来源：[电力观测记录](../../信息/电力记录.md)

                ## 统一统计口径

                **原文要点：** 论坛开场提出先明确统计口径，再汇总各时段的观测值。

                **判断：** 应把采样间隔、测量边界和停机时段写入记录，避免把缺测值当作零。

                - 来源：[电力论坛开场](../../会议/合成电力论坛/2026/发言.md)

                ## 补齐复核证据

                **原文要点：** 复核笔记要求比较前统一测量单位，并保留各时段的原始记录。

                **判断：** 下一轮优先补齐时间戳和设备状态，复核表中逐项标明数据出处。

                - 来源：[负载复核笔记](../../笔记/复核.md)
                """, modified: issue)
            let past = Date(timeIntervalSince1970: 1_600_000_000)
            try Self.document(in: quiet, "旧记录.md", "旧电力记录", "信息", "这是旧日期样本。", modified: past, published: "2020-09-13")
        }

        func moveLibrary() throws -> LibraryLocation {
            let parent = movableLibrary.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: movableLibrary, withIntermediateDirectories: false)
            let note = "隔离文稿.md"
            try Self.document(in: movableLibrary, note, "原位置的合成文稿", "信息", "用来验证移动后的内容完整性。")
            let original = try LibraryLocation(movableLibrary)
            let before = try Data(contentsOf: movableLibrary.appendingPathComponent(note))
            let moved = parent.appendingPathComponent("已移动的合成资料库", isDirectory: true)
            try FileManager.default.moveItem(at: movableLibrary, to: moved)
            let current = try LibraryLocation(moved)
            try #require(current.folder != original.folder && current.inode == original.inode && current.volume == original.volume)
            try #require(try Data(contentsOf: moved.appendingPathComponent(note)) == before)
            return original
        }

        private static func directory(_ name: String, under root: URL) throws -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }

        private static func document(in root: URL, _ path: String, _ title: String, _ kind: String,
                                     _ body: String, modified: Date? = nil, published: String = "") throws {
            let text = LibraryWriter.document(title, kind: kind, source: "合成电力论坛", body: body, published: published)
            try LibraryWriter.write(LibraryLocation(root), path: path, text: text)
            if let modified {
                try FileManager.default.setAttributes([.modificationDate: modified],
                                                      ofItemAtPath: root.appendingPathComponent(path).path)
            }
        }
    }

    @MainActor private final class SceneRun {
        let folder: URL
        private let ids: [String]
        private let presentations: [String]
        private let groupByPresentation: Bool
        private var currentPresentation = ""
        private var rows: [String] = []

        init(parent: String, ids: [String], presentations: [String], groupByPresentation: Bool) throws {
            self.ids = ids
            self.presentations = presentations
            self.groupByPresentation = groupByPresentation
            let fm = FileManager.default
            try #require(parent.isEmpty || parent.hasPrefix("/"), "SPARK_SCENE_DIR 须为绝对路径或空字符串")
            let base = parent.isEmpty ? fm.temporaryDirectory : URL(fileURLWithPath: parent, isDirectory: true)
            let resolved = base.resolvingSymlinksInPath().standardizedFileURL
            try #require(!base.pathComponents.contains { $0.hasPrefix(".") } &&
                         !resolved.pathComponents.contains { $0.hasPrefix(".") }, "请选择非隐藏目录")
            // Store evidence outside libraries and source directories. The caller may create the parent first.
            let temporaryRoots = [fm.temporaryDirectory, URL(fileURLWithPath: "/tmp"), URL(fileURLWithPath: "/var/tmp")]
            try #require(temporaryRoots.contains {
                resolved.pathComponents.starts(with: $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
            }, "请选择系统临时目录下已有的非隐藏目录")
            folder = resolved.appendingPathComponent("SparkScenes-\(UUID())", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try writeStatus()
        }

        func begin(_ presentation: Presentation) throws {
            currentPresentation = presentation.label
            if groupByPresentation {
                let subfolder = folder.appendingPathComponent(currentPresentation, isDirectory: true)
                try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: false)
            }
        }

        func status(_ id: String, _ result: String, _ detail: String, file: String = "—") {
            rows.append("| \(id) | \(currentPresentation) | \(result) | \(file) | \(detail) |")
        }

        func writeStatus() throws {
            let header = """
            # Mac 原生场景取证

            合成 Markdown 与服务内存回放。宿主尺寸按点标记，弹窗保存实际内容尺寸，WebKit 正文由原生快照合成。
            「已取图」表示观察到所列状态。原型配对、开发包实窗和真机均待验。
            本次选择 \(ids.count) 个原型 ID（\(ids.joined(separator: ", "))）。
            宿主尺寸与主题组合（\(presentations.joined(separator: ", "))）。

            | 原型 ID | 宿主尺寸与主题 | 状态 | PNG | 入口、合成状态与范围 |
            |---|---|---|---|---|
            """
            try Data(([header] + rows).joined(separator: "\n").appending("\n").utf8)
                .write(to: folder.appendingPathComponent("状态.md"), options: .atomic)
        }

        func capture(_ id: String, _ window: NSWindow, _ marker: String, _ detail: String,
                     variant: String? = nil, web: Bool = false, verifyPixels: Bool = false,
                     pixelDetails: [String] = []) async throws {
            let markerInBody = web && (["article", "split", "brief"].contains(id) || (id == "briefRead" && variant == "last") || (id == "answer" && variant == "source"))
            if !markerInBody {
                try await SceneCaptureTests.eventually("应显示「\(marker)」") {
                    try SceneCaptureTests.visible(marker, in: window) ? true : nil
                }
            }
            let view = try #require(window.contentView)
            window.displayIfNeeded()
            let background: NSBitmapImageRep
            if !pixelDetails.isEmpty {
                background = try await SceneCaptureTests.eventually("设备面板应完成布局，截图包含标题和全部详情") {
                    window.displayIfNeeded()
                    let bitmap = try SceneCaptureTests.bitmap(view)
                    let pixels = try #require(bitmap.cgImage)
                    for text in [marker] + pixelDetails {
                        if try SceneCaptureTests.recognizedText(pixels, matching: text) == nil { return nil }
                    }
                    return bitmap
                }
            } else {
                background = try SceneCaptureTests.bitmap(view)
            }
            if verifyPixels {
                let pixels = try #require(background.cgImage)
                try #require(try SceneCaptureTests.recognizedText(pixels, matching: marker) != nil,
                             "确认图必须能识别「\(marker)」")
            }
            let result: NSBitmapImageRep
            if web {
                let webView = try await SceneCaptureTests.eventually("等待本机 WebKit 正文") {
                    SceneCaptureTests.views(in: view).compactMap { $0 as? WKWebView }.first {
                        !$0.isLoading && $0.url != nil && !$0.bounds.isEmpty
                    }
                }
                let renderedBody = try await webView.evaluateJavaScript("document.body.innerText") as? String
                if markerInBody {
                    try #require(renderedBody?.contains(marker) == true)
                } else {
                    try #require(renderedBody?.contains("核对两个负载时段") == true)
                }
                let body = try await webView.takeSnapshot(configuration: nil)
                var rect = webView.convert(webView.bounds, to: view)
                rect.origin.x -= view.bounds.minX
                rect.origin.y -= view.bounds.minY
                if view.isFlipped { rect.origin.y = view.bounds.height - rect.maxY }
                let drawRect = rect
                let composite = NSImage(size: view.bounds.size, flipped: false) { bounds in
                    _ = background.draw(in: bounds)
                    body.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
                    return true
                }
                let data = try #require(composite.tiffRepresentation)
                result = try #require(NSBitmapImageRep(data: data))
            } else {
                result = background
            }
            let bytes = try #require(result.representation(using: .png, properties: [:]))
            let filename = id + (variant.map { "-" + $0 } ?? "") + ".png"
            let path = groupByPresentation ? currentPresentation + "/" + filename : filename
            try bytes.write(to: folder.appendingPathComponent(path), options: .withoutOverwriting)
            status(id, "已取图", detail, file: path)
        }
    }

    @discardableResult
    private static func eventually<T>(_ message: String, _ read: () throws -> T?) async throws -> T {
        for _ in 0..<50 {
            if let value = try read() { return value }
            try await Task.sleep(for: .milliseconds(80))
        }
        return try #require(try read(), "\(message)")
    }

    @discardableResult
    private func eventually<T>(_ message: String, _ read: () throws -> T?) async throws -> T {
        try await Self.eventually(message, read)
    }

    private func sheet(of window: NSWindow) async throws -> NSWindow {
        try await Self.eventually("应打开原生附属面板") {
            window.displayIfNeeded()
            return window.attachedSheet
        }
    }

    private func cancelSheet(_ panel: NSWindow, of window: NSWindow) async throws {
        // Only use the exact cancel button in an attached sheet. The default action may write or send.
        try await cancelIn(panel)
        try await Self.eventually("取消后应关闭面板") { window.attachedSheet == nil ? true : nil }
    }

    private func cancelIn(_ window: NSWindow) async throws {
        try await press("取消", in: window, allowImageClick: false)
    }

    private func shortcut(_ characters: String, code: UInt16, in window: NSWindow,
                          opened: () -> Bool) async throws -> Bool {
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        let event = try keyEvent(characters, code: code, modifiers: .command, in: window)
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        for _ in 0..<15 {
            if opened() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return opened()
    }

    private func keyEvent(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags,
                          in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: code))
    }

    private func surface(_ marker: String, near window: NSWindow) async throws -> NSWindow {
        try await Self.eventually("应显示原生弹窗「\(marker)」") {
            let auxiliary = (window.childWindows ?? []) + [window.attachedSheet].compactMap { $0 }
            return try (auxiliary.filter(\.isVisible) + [window]).first { try Self.visible(marker, in: $0) }
        }
    }

    private func requireVisible(_ marker: String, in window: NSWindow, scrollIfNeeded: Bool = false,
                                identifier: String? = nil) async throws {
        func found() throws -> Bool {
            if let identifier, element(identifier, in: window) != nil { return true }
            return try visible(marker, in: window)
        }
        if scrollIfNeeded, let host = window.contentView {
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            if try found() { return }
            let scroll = Self.views(in: host).compactMap { $0 as? NSScrollView }.filter { scroll in
                guard let document = scroll.documentView else { return false }
                return document.bounds.height > scroll.contentView.bounds.height + 2
            }.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
            if let scroll, let document = scroll.documentView {
                let clip = scroll.contentView
                let bottom = document.bounds.maxY - clip.bounds.height
                let step = clip.bounds.height * 0.75
                if step > 0 {
                    for y in Array(stride(from: document.bounds.minY, to: bottom, by: step)) + [bottom] {
                        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
                        scroll.reflectScrolledClipView(clip)
                        try await Task.sleep(for: .milliseconds(100))
                        if try found() { return }
                    }
                }
            }
        }
        try await eventually("应显示「\(marker)」") { try found() ? true : nil }
    }

    private func choosePopupItem(_ title: String, in window: NSWindow) async throws {
        let popup = try await eventually("应有原生处理位置选单和「\(title)」选项") {
            window.displayIfNeeded()
            return window.contentView.flatMap { content in
                Self.views(in: content).compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains(title) }
            }
        }
        popup.selectItem(withTitle: title)
        try #require(popup.selectedItem?.title == title)
        try #require(popup.sendAction(popup.action, to: popup.target))
    }

    @MainActor private final class SceneMenuHandler: NSObject {
        let title: String
        private var trackedMenu: NSMenu?
        private(set) var finishedTracking = false

        init(title: String) {
            self.title = title
        }

        @objc func selectItem(_ notification: Notification) {
            guard let menu = notification.object as? NSMenu else {return}
            guard menu.items.contains(where: { $0.title == title }) else { return }
            trackedMenu = menu
            menu.cancelTrackingWithoutAnimation()
            finishedTracking = true
        }

        func activate() throws {
            let menu = try #require(trackedMenu, "应打开包含「\(title)」的原生选单")
            let index = try #require(menu.items.firstIndex { $0.title == title })
            try #require(menu.items[index].isEnabled)
            menu.performActionForItem(at: index)
        }
    }

    private func chooseMenuItem(_ title: String, from selectedTitle: String, identifier: String,
                                in panel: NSWindow) async throws {
        if let content = panel.contentView,
           Self.views(in: content).compactMap({ $0 as? NSPopUpButton }).contains(where: { $0.itemTitles.contains(title) }) {
            try await choosePopupItem(title, in: panel)
            return
        }
        let observer = SceneMenuHandler(title: title)
        NotificationCenter.default.addObserver(observer, selector: #selector(SceneMenuHandler.selectItem(_:)),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
        defer {
            NotificationCenter.default.removeObserver(observer)
        }

        let popup = Self.element(identifier, in: panel, role: .popUpButton, searchScrollContents: true)
        let point: CGPoint
        if ["model.episode.provider", "library.source"].contains(identifier), let host = panel.contentView,
           let image = try Self.bitmap(host).cgImage,
           let right = image.cropping(to: CGRect(x: image.width / 2, y: 0, width: image.width / 2, height: identifier == "library.source" ? image.height / 3 : image.height)),
           let box = try Self.recognizedText(right, matching: selectedTitle) {
            // The left pane repeats the selected name in a label or result heading.
            let fromTop = (1 - box.midY) * CGFloat(right.height) / CGFloat(image.height)
            let y = host.isFlipped ? fromTop : 1 - fromTop
            point = host.convert(CGPoint(x: host.bounds.midX + host.bounds.width * box.midX / 2,
                                         y: host.bounds.minY + y * host.bounds.height), to: nil)
        } else if let frame = popup?.accessibilityFrame?(), !frame.isEmpty {
            point = panel.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        } else {
            point = try #require(try Self.renderedPosition(selectedTitle, in: panel), "应能打开「\(selectedTitle)」选单")
        }
        panel.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(200))
        if popup?.accessibilityPerformPress?() != true || !observer.finishedTracking {
            try click(point, in: panel)
        }
        try await eventually("应打开包含「\(title)」的原生选单并结束跟踪") {
            observer.finishedTracking ? true : nil
        }
        try observer.activate()
    }

    private func press(_ name: String, in window: NSWindow, identifier: String? = nil,
                       matchingText: String? = nil, allowImageClick: Bool = true) async throws {
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        if let button = Self.element(identifier ?? name, in: window, role: .button, searchScrollContents: true) {
            try #require(button.isAccessibilityEnabled?() != false, "按钮 \(name) 应可用")
            if button.accessibilityPerformPress?() == true { return }
        }
        try #require(allowImageClick, "应能准确定位并按下 \(name)")
        let match = matchingText ?? (name == "重新建立本机搜索索引…" ? "建立本机搜索" : name)
        let point = try #require(try Self.renderedPosition(match, in: window), "找不到按钮 \(name)")
        try click(point, in: window)
    }

    private func pressSceneControl(_ labels: [String], in window: NSWindow) async throws {
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        for label in labels {
            if let node = Self.element(label, in: window, role: .button, searchScrollContents: true) {
                try #require(node.isAccessibilityEnabled?() != false, "控件「\(label)」应可用")
                if node.accessibilityPerformPress?() == true { return }
            }
            if let node = Self.element(label, in: window), let frame = node.accessibilityFrame?() {
                let center = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
                try click(center, in: window)
                return
            }
        }
        let label = try #require(labels.last)
        try await press(label, in: window)
    }

    private func enter(_ text: String, into label: String, in window: NSWindow) async throws {
        let point: CGPoint = try await Self.eventually("应显示输入框「\(label)」") {
            if let root = window.contentView,
               let field = Self.views(in: root).compactMap({ $0 as? NSTextField }).first(where: {
                   $0.isEditable && !$0.isHiddenOrHasHiddenAncestor && $0.placeholderString == label
               }) {
                return field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
            }
            if let frame = Self.element("service.search.query", in: window, searchScrollContents: true)?.accessibilityFrame?(),
               !frame.isEmpty {
                return window.convertPoint(fromScreen: .init(x: frame.midX, y: frame.midY))
            }
            return try Self.renderedPosition(label, in: window)
        }
        try click(point, in: window)
        let editor = try await Self.eventually("应聚焦搜索输入框") { window.firstResponder as? NSTextView }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try #require(editor.string == text)
        _ = window.makeFirstResponder(nil)
    }

    private func click(_ point: CGPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }

    private func visible(_ text: String, in window: NSWindow) throws -> Bool {
        try Self.visible(text, in: window)
    }

    private static func visible(_ text: String, in window: NSWindow) throws -> Bool {
        if element(text, in: window, allowingPartialLabel: true) != nil { return true }
        return try renderedPosition(text, in: window) != nil
    }

    private static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    private static func bitmap(_ view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func renderedPosition(_ text: String, in window: NSWindow) throws -> CGPoint? {
        window.displayIfNeeded()
        guard let view = window.contentView, !view.bounds.isEmpty else { return nil }
        let bounds = view.bounds
        let rep = try bitmap(view)
        let image = try #require(rep.cgImage)
        guard let box = try recognizedText(image, matching: text) else { return nil }
        let y = view.isFlipped ? 1 - box.midY : box.midY
        return view.convert(CGPoint(x: bounds.minX + box.midX * bounds.width, y: bounds.minY + y * bounds.height), to: nil)
    }

    private static func recognizedText(_ image: CGImage, matching text: String) throws -> CGRect? {
        if let box = try recognizeText(in: image, matching: text) { return box }
        // Vision can misread compact labels in a full-window image. Retry overlapping
        // crops of those same pixels and map the matched box back to the full window.
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let cropWidth = ceil(width * 0.6)
        let cropHeight = ceil(height * 0.6)
        for x in [0, width - cropWidth] {
            for y in [0, height - cropHeight] {
                let crop = CGRect(x: x, y: y, width: cropWidth, height: cropHeight)
                guard let pixels = image.cropping(to: crop),
                      let box = try recognizeText(in: pixels, matching: text) else { continue }
                return CGRect(x: (x + box.minX * crop.width) / width,
                              y: (height - crop.maxY + box.minY * crop.height) / height,
                              width: box.width * crop.width / width, height: box.height * crop.height / height)
            }
        }
        return nil
    }

    private static func recognizeText(in image: CGImage, matching text: String) throws -> CGRect? {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.customWords = [text]
        request.minimumTextHeight = 0.008
        try VNImageRequestHandler(cgImage: image).perform([request])
        let pattern = text.trimmingCharacters(in: CharacterSet(charactersIn: "…？?."))
            .filter { !$0.isWhitespace }.map { character in
                switch character {
                case "（", "(": "[（(]"
                case "）", ")": "[）)]"
                default: NSRegularExpression.escapedPattern(for: String(character))
                }
            }
            .joined(separator: "\\s*")
        // Prefer an exact button label over an earlier heading with the same prefix.
        let candidates = (request.results ?? []).flatMap { $0.topCandidates(3) }
        if let exact = candidates.first(where: { $0.string.filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace } }),
           let box = try exact.boundingBox(for: exact.string.startIndex..<exact.string.endIndex)?.boundingBox {
            return box
        }
        for match in candidates {
            guard
                  let range = match.string.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
                  let box = try match.boundingBox(for: range)?.boundingBox else { continue }
            return box
        }
        return nil
    }

    private func element(_ name: String, in window: NSWindow, role: NSAccessibility.Role? = nil) -> AnyObject? {
        Self.element(name, in: window, role: role)
    }

    private static func accessibilityText(_ selector: Selector, from node: AnyObject) -> String? {
        // SwiftUI can return NSAttributedString from selectors imported as String?.
        // Inspect the Objective-C result before Swift attempts to bridge it.
        guard let object = node as? NSObject, object.responds(to: selector),
              let value = object.perform(selector)?.takeUnretainedValue() else { return nil }
        if let richText = value as? NSAttributedString { return richText.string }
        return (value as? NSString).map { $0 as String }
    }

    private final class AccessibilityTextFixture: NSObject {
        @objc let labelValue: NSObject?

        init(_ labelValue: NSObject?) {
            self.labelValue = labelValue
        }
    }

    @Test func normalizesAccessibilityText() {
        let selector = #selector(getter: AccessibilityTextFixture.labelValue)
        let rich = AccessibilityTextFixture(NSAttributedString(string: "合成复盘"))
        let plain = AccessibilityTextFixture(NSString(string: "普通标签"))
        let unrelated = AccessibilityTextFixture(NSNumber(value: 7))
        #expect(Self.accessibilityText(selector, from: rich) == "合成复盘")
        #expect(Self.accessibilityText(selector, from: plain) == "普通标签")
        #expect(Self.accessibilityText(selector, from: unrelated) == nil)
        #expect(Self.accessibilityText(selector, from: AccessibilityTextFixture(nil)) == nil)
    }

    private static func element(_ name: String, in window: NSWindow, role: NSAccessibility.Role? = nil,
                                allowingPartialLabel: Bool = false, searchScrollContents: Bool = false) -> AnyObject? {
        guard let view = window.contentView else { return nil }
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil)).insetBy(dx: -1, dy: -1)
        var visited = Set<ObjectIdentifier>()
        func find(_ node: AnyObject) -> AnyObject? {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
            if searchScrollContents, (role == nil || node.accessibilityRole?() == role),
               accessibilityText(NSSelectorFromString("accessibilityIdentifier"), from: node) == name {
                return node
            }
            if role == nil || node.accessibilityRole?() == role,
               let bounds = node.accessibilityFrame?(), !bounds.isEmpty, (frame.contains(bounds) || (searchScrollContents && frame.contains(CGPoint(x: bounds.midX, y: bounds.midY)))) {
                let nodeRole = node.accessibilityRole?()
                let selectors = nodeRole == .staticText || nodeRole == .popUpButton
                    ? ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
                    : ["accessibilityLabel", "accessibilityTitle"]
                let labels = selectors.compactMap {
                    accessibilityText(NSSelectorFromString($0), from: node)
                }
                if accessibilityText(NSSelectorFromString("accessibilityIdentifier"), from: node) == name ||
                    labels.contains(where: { $0 == name || (allowingPartialLabel && $0.contains(name)) }) { return node }
            }
            for child in node.accessibilityChildren?() ?? [] {
                if let found = find(child as AnyObject) { return found }
            }
            if searchScrollContents, node.accessibilityRole?() == .scrollArea, let object = node as? NSObject {
                for name in ["accessibilityVisibleChildren", "accessibilityContents"] {
                    let selector = NSSelectorFromString(name)
                    guard object.responds(to: selector),
                          let children = object.perform(selector)?.takeUnretainedValue() as? [AnyObject] else { continue }
                    for child in children {
                        if let found = find(child) { return found }
                    }
                }
            }
            if let childView = node as? NSView {
                for child in childView.subviews {
                    if let found = find(child) { return found }
                }
            }
            return nil
        }
        return find(window) ?? find(view)
    }
}

extension SceneCaptureTests {
    /// Opt in with SPARK_EXTRA_SCENES set to an existing temporary directory or an empty string.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_EXTRA_SCENES"] != nil))
    func captureExtraPrototypeScenes() async throws {
        let env = ProcessInfo.processInfo.environment
        try #require(env["SPARK_NO_BROWSER"] == "1")
        try #require(env["SPARK_SCENE_DIR"] == nil && env["SPARK_NATIVE_MATRIX"] == nil,
                     "请单独运行余项原生窗口取证。")
        let run = try SceneRun(parent: #require(env["SPARK_EXTRA_SCENES"]),
                               ids: ["server", "cloud", "limited", "conflict"],
                               presentations: [presentation.label], groupByPresentation: false)
        try run.begin(presentation)
        defer { try? run.writeStatus() }
        _ = NSApplication.shared
        print("原型余项取证目录 \(run.folder.path)")
        for id in ["server", "cloud"] {
            do { try await captureSourceFilter(id, Fixtures(), run) }
            catch { Issue.record(error) }
        }
        for capture in [captureLimitedScope, captureConflict] {
            do { try await capture(Fixtures(), run) }
            catch { Issue.record(error) }
        }
    }

    private func captureSourceFilter(_ id: String, _ fixtures: Fixtures, _ run: SceneRun) async throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkSourceScenes-\(UUID())")))
        let ws = try await workspace(fixtures, defaults: defaults)
        let local = try #require(ws.articles.first { $0.title == "电力观测记录" })
        let originalLocation = try #require(ws.local?.location)
        let recorder = SourceReplay()
        let location: ShelfServiceLocation = id == "server" ? .team : .cloud
        let title = location == .team ? "Team 电力资料" : "云端电力资料"
        let otherTitle = location == .team ? "云端电力资料" : "Team 电力资料"
        ws.services = [try recorder.link(.team), try recorder.link(.cloud)]
        ws.go(.library)
        ws.shelfQuery = "电力"
        ws.selection = [local.id]
        let window = hosted(WorkspaceView(workspace: ws), defaults: defaults, prefs: makePreferences())
        defer { window.close() }

        try await requireVisible(local.title, in: window)
        try await chooseMenuItem(location.rawValue, from: "本机", identifier: "library.source", in: window)
        try await eventually("应切换至\(location.rawValue)") { ws.shelfServiceLocation == location ? true : nil }
        try await requireVisible("搜索此位置", in: window)
        #expect(await recorder.calls.isEmpty)
        try await pressSceneControl(["搜索此位置"], in: window)
        try await run.capture(id, window, title, "在书架位置选单切换至\(location.rawValue)后显式搜索。两端回放相同文档 ID。")
        #expect(try !visible(otherTitle, in: window))
        #expect(await recorder.calls.allSatisfy { $0.service == location })
        if location == .team {
            try await press(title, in: window)
            try await run.capture(id, window, "Team 合成正文", "复核版本后只读预览。", variant: "read")
            try await press("返回位置结果", in: window)
            try await requireVisible(title, in: window)
        }

        try await press("清除位置筛选", in: window, allowImageClick: false)
        try await requireVisible(local.title, in: window)
        try #require(ws.shelfServiceLocation == .local)
        try await requireVisible("篇匹配资料", in: window)
        try await run.capture(id, window, local.title, "清除位置后回到本机结果，关键词、选材及保存库保持。",
                              variant: location == .team ? "back" : "return")
        #expect(ws.shelfQuery == "电力")
        #expect(ws.libraryScope == "全部")
        #expect(ws.selection == [local.id])
        #expect(ws.local?.location == originalLocation)
        let searches = await recorder.calls.filter { $0.operation == "search" }
        #expect(searches.map(\.service) == [location])
        #expect(searches.allSatisfy { $0.query == "电力" })
    }

    private func captureLimitedScope(_ fixtures: Fixtures, _ run: SceneRun) async throws {
        try await captureLocalScope(fixtures, run)
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkLimitedScene-\(UUID())")))
        let ws = Workspace(defaults: defaults)
        let local = try #require(Article.samples.first { $0.place == "本机" && $0.ownership == "仅自己" })
        let shared = Article.podcast
        try #require(ReviewScope.Material(shared, localLibrary: false).permission == .localOnly)
        ws.selection = [local.id, shared.id]
        ws.discussionDraft = "比较合成材料的结论"
        ws.go(.review)
        let window = hosted(WorkspaceView(workspace: ws), defaults: defaults, prefs: makePreferences())
        defer { window.close() }

        try await requireVisible("复盘选中资料", in: window, scrollIfNeeded: true)
        try await press("复盘选中资料", in: window)
        let panel = try await sheet(of: window)
        try await run.capture("limited", panel, "共享材料只允许本机复盘", "产品内置示例中混选本机稿与限本机共享稿。")
        #expect(try !visible("云端模型示例", in: panel))
        try await requireVisible("本机示例", in: panel)
        let removeLabel = "排除 " + shared.title
        if let button = Self.element(removeLabel, in: panel, role: .button, searchScrollContents: true) {
            try #require(button.accessibilityPerformPress?() == true)
        } else {
            let title = try #require(try Self.renderedPosition("技术扩散", in: panel))
            let view = try #require(panel.contentView)
            // The trailing remove control is centred on the material title.
            try click(CGPoint(x: view.bounds.maxX - 42, y: title.y), in: panel)
        }
        try await eventually("排除共享稿后应清除限本机提示") {
            try !visible("共享材料只允许本机复盘", in: panel) ? true : nil
        }
        try await run.capture("limited", panel, local.title, "排除限本机共享稿后，正式面板移除限制提示并保留本机稿。", variant: "after-removal")
        try await cancelSheet(panel, of: window)
        #expect(ws.selection == [local.id, shared.id])
        #expect(ws.discussionDraft == "比较合成材料的结论")
    }

    private func captureLocalScope(_ fixtures: Fixtures, _ run: SceneRun) async throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkLocalScopeScene-\(UUID())")))
        let ws = try await workspace(fixtures, defaults: defaults)
        let jobs = try #require(ws.jobs)
        let note = try #require(ws.articles.first { $0.title == "负载复核笔记" })
        jobs.provider = .local
        jobs.question = "如何比较两次负载？"
        ws.selection = [note.id]
        ws.go(.review)
        let window = hosted(WorkspaceView(workspace: ws), defaults: defaults, prefs: makePreferences())
        defer { window.close() }

        try await requireVisible("核对复盘范围", in: window, scrollIfNeeded: true)
        try await press("核对复盘范围…", in: window)
        let panel = try await sheet(of: window)
        try await run.capture("limited", panel, "在本机检索", "真实本机复盘入口，使用合成 Markdown，仅预览后取消。", variant: "local-library")
        #expect(try !visible("发送并问答", in: panel))
        try await cancelSheet(panel, of: window)
        #expect(jobs.answer.isEmpty && jobs.question == "如何比较两次负载？")
        #expect(ws.selection == [note.id])
    }

    private func captureConflict(_ fixtures: Fixtures, _ run: SceneRun) async throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkConflictScene-\(UUID())")))
        let ws = try await workspace(fixtures, defaults: defaults)
        let jobs = try #require(ws.jobs)
        let library = try #require(ws.local)
        let note = try #require(ws.articles.first { $0.title == "负载复核笔记" })
        let path = try #require(note.documents.first?.path)
        let original = try #require(note.originals[path])
        let newer = LibraryWriter.document(note.title, kind: "随手记", source: "合成样本", body: "磁盘新版使用另一种采样口径。")
        jobs.reportTarget = note
        jobs.report = "本机草稿新增复核步骤。"
        let window = hosted(LibraryTools(workspace: ws, library: library, jobs: jobs, tab: "编辑"),
                            defaults: defaults, prefs: makePreferences())
        defer { window.close() }
        try await requireVisible("写回原文", in: window)
        let originalID = try #require(MarkdownIdentity(original).id)
        try LibraryWriter.write(library.location, path: path, text: newer, expected: original)
        let savedNewer = try LibraryWriter.latest(library.location, path: path)
        try #require(savedNewer == MarkdownIdentity(newer).setting(originalID))
        try await press("写回原文…", in: window)
        let confirm = try await surface("备份并写回", near: window)
        try await pressSceneControl(["备份并写回"], in: confirm)
        try await requireVisible("核对版本与批注", in: window)
        try await press("核对版本与批注", in: window)
        let comparison = try await sheet(of: window)
        try await run.capture("conflict", comparison, "核对两个版本", "实际写回冲突，保留磁盘新版和本机草稿，提示无法唯一定位的划线。")
        try await requireVisible("无法在新版唯一定位", in: comparison)
        let parent = library.location.folder.appendingPathComponent(path).deletingLastPathComponent()
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: parent.path))
        try await press("稍后处理", in: comparison, allowImageClick: false)
        try await eventually("稍后处理返回编辑") { window.attachedSheet == nil ? true : nil }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: parent.path)) == before)
        try await press("核对版本与批注", in: window)
        let reopened = try await sheet(of: window)
        try await press("保留两份", in: reopened, allowImageClick: false)
        try await eventually("另存后关闭对照") { window.attachedSheet == nil ? true : nil }
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: parent.path))
        let copies = after.subtracting(before)
        #expect(copies.count == 1)
        let copy = try #require(copies.first(where: { $0.hasSuffix(".md") }))
        let copyText = try String(contentsOf: parent.appendingPathComponent(copy), encoding: .utf8)
        let copyID = try #require(MarkdownIdentity(copyText).id)
        try #require(copyID != originalID)
        let expectedDraft = original + "\n\n---\n\n本机草稿新增复核步骤。"
        try #require(copyText == MarkdownIdentity(expectedDraft).setting(copyID))
        try #require(try LibraryWriter.latest(library.location, path: path) == savedNewer)
        try await run.capture("conflict", window, "草稿已另存", "稍后处理不写文件，重开保留两份后核对磁盘两份正文。", variant: "saved")
    }

    private actor SourceReplay {
        struct Call: Sendable {
            let service: ShelfServiceLocation
            let operation: String
            let query: String?
        }
        private(set) var calls: [Call] = []

        nonisolated func link(_ location: ShelfServiceLocation) throws -> ServiceLink {
            let service = location == .team ? "team" : "cloud"
            let api = try ServiceConnection(address: "https://\(service).source-scene.invalid",
                                            token: String(repeating: "x", count: 43)) { request in
                try await self.respond(request, location: location)
            }
            return ServiceLink(api: api, info: .init(version: 1, workspace: service, service: service,
                member: "fixture-reader", role: "member", paired: false, episode: false, remaining: 0))
        }

        private func respond(_ request: URLRequest, location: ShelfServiceLocation) throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            let operation = url.lastPathComponent
            let payload = try #require(request.httpBody)
            let fields = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            calls.append(.init(service: location, operation: operation, query: fields["query"] as? String))
            let prefix = location == .team ? "Team" : "云端"
            let title = location == .team ? "Team 电力资料" : "云端电力资料"
            var document: [String: Any] = ["id": "fixture-doc", "owner": "fixture-author",
                                           "title": title, "rev": 1, "archived": false]
            let response: [String: Any]
            switch operation {
            case "search": response = ["items": [document, document]]
            case "versions": response = ["fixture-doc": 1]
            case "read":
                document["body"] = prefix + " 合成正文"
                response = document
            default:
                Issue.record("合成来源取证触发了非预期操作 \(operation)")
                throw URLError(.unsupportedURL)
            }
            let http = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: response), http)
        }
    }
}
