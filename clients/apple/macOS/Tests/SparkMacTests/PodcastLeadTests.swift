import AppKit
import CryptoKit
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

@MainActor
struct PodcastLeadTests {
    @Test func playbackThenReadingThenPlayableThenLatest() throws {
        let location = try LibraryLocation(FileManager.default.temporaryDirectory.resolvingSymlinksInPath())
        let newest = episode("最新")
        let playable = episode("可播放", audio: true)
        let reading = episode("读到一半", audio: true)
        let otherReading = episode("较早阅读")
        let items = [newest, playable, reading, otherReading]
        let library = LocalLibrary(location: location, articles: items, skipped: 0, assets: ["Spark/audio.m4a": 1])
        let catalog = ShelfCatalog()
        let history = [newest.id, "已移除", reading.id, otherReading.id]
        let spots: [String: ReadingSpot] = [
            newest.id: .init(part: 0, block: 60, percent: 100),
            "已移除": .init(part: 0, block: 10, percent: 20),
            reading.id: .init(part: 1, block: 30, percent: 45, edition: "speech"),
            otherReading.id: .init(part: 0, block: 5, imported: true, tab: "note")
        ]

        catalog.audio.active = playable.id
        catalog.audio.position = 42
        catalog.audio.playing = true
        let playing = catalog.podcastLead(items, library: library, history: history, spots: spots)
        #expect(playing?.article.id == playable.id)
        #expect(playing?.heading == "正在播放")

        catalog.audio.playing = false
        let resume = catalog.podcastLead(items, library: library, history: history, spots: spots)
        #expect(resume?.article.id == reading.id)
        #expect(resume?.heading == "接着读")
        #expect(catalog.podcastLead([newest, playable, otherReading], library: library,
                                   history: history, spots: spots)?.article.id == otherReading.id)

        let listen = catalog.podcastLead(items, library: library, history: history, spots: [:])
        #expect(listen?.article.id == playable.id)
        #expect(listen?.heading == "接着听")
        #expect(catalog.podcastLead([reading, playable], library: library, history: [], spots: [:])?.article.id == playable.id)
        catalog.audio.duration = 42
        #expect(catalog.podcastLead([reading, playable], library: library, history: [], spots: [:])?.article.id == reading.id)
        catalog.audio.active = nil
        #expect(catalog.podcastLead(items, library: library, history: [], spots: [:])?.heading == "开始收听")
        let latest = catalog.podcastLead(items, library: nil, history: [newest.id], spots: spots.filter { $0.key == newest.id })
        #expect(latest?.article.id == newest.id)
        #expect(latest?.heading == "最新一期")
        #expect(catalog.podcastLead([], library: library, history: history, spots: spots) == nil)
    }

    @Test func resumeActionRestoresSavedEditionAndBlock() async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "SparkPodcastLead-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let item = episode("续读样本", audio: true)
        let newer = episode("新节目", audio: true)
        var library = LocalLibrary(location: try LibraryLocation(root), articles: [newer, item], skipped: 0,
                                   assets: ["Spark/audio.m4a": 1])
        for (index, document) in item.documents.enumerated() {
            var source = item
            source.documents = [document]
            library.records[document.path] = .init(inode: UInt64(index + 2),
                                                     digest: SHA256.hash(data: Data(document.markdown.utf8)),
                                                     date: .now, article: source)
        }
        let spot = ReadingSpot(part: 1, block: 30, offset: 0.3, percent: 45, edition: "speech")
        let prior = Workspace(local: library, defaults: defaults)
        let priorItem = try #require(prior.articles.first { $0.title == item.title })
        prior.open(priorItem)
        prior.recordSpot(priorItem, spot)

        let workspace = Workspace(local: library, defaults: defaults)
        let bound = try #require(workspace.local)
        let lead = try #require(workspace.catalog.podcastLead(workspace.articles, library: bound,
                                                             history: workspace.recentlyRead, spots: workspace.savedSpots))
        try #require(lead.article.id == priorItem.id)
        try #require(lead.heading == "接着读")
        workspace.resumePodcastReading(lead.article)
        #expect(workspace.selected?.id == priorItem.id)
        #expect(workspace.savedSpots[priorItem.id] == spot)
        #expect(workspace.catalog.audio.active == nil)

        _ = NSApplication.shared
        let reader = RichArticle(workspace: workspace, article: lead.article, library: bound, style: .init(),
                                 green: false, night: false, jump: workspace.readerJump,
                                 pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
        let coordinator = reader.makeCoordinator()
        let web = coordinator.makeView()
        let frame = CGRect(x: 0, y: 0, width: 820, height: 640)
        web.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer {
            RichArticle.dismantleNSView(web, coordinator: coordinator)
            window.close()
        }
        for _ in 0..<400 {
            if coordinator.loaded || coordinator.lastError != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(coordinator.loaded, Comment(rawValue: coordinator.lastError ?? "阅读器未加载"))
        let restored = try await web.callAsyncJavaScript("""
            const position = spot()
            return episode.current === 'speech' && position.part === part &&
                position.block === block && Math.abs(position.offset - offset) < 0.15
            """, arguments: ["part": spot.part, "block": spot.block, "offset": spot.offset], contentWorld: .page)
        #expect(restored as? Bool == true)
        workspace.back()
        #expect(workspace.route.space == .library)
        #expect(workspace.selected == nil)
    }

    private func episode(_ id: String, audio: Bool = false) -> Article {
        var item = Article(id: id, kind: "播客", source: "合成节目", title: id, summary: "测试摘要", sections: [])
        item.documents = [
            .init(path: "Spark/\(id)-note.md", markdown: "## 小结\n\n合成小结。", tab: "note"),
            .init(path: "Spark/\(id)-speech.md",
                  markdown: (["## 整理稿"] + (1...72).map { "合成文稿第 \($0) 段。" }).joined(separator: "\n\n"),
                  tab: "speech")
        ]
        if audio { item.meta.audio = "audio.m4a" }
        return item
    }
}
