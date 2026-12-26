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
}
