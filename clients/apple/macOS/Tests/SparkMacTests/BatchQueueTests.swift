import Foundation
import Testing
import SparkMobile
@testable import SparkMac

@MainActor struct BatchQueueTests {
    private let feed = Subscription(title: "合成节目", kind: "播客", url: URL(string: "https://www.youtube.com/@one")!, format: "youtube")

    private var entries: [FeedParser.Entry] {
        (1...4).map { FeedParser.Entry(title: "E\($0)", link: "https://www.youtube.com/watch?v=V000000000\($0)", key: "yt:video:V000000000\($0)") }
    }

    private actor Gate {
        private var open = false
        func release() { open = true }
        func pass() async { while !open { await Task.yield() } }
    }

    private func setUp(_ defaults: UserDefaults? = nil) async throws -> (Workspace, LibraryJobs, [FeedResult], UserDefaults) {
        let (_, library, _) = try await RoundOne().fixture()
        let defaults = try defaults ?? #require(UserDefaults(suiteName: testSuite("queue." + UUID().uuidString)))
        let workspace = Workspace(local: library, defaults: defaults)
        let jobs = try #require(workspace.jobs)
        let rows = try FeedResult.discover(entries, feed: feed, library: library, previous: [], index: EpisodeIndex(library))
        jobs.subscriptions = [feed]
        jobs.presentedFeeds = [feed.id]
        jobs.results[feed.id] = rows
        jobs.setOutcome(feed, at: 0)
        let entries = entries
        jobs.io.read = { _, _ in entries }
        return (workspace, jobs, rows, defaults)
    }

