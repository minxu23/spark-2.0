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
