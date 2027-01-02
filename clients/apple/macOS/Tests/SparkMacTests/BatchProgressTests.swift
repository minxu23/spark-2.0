import Foundation
import SparkMobile
import Testing
@testable import SparkMac

@MainActor struct BatchProgressTests {
    private func defaults() throws -> UserDefaults { try #require(UserDefaults(suiteName: testSuite("runs." + UUID().uuidString))) }
    private let three = [(id: "1", title: "一"), (id: "2", title: "二"), (id: "3", title: "三")]

    @Test func theTotalsAndWhatIsLeft() throws {
        let board = RunBoard(try defaults(), "k")
        let run = board.begin(title: "整理", items: three + [(id: "4", title: "四"), (id: "1", title: "重复")])
        #expect(board.runs[0].items.count == 4 && board.runs[0].remaining == nil)
        board.start("1", of: run)
        board.step("读取字幕", "1", of: run)
        board.step("读取字幕", "1", of: run)
        board.step("翻译", "1", of: run)
        #expect(board.runs[0].current?.steps.map(\.name) == ["读取字幕", "翻译"] && board.runs[0].current?.steps[0].ended != nil)
        board.end("1", of: run, .done)
        // One done episode says too little, and one that was skipped says nothing.
        board.end("2", of: run, .skipped)
        board.start("3", of: run)
        board.end("3", of: run, .failed, reason: "没有字幕")
        var now = board.runs[0]
        #expect(now.done == 1 && now.skipped == 1 && now.failed == 1 && now.left == 1 && now.remaining == nil)
        now.items[3].state = .done
        now.items[3].began = Date(timeIntervalSince1970: 0)
        now.items[3].ended = Date(timeIntervalSince1970: 10)
        now.items.append(.init(id: "5", title: "五"))
        #expect(now.remaining != nil)
    }

    @Test func whatEachEpisodeCostsIsCountedForItAlone() async throws {
        let ledger = ModelUsage.Store(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try ledger.update { $0.rates[ModelUsage.key(.init(provider: .router, model: "m"))] = .init(input: 1, output: 2) }
        let answer = Data(#"{"usage":{"prompt_tokens":1000000,"completion_tokens":0}}"#.utf8)
        let ask: @Sendable () async throws -> Void = {
            var request = URLRequest(url: URL(string: "https://example.com")!)
            request.httpBody = Data(#"{"max_tokens":10}"#.utf8)
            _ = try await ledger.perform(.init(provider: .router, model: "m"), request: request) { _ in
                try await Task.sleep(for: .milliseconds(5))
                return (answer, 200)
            }
        }
        let one = CostMeter(), two = CostMeter()
        async let first: Void = ModelUsage.$meter.withValue(one) { try await ask(); try await ask() }
        async let second: Void = ModelUsage.$meter.withValue(two) { try await ask() }
        _ = try await (first, second)
        // A request that nobody counts for is in the ledger and in no episode.
        try await ask()
        #expect(one.read.requests == 2 && one.read.cost == 2 && two.read.requests == 1 && two.read.cost == 1)
        #expect(try ledger.read().entries.count == 4)
        let unknown = CostMeter()
        unknown.add(1); unknown.add(nil); unknown.add(1)
        #expect(unknown.read.requests == 3 && unknown.read.cost == nil)
    }

    @Test func aRunOfAProcessThatIsGoneIsNotRunning() throws {
        let defaults = try defaults()
        var run = BatchRun(id: "a", title: "整理", origin: "本机", items: [.init(id: "1", title: "一", state: .done), .init(id: "2", title: "二", state: .running)], process: 999_999)
        defaults.set(try JSONEncoder().encode([run]), forKey: "k.runs")
        let board = RunBoard(defaults, "k")
        #expect(board.runs.first?.state == .interrupted && board.runs.first?.done == 1 && board.runs.first?.items[1].state == .waiting)
        // Another process that is there keeps its run, and a pause asked here reaches it.
        run.process = 1
        defaults.set(try JSONEncoder().encode([run]), forKey: "k.runs")
        let other = RunBoard(defaults, "k")
        #expect(other.runs.first?.state == .running)
        other.pause("a")
        #expect(other.asksPause("a"))
    }

    @Test func aRunWrittenWithoutTheLaterFieldsIsStillRead() throws {
        let defaults = try defaults()
        defaults.set(Data(#"[{"id":"a","title":"整理","origin":"本机","began":0,"state":"done","process":1,"items":[{"id":"1","title":"一","state":"done","steps":[],"requests":0}]}]"#.utf8), forKey: "k.runs")
        #expect(RunBoard(defaults, "k").runs.first?.done == 1)
    }

    /// The episode in hand is finished, and the next one is not started.
    @Test func aPauseTakesEffectBetweenTwoEpisodes() async throws {
        let (_, library, _) = try await RoundOne().fixture()
        let workspace = Workspace(local: library, defaults: try defaults())
        let jobs = try #require(workspace.jobs)
        let feed = Subscription(title: "one", kind: "播客", url: URL(string: "https://www.youtube.com/@one")!, format: "youtube")
        let entries = (1...3).map { FeedParser.Entry(title: "E\($0)", link: "https://www.youtube.com/watch?v=V000000000\($0)", key: "yt:video:V000000000\($0)") }
        jobs.subscriptions = [feed]
        jobs.presentedFeeds = [feed.id]
        let rows = try FeedResult.discover(entries, feed: feed, library: library, previous: [], index: EpisodeIndex(library))
        jobs.results[feed.id] = rows
        let board = jobs.board
        jobs.collect(Set(rows.map(\.id)), mode: .subtitles, workspace: workspace, timedSubtitles: { _ in
            await MainActor.run { board.pause(board.runs[0].id) }
            throw LibraryWriter.Failure("没有字幕")
        })
        await jobs.task?.value
        let run = try #require(board.runs.first)
        #expect(run.state == .paused && run.left == 2 && run.done + run.failed == 1)
        #expect(jobs.importSummary.hasPrefix("已暂停"))
    }

    @Test func whatADeviceAskedForShowsOnTheSamePage() async throws {
        let location = try LibraryLocation(WorkflowTests().root()), defaults = try defaults()
        let store = PersonalStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let conditions = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")
        let items: [BatchTask.Item] = (0..<2).map { .init(link: "https://example.com/\($0)", title: "合成 \($0)", kind: "信息", source: "合成来源") }
        let batches = try PersonalBatches(store, conditions: { _ in conditions }, perform: { item, _, _ in
            ModelUsage.meter?.add(1)
            return item.title == "合成 0" ? .done : .failed("读不到")
        }, pause: .milliseconds(1))
        let board = LibraryJobs.board(location, defaults: defaults)
        batches.board = { _ in board }
        let id = UUID().uuidString
        _ = try batches.submit(.init(request: id, action: .process, conditions: conditions, items: items), from: "phone", to: location)
        await batches.settled()
        let run = try #require(board.runs.first)
        #expect(run.origin == "手机" && run.state == .done && run.done == 1 && run.failed == 1 && run.cost == 2 && run.requests == 2)
        #expect(batches.progress([id], of: "phone").first.map { [$0.done, $0.failed] } == [1, 1])
    }

    @Test func moneyShowsWhileAnEpisodeIsInHandAndStaysWhenItIsCutShort() throws {
        let board = RunBoard(try defaults(), "k")
        let run = board.begin(title: "整理", items: three), meter = CostMeter()
        board.start("1", of: run, meter: meter)
        meter.add(1)
        board.step("翻译", "1", of: run)
        meter.add(1)
        board.step("翻译", "1", of: run)
        #expect(board.runs[0].cost == 2 && board.runs[0].requests == 2)
        meter.add(1)
        board.finish(run, .stopped, note: "停了")
        #expect(board.runs[0].cost == 3 && board.runs[0].requests == 3 && board.runs[0].items[0].state == .waiting && board.runs[0].note == "停了")
        // Taken up again, the new attempt comes on top.
        let again = CostMeter()
        board.begin(run, title: "整理", items: three)
        board.start("1", of: run, meter: again)
        again.add(1)
        board.end("1", of: run, .done)
        #expect(board.runs[0].cost == 4 && board.runs[0].requests == 4)
    }

    /// Held by the ledger, cancelled by the phone or cut off by the Mac: none of it stays 「进行中」.
    @Test(arguments: ["cancelled", "stopped"]) func aBatchThatNobodyWorksOnIsNotRunning(_ how: String) async throws {
        let location = try LibraryLocation(WorkflowTests().root()), defaults = try defaults()
        let store = PersonalStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let conditions = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")
        let items: [BatchTask.Item] = (0..<2).map { .init(link: "https://example.com/\($0)", title: "合成 \($0)", kind: "信息", source: "合成来源") }
        let batches = try PersonalBatches(store, conditions: { _ in conditions }, perform: { _, _, _ in .again("稍后") }, pause: .seconds(30))
        let board = LibraryJobs.board(location, defaults: defaults)
        batches.board = { _ in board }
        let id = UUID().uuidString
        _ = try batches.submit(.init(request: id, action: .process, conditions: conditions, items: items), from: "phone", to: location)
        for _ in 0..<200 where board.runs.first?.items.contains(where: { $0.reason != nil }) != true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(board.runs.first?.state == .running)
        if how == "cancelled" { batches.cancel([id]) } else { batches.stop() }
        #expect(board.runs.first?.state == .stopped && board.runs.first?.left == 2)
        batches.stop()
    }
}
