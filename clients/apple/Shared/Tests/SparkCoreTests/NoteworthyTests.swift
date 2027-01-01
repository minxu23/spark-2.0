import Foundation
import Testing
@testable import SparkCore

private func contract<Value: Decodable>(_ type: Value.Type, _ name: String) throws -> Value {
    let repository = URL(filePath: #filePath).pathComponents.dropLast(6).joined(separator: "/")
    return try JSONDecoder().decode(type, from: Data(contentsOf: URL(filePath: repository + "/contracts/formats/" + name)))
}

struct NoteworthyTests {
    private struct Contract: Decodable {
        struct Arrival: Decodable { let id: String, kind: MaterialChange.Kind?, title, revision, origin: String?, topics: Set<String>? }
        struct Case: Decodable { let name: String, arrive: [Arrival], shown: [String] }
        let follows: Set<String>, cases: [Case]
    }

    @Test func cases() throws {
        let contract = try contract(Contract.self, "noteworthy.json")
        for one in contract.cases {
            var state = Noteworthy()
            for (number, arrival) in one.arrive.enumerated() {
                let change = MaterialChange(sequence: Int64(number), material: arrival.id, kind: arrival.kind ?? .added, revision: arrival.revision, at: 100 - Int64(number))
                state.take([change]) { id in
                    .init(id: id, local: id, title: arrival.title ?? "", revision: arrival.revision ?? "", origin: arrival.origin, topics: arrival.topics ?? [])
                }
            }
            #expect(state.due(at: .now, follows: contract.follows).map { $0.material + " " + $0.reason.rawValue } == one.shown, "\(one.name)")
            #expect(state.due(at: .now, follows: []).isEmpty, "\(one.name)")
        }
    }

    @Test func onceAndNotAgain() throws {
        var state = Noteworthy()
        let added = MaterialChange(sequence: 1, material: "a", kind: .added, revision: "1", at: 1)
        func find(_ id: String) -> Noteworthy.Candidate? { .init(id: id, local: id, title: "甲", revision: "1", origin: nil, topics: ["电网"]) }
        state.take([added], find: find)
        let item = try #require(state.due(at: .now, follows: ["电网"]).first)
        state.postpone(item.id, until: .now.addingTimeInterval(60))
        #expect(state.due(at: .now, follows: ["电网"]).isEmpty)
        #expect(state.due(at: .now.addingTimeInterval(61), follows: ["电网"]).count == 1)
        state.finish(item.id)
        state = try JSONDecoder().decode(Noteworthy.self, from: JSONEncoder().encode(state))
        state.take([added], find: find)
        #expect(state.due(at: .now.addingTimeInterval(120), follows: ["电网"]).isEmpty)
        // Material that research may not use is not pointed out.
        state.take([.init(sequence: 2, material: "b", kind: .added, revision: "2", at: 2)]) { _ in nil }
        #expect(state.items.isEmpty)
    }
}

struct ResearchTaskTests {
    private struct Contract: Decodable {
        struct Case: Decodable {
            let name: String, space, member, revision: String?, health: MaterialHealth?, permission: MaterialPermission?, place: ResearchTask.Place?
            let missing, consent, usesCloudModel: Bool?, now: Int64?, refusal: ResearchTask.Refusal?
        }
        let kinds, places, states, refusals: [String], task: ResearchTask, progress: ResearchProgress, cases: [Case]
    }

    @Test func cases() throws {
        let contract = try contract(Contract.self, "research-task.json"), task = contract.task
        #expect(contract.kinds == ResearchTask.Kind.allCases.map(\.rawValue) && contract.places == ResearchTask.Place.allCases.map(\.rawValue))
        #expect(contract.states == ResearchProgress.State.allCases.map(\.rawValue) && contract.refusals == ResearchTask.Refusal.allCases.map(\.rawValue))
        for one in contract.cases {
            let asked = ResearchTask(id: task.id, kind: task.kind, question: task.question, place: one.place ?? task.place, scope: task.scope,
                                     consent: one.consent == false ? nil : task.consent)
            let material = Material(id: "a", local: "a", title: "甲", kind: "剪藏", materialClass: nil, paths: [], permission: one.permission ?? .cloudModel,
                                    health: one.health ?? .normal, revision: one.revision ?? "r1")
            #expect(asked.refusal(space: one.space ?? "s", member: one.member ?? "m", library: one.missing == true ? [:] : ["a": material],
                                  usesCloudModel: one.usesCloudModel ?? true, at: one.now ?? 1000) == one.refusal, "\(one.name)")
        }
    }

    @Test func anOlderReportIsPassedOver() throws {
        let first = try contract(Contract.self, "research-task.json").progress
        func report(_ number: Int, _ state: ResearchProgress.State) -> ResearchProgress {
            .init(task: first.task, number: number, state: state, done: 1, all: 4, spent: 0, refusal: nil, result: nil, at: 0)
        }
        #expect(first.follows(nil) && !first.follows(report(3, .running)) && report(3, .finished).follows(first) && !report(4, .running).follows(report(3, .finished)))
    }
}
