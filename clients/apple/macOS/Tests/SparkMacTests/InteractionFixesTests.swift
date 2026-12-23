import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SparkMac

/// 2026-12-23 修复的 Mac 遗留问题。资料全部为合成内容。
@MainActor struct InteractionFixesTests {
    private func workspace() async throws -> Workspace {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        return Workspace(local: library, defaults: try #require(UserDefaults(suiteName: testSuite("fixes." + UUID().uuidString))))
    }

    private func feed(_ name: String) -> Subscription {
        Subscription(title: name, kind: "信息", url: URL(string: "https://example.invalid/" + name)!)
    }

    @Test func greenThemesKeepTheirAccentInTheDark() {
        let before = PaletteSelection.app.value
        defer { PaletteSelection.app.value = before }
        func dark(_ color: Color) -> NSColor? {
            var result: NSColor?
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance { result = NSColor(color).usingColorSpace(.sRGB) }
            return result
        }
        for palette in AppPalette.allCases {
            PaletteSelection.app.value = palette
            #expect(dark(Theme.accent) == dark(palette.accentColor))
        }
        PaletteSelection.app.value = .pine
        let green = dark(Theme.accent)
        PaletteSelection.app.value = .cloud
        #expect(green != dark(Theme.accent))
    }

    // Search in an article

    @Test func aWholeQuestionFindsTheParagraphsThatShareItsWords() {
        let article = Article(id: "a", kind: "随手记", source: "样例", title: "标题", summary: "", sections: [
            "## 数据中心", "今年的雨水比往年多。", "数据中心的扩建受到电网接入周期的限制。", "推理成本下降以后，请求量增长更快。",
        ])
        let found = AssistantBox.excerpts(matching: "为什么数据中心的扩建会受到电网限制？", in: article)
        #expect(found.first == article.sections[2])
        #expect(!found.contains(article.sections[1]))
        #expect(AssistantBox.excerpts(matching: "为什么？", in: article).isEmpty)
        #expect(AssistantBox.excerpts(matching: "  ", in: article).isEmpty)
    }

    @Test func aQuestionGoesToReviewWithoutLosingWhatIsThere() async throws {
        let workspace = try await workspace()
        let jobs = try #require(workspace.jobs), library = try #require(workspace.local)
        try LibraryWriter.write(library.location, path: library.prefix + "随手记/合成资料.md",
                                text: LibraryWriter.document("合成资料", kind: "随手记", source: "本机", body: "合成正文"))
        workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library))
        let article = try #require(workspace.articles.first { workspace.canAskInReview($0) })
        workspace.selection = ["other"]
        jobs.question = "已写的问题"
        workspace.discussionDraft = "新问题"
        workspace.askInReview("新问题", about: article)
        #expect(jobs.question == "已写的问题\n新问题")
        #expect(workspace.selection == ["other", article.id])
        #expect(workspace.route.space == .review && workspace.discussionDraft.isEmpty)
        #expect(!Workspace().canAskInReview(Article.samples[1]))
    }

    // A running task

    @Test func checksLeaveSourcesAndSavingFree() async throws {
        let workspace = try await workspace()
        let jobs = try #require(workspace.jobs)
        let feeds = ["one", "two", "three"].map(feed)
        jobs.subscriptions = feeds
        jobs.checkSubscriptions(feeds, workspace: workspace, read: { [weak jobs] feed, _ in
            await MainActor.run {
                guard feed.title == "one", let jobs else { return }
                #expect(jobs.busy && jobs.checksOnly && jobs.canEditSources && !jobs.holdsLibrary)
                // The source being checked is removed, another gets a group, and one is added.
                jobs.subscriptions.removeAll { $0.title == "one" }
                if let i = jobs.subscriptions.firstIndex(where: { $0.title == "two" }) { jobs.subscriptions[i].legacyGroup = "新分组" }
                jobs.subscriptions.append(Subscription(title: "four", kind: "信息", url: URL(string: "https://example.invalid/four")!))
            }
            return []
        })
        await jobs.task?.value
        #expect(!jobs.busy && !jobs.checksOnly && jobs.completed == 3)
        #expect(jobs.subscriptions.map(\.title) == ["two", "three", "four"])
        #expect(jobs.results[feeds[0].id] == nil)
        #expect(jobs.subscriptions[0].legacyGroup == "新分组")
        // The rest of the batch still ran.
        #expect(jobs.subscriptions[0].result != nil && jobs.subscriptions[1].result != nil && jobs.subscriptions[2].result == nil)
    }

    @Test func aNoteSavedDuringATaskAppearsAfterIt() async throws {
        let workspace = try await workspace()
        let jobs = try #require(workspace.jobs), library = try #require(workspace.local)
        let generation = library.generation
        jobs.busy = true
        #expect(jobs.holdsLibrary && !jobs.canEditSources)
        for name in ["任务中保存一", "任务中保存二"] {
            try LibraryWriter.write(library.location, path: library.prefix + "随手记/" + name + ".md",
                                    text: LibraryWriter.document(name, kind: "随手记", source: "本机", body: "合成正文", link: ""))
            workspace.rescanWhenIdle()
        }
        try await Task.sleep(for: .milliseconds(150))
        // The running task keeps the library it started with.
        #expect(workspace.local?.generation == generation)
        jobs.busy = false
        for _ in 0..<200 where workspace.local?.generation == generation { try await Task.sleep(for: .milliseconds(25)) }
        #expect(Set(workspace.articles.map(\.title)).isSuperset(of: ["任务中保存一", "任务中保存二"]))
    }

    // Checks that go on at the service

    @Test func remoteChecksAreAnnouncedAndFollowed() async throws {
        func box(_ checking: String) -> PublicStub.Reply {
            .json(#"{"version":"v","service":"team","episode":false\#(checking),"sources":[{"id":"s","name":"N","kind":"info","group":"","url":"https://example.com","checked":0,"revision":1,"error":""}],"items":[]}"#)
        }
        let stub = PublicStub(["subscription_check": [box(#","checking":["s"]"#)],
                               "subscription_inbox": [box(#","checking":["s"]"#), box(#","checking":[]"#)]])
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) {
            try await stub.answer($0)
        }
        let info = ServiceConnection.Info(version: 1, workspace: "w", service: "team", member: "m", role: "member", paired: false,
                                          episode: false, subscriptionSources: true, remaining: 3)
        let link = ServiceLink(api: api, info: info), model = RemoteSubscriptionModel()
        try await model.load(link, check: ["s"])
        let source = try #require(model.inbox?.sources.first)
        #expect(model.inbox?.isChecking(source) == true && model.notice.contains("1 个来源仍在后台检查"))
        // A saved plan stays until the person is done with it.
        model.saved = "p"
        await model.followChecks(link)
        #expect(model.saved == "p")
        #expect(await stub.names() == ["subscription_check"])
        model.saved = nil
        await model.followChecks(link)
        #expect(model.inbox?.isChecking(source) == true)
        await model.followChecks(link)
        #expect(model.inbox?.isChecking(source) == false && model.notice.contains("后台检查已完成"))
        await model.followChecks(link)
        #expect(await stub.names().count == 3)

        await stub.set("subscription_check", [box("")])
        try await model.load(link, check: ["s"])
        #expect(model.inbox?.checking == nil && model.notice == "检查完成。")
    }

    // Articles from the public directory

    private func publicLink(_ stub: PublicStub) throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) {
            try await stub.answer($0)
        }
        let info = #"{"version":1,"workspace":"w","service":"cloud","member":"m","role":"member","paired":false,"episode":false,"#
            + #""publicationHistory":true,"deletionState":"active","remaining":3,"publicSources":true,"publicMarks":true}"#
        return ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8)))
    }

    private func article(rev: Int) -> PublicStub.Reply {
        .json(#"{"kind":"doc","id":"d","rev":\#(rev),"owner":"m","body":"第一段\n\n第二段\n\n第三段","summary":"","version":0,"section":"body","paragraph":0,"marks":[]}"#)
    }

    private let document = ServiceConnection.Document(id: "d", owner: "m", title: "合成文章", rev: 4,
                                                      body: "第一段\n\n第二段\n\n第三段", archived: false)

    @Test func publicArticleMustBeTheOpenedRevision() async throws {
        let stub = PublicStub(["reader": [article(rev: 4), article(rev: 5)]])
        let link = try publicLink(stub)
        #expect(try await link.api.publicArticle(document).lines("body").count == 3)
        await #expect(throws: ServiceConnection.Failure.self) { try await link.api.publicArticle(document) }
    }

    /// The window that opens from 公共订阅. Also kept as a picture when a folder is given.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil), arguments: [false, true])
    func publicArticleShowsWhatOthersMarked(_ dark: Bool) async throws {
        let marks = #"{"listed":true,"counting":false,"counts":[{"paragraph":1,"count":2}],"notes":[{"id":"n","kind":"annotation","title":"t","#
            + #""text":"> 第二段\n\n公开的看法","nickname":"读者","created":1767600000,"withdrawn":0,"seq":2,"paragraph":1,"mine":false}]}"#
        let stub = PublicStub(["reader": [article(rev: 4)], "public_marks": [.json(marks)]])
        let link = try publicLink(stub)
        let host = NSHostingView(rootView: PublicArticleSheet(document: document, link: link).environment(ReaderPreferences(defaults: nil)))
        try await capture(host, dark: dark, name: dark ? "公共文章-深色" : "公共文章") { await stub.names().filter { $0 == "reader" }.count >= 2 }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil))
    func portfolioIsOfferedWithoutProjects() async throws {
        let workspace = try await workspace()
        #expect(workspace.research.available && workspace.research.entries.isEmpty)
        workspace.open(project: InvestmentPortfolioPage.route, fresh: true)
        let host = NSHostingView(rootView: WorkspaceView(workspace: workspace).environment(ReaderPreferences(defaults: nil)).frame(width: 1260, height: 820))
        try await capture(host, dark: false, name: "没有项目时的组合与复盘") { true }
    }

    private func capture(_ host: NSView, dark: Bool, name: String, ready: () async -> Bool) async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"]))
            .appendingPathComponent("InteractionFixes", isDirectory: true)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        for _ in 0..<200 { if await ready() { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(await ready())
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
    }
}
