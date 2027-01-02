import Foundation
import Testing
@testable import SparkMac

@MainActor struct SubscriptionTableTests {
    private func video(_ name: String, kind: String = "播客") -> Subscription {
        Subscription(title: name, kind: kind, url: URL(string: "https://www.youtube.com/@" + name)!, format: "youtube")
    }

    private func setUp() async throws -> (LibraryJobs, [Subscription], UserDefaults, Workspace) {
        let (_, library, _) = try await RoundOne().fixture()
        let defaults = try #require(UserDefaults(suiteName: testSuite("table." + UUID().uuidString)))
        let workspace = Workspace(local: library, defaults: defaults)
        let jobs = try #require(workspace.jobs)
        var captions = video("one")
        (captions.automatic, captions.interval, captions.captionsSince) = (true, 360, Date(timeIntervalSince1970: 100))
        let feeds = [captions, video("two"), Subscription(title: "blog", kind: "信息", url: URL(string: "https://example.com/feed")!)]
        jobs.subscriptions = feeds
        return (jobs, feeds, defaults, workspace)
    }

    private func kept(_ workspace: Workspace, _ defaults: UserDefaults) -> [Subscription] {
        Workspace(local: workspace.local!, defaults: defaults).jobs!.subscriptions
    }

    @Test func aChangeOfSeveralTouchesThoseAloneAndStays() async throws {
        let (jobs, feeds, defaults, workspace) = try await setUp()
        let ids = Set(feeds[0...1].map(\.id))
        jobs.setFrequency(ids, minutes: 1440)
        jobs.setGroup(ids, "  投资 ")
        jobs.setShorts(Set(feeds.map(\.id)), skips: false)
        let now = kept(workspace, defaults)
        #expect(now.map(\.minutes) == [1440, 1440, 0] && now.map(\.legacyGroup) == ["投资", "投资", nil])
        #expect(now.map(\.skipShorts) == [false, false, nil])
        // The consent for captions is kept, and none is given to the other.
        #expect(now[0].captionsSince == Date(timeIntervalSince1970: 100) && now[1].captionsSince == nil)
        jobs.setAutomatic(ids, false)
        jobs.setAutomatic(ids, true)
        #expect(kept(workspace, defaults).map(\.minutes) == [1440, 1440, 0])
        jobs.unsubscribe([feeds[1].id])
        #expect(kept(workspace, defaults).map(\.title) == ["one", "blog"])
    }

    @Test func nothingChangesWhileATaskRuns() async throws {
        let (jobs, feeds, _, _) = try await setUp()
        jobs.busy = true
        jobs.unsubscribe(Set(feeds.map(\.id)))
        jobs.setGroup([feeds[0].id], "x")
        #expect(jobs.subscriptions == feeds)
    }

    /// A group of a programme is for the list of sources. The shelf goes by it for information only.
    @Test func theGroupOfAProgrammeLeavesTheShelfAlone() async throws {
        let (jobs, _, _, workspace) = try await setUp()
        let item = try #require(workspace.articles.first { !$0.source.isEmpty })
        let feed = Subscription(title: item.source, kind: "播客", url: URL(string: "https://example.com/show")!)
        jobs.subscriptions = [feed]
        let before = workspace.categoryItems.map(\.meta.subject)
        jobs.setGroup([feed.id], "别的名字")
        #expect(workspace.categoryItems.map(\.meta.subject) == before && feed.kind == "播客")
    }

    @Test func newOnesAndOlderOnesAreCountedApart() throws {
        func row(_ key: String, _ status: FeedResult.Status, older: Bool = false, ignored: Bool = false, published: String = "") -> FeedResult {
            var row = FeedResult(.init(title: key, link: "https://example.com/" + key, key: key, published: published), path: key, status: status)
            (row.older, row.ignored, row.subscriptionKey) = (older ? true : nil, ignored ? true : nil, key)
            return row
        }
        var feed = video("one")
        let rows = [row("a", .pending, published: "2026-05-01"), row("b", .pending, older: true), row("c", .pending, older: true, ignored: true),
                    row("d", .link), row("e", .stored)]
        #expect(SourceRow(feed, results: rows).pending == 1 && SourceRow(feed, results: rows).back == 1)
        // Not looked at for long is not the same as nothing new.
        #expect(!SourceRow(feed, results: rows).isStale && SourceRow(video("two"), results: []).state == "尚未检查")
        feed.lastChecked = FeedParser.Entry.publicationInstant("2026-05-03T00:00:00Z")
        #expect(!SourceRow(feed, results: rows).isStale)
        feed.lastChecked = FeedParser.Entry.publicationInstant("2026-08-01T00:00:00Z")
        #expect(SourceRow(feed, results: rows).isStale && SourceState.stale.holds(SourceRow(feed, results: rows)))
    }

