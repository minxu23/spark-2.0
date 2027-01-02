import Foundation
import SparkMobile
import Testing
@testable import SparkMac

/// The queue of the Mac, with a stand-in for the work. Nothing is fetched and no model is asked.
@MainActor struct PersonalBatchTests {
    @MainActor private final class Mac {
        let store = PersonalStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let location: LibraryLocation
        var conditions = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")
        var done = [String]()
        var answers = [String: PersonalBatches.Outcome]()
        /// Held up until it is let go or stopped, as a model that takes long.
        var slow = Set<String>()
        var pause = Duration.milliseconds(1)
        init() throws { location = try LibraryLocation(WorkflowTests().root()) }

        func batches() throws -> PersonalBatches {
            try PersonalBatches(store, conditions: { [unowned self] _ in conditions }, perform: { [unowned self] item, _, _ in
                done.append(item.id)
                while slow.contains(item.id), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                return answers[item.id] ?? .done
            }, pause: pause)
        }
    }

    private func submit(_ conditions: BatchTask.Conditions, count: Int = 3) -> BatchTask.Submit {
        .init(request: UUID().uuidString, action: .process, conditions: conditions,
              items: (0..<count).map { .init(link: "https://example.com/\($0)", title: "合成 \($0)", kind: "信息", source: "合成来源") })
    }

    @Test func aBatchThatArrivesTwiceIsDoneOnce() async throws {
        let mac = try Mac(), batches = try mac.batches(), one = submit(mac.conditions)
        _ = try batches.submit(one, from: "phone", to: mac.location)
        await batches.settled()
        // The answer was lost and the phone sends it again, also after the models were changed.
        mac.conditions.articleModel = "router · c"
        let again = try batches.submit(one, from: "phone", to: mac.location)
        await batches.settled()
        #expect(again.done == 3 && again.isOver && mac.done == one.items.map(\.id))
        var other = one
        other.items.removeLast()
        #expect(throws: BatchLedger.Problem.changed) { try batches.submit(other, from: "phone", to: mac.location) }
        // Another device may not read how it stands.
        #expect(batches.progress([one.request], of: "tablet").isEmpty)
    }

    @Test func anotherModelOrLibraryTakesNothing() throws {
        let mac = try Mac(), batches = try mac.batches()
        var dearer = mac.conditions
        dearer.articleModel = "router · dearer"
        #expect(throws: BatchLedger.Problem.changed) { try batches.submit(submit(dearer), from: "phone", to: mac.location) }
        var elsewhere = mac.conditions
        elsewhere.library = "L2"
        #expect(throws: BatchLedger.Problem.changed) { try batches.submit(submit(elsewhere), from: "phone", to: mac.location) }
        #expect(batches.ledger.tasks.isEmpty)
    }

    @Test func whatWasAcceptedGoesOnAfterSparkWasEnded() async throws {
        let mac = try Mac(), one = submit(mac.conditions)
        var ledger = BatchLedger()
        _ = try ledger.accept(one, from: "phone", library: "L1")
        ledger.finish(one.items[0].id, of: one.request, device: "phone", .done)
        try mac.store.write(ledger, "batches.json")
        let batches = try mac.batches()
        batches.start(mac.location)
        await batches.settled()
        #expect(mac.done == [one.items[1].id, one.items[2].id])
        #expect(batches.progress([one.request], of: "phone").first?.done == 3)
    }

    @Test func aModelThatChangedInBetweenHoldsTheRest() async throws {
        let mac = try Mac(), one = submit(mac.conditions)
        var ledger = BatchLedger()
        _ = try ledger.accept(one, from: "phone", library: "L1")
        try mac.store.write(ledger, "batches.json")
        mac.conditions.episodeModel = "router · z"
        let batches = try mac.batches()
        batches.start(mac.location)
        await batches.settled()
        let progress = try #require(batches.progress([one.request], of: "phone").first)
        #expect(mac.done.isEmpty && progress.isHeld && progress.waiting == 3 && progress.note != nil)
    }

