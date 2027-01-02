import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor @Suite final class ServiceBatchTests {
    private var held = [MobileSession]()
    private let folder = FileManager.default.temporaryDirectory.appending(path: "spark-batch-" + UUID().uuidString)
    private let service = FakeService()

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func connection(episodes: Bool = true) async throws -> Connection {
        await service.set { $0.abilities = ["taskExecution": episodes, "library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": false] as [String: Any]] }
        let session = await connect(service)
        held.append(session)
        return try #require(session.connection)
    }

    private func charge(_ model: String) async {
        await service.set {
            $0.answering = { operation, input in
                switch operation {
                case "preview": .value(["video": input["video"]!, "allowAudio": false, "result": "private", "paidModel": true, "modelCost": 0,
                                        "audioUploadBytes": 0, "remaining": 5, "payer": "member", "model": model])
                case "submit": .value(["id": "job-" + (input["video"] as! String), "state": "queued"])
                default: nil
                }
            }
        }
    }

    private func submitted() async -> [NSDictionary] {
        await service.calls.filter { $0.operation == "submit" }.map { (try! JSONSerialization.jsonObject(with: $0.body)) as! NSDictionary }
    }

    private func videos(_ letters: String) -> [BatchTask.Item] {
        letters.map { BatchTask.Item(link: "https://youtu.be/" + String(repeating: $0, count: 11), title: "第\($0)期", kind: "播客", source: "合成", video: String(repeating: $0, count: 11)) }
    }

    private let agreed = ServiceOutbox.Terms(paid: true, model: "some/model")

    @Test func videosAreHandedOverOnceEachAndOtherItemsStay() async throws {
        let connection = try await connection(), queue = ServiceBatches(folder: folder)
        await charge("some/model")
        let article = BatchTask.Item(link: "https://example.com/a", title: "文章", kind: "资讯", source: "合成")
        #expect(try queue.add(videos("ab") + [article] + videos("a"), .process, over: connection, agreed: agreed) == 2)
        await queue.run(connection)
        #expect(queue.outbox.items.map(\.state) == [.sent, .sent] && queue.outbox.items[0].task == "job-aaaaaaaaaaa")
        #expect(await submitted().map { $0["model"] as? String } == ["some/model", "some/model"])
        #expect(await submitted().allSatisfy { $0["allowAudio"] as? Bool == false })
        #expect(try queue.add(videos("a"), .collect, over: connection, agreed: agreed) == 0)
    }

    @Test func aLostReplyKeepsItsNameThroughARestart() async throws {
        let connection = try await connection(), queue = ServiceBatches(folder: folder)
        await charge("some/model")
        try _ = queue.add(videos("abc"), .collect, over: connection, agreed: agreed)
        await service.set { $0.lost = ["submit"] }
        await queue.run(connection)
        #expect(queue.outbox.items.map(\.state) == [.asked, .queued, .queued])
        await service.set { $0.lost = [] }
        let again = ServiceBatches(folder: folder)
        await again.run(connection)
        #expect(again.outbox.items.allSatisfy { $0.state == .sent })
        let names = await submitted().map { $0["request"] as! String }
        #expect(names.count == 4 && names[0] == names[1] && Set(names).count == 3)
        // Collecting names no model.
        #expect(await submitted().allSatisfy { $0["model"] == nil })
    }

    @Test func aChangedModelWaitsForThePersonAndSentOnesAreNotSentAgain() async throws {
        let connection = try await connection(), queue = ServiceBatches(folder: folder)
        await charge("some/model")
        try _ = queue.add(videos("a"), .process, over: connection, agreed: agreed)
        await queue.run(connection)
        try _ = queue.add(videos("b"), .process, over: connection, agreed: agreed)
        await charge("dearer/model")
        await queue.run(connection)
        #expect(queue.outbox.items.map(\.state) == [.sent, .held])
        #expect(await submitted().count == 1)
        try queue.confirm(connection, agreed: .init(paid: true, model: "dearer/model"))
        await queue.run(connection)
        #expect(await submitted().map { $0["model"] as? String } == ["some/model", "dearer/model"])
        // Queued without ever having seen the terms: it waits as well.
        try _ = queue.add(videos("c"), .process, over: connection, agreed: nil)
        await queue.run(connection)
        #expect(queue.outbox.items.last?.state == .held)
    }

    @Test func aUsedUpQuotaKeepsTheRestQueued() async throws {
        let connection = try await connection(), queue = ServiceBatches(folder: folder)
        await charge("some/model")
        try _ = queue.add(videos("ab"), .process, over: connection, agreed: agreed)
        await service.set { $0.refusals["submit"] = (429, "quota_exhausted") }
        await queue.run(connection)
        #expect(queue.outbox.items.map(\.state) == [.queued, .queued] && queue.problem != nil)
        #expect(await submitted().count == 1)
    }

    @Test func withoutAChosenModelNothingIsPromisedAsSummedUp() throws {
        let offer = try JSONDecoder().decode(WritingClient.EpisodeOffer.self, from: Data(#"{"video":"aaaaaaaaaaa","result":"private","allowAudio":false,"paidModel":false,"modelCost":0,"audioUploadBytes":0,"remaining":5}"#.utf8))
        #expect(ServiceOutbox.Terms(offer, ownModels: true)?.summarizes == false)
        #expect(ServiceOutbox.Terms(offer, ownModels: false)?.summarizes == true)
    }

    @Test func aFullAccountKeepsTheWholeBatch() async throws {
        let connection = try await connection(), queue = ServiceBatches(folder: folder)
        await charge("some/model")
        try _ = queue.add(videos("ab"), .collect, over: connection, agreed: agreed)
        await service.set { $0.refusals["submit"] = (413, "storage_limit") }
        await queue.run(connection)
        #expect(queue.outbox.items.map(\.state) == [.queued, .queued] && queue.problem != nil)
        // Asked to be summed up before it left: the same video is upgraded, not dropped.
        #expect(try queue.add(videos("a"), .process, over: connection, agreed: agreed) == 1)
        #expect(queue.outbox.items.count == 2 && queue.outbox.items.last?.action == .process)
    }

    @Test func oneThatKeepsBeingRefusedStepsAside() async throws {
        let connection = try await connection(), queue = ServiceBatches(folder: folder)
        await charge("some/model")
        try _ = queue.add(videos("abc"), .collect, over: connection, agreed: agreed)
        await service.set { $0.lost = ["submit"] }
        await queue.run(connection)
        await service.set {
            $0.lost = []
            let charged = $0.answering
            $0.answering = { operation, input in
                operation == "submit" && input["video"] as? String == "aaaaaaaaaaa" ? .refusal(500, "internal") : charged?(operation, input)
            }
        }
        await queue.run(connection)
        #expect(queue.outbox.items.map(\.state) == [.asked, .sent, .sent] && queue.outbox.items[0].note != nil)
        try queue.remove(item: queue.outbox.items[0].id)
        #expect(queue.outbox.items.count == 2)
    }

    @Test func anotherAccountOrAServiceWithoutEpisodesReceivesNothing() async throws {
        let first = try await connection(), queue = ServiceBatches(folder: folder)
        await charge("some/model")
        try _ = queue.add(videos("a"), .process, over: first, agreed: agreed)
        let owner = ServiceBatches.owner(of: first)
        await service.set { $0.answering = nil }
        let other = try await connection(episodes: false)
        await queue.run(other)
        #expect(await submitted().isEmpty)
        #expect(queue.outbox.due(.init(account: "another", place: owner.place)).isEmpty)
        #expect(queue.outbox.due(.init(account: owner.account, place: "elsewhere")).isEmpty)
        #expect(queue.outbox.due(owner).count == 1)
    }
}