    @Test func pastedLinesSayWhatBecomesOfEachOne() async throws {
        let existing = [Subscription(title: "old", kind: "信息", url: URL(string: "https://example.com/feed")!)]
        let text = """
        https://www.example.com/feed
        fresh.example.org/rss

        https://fresh.example.org/rss
        https://user:pass@example.net/feed
        https://broken.example.org/rss
        https://www.youtube.com/@handle
        https://www.youtube.com/channel/UCabc
        """
        let rows = await PastedSource.check(text, existing: existing) { url in
            if url.host == "broken.example.org" { throw LibraryWriter.Failure("读不到") }
            var found = FeedCheck(url: url, format: url.host == "www.youtube.com" ? "youtube" : "rss", title: url.host ?? "")
            if url.path == "/@handle" { found.resolved = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=UCabc") }
            return found
        }
        #expect(rows.map(\.problem.isEmpty) == [false, true, false, false, false, true, false])
        let feeds = rows.compactMap { $0.subscription(kind: nil, minutes: 0, group: "新") }
        #expect(feeds.map(\.kind) == ["信息", "播客"] && feeds.allSatisfy { !$0.automatic && $0.legacyGroup == "新" && $0.captionsSince == nil })
    }

    @Test func onlyAChannelHasItsWholePastListed() {
        #expect(video("one").canListEverything)
        var list = video("one")
        list.url = URL(string: "https://www.youtube.com/playlist?list=PL1")!
        #expect(!list.canListEverything)
    }

    @Test func whatWasNotAddedStaysInTheBox() async throws {
        let (jobs, _, _, _) = try await setUp()
        let text = "https://a.example.org/rss\nhttps://b.example.org/rss\nhttps://c.example.org/rss"
        // Stopped after the first line.
        let url = URL(string: "https://a.example.org/rss")!
        var first = PastedSource(id: 0, line: url.absoluteString)
        (first.url, first.found) = (url, FeedCheck(url: url, format: "rss", title: "a"))
        let feed = try #require(first.subscription(kind: nil, minutes: 0, group: ""))
        let there = jobs.addSources([feed])
        #expect(PastedSource.left(text, checked: [first], added: there) == "https://b.example.org/rss\nhttps://c.example.org/rss")
        // Subscribed in the meantime: not twice.
        let count = jobs.subscriptions.count
        var again = feed
        again.id = UUID()
        #expect(!jobs.addSources([again, again]).isEmpty && jobs.subscriptions.count == count)
        jobs.busy = true
        #expect(jobs.addSources([feed]).isEmpty && !jobs.unsubscribe([jobs.subscriptions[0].id]) && !jobs.setGroup([jobs.subscriptions[0].id], "x"))
    }

    @Test func noGroupChosenClearsTheSubjectThatOlderNotesCarry() async throws {
        let (jobs, _, defaults, workspace) = try await setUp()
        let item = try #require(workspace.articles.first { $0.kind == "信息" && !$0.source.isEmpty })
        let feed = Subscription(title: item.source, kind: "信息", url: URL(string: "https://example.com/news")!, legacyGroup: "旧组")
        jobs.subscriptions = [feed]
        jobs.setGroup([feed.id], "")
        #expect(kept(workspace, defaults)[0].legacyGroup == "" && kept(workspace, defaults)[0].groupName == "未分组")
        workspace.libraryScope = "信息"
        #expect(workspace.categoryItems.first { $0.id == item.id }?.meta.subject == "未分组")
    }
}