    private func plan(_ jobs: LibraryJobs, _ rows: [FeedResult], _ mode: EpisodeMode) -> SubscriptionPlan {
        SubscriptionPlan(feeds: jobs.subscriptions, rows: jobs.results, selected: Set(rows.map { $0.choice(feed) }), scope: [], mode: mode, target: jobs.episodeTarget)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    @Test func aSecondBatchWaitsAndGetsOnlyWhatWasConfirmed() async throws {
        let (workspace, jobs, rows, _) = try await setUp()
        let gate = Gate(), entries = entries
        jobs.io.read = { _, _ in await gate.pass(); return entries }
        jobs.enqueue(plan(jobs, Array(rows[0..<2]), .link), workspace: workspace)
        jobs.enqueue(plan(jobs, Array(rows[1..<3]), .link), workspace: workspace)
        // The one that both chose is asked for once.
        #expect(jobs.board.queue.count == 2 && jobs.board.runs.first { $0.id == jobs.board.queue[1].id }?.items.count == 1)
        #expect(jobs.board.runs.first { $0.id == jobs.board.queue[1].id }?.state == .queued)
        await gate.release()
        try await wait { jobs.board.queue.isEmpty && !jobs.busy && !jobs.chain }
        #expect(jobs.board.runs.map(\.state) == [.done, .done] && jobs.board.runs.map(\.done).sorted() == [1, 2])
        #expect(jobs.results[feed.id]?.map(\.status) == [.link, .link, .link, .pending])
    }

    @Test func theOrderCanBeChangedAndOneTakenOut() async throws {
        let (workspace, jobs, rows, _) = try await setUp()
        let gate = Gate(), entries = entries
        jobs.io.read = { _, _ in await gate.pass(); return entries }
        for row in rows[0..<3] { jobs.enqueue(plan(jobs, [row], .link), workspace: workspace) }
        let ids = jobs.board.queue.map(\.id)
        jobs.board.move(ids[2], by: -1)
        jobs.board.remove(ids[1])
        #expect(jobs.board.queue.map(\.id) == [ids[0], ids[2]])
        #expect(jobs.board.runs.first { $0.id == ids[1] }?.state == .stopped)
        await gate.release()
        try await wait { jobs.board.queue.isEmpty && !jobs.busy && !jobs.chain }
        #expect(jobs.results[feed.id]?.map(\.status) == [.link, .pending, .link, .pending])
    }

    /// Opened again, nothing goes out by itself; 「继续」 does what was left.
    @Test func afterARestartItWaitsForThePerson() async throws {
        let (workspace, jobs, rows, defaults) = try await setUp()
        let gate = Gate(), entries = entries
        jobs.io.read = { _, _ in await gate.pass(); return entries }
        jobs.enqueue(plan(jobs, Array(rows[0..<2]), .link), workspace: workspace)
        var entry = try #require(jobs.board.queue.first)
        try await wait { jobs.task != nil }
        jobs.task?.cancel()
        await gate.release()
        try await wait { !jobs.busy && !jobs.chain }
        // As another process would find it.
        entry.process = 999_999
        let key = try #require(defaults.dictionaryRepresentation().keys.first { $0.hasSuffix(".runs.queue") })
        defaults.set(try JSONEncoder().encode([entry]), forKey: key)
        let again = RunBoard(defaults, String(key.dropLast(".runs.queue".count)))
        #expect(again.queue.count == 1 && again.nextQueued == nil)
        again.release(entry.id)
        #expect(again.nextQueued?.id == entry.id)
    }

    @Test func aStopHoldsTheWholeQueueAndGoingOnFinishesIt() async throws {
        let (workspace, jobs, rows, _) = try await setUp()
        let gate = Gate(), entries = entries
        jobs.io.read = { _, _ in await gate.pass(); return entries }
        jobs.enqueue(plan(jobs, [rows[0]], .link), workspace: workspace)
        jobs.enqueue(plan(jobs, [rows[1]], .link), workspace: workspace)
        try await wait { jobs.task != nil }
        jobs.task?.cancel()
        await gate.release()
        try await wait { !jobs.busy && !jobs.chain && jobs.board.queue.allSatisfy { !$0.waiting } }
        try await Task.sleep(for: .milliseconds(50))
        #expect(jobs.board.queue.count == 2 && jobs.task == nil)
        jobs.goOn(jobs.board.queue[0].id, workspace: workspace)
        try await wait { jobs.board.queue.count == 1 && !jobs.busy && !jobs.chain }
        #expect(jobs.results[feed.id]?.map(\.status) == [.link, .pending, .pending, .pending])
    }

    @Test func failuresAreGroupedAndAskedAgainTogether() async throws {
        let (workspace, jobs, rows, _) = try await setUp()
        jobs.io.timedSubtitles = { _ in throw URLError(.timedOut) }
        jobs.enqueue(plan(jobs, Array(rows[0..<2]), .subtitles), workspace: workspace)
        try await wait { !jobs.busy && !jobs.chain && jobs.board.runs.first?.state == .done }
        let run = try #require(jobs.board.runs.first)
        #expect(run.failed == 2 && run.items.allSatisfy { $0.kind == "网络" } && jobs.board.queue.count == 1)
        jobs.io.timedSubtitles = { _ in throw LibraryWriter.Failure("读不到字幕", sourceIssue: .unavailable) }
        jobs.retry(run.items.map(\.id), of: run.id, workspace: workspace)
        try await wait { !jobs.busy && !jobs.chain && jobs.board.runs.first?.items.allSatisfy { $0.kind == "字幕还不能用" } == true }
        #expect(jobs.board.runs.count == 1)
    }

    @Test func anotherModelThanTheConfirmedOneAsksNothing() async throws {
        let (workspace, jobs, rows, _) = try await setUp()
        jobs.episodeProvider = .claude
        jobs.episodeCloudModels["Anthropic"] = "confirmed"
        jobs.io.timedSubtitles = { _ in throw LibraryWriter.Failure("读不到字幕") }
        jobs.enqueue(plan(jobs, [rows[0]], .subtitles), workspace: workspace)
        try await wait { !jobs.busy && !jobs.chain && jobs.board.queue.allSatisfy { !$0.waiting } }
        jobs.episodeCloudModels["Anthropic"] = "another"
        let run = try #require(jobs.board.runs.first)
        jobs.retry(run.items.map(\.id), of: run.id, workspace: workspace)
        try await wait { jobs.board.runs.first?.note?.contains("模型变了") == true }
        #expect(!jobs.busy && jobs.task == nil && jobs.board.queue.first?.waiting == false)
    }

    /// What was used before a pause is taken off what may still be sent.
    @Test func theCeilingHoldsAcrossPausesAndRestarts() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("budget." + UUID().uuidString)))
        let first = RunBoard(defaults, "k").budget("1", of: "run")
        for _ in 0..<200 { try first.take() }
        let board = RunBoard(defaults, "k")
        let second = board.budget("1", of: "run")
        for _ in 0..<40 { try second.take() }
        #expect(throws: LibraryWriter.Failure.self) { try second.take() }
        #expect(board.spent("1", of: "run") == CallBudget.perEpisode)
        // A retry that was confirmed anew has its own.
        board.reset("1", of: "run")
        try board.budget("1", of: "run").take()
    }

    @Test func aPhoneBatchCanBePausedAndResumedAndAnOldLedgerIsRead() throws {
        var ledger = BatchLedger()
        let conditions = BatchTask.Conditions(library: "L1", episodeModel: "a", articleModel: "b")
        let items: [BatchTask.Item] = [.init(link: "https://example.com/1", title: "合成", kind: "信息", source: "合成来源")]
        _ = try ledger.accept(.init(request: UUID().uuidString, action: .collect, conditions: conditions, items: items), from: "phone", library: "L1")
        let old = try JSONEncoder().encode(ledger)
        #expect(String(data: old, encoding: .utf8)?.contains("isPaused") == false)
        #expect(try JSONDecoder().decode(BatchLedger.self, from: old) == ledger)
        let request = ledger.tasks[0].submit.request
        ledger.pause(request, true)
        #expect(ledger.next(library: "L1", now: Date(), videos: true) == nil && !ledger.tasks[0].isHeld)
        ledger.pause(request, false)
        #expect(ledger.next(library: "L1", now: Date(), videos: true) != nil)
    }

    @Test func aTaskOnItsOwnShowsItsStepCostAndFailure() async throws {
        let (_, jobs, _, _) = try await setUp()
        jobs.task = jobs.tracked("节目总结", "合成节目") { note in
            jobs.importProgress = "正在写节目总结"
            ModelUsage.meter?.add(1)
            note.failure = "没有写成"
        }
        #expect(jobs.board.runs[0].state == .running)
        await jobs.task?.value
        let run = jobs.board.runs[0]
        #expect(run.state == .done && run.failed == 1 && run.cost == 1 && run.items[0].reason == "没有写成")
        #expect(run.items[0].steps.map(\.name) == ["正在写节目总结"])
        jobs.importProgress = "别的任务"
        #expect(jobs.board.runs[0].items[0].steps.count == 1)
    }

    /// Between two episodes gone on with, a batch of the queue does not slip in beside them.
    @Test func theQueueStaysOutWhileSeveralAreGoneOnWith() async throws {
        let (workspace, jobs, rows, _) = try await setUp()
        jobs.chain = true
        jobs.enqueue(plan(jobs, [rows[0]], .link), workspace: workspace)
        #expect(!jobs.busy && jobs.task == nil && jobs.board.runs.first?.state == .queued)
        jobs.chain = false
        jobs.pump()
        try await wait { jobs.board.queue.isEmpty && !jobs.busy && !jobs.chain }
        #expect(jobs.results[feed.id]?.first?.status == .link)
    }
}
