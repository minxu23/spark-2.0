import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor struct StudyDecisionIsolationTests {
    private func report(in library: LocalLibrary) async throws -> ResearchArchive {
        let body = "输入材料。"
        let item = LocalLibrary.Entry(id: "input", title: "原始证据", rev: 1, created: 1, updated: 1, category: "剪藏")
        try await library.create(item, body: body, files: [])
        let claim = ResearchArchive.Claim(id: "C1", chapter: "", paragraph: "【事实】输入材料 [E1]", pending: false)
        let corpus = try ResearchCorpus([.init(title: item.title, paragraphs: [body])])
        let evidence = try ResearchEvidence(corpus: corpus, sources: [.init(id: item.id, carrier: nil, paragraphs: [body])],
                                            claims: [claim])
        var archive = ResearchArchive(question: "核查", markdown: "报告正文", claims: [claim], baseline: [],
                                      inputs: .init(ids: [item.id], references: [], chapters: 1, separate: false, parent: nil),
                                      evidence: evidence)
        archive.excerpts = [.init(title: item.title, revision: 1, paragraphs: [body])]
        try archive.save(in: library.root.appending(path: "Brain/Archives"))
        return archive
    }

    /// FakeService is in-memory. Both members deliberately share one phone library and archive.
    private func pair(_ member: String, service: FakeService, session: MobileSession) async throws -> Episodes.CitationAccess {
        let old = session.connection?.id
        let revision = session.local?.revision ?? 0
        await service.set { server in
            server.state = "allowed"
            server.abilities["member"] = member
        }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成测试", remember: false)
        try #require(await until {
            session.connection?.info.member == member && session.connection?.id != old &&
                (session.local?.revision ?? 0) > revision
        })
        return try #require(session.episodes?.citationAccess)
    }

    @Test func sameArchiveDifferentMembersAndStaleGeneration() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        let archive = try await report(in: library)
        let service = FakeService()
        let session = MobileSession(store: MemoryStore(), library: library, readPage: { _ in throw URLError(.notConnectedToInternet) },
                                    keys: Keys(), askModel: { _ in throw URLError(.notConnectedToInternet) },
                                    send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        let episodes = try #require(session.episodes)
        let a = try await pair("alice", service: service, session: session)
        let first = try await episodes.recordDecision(archive, claim: "C1", action: .revise, text: "甲的结论",
                                                      reason: "甲的理由", after: nil, citations: [1], access: a)
        let page = try #require(session.local?.page(kind: .doc, id: "input", title: "原始证据", updated: 1))
        await page.read()
        let block = try #require(page.current.first)
        let ref = try await episodes.citation(on: page, revision: 1, section: .body, paragraph: 0, block: block.id, access: a)
        try await episodes.addCitation(ref, from: page, to: .report(archive), access: a)

        let b = try await pair("bob", service: service, session: session)
        #expect(a.scope != b.scope)
        #expect(try await episodes.studyDecisions(archive).isEmpty)
        #expect(try await episodes.citations(for: .report(archive), access: b).isEmpty)
        #expect((try? await episodes.openCitation(ref, in: .report(archive), access: b)) == nil)
        await #expect(throws: LocalLibrary.Problem.missing) {
            _ = try await episodes.recordDecision(archive, claim: "C1", action: .keep, text: "", reason: "旧窗口", after: nil, access: a)
        }
        let second = try await episodes.recordDecision(archive, claim: "C1", action: .keep, text: "", reason: "乙的理由", after: nil, access: b)
        #expect(second.map(\.reason) == ["乙的理由"])

        let again = try await pair("alice", service: service, session: session)
        #expect(again.scope == a.scope && again != a)
        #expect(try await episodes.studyDecisions(archive) == first)
        #expect(try await episodes.citations(for: .report(archive), access: again) == [ref])
        await #expect(throws: LocalLibrary.Problem.missing) {
            _ = try await episodes.recordDecision(archive, claim: "C1", action: .valid, text: "", reason: "",
                                                  after: first.last?.id, access: a)
        }
        #expect(try await episodes.studyDecisions(archive) == first)
    }

    @Test func legacyIsUntouchedAndMismatchedOwnerFailsClosed() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        let archive = try await report(in: library)
        let session = MobileSession(store: MemoryStore(), library: library, keys: Keys(), send: { _, _, _ in
            throw URLError(.notConnectedToInternet)
        })
        defer { withExtendedLifetime(session) {} }
        session.openLibrary()
        session.showsLocal = true
        try #require(await until { (session.local?.revision ?? 0) > 0 })
        let episodes = try #require(session.episodes)
        let directory = root.appending(path: "Brain/Decisions")
        let legacy = directory.appending(path: archive.id.uuidString + ".json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        struct OldFile: Encodable {
            let archive: UUID
            let signature: String
            let entries: [StudyDecision]
        }
        let old = StudyDecision(id: UUID(), date: .now, claim: "C1", action: .revise, text: "未知归属", reason: "旧记录", due: nil)
        let legacyData = try JSONEncoder().encode(OldFile(archive: archive.id, signature: try await library.checkedStudySignature(archive),
                                                           entries: [old]))
        try legacyData.write(to: legacy)
        #expect(try await episodes.studyDecisions(archive).isEmpty)
        let records = try await episodes.recordDecision(archive, claim: "C1", action: .keep, text: "", reason: "新记录", after: nil)
        #expect(records.map(\.reason) == ["新记录"])
        #expect(try Data(contentsOf: legacy) == legacyData)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let scoped = try #require(files.first { $0.lastPathComponent != legacy.lastPathComponent })
        var payload = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: scoped)) as? [String: Any])
        payload["scope"] = "a-different-account"
        let invalid = try JSONSerialization.data(withJSONObject: payload)
        try invalid.write(to: scoped)
        await #expect(throws: LocalLibrary.Problem.disk) { _ = try await episodes.studyDecisions(archive) }
        await #expect(throws: LocalLibrary.Problem.disk) {
            _ = try await episodes.recordDecision(archive, claim: "C1", action: .valid, text: "", reason: "", after: records.last?.id)
        }
        #expect(try Data(contentsOf: scoped) == invalid)
        #expect(try Data(contentsOf: legacy) == legacyData)
    }
}
