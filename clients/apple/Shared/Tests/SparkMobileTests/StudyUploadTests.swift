import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// What goes up when a project of the phone is put on a service.
@MainActor @Suite final class StudyUploadTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-upload-" + UUID().uuidString)
    private let service = FakeService()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    @Test func theWritesAreLaidDownOnceAndLeaveOutWhatIsGone() async throws {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.showLibrary()
        let research = try #require(session.research)
        await research.load()
        let id = try #require(await research.create(name: "项目", kind: "security").id)
        let file = research.file(id)
        await file.load()
        #expect(await file.addJudgement("需求会继续增长", next: "2999-01-01") == nil)
        var thesis = try #require(file.contents?.judgements.first)
        #expect(await file.review(thesis, status: "pending", next: "2999-01-01", reason: "看过了") == nil)
        #expect(await file.addTask("核对产能", due: nil) == nil)
        thesis = try #require(file.contents?.judgements.first)

        let store = try #require(session.library?.studies)
        let first = try await store.upload(id, to: "team")
        #expect(first.name == "项目" && first.kind == "security" && first.sent == 0 && first.project == nil)
        let changes = first.writes.flatMap(\.changes)
        #expect(changes.map(\.type) == ["thesis", "thesis", "task"] && changes.map(\.base) == [0, 1, 0])
        #expect(Set(first.writes.map(\.request)).count == first.writes.count)
        // What is written afterwards doesn't change what was laid down.
        #expect(await file.addTask("又一条", due: nil) == nil)
        let again = try await store.upload(id, to: "team")
        #expect(again.writes.map(\.request) == first.writes.map(\.request))
        #expect(await store.uploaded(id, to: "team") == nil)
    }

    @Test func whatTheServiceRefusesDoesNotGoUp() async throws {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.showLibrary()
        let research = try #require(session.research)
        await research.load()
        let id = try #require(await research.create(name: "项目", kind: "security").id)
        let file = research.file(id)
        await file.load()
        #expect(await file.addJudgement("判断", next: nil) == nil)
        // A diary is stamped with what stood then, and the Mac can add a condition after a sync.
        #expect(await file.addDiary("日记", action: "follow") == nil)
        let writer = try #require(session.local).writer
        let condition = ResearchChange(type: "condition", data: ["text": "条件", "kind": "manual", "purpose": "refute", "owner": "local"])
        try await writer.writeResearch(id, request: UUID().uuidString.lowercased(), changes: [condition])
        await file.load()
        let thesis = try #require(file.contents?.judgements.first)
        let data = try #require(thesis.data).setting("conditions", .list([.text(condition.id)])).setting("reason", "挂上条件")
        try await writer.writeResearch(id, request: UUID().uuidString.lowercased(), changes: [ResearchChange(type: "thesis", id: thesis.id, base: thesis.rev, data: data)])

        // A page can come without a title.
        let evidence = ResearchChange(type: "evidence", data: ["material": "m1", "position": ["section": "body", "paragraph": 0], "nature": "third"])
        try await writer.writeResearch(id, request: UUID().uuidString.lowercased(), changes: [evidence], material: ["id": "m1", "title": "", "text": "正文。", "summary": ""])

        let store = try #require(session.library?.studies)
        let writes = try await store.upload(id, to: "team").writes, changes = writes.flatMap(\.changes)
        #expect(changes.map(\.type) == ["thesis", "decision", "thesis", "evidence"])
        #expect(writes.compactMap(\.material).map { $0["title"]?.string } == ["未命名"])
        #expect(changes.allSatisfy { $0.data["snapshot"] == nil && $0.data["conditions"] == nil })
    }
}
