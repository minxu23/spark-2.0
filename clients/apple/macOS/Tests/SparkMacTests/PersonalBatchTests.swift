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
        init() throws { location = try LibraryLocation(WorkflowTests().root()) }

        func batches() throws -> PersonalBatches {
            try PersonalBatches(store, conditions: { [unowned self] _ in conditions }, perform: { [unowned self] item, _, _ in
                done.append(item.id)
                return answers[item.id] ?? .done
            }, pause: .milliseconds(1))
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
        mac.answers[one.items[0].id] = .later("忙")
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

    @Test func aRemovedDeviceHasNothingDoneForIt() throws {
        var ledger = BatchLedger()
        let conditions = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")
        _ = try ledger.accept(submit(conditions), from: "phone", library: "L1")
        ledger.keep(devices: [])
        #expect(ledger.next(library: "L1") == nil)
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
            await PersonalBatchWork.perform(item(link), action, location, defaults: defaults)
        }
        #expect(await perform("https://example.com/a", .collect) == .done)
        #expect(await perform("https://example.com/a", .process) == .done)
        guard case .failed(let note) = await perform("https://example.com/b", .process) else { Issue.record("应当说明正文不足"); return }
        #expect(note.contains("正文不足"))
        #expect(try String(contentsOf: first, encoding: .utf8) == summed)
    }
}
