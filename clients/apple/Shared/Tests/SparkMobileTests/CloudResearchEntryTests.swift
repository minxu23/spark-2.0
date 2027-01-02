import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor struct CloudResearchEntryTests {
    @Test func aPairedPhoneStartsResearch() async throws {
        let service = FakeService()
        await service.set {
            $0.abilities = ["research": ["version": 2, "topic": true, "tracking": true, "reason": "", "trackingModel": "", "daily": 3_000_000, "materials": 50]]
            $0.answers = ["research_list": ["items": [[String: Any]]()],
                          "research_prepare": ["materials": [["material": "a", "revision": "1", "usable": true]], "most": 1000, "parts": 2, "skipped": 0, "left": 1000,
                                               "model": ["provider": "openrouter", "name": "m"]]]
            $0.answering = { operation, input in
                guard operation == "research_start", let task = input["task"] as? [String: Any] else { return nil }
                return .value(["task": task["id"]!, "number": 1, "state": "waiting", "done": 0, "all": 0, "spent": 0, "at": 1])
            }
        }
        let session = await connect(service), connection = try #require(session.connection)
        let model = CloudResearch(try #require(connection.cloudResearch), isPhone: true)
        await model.load()
        #expect(model.entry == .ready && model.tasks == [])
        model.question = "问题"
        model.toggle(ShelfItem(kind: .doc, id: "a", title: "甲", rev: 1, updated: 1))
        await model.prepare()
        #expect(await model.start())
        let sent = try #require(await service.calls.last { $0.operation == "research_start" })
        let task = try #require((JSONSerialization.jsonObject(with: sent.body) as? [String: Any])?["task"] as? [String: Any])
        // The service refuses a task with any other field.
        #expect(Set(task.keys) == ["id", "kind", "question", "place", "scope", "consent"] && task["place"] as? String == "team")
        #expect((task["scope"] as? [String: Any])?["space"] as? String == "synthetic")
    }

    @Test func anOlderServiceSaysSo() async throws {
        let session = await connect(FakeService()), connection = try #require(session.connection)
        let model = CloudResearch(try #require(connection.cloudResearch), isPhone: true)
        await model.load()
        #expect(model.entry == .old && !model.canBegin && model.problem == nil)
    }
}