    @Test func aBusyMacTriesAgainAndAFailureIsCounted() async throws {
        let mac = try Mac(), one = submit(mac.conditions, count: 2)
        mac.answers[one.items[0].id] = .again("忙")
        mac.answers[one.items[1].id] = .failed("合成 1：正文不足，没有整理。")
        let batches = try mac.batches()
        _ = try batches.submit(one, from: "phone", to: mac.location)
        for _ in 0..<200 where mac.done.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        mac.answers[one.items[0].id] = .done
        await batches.settled()
        let progress = try #require(batches.progress([one.request], of: "phone").first)
        #expect(progress.done == 1 && progress.failed == 1 && progress.isOver && progress.note?.contains("合成 1") == true)
        #expect(mac.done.count > 3)
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<600 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    @Test func aStoppedBatchStopsTheCallUnderWayAndDoesNotStartAgain() async throws {
        let mac = try Mac(), batches = try mac.batches(), one = submit(mac.conditions)
        mac.slow = [one.items[0].id]
        _ = try batches.submit(one, from: "phone", to: mac.location)
        try await wait { !mac.done.isEmpty }
        batches.cancel([one.request])
        await batches.settled()
        let again = try batches.submit(one, from: "phone", to: mac.location)
        await batches.settled()
        #expect(mac.done == [one.items[0].id] && again.isCancelled == true && again.isOver && again.done == 0)
        // Stopped before it ever arrived.
        let late = submit(mac.conditions)
        batches.cancel([late.request])
        #expect(try batches.submit(late, from: "phone", to: mac.location).isCancelled == true)
        await batches.settled()
        #expect(mac.done.count == 1)
    }

    @Test func oneThatWaitsHoldsUpNobodyElseAndANewBatchStartsAtOnce() async throws {
        let mac = try Mac()
        mac.pause = .seconds(600)
        let batches = try mac.batches(), one = submit(mac.conditions, count: 1)
        mac.answers[one.items[0].id] = .again("忙")
        _ = try batches.submit(one, from: "phone", to: mac.location)
        try await wait { mac.done.count == 1 }
        let other = BatchTask.Submit(request: UUID().uuidString, action: .collect, conditions: mac.conditions,
                                     items: [.init(link: "https://example.com/other", title: "另一篇", kind: "信息", source: "合成来源")])
        _ = try batches.submit(other, from: "tablet", to: mac.location)
        try await wait { batches.progress([other.request], of: "tablet").first?.done == 1 }
        #expect(batches.progress([one.request], of: "phone").first?.waiting == 1)
        batches.stop()
    }

    @Test func afterSixTimesItIsNotedAndCanBeAskedForAgain() async throws {
        let mac = try Mac(), batches = try mac.batches(), one = submit(mac.conditions, count: 1)
        mac.answers[one.items[0].id] = .again("模型服务暂时不可用。")
        _ = try batches.submit(one, from: "phone", to: mac.location)
        try await wait { batches.progress([one.request], of: "phone").first?.failed == 1 }
        #expect(mac.done.count == 6)
        mac.answers = [:]
        batches.retry([one.request], of: "phone", mac.location)
        try await wait { batches.progress([one.request], of: "phone").first?.done == 1 }
    }

    @Test func anotherLibraryOrALongSilenceStopsTheModel() throws {
        var ledger = BatchLedger()
        let conditions = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")
        let one = submit(conditions)
        _ = try ledger.accept(one, from: "phone", library: "L1")
        ledger.heard["phone"] = Date(timeIntervalSinceNow: -BatchLedger.unheard - 60)
        #expect(ledger.next(library: "L1", now: Date(), videos: true) == nil)
        ledger.heard["phone"] = Date()
        #expect(ledger.next(library: "L1", now: Date(), videos: true) != nil)
        ledger.hold(otherThan: "L2")
        #expect(ledger.progress([one.request], of: "phone").first?.isHeld == true)
    }

    @Test func onlyFailuresThatPassAreTriedAgain() {
        func again(_ error: any Error) -> Bool { if case .again = PersonalBatchWork.outcome(of: error, "甲") { true } else { false } }
        #expect(again(URLError(.notConnectedToInternet)) && again(URLError(.timedOut)))
        #expect(again(ModelConnection.failure(429)) && again(ModelConnection.failure(503)) && !again(ModelConnection.failure(401)))
        #expect(again(URLError(.badServerResponse)))
        #expect(!again(URLError(.badURL)) && !again(LibraryWriter.Failure("正文不足。")))
    }

    @Test func aRemovedDeviceHasNothingDoneForIt() throws {
        var ledger = BatchLedger()
        let conditions = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")
        _ = try ledger.accept(submit(conditions), from: "phone", library: "L1")
        ledger.keep(devices: [])
        #expect(ledger.next(library: "L1", now: Date(), videos: true) == nil)
    }
}

/// The work itself, on articles that are already in the library, so that nothing is fetched and no model is asked.
@MainActor struct PersonalBatchWorkTests {
    @Test func whatIsThereIsNotFetchedOrPaidForAgain() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: testSuite("batch-work-" + UUID().uuidString)))
        let location = try LibraryLocation(root)
        func add(_ title: String, _ body: String, _ link: String) async throws -> URL {
            let library = try await LocalLibrary.load(LocalLibrary.scan(location))
            let place = LibraryWriter.archiveDestination(library, kind: "剪藏", title: title, source: "合成", date: LibraryWriter.contentDay(""))
            let path = try place.create(LibraryWriter.document(title, kind: "剪藏", source: "合成", body: body, link: link))
            return location.folder.appendingPathComponent(path)
        }
        let first = try await add("甲", "## 摘要\n\n已经整理过。\n\n## 正文\n\n合成正文。", "https://example.com/a")
        _ = try await add("乙", "短。", "https://example.com/b")
        let summed = try String(contentsOf: first, encoding: .utf8)
        func item(_ link: String) -> BatchTask.Item { .init(link: link, title: "合成", kind: "剪藏", source: "") }
        func perform(_ link: String, _ action: BatchTask.Action) async -> PersonalBatches.Outcome {
            await PersonalBatchWork(defaults: defaults).perform(item(link), action, location)
        }
        #expect(await perform("https://example.com/a", .collect) == .done)
        #expect(await perform("https://example.com/a", .process) == .done)
        guard case .failed(let note) = await perform("https://example.com/b", .process) else { Issue.record("应当说明正文不足"); return }
        #expect(note.contains("正文不足"))
        #expect(try String(contentsOf: first, encoding: .utf8) == summed)
    }
}

