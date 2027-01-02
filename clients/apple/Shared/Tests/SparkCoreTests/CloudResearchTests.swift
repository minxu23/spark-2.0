import Foundation
import Testing
@testable import SparkCore

@MainActor struct CloudResearchTests {
    private struct Contract: Decodable {
        struct Entry: Decodable {
            struct Case: Decodable { let name: String, capability: CloudResearchCapability?, entry: CloudResearchEntry }
            let reasons: [String], cases: [Case]
        }
        let phoneMaterials: Int, entry: Entry, prepared: CloudResearchOffer, listed: CloudResearchTask, found: CloudResearchFindings
    }
    private func read() throws -> Contract { try contract(Contract.self, "research-task.json") }

    @Test func theEntranceSaysWhyItIsClosed() throws {
        let contract = try read()
        for one in contract.entry.cases {
            let entry = CloudResearchEntry(one.capability)
            #expect(entry == one.entry, "\(one.name)")
            #expect((entry.words == nil) == (entry == .ready), "\(one.name)")
        }
        #expect(contract.entry.reasons.allSatisfy { CloudResearchEntry(rawValue: $0)?.words != nil })
        #expect(CloudResearch.phoneMaterials == contract.phoneMaterials)
    }

    @Test func samplesOfTheService() throws {
        let contract = try read()
        #expect(contract.prepared.usable == [.init(material: "a", revision: "r1")] && contract.prepared.canStart && !contract.prepared.takesLonger)
        #expect(contract.listed.words == "正在研究，已完成1/4" && contract.listed.isOpen && contract.listed.limit == 1_000_000 && contract.listed.spending == "已花和预留0.12美元")
        let item = try #require(contract.found.items.first)
        #expect(item.target?.id == "n" && item.words == "提到“星图”" && item.related == nil)
        #expect(CloudResearch.dollars(420_001) == "0.43美元" && CloudResearch.dollars(3_000_000) == "3美元" && CloudResearch.dollars(0) == "0美元")
    }

