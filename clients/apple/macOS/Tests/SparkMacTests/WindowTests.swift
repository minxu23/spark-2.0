import AppKit
import SwiftUI
import Testing
@testable import SparkMac

/// 默认只渲染内置示例。可显式传入旧版测试样例的隔离副本，绝不读取用户保存的位置。
@MainActor struct WindowTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil))
    func snapshots() async throws {
        let target = try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"])
        let folder = URL(fileURLWithPath: target, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let scenes = ["首次打开","今天", "书架", "阅读", "阅读版式", "复盘", "我的", "02-打开简报", "03-筛选会议", "04-接着读", "05-继续讨论", "06-窄窗口", "简报已读", "暂无变化"]
        let custom = ["今天","书架","阅读","阅读版式","02-打开简报"]
        var legacy: [String: Workspace] = [:]
        let names = ["OCP Global Summit","All-In Liquidity","Agentic AI Summit","AI Ascent","All-In Davos","OCP APAC","Frontier & Pioneer","YC Startup School"]
        let meetings = names.enumerated().map { i,name in
            Article(id:"meeting-\(i)",kind:"会议",source:name,title:"\(name) 主旨演讲",summary:"样例内容",sections:["演讲"],modified:Article.contentDate([:],"20260401"))
        }
        let root = try WorkflowTests().root()
        legacy["会议书架"] = Workspace(local:LocalLibrary(location:try LibraryLocation(root),articles:meetings,skipped:0))
        if let path = ProcessInfo.processInfo.environment["SPARK_LEGACY_FIXTURE"] {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
            let episode = try #require(library.articles.first { $0.title == "Episode 12: Keeping a Lab Notebook" })
            let reader = Workspace(local: library)
            reader.open(episode)
            legacy["旧版样例书架"] = Workspace(local: library)
            legacy["旧版样例播客"] = reader
        }
        for (index, page) in (scenes + custom + legacy.keys.sorted()).enumerated() {
            let prefs = ReaderPreferences(defaults: nil)
            let customFont = index >= scenes.count && legacy[page] == nil
            if customFont {
                prefs.layout.heading = "SourceHanSansCN-Medium"
                prefs.layout.explicitHeading = true
                prefs.layout.body = "LXGWWenKai-Regular"
            }
            // The approved pictures show the text at 666. The slider starts at 640 now, so 792 puts it at the same place.
            prefs.layout.width = page == "阅读版式" ? 792 : 666
            let width: CGFloat = page == "06-窄窗口" ? 900 : 1260
            let state = legacy[page] ?? Workspace(quietDay: page == "暂无变化")
            if page == "简报已读" { state.briefRead = true }
            if page == "02-打开简报" { state.open(Article.samples[0]) }
            if page == "03-筛选会议" { state.go(.library); state.libraryScope = "会议" }
            if page == "04-接着读" { state.open(state.evidence, paragraph: 1) }
            if page == "05-继续讨论" {
                state.resumeDiscussion()
            }
            if page == "阅读" || page == "阅读版式" { state.open(state.evidence) }
            else if let tab = Space(rawValue: page) { state.go(tab) }
            if page == "会议书架" { state.go(.library); state.libraryScope = "会议"; state.catalog.group("会议", true) }
            let view = NSHostingView(rootView: Group {
                if page == "首次打开" { WelcomeView(session:LibrarySession(defaults:nil)) }
                else { WorkspaceView(workspace: state, editingLayout: page == "阅读版式") }
            }
                .environment(prefs).environment(\.colorScheme, .light)
                .frame(width: width, height: 820))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 820),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = view
            defer { window.close() }
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: folder.appendingPathComponent((customFont ? "自选-" : "") + page + ".png"))
        }
    }
}