extension PersonalBatchWorkTests {
    private func page(_ address: String) throws -> WebCapture.ArchivePage {
        let body = String(repeating: "这是一段合成的正文，用来整理。", count: 60)
        return .init(title: "合成网页", markdown: body, url: URL(string: address)!)
    }

    /// The whole way with stand-ins for the web and the model: a page that moved is kept once and summed up once.
    @Test func aPageIsCollectedAndSummedUpOnce() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: testSuite("batch-whole-" + UUID().uuidString))), location = try LibraryLocation(root)
        var reads = 0, summaries = 0
        var tools = PersonalBatchWork.Tools()
        tools.read = { _ in reads += 1; return try page("https://example.com/moved") }
        tools.summarize = { _, _, _, _, _ in summaries += 1; return "合成摘要。" }
        let work = PersonalBatchWork(defaults: defaults, tools: tools)
        for link in ["https://example.com/old", "http://example.com/plain"] {
            let item = BatchTask.Item(link: link, title: "合成", kind: "剪藏", source: "")
            if link.hasPrefix("http:") { tools.read = { _ in reads += 1; return try page("http://example.com/plain") } }
            let one = link.hasPrefix("http:") ? PersonalBatchWork(defaults: defaults, tools: tools) : work
            #expect(await one.perform(item, .process, location) == .done)
            // Also after a restart that lost the note of it: the page may be read again, and nothing is kept or paid twice.
            #expect(await one.perform(item, .process, location) == .done)
        }
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(library.articles.count == 2 && summaries == 2 && reads <= 4)
        #expect(library.articles.allSatisfy { $0.originals.values.first?.contains("tldr: \"合成摘要。\"") == true })
    }
}

extension PersonalBatchWorkTests {
    /// A finished episode that arrives again, and a sound file that is found in its list by its mark.
    @Test func finishedAndSoundEpisodesAreNotDoneTwice() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: testSuite("batch-sound-" + UUID().uuidString))), location = try LibraryLocation(root)
        var asked = 0
        var tools = PersonalBatchWork.Tools()
        let feed = "https://example.com/feed.xml"
        tools.entries = { _, _ in
            asked += 1
            return try FeedParser().parse(Data("""
            <rss><channel><title>合成节目</title>
            <item><title>第一期</title><link>https://example.com/1</link><guid>1</guid><enclosure url="https://example.com/a.mp3" type="audio/mpeg"/></item>
            <item><title>第二期</title><link>https://example.com/2</link><guid>2</guid><enclosure url="https://example.com/b.mp3" type="audio/mpeg"/></item>
            </channel></rss>
            """.utf8))
        }
        let work = PersonalBatchWork(defaults: defaults, tools: tools)
        func item(_ file: String) -> BatchTask.Item {
            .init(link: feed, title: "合成", kind: "播客", source: "合成节目", audio: BatchTask.Item.mark(ofSound: "https://example.com/" + file), feed: feed)
        }
        #expect(await work.perform(item("a.mp3"), .collect, location) == .done)
        #expect(await work.perform(item("a.mp3"), .collect, location) == .done)
        #expect(await work.perform(item("b.mp3"), .collect, location) == .done)
        guard case .failed(let note) = await work.perform(item("gone.mp3"), .collect, location) else { Issue.record("应当说明这一期不在了"); return }
        #expect(note.contains("已经没有") && asked == 1)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(library.articles.count == 2)
    }
}

