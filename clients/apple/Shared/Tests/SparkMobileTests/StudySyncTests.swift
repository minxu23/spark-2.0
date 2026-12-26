import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// Research projects of the phone and of the person's Mac, kept alike.
@MainActor @Suite final class StudySyncTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-studies-" + UUID().uuidString)
    private let mac = FakeMac()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func session() throws -> MobileSession {
        let route = try ServiceRoute(addresses: [URL(string: "https://synthetic.local:18764")!], certificate: FakeService.certificate)
        let session = MobileSession(store: MemoryStore(), library: LocalLibrary(root), mac: MemoryStore(.init(service: .personal, route: route, token: "phone")), send: mac.send,
                                    pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.openLibrary()
        return session
    }

    private func project(_ session: MobileSession) async throws -> ResearchFile {
        let research = try #require(session.research)
        await research.load()
        let id = try #require(await research.create(name: "项目", kind: "security").id)
        let file = research.file(id)
        await file.load()
        #expect(await file.addJudgement("需求会继续增长", next: "2999-01-01") == nil)
        return file
    }

    private func sync(_ session: MobileSession) async throws {
        let sync = try #require(session.mac)
        await sync.run()
        #expect(sync.problem == nil)
    }

    private func onMac(_ id: String) async throws -> InvestmentProject {
        let lines = try #require(await mac.studies?[id])
        let commits = try lines.map { try JSONDecoder().decode(InvestmentCommit.self, from: Data($0.utf8)) }
        return try #require(InvestmentProject(id: id, commits: commits))
    }

    private func thesisID(_ file: ResearchFile) throws -> String { try #require(file.contents?.judgements.first).id }

    /// The judgements of a project of the Mac, as it has them.
    private func statements(_ id: String) async throws -> [String] {
        let lines = try #require(await mac.studies?[id])
        let ids = try lines.flatMap { try JSONDecoder().decode(InvestmentCommit.self, from: Data($0.utf8)).items.compactMap(\.record) }
            .filter { $0.type == "thesis" }.map(\.id)
        let project = try await onMac(id)
        return Set(ids).compactMap { project.record("thesis", $0)?.text("statement") }
    }

    /// The same judgement, written anew on the Mac.
    private func rewriteOnMac(_ id: String, _ judgement: String, _ statement: String) async throws {
        let project = try await onMac(id), now = Int(Date().timeIntervalSince1970)
        let thesis = try #require(project.record("thesis", judgement))
        let data = try #require(thesis.data).setting("statement", .text(statement)).setting("reason", "在 Mac 上改")
        let records = try project.stage([.init("thesis", thesis.id, base: thesis.rev, data)], author: "local", members: ["local"], now: now) { _ in nil }
        let line = String(decoding: try JSONEncoder().encode(InvestmentCommit(at: now, items: records.map { .init(record: $0) })), as: UTF8.self)
        await mac.set { $0.studies?[id, default: []].append(line) }
    }

    @Test func aProjectOfThePhoneReachesTheMacOnce() async throws {
        await mac.set { $0.studies = [:] }
        let session = try session(), file = try await project(session)
        try await sync(session)
        #expect(try await statements(file.id) == ["需求会继续增长"])
        await mac.clear()
        try await sync(session)
        #expect(await mac.asked == ["pair_status", "library", "research"])
    }

    @Test func anOlderSparkOnTheMacLeavesTheProjectsAlone() async throws {
        let session = try session(), file = try await project(session)
        try await sync(session)
        await file.load()
        #expect(file.contents?.judgements.count == 1)
        // Updated meanwhile, it gets them.
        await mac.set { $0.studies = [:] }
        try await sync(session)
        #expect(await mac.studies?[file.id]?.isEmpty == false)
    }

    @Test func whatBrokeOffIsFinishedNextTime() async throws {
        await mac.set { ($0.studies, $0.puts) = ([:], 0) }
        let session = try session(), file = try await project(session)
        await session.mac?.run()
        #expect(await mac.studies?[file.id] == nil)
        await mac.set { $0.puts = .max }
        try await sync(session)
        let lines = try #require(await mac.studies?[file.id])
        #expect(Set(lines).count == lines.count && lines.count == 2)
    }

    @Test func whatBothChangedIsKeptTwiceUntilThePersonChooses() async throws {
        await mac.set { $0.studies = [:] }
        let session = try session(), file = try await project(session)
        try await sync(session)
        await file.load()
        try await rewriteOnMac(file.id, try thesisID(file), "Mac 上的说法")
        await file.load()
        let thesis = try #require(file.contents?.judgements.first)
        #expect(await file.review(thesis, status: "pending", next: "2999-01-01", reason: "在手机上改") == nil)
        try await sync(session)
        await file.load()
        let clash = try #require(file.contents?.clashes.first)
        #expect(clash.versions.count == 2)
        #expect(try await onMac(file.id).conflicts.count == 1)
        let chosen = try #require(clash.versions.first { $0.text("statement") == "Mac 上的说法" })
        #expect(await file.settle(chosen, of: clash) == nil)
        #expect(file.contents?.clashes.isEmpty == true)
        try await sync(session)
        let settled = try await onMac(file.id)
        #expect(settled.conflicts.isEmpty && settled.record("thesis", thesis.id)?.text("statement") == "Mac 上的说法")
    }

    @Test func aChangeThatTheOtherSideOvertookIsStillOffered() async throws {
        await mac.set { $0.studies = [:] }
        let session = try session(), file = try await project(session)
        try await sync(session)
        await file.load()
        let id = try thesisID(file)
        try await rewriteOnMac(file.id, id, "Mac 第一次改")
        try await rewriteOnMac(file.id, id, "Mac 第二次改")
        let thesis = try #require(file.contents?.judgements.first)
        #expect(await file.review(thesis, status: "pending", next: "2999-01-01", reason: "在手机上改") == nil)
        try await sync(session)
        await file.load()
        let clash = try #require(file.contents?.clashes.first)
        let over = try #require(clash.overtaken)
        #expect(over.current.text("statement") == "Mac 第二次改" && over.lost.text("reason") == "在手机上改" && !over.lostOnMac)
        // Still there after another round, until the person chooses.
        try await sync(session)
        await file.load()
        #expect(file.contents?.clashes.count == 1)
        #expect(await file.settle(over.lost, of: clash) == nil)
        #expect(file.contents?.clashes.isEmpty == true)
        try await sync(session)
        #expect(try await statements(file.id) == ["需求会继续增长"])
    }

    @Test func aProjectTakenAwayOnTheMacIsNotPutBack() async throws {
        await mac.set { $0.studies = [:] }
        let session = try session(), file = try await project(session)
        try await sync(session)
        await mac.set { $0.studies = [:] }
        try await sync(session)
        #expect(await mac.studies?.isEmpty == true)
        await file.load()
        #expect(file.contents?.judgements.count == 1)
    }

    @Test func aProjectOfTheMacArrivesAndItsChangesGoBack() async throws {
        let info = InvestmentInfo(kind: "security", lead: "local", seq: 1, data: ["name": "Mac 项目", "timezone": "UTC"])
        let line = String(decoding: try JSONEncoder().encode(InvestmentCommit(at: 1, items: [.init(project: info)])), as: UTF8.self)
        await mac.set { $0.studies = ["abc": [line]] }
        let session = try session()
        try await sync(session)
        let research = try #require(session.research)
        await research.load()
        #expect(research.projects?.map(\.name) == ["Mac 项目"])
        let file = research.file(PhoneResearch.name(ofMac: "abc"))
        await file.load()
        #expect(await file.addJudgement("手机上添的判断", next: nil) == nil)
        try await sync(session)
        #expect(await mac.studies?.keys.sorted() == ["abc"])
        #expect(try await statements("abc") == ["手机上添的判断"])
    }
}