    /// Answers from memory, and remembers what was started.
    private actor Service: CloudResearchService {
        var version = 2, reason = "", most: Int64 = 420_000, revision = "r1"
        var loses = false, refuses: ReadingProblem?
        private(set) var started = [UUID: ResearchTask](), sent = [ResearchTask](), models = [String?]()
        /// Runs while the list is on its way.
        var during: (@Sendable () async -> Void)?
        func set(_ change: @Sendable (isolated Service) -> Void) { change(self) }

        private func made<T: Decodable>(_ value: [String: Any]) throws -> T { try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value)) }
        func researchState() throws -> CloudResearchState {
            try made(["workspace": "s", "member": "m", "service": "cloud", "research": version == 0 ? NSNull() :
                ["version": version, "topic": reason.isEmpty, "tracking": ["", "model", "price"].contains(reason), "reason": reason, "trackingModel": "", "daily": 3_000_000, "materials": 50] as [String: Any]])
        }
        func researchTasks() async throws -> [CloudResearchTask] {
            let started = started
            if let during { self.during = nil; await during() }
            return try started.values.map { try made(["task": $0.id.uuidString, "number": 1, "state": "waiting", "done": 0, "all": 0, "spent": 0, "at": 1,
                                                "kind": $0.kind.rawValue, "question": $0.question, "materials": $0.scope.materials.count, "limit": $0.consent?.limit ?? 0]) }
        }
        func prepareResearch(_ materials: [String], question: String) throws -> CloudResearchOffer {
            if let refuses { throw refuses }
            return try made(["materials": materials.map { ["material": $0, "revision": revision, "usable": $0 != "shared"] as [String: Any] }, "most": most, "parts": 2,
                             "skipped": 0, "left": 3_000_000, "model": ["provider": "openrouter", "name": "m"]])
        }
        func startResearch(_ task: ResearchTask, model: CloudResearchCapability.Model?) throws -> ResearchProgress {
            sent.append(task)
            models.append(model?.name)
            if let refuses { throw refuses }
            started[task.id] = task
            if loses { throw ReadingProblem.lost }
            return .init(task: task.id, number: 1, state: .waiting, done: 0, all: 0, spent: 0, refusal: nil, result: nil, at: 1)
        }
        func stopResearch(_ id: UUID) throws -> ResearchProgress { .init(task: id, number: 2, state: .finished, done: 0, all: 0, spent: 0, refusal: nil, result: nil, at: 2) }
        func researchFindings(_ id: UUID, after: Int) throws -> CloudResearchFindings {
            try made(["items": [["sequence": after + 1, "material": "n", "title": "甲", "reason": "added", "word": "星图", "at": 1]], "next": after + 1, "hasMore": after == 0, "waiting": 0, "missed": 2])
        }
        func researchShelf(query: String, after: String) throws -> ShelfPage { ShelfPage(items: [], next: nil) }
    }

    private func item(_ id: String, _ kind: ResourceKind = .doc) -> ShelfItem { ShelfItem(kind: kind, id: id, title: id, rev: 1, updated: 1) }
    private func ready(_ service: Service, isPhone: Bool = false) async -> CloudResearch {
        let model = CloudResearch(service, isPhone: isPhone, now: { Date(timeIntervalSince1970: 1000) })
        await model.load()
        model.question = " 合成问题 "
        model.toggle(item("a")); model.toggle(item("b", .job)); model.toggle(item("shared"))
        return model
    }

    @Test func nothingStartsBeforeThePriceWasSeen() async throws {
        let service = Service(), model = await ready(service)
        #expect(model.canPrepare)
        #expect(await !model.start())
        await model.prepare()
        #expect(model.offer?.most == 420_000 && model.left.map(\.id) == ["shared"])
        // Any change asks again.
        model.question = "合成问题二"
        #expect(model.offer == nil)
        #expect(await !model.start())
        await model.prepare()
        #expect(await model.start())
        let task = try #require(await service.sent.first)
        #expect(await service.sent.count == 1)
        #expect(task.place == .cloud && task.scope == .init(space: "s", member: "m", materials: [.init(material: "a", revision: "r1"), .init(material: "job:b", revision: "r1")]))
        #expect(task.consent == .init(usesCloudModel: true, limit: 420_000, until: 1000 + 30 * 86_400) && task.question == "合成问题二")
        #expect(model.question.isEmpty && model.picked.isEmpty && model.tasks?.count == 1)
    }

    @Test func whatChangedMeanwhileIsAskedAgain() async {
        let service = Service(), model = await ready(service)
        await model.prepare()
        await service.set { $0.most = 500_000 }
        #expect(await !model.start())
        #expect(await service.sent.isEmpty)
        #expect(model.offer?.most == 500_000 && model.note != nil)
        #expect(await model.start())
        #expect(await service.sent.first?.consent?.limit == 500_000)
    }

    @Test func aLostAnswerStartsNothingTwice() async {
        let service = Service(), model = await ready(service)
        await model.prepare()
        await service.set { $0.loses = true }
        #expect(await !model.start())
        #expect(model.uncertain != nil && !model.canPrepare)
        // Too many requests says nothing about the first one.
        await service.set { $0.refuses = .refused(status: 429, reason: "rate_limit") }
        #expect(await !model.start())
        #expect(model.uncertain != nil)
        await service.set { ($0.loses, $0.refuses) = (false, nil) }
        #expect(await model.start())
        #expect(model.uncertain == nil)
        #expect(Set(await service.sent.map(\.id)).count == 1)
        #expect(await service.models == ["m", "m", "m"])
        #expect(await service.started.count == 1)
    }

    @Test func aRefusalLetsThePersonChange() async {
        let service = Service(), model = await ready(service)
        await model.prepare()
        await service.set { $0.refuses = .refused(status: 413, reason: "too_large") }
        #expect(await !model.start())
        #expect(model.note?.contains("40万字") == true && model.uncertain == nil && model.canPrepare && !model.busy)
    }

    @Test func aPhoneTakesTenAndNamesTheOthers() async {
        let service = Service(), model = CloudResearch(service, isPhone: true)
        await model.load()
        for number in 0..<10 { #expect(model.toggle(item("\(number)"))) }
        #expect(!model.toggle(item("10")) && model.picked.count == 10 && model.tooMany.contains("iPad或Mac"))
        model.isPhone = false
        #expect(model.toggle(item("10")) && !model.tooMany.contains("iPad"))
        model.question = "问题"
        model.isPhone = true
        #expect(!model.canPrepare)
    }

    @Test func trackingNeedsNoModel() async throws {
        let service = Service()
        await service.set { $0.reason = "model" }
        let model = CloudResearch(service, isPhone: true, now: { Date(timeIntervalSince1970: 1000) })
        await model.load()
        #expect(model.entry == .model && model.canBegin && model.kind == .tracking)
        model.question = "星图、 云帆\n星图，一"
        #expect(model.names == ["星图", "云帆"])
        #expect(await model.start())
        let task = try #require(await service.sent.first)
        #expect(task.kind == .tracking && task.question == "星图\n云帆" && task.consent == .init(usesCloudModel: false, limit: 0, until: 1000 + 365 * 86_400))
        let found = try await model.findings(task.id)
        #expect(found.items.map(\.sequence) == [2, 1] && found.note(smallModel: true)?.contains("2篇") == true && found.note(smallModel: false)?.hasPrefix("只按名称") == true)
    }

    @Test func aClosedServiceOffersNothing() async {
        for (version, reason) in [(0, ""), (1, ""), (2, "off"), (2, "role"), (2, "account")] {
            let service = Service()
            await service.set { ($0.version, $0.reason) = (version, reason) }
            let model = CloudResearch(service, isPhone: false)
            await model.load()
            #expect(!model.canBegin && model.entry?.words != nil && model.problem == nil)
        }
    }

    @Test func aListThatIsOnItsWayHidesNothing() async throws {
        let service = Service(), model = await ready(service)
        await model.prepare()
        await service.set { $0.during = { _ = await model.start() } }
        await model.load()
        #expect(model.tasks?.count == 1)
        let task = try #require(model.tasks?.first)
        await service.set { $0.during = { await model.stop(task) } }
        await model.load()
        #expect(model.tasks?.first?.words == "已停止")
    }

    @Test func stoppingShowsAtOnce() async throws {
        let service = Service(), model = await ready(service)
        await model.prepare()
        #expect(await model.start())
        let task = try #require(model.tasks?.first)
        #expect(task.isOpen && task.words == "等待开始" && model.isWatching)
        await model.stop(task)
        #expect(model.tasks?.first?.words == "已停止" && !model.isWatching && model.stopping.isEmpty)
    }
}
