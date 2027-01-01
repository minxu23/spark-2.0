import Foundation
import Testing
@testable import SparkMac

@MainActor struct SubscriptionShelvingTests {
    private func start() async throws -> (LibraryLocation, Workspace, LibraryJobs) {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let workspace = Workspace(local: library, defaults: WorkerPreferences(location.folder))
        return (location, workspace, try #require(workspace.jobs))
    }

    @Test func newArticlesGoToTheShelfAndOneMovedAwayStaysAway() async throws {
        let (location, workspace, jobs) = try await start()
        let feed = Subscription(title: "样例来源", kind: "信息", url: URL(string: "https://example.invalid/rss")!)
        let entries = ["甲", "乙"].map { FeedParser.Entry(title: $0, body: "样例正文 " + $0, key: $0) }
        jobs.subscriptions = [feed]
        jobs.checkSubscriptions([feed], workspace: workspace, read: { _, _ in entries })
        await jobs.task?.value
        let rows = try #require(jobs.results[feed.id])
        #expect(rows.count == 2 && rows.allSatisfy { $0.status != .pending })
        #expect(try await LocalLibrary.scan(location).files.count == 2)
        #expect(workspace.local?.articles.count == 2)
        jobs.checkSubscriptions(jobs.subscriptions, workspace: workspace, read: { _, _ in entries })
        await jobs.task?.value
        #expect(try await LocalLibrary.scan(location).files.count == 2)
    }

    @Test func aLongerListDoesNotBringTheBackCatalogue() async throws {
        let (location, workspace, jobs) = try await start()
        let feed = Subscription(title: "样例来源", kind: "信息", url: URL(string: "https://example.invalid/rss")!)
        func entry(_ key: String, _ day: String) -> FeedParser.Entry {
            FeedParser.Entry(title: key, body: "样例正文" + key, key: key, published: day + "T08:00:00Z")
        }
        jobs.subscriptions = [feed]
        // Seen before, but nothing of it was saved.
        jobs.results[feed.id] = try FeedResult.checking([entry("甲", "2027-01-01")], feed: feed,
            library: try #require(workspace.local), previous: [], index: EpisodeIndex(try #require(workspace.local)))
        let old = (1...30).map { entry("旧\($0)", "2026-03-\(String(format: "%02d", $0))") }
        let longer = [entry("甲", "2027-01-01")] + old
        jobs.checkSubscriptions([feed], workspace: workspace, read: { _, _ in longer })
        await jobs.task?.value
        #expect(try await LocalLibrary.scan(location).files.isEmpty)
    }

    @Test func whatWasMovedAwayStaysAwayAndLaterItemsStillArrive() async throws {
        let (location, workspace, jobs) = try await start()
        let feed = Subscription(title: "样例来源", kind: "信息", url: URL(string: "https://example.invalid/rss")!)
        let first = FeedParser.Entry(title: "甲", body: "样例正文甲", key: "甲", published: "2027-01-01T08:00:00Z")
        let later = FeedParser.Entry(title: "乙", body: "样例正文乙", key: "乙", published: "2027-01-02T08:00:00Z")
        jobs.subscriptions = [feed]
        jobs.checkSubscriptions([feed], workspace: workspace, read: { _, _ in [first] })
        await jobs.task?.value
        let saved = try #require(workspace.local?.records.keys.first)
        try FileManager.default.removeItem(at: location.folder.appendingPathComponent(saved))
        jobs.checkSubscriptions(jobs.subscriptions, workspace: workspace, read: { _, _ in [first] })
        await jobs.task?.value
        #expect(try await LocalLibrary.scan(location).files.isEmpty)
        jobs.checkSubscriptions(jobs.subscriptions, workspace: workspace, read: { _, _ in [later, first] })
        await jobs.task?.value
        let paths = try await LocalLibrary.load(LocalLibrary.scan(location)).records.keys
        #expect(paths.count == 1)
        #expect(try LibraryWriter.latest(location, path: try #require(paths.first)).contains("样例正文乙"))
    }

    @Test(arguments: [true, false])
    func movedToTheTrashStaysAwayAfterTheSourceLeftItOut(dated: Bool) async throws {
        let (location, workspace, jobs) = try await start()
        let feed = Subscription(title: "样例来源", kind: "信息", url: URL(string: "https://example.invalid/rss")!)
        let first = FeedParser.Entry(title: "甲", body: "样例正文甲", key: "甲", published: dated ? "2027-01-01T08:00:00Z" : "")
        let later = FeedParser.Entry(title: "乙", body: "样例正文乙", key: "乙", published: dated ? "2027-01-02T08:00:00Z" : "")
        jobs.subscriptions = [feed]
        func check(_ entries: [FeedParser.Entry]) async {
            jobs.checkSubscriptions(jobs.subscriptions, workspace: workspace, read: { _, _ in entries })
            await jobs.task?.value
        }
        await check([first])
        let article = try #require(workspace.local?.articles.first)
        try workspace.trash(article, discard: { try FileManager.default.removeItem(at: $0) })
        await check([])
        await check([first])
        #expect(try await LocalLibrary.scan(location).files.isEmpty)
        await check([later])
        await check([later, first])
        #expect(try await LocalLibrary.load(LocalLibrary.scan(location)).records.count == 1)
    }

    @Test func whatArrivedOfAHalfFetchedListGoesToTheShelf() async throws {
        let (location, workspace, jobs) = try await start()
        let feed = Subscription(title: "样例来源", kind: "信息", url: URL(string: "https://example.invalid/rss")!)
        let entry = FeedParser.Entry(title: "甲", body: "样例正文甲", key: "甲", published: "2027-01-01T08:00:00Z")
        jobs.subscriptions = [feed]
        jobs.checkSubscriptions([feed], workspace: workspace, read: { _, _ in
            throw FeedSource.IncompleteArticles(entries: [entry], failures: 1)
        })
        await jobs.task?.value
        #expect(try await LocalLibrary.scan(location).files.count == 1)
        #expect(jobs.subscriptions.first?.failed == true)
    }

    @Test(arguments: [true, false])
    func twoSourcesWithOneLink(together: Bool) async throws {
        let (location, workspace, jobs) = try await start()
        let feeds = ["一", "二"].map { Subscription(title: "来源" + $0, kind: "信息", url: URL(string: "https://example.invalid/" + $0)!) }
        let entry = FeedParser.Entry(title: "甲", link: "https://example.invalid/post/1", body: "样例正文甲", key: "甲",
                                     published: "2027-01-01T08:00:00Z")
        jobs.subscriptions = feeds
        for group in together ? [feeds] : feeds.map({ [$0] }) {
            jobs.checkSubscriptions(group, workspace: workspace, read: { _, _ in [entry] })
            await jobs.task?.value
        }
        #expect(try await LocalLibrary.scan(location).files.count == 1)
    }

    @Test func twoScheduledSourcesWithOneLinkSaveItOnce() async throws {
        let (location, _, jobs) = try await start()
        let feeds = ["一", "二"].map {
            Subscription(title: "来源" + $0, kind: "信息", url: URL(string: "https://example.invalid/" + $0)!, automatic: true)
        }
        let entry = FeedParser.Entry(title: "甲", link: "https://example.invalid/post/1", body: "样例正文甲", key: "甲",
                                     published: "2027-01-01T08:00:00Z")
        jobs.subscriptions = feeds
        await jobs.perform(feeds, media: nil, automatic: false, scheduled: true, scheduledAt: Date(), read: { _, _ in [entry] })
        #expect(try await LocalLibrary.scan(location).files.count == 1)
    }

    @Test func videosWaitingForSubtitlesAreNotTurnedIntoLinks() async throws {
        let (location, _, jobs) = try await start()
        var feed = Subscription(title: "样例频道", kind: "播客", url: URL(string: "https://www.youtube.com/@fixture")!, format: "youtube")
        feed.automatic = true
        feed.captionsSince = Date(timeIntervalSince1970: 0)
        let entries = [FeedParser.Entry(title: "节目", link: "https://www.youtube.com/watch?v=V0000000001",
                                        key: "yt:video:V0000000001", published: "2027-01-01T08:00:00Z")]
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        var index = EpisodeIndex(library)
        let rows = try VideoRefresh(feed: feed, entries: entries, previous: [], library: library, index: index).rows
        let shelf = await jobs.shelve(feed, entries: entries, rows: rows, previous: [], library: library, index: &index,
                                      authorized: { true })
        #expect(shelf.stored == 0 && shelf.rows.first?.status == .pending)
        #expect(try await LocalLibrary.scan(location).files.isEmpty)
    }

    @Test func newVideosAreKeptAsLinksAndTheFirstCheckIsBounded() async throws {
        let (location, workspace, jobs) = try await start()
        let feed = Subscription(title: "样例频道", kind: "播客", url: URL(string: "https://www.youtube.com/@fixture")!, format: "youtube")
        let entries = (0..<15).map {
            FeedParser.Entry(title: "节目 \($0)", link: "https://www.youtube.com/watch?v=" + String(format: "V%010d", $0),
                             key: "yt:video:" + String(format: "V%010d", $0), published: "2027-01-\(String(format: "%02d", $0 + 1))T08:00:00Z")
        }
        jobs.subscriptions = [feed]
        jobs.checkSubscriptions([feed], workspace: workspace, read: { _, _ in entries })
        await jobs.task?.value
        let rows = try #require(jobs.results[feed.id])
        let linked = rows.filter { $0.status == .link }
        #expect(linked.count == FeedBoundary.limit)
        let note = try LibraryWriter.latest(location, path: try #require(linked.first).path)
        #expect(note.contains("[原文](<https://www.youtube.com/watch?v=") && !note.contains("## 整理稿"))
        // The rest of the first check waits, and a second check leaves it there.
        jobs.checkSubscriptions(jobs.subscriptions, workspace: workspace, read: { _, _ in entries })
        await jobs.task?.value
        #expect(try await LocalLibrary.scan(location).files.count == FeedBoundary.limit)
    }
}
