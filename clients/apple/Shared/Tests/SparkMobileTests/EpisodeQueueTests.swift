import Foundation
import Testing
@testable import SparkMobile

@MainActor @Suite final class EpisodeQueueTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "episode-queue-" + UUID().uuidString)
    deinit { try? FileManager.default.removeItem(at: root) }

    private func feed(_ episodes: [String] = ["3","2","1"], library: LocalLibrary) async throws -> Subscriptions {
        let subs = Subscriptions(library: library, load: { request in
            let items = episodes.map { name in
                "<item><title>第\(name)期</title><guid>\(name)</guid><enclosure url=\"https://cdn.example/\(name).mp3\" type=\"audio/mpeg\"/></item>"
            }.joined()
            return .init(Data("<rss><channel><title>播客</title>\(items)</channel></rss>".utf8), request.url!)
        }, reviewPodcasts: true)
        let offer = try await subs.look("https://example.com/feed")
        try #require(await subs.add(offer, title: "播客", kind: "播客", group: "", start: 3))
        return subs
    }

    @Test func unrelatedLocalClipAndOtherAccountCannotAuthorizeOrConsume() async throws {
        let library = LocalLibrary(root)
        let source = Feed(title: "同名", kind: "信息", address: "https://example.org/feed", start: 1)
        let item = FeedItem(title: "文章", link: "https://example.org/article", text: "新的正文")
        try await library.create(.init(id: "clip", title: "未订阅", rev: 1, created: 1, updated: 1,
                                      category: "剪藏", source: source.title), body: "剪藏", files: [])
        try await library.create(.init(id: "other", title: item.title, rev: 1, created: 1, updated: 1,
                                      category: source.kind, source: source.title, link: item.link, origin: "otheruser"),
                                 body: "其他账户", files: [])
        let result = try await library.acceptCandidate(item, of: source, isOwn: true, others: [])
        #expect(result.created)
        let allowed = try await library.owned(["clip", "other", result.id], by: [source.id])
        #expect(allowed == [result.id])
    }

    @Test func chooseOnceAndResumeOffline() async throws {
        let library = LocalLibrary(root)
        let subs = try await feed(library: library)
        #expect(subs.pending().count == 3)
        #expect(subs.result == "新增 3 期待选。")
        #expect(await library.entries.isEmpty)
        let second = subs.pending()[1]
        #expect(await subs.collect([second, second]) == 1)
        #expect(await subs.collect([second]) == 0)
        #expect(await library.entries.values.map(\.title) == ["第2期"])
        await subs.check()
        #expect(subs.pending().map(\.title) == ["第3期","第1期"])
        subs.setPaused(second.feed, true)
        let reopened = Subscriptions(library: LocalLibrary(root), load: { _ in
            Issue.record("Paused feed contacted network")
            throw URLError(.notConnectedToInternet)
        }, reviewPodcasts: true)
        try #require(reopened.open())
        #expect(reopened.feeds.first?.paused == true)
        await reopened.check()
        #expect(reopened.pending().map(\.id) == subs.pending().map(\.id))
        reopened.setPaused(second.feed, false)
        #expect(reopened.feeds.first?.paused == false)
        #expect(await reopened.collect(reopened.pending()) == 2)
        #expect(reopened.pending().isEmpty)
    }

    /// An older version kept new items back until they were chosen.
    @Test func whatWaitedGoesToTheShelfOnce() async throws {
        let old = try await feed(library: LocalLibrary(root))
        #expect(old.pending().count == 3)
        let source = try #require(old.feeds.first)
        old.setPaused(source.id, true)
        old.isAutomatic = false
        // Also without network, when nothing is checked by itself, and for a source that is paused.
        let library = LocalLibrary(root)
        let subs = Subscriptions(library: library, load: { _ in
            Issue.record("Paused feed contacted network")
            throw URLError(.notConnectedToInternet)
        })
        await subs.checkIfDue()
        #expect(await Set(library.entries.values.map(\.title)) == ["第1期", "第2期", "第3期"])
        #expect(subs.pending().isEmpty)
        #expect(subs.result == "收到3篇新内容。")
        let again = Subscriptions(library: library, load: { request in
            let items = ["4", "3", "2", "1"].map { "<item><title>第\($0)期</title><guid>\($0)</guid><enclosure url=\"https://cdn.example/\($0).mp3\" type=\"audio/mpeg\"/></item>" }.joined()
            return .init(Data("<rss><channel><title>播客</title>\(items)</channel></rss>".utf8), request.url!)
        })
        try #require(again.open())
        again.setPaused(source.id, false)
        await again.check()
        #expect(await library.entries.count == 4)
        #expect(again.pending().isEmpty)
    }

    @Test func staleAndResubscribed() async throws {
        let library = LocalLibrary(root)
        let subs = try await feed(library: library)
        let first = try #require(subs.pending().first)
        await subs.change(first.feed, title: "改名", kind: "播客", group: "", skipsShorts: false)
        #expect(await subs.collect([first]) == 0)
        #expect(await library.entries.isEmpty)
        let after = try #require(subs.pending().first)
        #expect(await subs.collect([after]) == 1)
        let stale = subs.pending()
        subs.remove(first.feed)
        let next = try await feed(library: library)
        #expect(next.pending().count == 2)
        #expect(await next.collect(stale) == 0)
        #expect(await library.entries.count == 1)
        let fresh = try #require(next.pending().first)
        await next.change(fresh.feed, title: "信息", kind: "信息", group: "", skipsShorts: false)
        #expect(next.feeds.first?.kind == "播客" && next.pending().count == 2)
    }

    @Test func sameNameDoesNotAuthorizeTheOtherFeed() async throws {
        let library = LocalLibrary(root)
        let subs = Subscriptions(library: library, load: { request in
            let url = request.url!
            let name = url.lastPathComponent
            let rss = "<rss><channel><title>同名</title><item><title>\(name)</title><link>https://example.org/posts/\(name)</link><description>同名来源</description></item></channel></rss>"
            return .init(Data(rss.utf8), url)
        }, reviewPodcasts: true)
        for path in ["a", "b"] {
            let source = try await subs.look("https://example.org/" + path)
            try #require(await subs.add(source, title: "同名", kind: "信息", group: "", start: 1))
        }
        #expect(await library.entries.isEmpty)
        #expect(subs.pending().count == 2)
        let first = try #require(subs.feeds.first), second = try #require(subs.feeds.last)
        #expect(!subs.isDistinct(first))
        let a = subs.pending([first.id])
        let b = subs.pending([second.id])
        #expect(a.count == 1 && b.count == 1 && a.first?.feed != b.first?.feed)
        #expect(await subs.collect(a + b) == 2)
        let all = await library.entries
        let allowed = try await subs.owned(Array(all.keys), by: [first.id])
        #expect(allowed.count == 1 && all.values.first(where: { allowed.contains($0.id) })?.feed == first.id)
        await subs.check()
        #expect(subs.pending().isEmpty)
    }

    @Test func enclosureWithSharedURLCannotUndoTheStandaloneReceipt() async throws {
        let library = LocalLibrary(root)
        let url = "https://example.org/show/123"
        var saved = InboxItem(title: "一期", address: url)
        saved.markEpisode(source: "一个节目", learning: true)
        let id = try await library.collect(saved, files: [])
        let source = Feed(title: "一个节目", kind: "播客", address: "https://example.org/show.xml", start: 3)
        let item = FeedItem(title: "标题修改", link: url, audio: "https://example.org/file.mp3", hasOwnLink: false)
        let before = try await library.knownEpisodes([item], for: source, at: source.address, others: [])
        #expect(before.contains(item.stamp))
        #expect(try await library.take(item, of: source, at: .now) == nil)
        #expect(try await library.entry(id)?.learningPlaylist == true)
    }
}
