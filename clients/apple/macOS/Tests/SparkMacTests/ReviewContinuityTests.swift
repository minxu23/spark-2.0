import Foundation
import Testing
@testable import SparkMac

@MainActor struct ReviewContinuityTests {
    private func jobs() throws -> LibraryJobs {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("review-run-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return LibraryJobs(try LibraryLocation(root), defaults: nil)
    }

    @Test func leavingThePageKeepsTheRunAndMarksItsResult() async throws {
        let jobs = try jobs()
        let review = jobs.review
        let (gate, release) = AsyncStream<Void>.makeStream()
        review.visible = true
        review.start("检索资料") {
            for await _ in gate {}
            guard !Task.isCancelled else { return }
            jobs.answer = "合成回答"
        }
        let work = try #require(review.work)
        review.visible = false
        #expect(review.pending && !work.isCancelled)
        // A review never blocks saving or subscriptions.
        #expect(!jobs.hasServiceWork)
        release.finish()
        await work.value
        #expect(jobs.answer == "合成回答")
        #expect(!review.pending && review.unseen)
        review.visible = true
        #expect(!review.unseen)
    }

    @Test func stoppingTheLibraryCancelsTheRunWithoutAResult() async throws {
        let jobs = try jobs()
        let review = jobs.review
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        review.start("检索资料") { for await _ in gate {} }
        let work = try #require(review.work)
        jobs.stopService()
        #expect(work.isCancelled)
        await work.value
        #expect(!review.pending && !review.unseen)
    }

    @Test func quittingAsksWhileAReviewRuns() async throws {
        let jobs = try jobs()
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        jobs.review.start("检索资料") { for await _ in gate {} }
        var asked = 0
        let reply = ServiceExit().terminationReply(currentJobs: { [jobs] }, confirmPause: { asked += 1; return false },
                                                   reply: {})
        #expect(reply == .terminateCancel && asked == 1)
        #expect(jobs.review.pending)
        jobs.review.stop()
    }

    @Test func onlyRemovingAnApprovedArticleChangesTheScope() {
        let approved: Set = ["a", "b"]
        #expect(ReviewScope.selection(["a", "b", "c"], approved: approved, ids: ["a", "b"]) == approved)
        #expect(ReviewScope.selection(["a", "c"], approved: approved, ids: ["a"]) == approved)
        #expect(ReviewScope.selection(["a"], approved: approved, ids: ["a", "b"]) != approved)
        #expect(ReviewScope.selection(["c"], approved: nil, ids: ["c"]) == ["c"])
    }

    @Test func onlyLostAccessHidesTheReview() {
        #expect(ReviewFailure(URLError(.notConnectedToInternet)) == .retry)
        #expect(ReviewFailure(URLError(.timedOut)) == .retry)
        for code in [0, 429, 500, 503] { #expect(ReviewFailure(ServiceConnection.Failure(code: code)) == .retry) }
        for code in [401, 403, 404] { #expect(ReviewFailure(ServiceConnection.Failure(code: code)) == .denied) }
        #expect(ReviewFailure(ServiceConnection.Failure(code: 409)) == .changed)
        #expect(ReviewFailure(RemoteReview.Failure.changed) == .changed)
        #expect(ReviewFailure(RemoteReview.Failure.invalid) == .denied)
    }

    @Test func closingAsksOnlyAboutTextSetAsideInThisWindow() {
        let unsaved = ReviewUnsaved()
        unsaved.keep("上次保留", session: nil, account: "a")
        let known = Set(unsaved.entries("a").map(\.id))
        #expect(unsaved.added(since: known, account: "a").isEmpty)
        unsaved.keep("权限失效前写的", session: "s", account: "a")
        #expect(unsaved.added(since: known, account: "a").map(\.text) == ["权限失效前写的"])
        #expect(unsaved.added(since: known, account: "b").isEmpty)
        unsaved.added(since: known, account: "a").forEach { unsaved.remove($0, account: "a") }
        #expect(unsaved.entries("a").map(\.text) == ["上次保留"])
    }

    @Test func relatedArticlesChoiceIsRemembered() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("review-related-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let location = try LibraryLocation(root)
        let suite = "ReviewContinuityTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let first = LibraryJobs(location, defaults: defaults)
        #expect(first.discoversRelated)
        first.discoversRelated = false
        #expect(!LibraryJobs(location, defaults: defaults).discoversRelated)
        first.discoversRelated = true
        #expect(LibraryJobs(location, defaults: defaults).discoversRelated)
    }

    @Test func unsavedTextReturnsOnlyToItsAccountAndSession() {
        let unsaved = ReviewUnsaved()
        unsaved.keep("我的想法", session: "s", account: "a")
        unsaved.keep("我的想法", session: "s", account: "a")
        unsaved.keep(" \n", session: "s", account: "a")
        #expect(unsaved.entries("a").count == 1)
        #expect(unsaved.entries("b").isEmpty)
        #expect(unsaved.take(session: "s", account: "b") == nil)
        #expect(unsaved.take(session: "other", account: "a") == nil)
        #expect(unsaved.take(session: "s", account: "a") == "我的想法")
        #expect(unsaved.entries("a").isEmpty)
    }
}