extension PersonalBatchWorkTests {
    /// A video: the words are fetched once and the model is asked once, also when the batch arrives again or was cut short.
    @Test func aVideoIsFetchedAndSummedUpOnce() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: testSuite("batch-video-" + UUID().uuidString))), location = try LibraryLocation(root)
        let fetched = Count(), asked = Count()
        var tools = PersonalBatchWork.Tools(), fails = false
        tools.subtitles = { _ in
            await fetched.add()
            let lines = (0..<40).map { "This is synthetic line number \($0) about power grids and storage." }
            let file = "WEBVTT\n\n" + lines.enumerated().map { "00:\(String(format: "%02d", $0.offset)):00.000 --> 00:\(String(format: "%02d", $0.offset)):30.000\n\($0.element)" }.joined(separator: "\n\n") + "\n"
            return CaptionTimeline(lines: lines, seconds: (0..<40).map { $0 * 60 }, original: .init(data: Data(file.utf8), ext: "vtt", episodeTranscript: true))
        }
        tools.finish = { library, path, original, _, _ in
            await asked.add()
            // The person can collect by hand meanwhile: the library is not held.
            let folder = open(library.location.folder.path, O_RDONLY | O_DIRECTORY)
            #expect(folder >= 0 && flock(folder, LOCK_EX | LOCK_NB) == 0)
            close(folder)
            if fails { throw LibraryWriter.Failure("模型没有答复。") }
            let done = original.replacingOccurrences(of: "spark_summary: pending", with: "spark_summary: complete")
            try LibraryWriter.write(library.location, path: path, text: done, expected: original)
        }
        let work = PersonalBatchWork(defaults: defaults, tools: tools)
        func item(_ video: String) -> BatchTask.Item {
            .init(link: "https://www.youtube.com/watch?v=" + video, title: "合成视频 " + video, kind: "播客", source: "合成频道", video: video)
        }
        #expect(await work.perform(item("aaaaaaaaaaa"), .process, location) == .done)
        #expect(await work.perform(item("aaaaaaaaaaa"), .process, location) == .done)
        #expect(await fetched.value == 1)
        #expect(await asked.value == 1)
        // The model failed: the words are kept, and the next time only the summary is written.
        fails = true
        let second = PersonalBatchWork(defaults: defaults, tools: tools)
        guard case .failed = await second.perform(item("bbbbbbbbbbb"), .process, location) else { Issue.record("应当记为未完成"); return }
        fails = false
        #expect(await PersonalBatchWork(defaults: defaults, tools: tools).perform(item("bbbbbbbbbbb"), .process, location) == .done)
        #expect(await fetched.value == 2)
        #expect(await asked.value == 3)
    }

    actor Count {
        var value = 0
        func add() { value += 1 }
    }
}

// A request that may have been billed is not repeated by itself; one that never left, or was only told to wait, is.
@MainActor @Test func aModelRequestThatMayBeBilledIsNotRepeatedByItself() {
    func again(_ error: any Error) -> Bool {
        if case .again = PersonalBatchWork.paidOutcome(of: error, "一期") { return true }
        return false
    }
    #expect(!again(URLError(.timedOut)) && !again(URLError(.networkConnectionLost)) && !again(ModelConnection.failure(503)))
    #expect(again(URLError(.notConnectedToInternet)) && again(ModelConnection.failure(429)))
}

@Test func noMoreRequestsGoOutThanWereSaid() throws {
    let budget = CallBudget(2)
    try budget.take()
    try budget.take()
    #expect(throws: LibraryWriter.Failure.self) { try budget.take() }
    let notice = CallBudget.notice(episodes: 3, target: ModelConnection(provider: .compatible, model: "no/price", base: "https://fixture.invalid/v1"))
    #expect(notice.contains("约 90 次") && notice.contains("最多 720 次"))
}

@Test func theCountStopsRequestsWhereTheyGoOut() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ModelUsage.Store(directory: root)
    let target = ModelConnection(provider: .compatible, model: "test", base: "https://fixture.invalid/v1")
    let request = try ModelService.compatible.request(model: "test", prompt: "x", token: "synthetic", maxTokens: 10, base: target.base)
    let refused = await CallBudget.$current.withValue(CallBudget(2)) {
        var refused = 0
        for _ in 0..<5 {
            do { _ = try await store.perform(target, request: request) { _ in (Data("{}".utf8), 200) } }
            catch { refused += 1 }
        }
        return refused
    }
    #expect(refused == 3)
}
