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
        try await wait { board.runs.first?.state == .stopped }
        #expect(board.runs.first?.left == 2)
        batches.stop()
    }

    private func phone(_ pause: Duration, _ perform: @escaping PersonalBatches.Perform) throws -> (PersonalBatches, RunBoard, LibraryLocation, String) {
        let location = try LibraryLocation(WorkflowTests().root()), defaults = try defaults()
        let store = PersonalStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let conditions = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")
        let batches = try PersonalBatches(store, conditions: { _ in conditions }, perform: perform, pause: pause)
        let board = LibraryJobs.board(location, defaults: defaults)
        batches.board = { _ in board }
        let id = UUID().uuidString
        _ = try batches.submit(.init(request: id, action: .process, conditions: conditions,
                                     items: [.init(link: "https://example.com/one", title: "合成", kind: "信息", source: "合成来源")]), from: "phone", to: location)
        return (batches, board, location, id)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    @Test func oneThatIsGivenUpShowsAsFailedAndNotAsSkipped() async throws {
        let (batches, board, _, _) = try phone(.milliseconds(1)) { _, _, _ in .again("网络不通") }
        try await wait { board.runs.first?.state == .done }
        #expect(board.runs[0].items.map(\.state) == [.failed] && board.runs[0].items[0].reason == "网络不通")
        batches.stop()
    }

    /// The request that was already sent comes back after the stop: what it cost is still written down.
    @Test(arguments: ["cancelled", "stopped"]) func whatWasPaidForIsCountedAfterAStop(_ how: String) async throws {
        var release = false, asked = false
        let (batches, board, _, id) = try phone(.seconds(30)) { _, _, _ in
            asked = true
            while !release { await Task.yield() }
            ModelUsage.meter?.add(1)
            return .done
        }
        try await wait { asked }
        if how == "cancelled" { batches.cancel([id]) } else { batches.stop() }
        release = true
        try await wait { board.runs.first?.state == .stopped }
        #expect(board.runs[0].cost == 1 && board.runs[0].requests == 1 && board.runs[0].note != nil)
        batches.stop()
    }

    @Test func oneThatRestsDoesNotHideWhatJustEnded() throws {
        let board = RunBoard(try defaults(), "k")
        let waiting = board.begin(title: "手机", origin: "手机", items: three)
        board.rest(waiting)
        #expect(board.shown?.id == waiting)
        let local = board.begin(title: "本机", items: three)
        board.finish(local, .done)
        #expect(board.shown?.id == local)
        board.putAway(local)
        #expect(board.shown?.id == waiting)
    }

    @Test func oneBadRecordKeepsTheOthersAndALeftoverCanBeClosed() throws {
        let defaults = try defaults()
        let left = BatchRun(id: "left", title: "手机", origin: "手机", items: [.init(id: "1", title: "合成", state: .running)], process: 999_999)
        let good = try #require(String(data: JSONEncoder().encode(left), encoding: .utf8))
        defaults.set(Data("[{\"id\":7},\(good)]".utf8), forKey: "k.runs")
        let board = RunBoard(defaults, "k")
        #expect(board.runs.map(\.id) == ["left"] && board.runs[0].state == .interrupted)
        board.finish("left", .stopped, note: "手机停止了这一批。")
        #expect(RunBoard(defaults, "k").runs.first?.state == .stopped)
    }

    /// A later article of the same batch being done does not make the one that waits look busy.
    @Test func aBatchWithOnlyADeferredArticleRests() async throws {
        let location = try LibraryLocation(WorkflowTests().root()), defaults = try defaults()
        let store = PersonalStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let conditions = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")
        let items: [BatchTask.Item] = (0..<2).map { .init(link: "https://example.com/\($0)", title: "合成 \($0)", kind: "信息", source: "合成来源") }
        let batches = try PersonalBatches(store, conditions: { _ in conditions }, perform: { item, _, _ in
            item.title == "合成 0" ? .again("稍后") : .done
        }, pause: .seconds(30))
        let board = LibraryJobs.board(location, defaults: defaults)
        batches.board = { _ in board }
        _ = try batches.submit(.init(request: UUID().uuidString, action: .process, conditions: conditions, items: items), from: "phone", to: location)
        try await wait { board.runs.first?.done == 1 && board.runs.first?.resting == true }
        let local = board.begin(title: "本机", items: three)
        #expect(board.shown?.id == local)
        batches.stop()
    }

    private func show(_ jobs: LibraryJobs, _ library: SparkMac.LocalLibrary, shorts: Bool = false) throws -> (Subscription, [FeedResult]) {
        let feed = Subscription(title: "one", kind: "播客", url: URL(string: "https://www.youtube.com/@one")!, format: "youtube")
        let entries = (1...2).map { FeedParser.Entry(title: "E\($0)", link: "https://www.youtube.com/watch?v=V000000000\($0)", key: "yt:video:V000000000\($0)") }
        var rows = try FeedResult.discover(entries, feed: feed, library: library, previous: [], index: EpisodeIndex(library))
        if shorts { rows[0].short = true }
        jobs.subscriptions = [feed]
        jobs.presentedFeeds = [feed.id]
        jobs.results[feed.id] = rows
        return (feed, rows)
    }

    @Test func aLibraryThatMayNoLongerBeWrittenStopsTheRun() async throws {
        let (_, library, _) = try await RoundOne().fixture()
        let workspace = Workspace(local: library, defaults: try defaults())
        let jobs = try #require(workspace.jobs)
        let (_, rows) = try show(jobs, library)
        jobs.collect(Set(rows.map(\.id)), mode: .subtitles, workspace: workspace, timedSubtitles: { _ in
            await MainActor.run { jobs.service.close() }
            throw LibraryWriter.Failure("读不到字幕")
        })
        await jobs.task?.value
        let run = try #require(jobs.board.runs.first)
        #expect(run.state == .stopped && run.skipped == 0 && run.left == 1 && run.note?.contains("不能再写入") == true)
    }

    /// The figure kept is the one that was asked about: a short video of a show is not sent to the model.
    @Test func theCeilingKeptIsTheOneThatWasConfirmed() async throws {
        let (_, library, _) = try await RoundOne().fixture()
        let workspace = Workspace(local: library, defaults: try defaults())
        let jobs = try #require(workspace.jobs)
        jobs.episodeProvider = .claude
        jobs.episodeCloudModels["Anthropic"] = "episode"
        let (_, rows) = try show(jobs, library, shorts: true)
        let target = jobs.episodeTarget
        jobs.collect(Set(rows.map(\.id)), mode: .subtitles, workspace: workspace, approval: target, timedSubtitles: { _ in
            throw LibraryWriter.Failure("读不到字幕")
        })
        await jobs.task?.value
        #expect(jobs.board.runs.first?.ceiling == CallBudget.notice(episodes: 1, target: target))
    }
}
