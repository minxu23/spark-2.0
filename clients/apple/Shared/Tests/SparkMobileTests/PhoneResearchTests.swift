import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// Research projects that live on the phone, with no service.
@MainActor @Suite final class PhoneResearchTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-research-" + UUID().uuidString)
    private let service = FakeService()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func alone() async throws -> (MobileSession, Research) {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.showLibrary()
        let research = try #require(session.research)
        await research.load()
        return (session, research)
    }

    private func made(_ research: Research, _ name: String = "项目") async throws -> ResearchFile {
        let answer = await research.create(name: name, kind: "security")
        #expect(answer.problem == nil)
        let file = research.file(try #require(answer.id))
        await file.load()
        return file
    }

    @Test func aProjectIsStartedAndWrittenWithoutAService() async throws {
        let (session, research) = try await alone()
        #expect(session.connection == nil && research.projects == [] && research.places == (true, false))
        let file = try await made(research)
        #expect(research.projects?.map(\.name) == ["项目"] && file.id.hasPrefix(PhoneResearch.prefix))
        #expect(await file.addJudgement("需求会继续增长", next: "2000-01-01") == nil)
        #expect(await file.addTask("核对产能", due: nil) == nil)
        var contents = try #require(file.contents)
        let thesis = try #require(contents.judgements.first)
        #expect(thesis.text("statement") == "需求会继续增长" && contents.isDue(thesis) && file.mayReview(thesis))
        #expect(research.dueCount == 1 && research.lead?.statement == "需求会继续增长")
        #expect(await file.review(thesis, status: "pending", next: "2999-01-01", reason: "看过了") == nil)
        #expect(research.dueCount == 0)
        // The old version may not be written over.
        #expect(await file.review(thesis, status: "pending", next: nil, reason: "迟了") == Research.conflict)
        contents = try #require(file.contents)
        #expect(contents.confirmed?.text("reason") == "看过了" && contents.tasks.count == 1)
    }

    @Test func everyKindOfProjectCanBeStarted() async throws {
        let (_, research) = try await alone()
        for kind in ResearchWords.kinds {
            let answer = await research.create(name: kind.name, kind: kind.id)
            #expect(answer.problem == nil && answer.id != nil)
        }
        #expect(research.projects?.count == ResearchWords.kinds.count)
    }

    @Test func allOfItIsThereAfterSparkStartsAnew() async throws {
        let (_, research) = try await alone()
        let file = try await made(research)
        #expect(await file.addJudgement("判断", next: nil) == nil)
        let (_, again) = try await alone()
        let same = again.file(file.id)
        await same.load()
        #expect(again.projects?.map(\.id) == [file.id] && same.contents?.judgements.map { $0.text("statement") } == ["判断"])
    }

    @Test func aSentenceOfAnArticleStaysAsItStood() async throws {
        let (session, research) = try await alone()
        let inbox = Inbox(folder: InboxFolder(root.appending(path: "Inbox")))
        let id = try #require(inbox.store(title: "报道", text: "第一段。\n\n产能在去年翻了一倍。"))
        #expect(await session.collect(id, from: inbox))
        let library = try #require(session.local)
        await library.shelf.reload()
        let page = library.page(try #require(library.shelf.items.first))
        await page.open()
        let paragraphs = try #require(page.paragraphs[.body])
        let excerpt = ResearchExcerpt(words: "产能在去年翻了一倍。", section: .body, paragraphs: paragraphs, range: (paragraphs.count - 1)...(paragraphs.count - 1), exact: nil)
        let file = try await made(research)
        #expect(await file.addJudgement("产能过剩", next: nil) == nil)
        let thesis = try #require(file.contents?.judgements.first)
        let source = try #require(research.phoneSource(of: page))
        #expect(await file.addEvidence(excerpt, from: source, for: thesis.id, relation: "supports", isTold: false) == nil)
        #expect(await file.addEvidence(excerpt, from: source, for: thesis.id, relation: "supports", isTold: false) == "这一处已经加入过。")
        var proofs = try #require(file.contents?.proofs(of: thesis.id))
        #expect(proofs.count == 1 && proofs[0].relation == "supports")
        #expect(await file.quote(proofs[0]) == "产能在去年翻了一倍。")
        // The article changes or goes. The project keeps the words it quoted.
        #expect(await library.archive([page.item]) == nil)
        await file.load()
        proofs = try #require(file.contents?.proofs(of: thesis.id))
        #expect(await file.quote(proofs[0]) == "产能在去年翻了一倍。")
    }

    @Test func theProjectsOfThePhoneStayWhenTheServiceCannotBeAsked() async throws {
        let (session, research) = try await alone()
        let file = try await made(research)
        await service.set {
            $0.state = "allowed"
            $0.abilities = ["investment": ["available": false, "phone": true]]
            $0.answering = { operation, _ in operation.hasPrefix("investment_") ? .refusal(500, "broken") : nil }
        }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { session.connection != nil })
        await research.load()
        #expect(research.places == (true, true) && research.projects?.map(\.id) == [file.id] && research.problem != nil)
        // It is written on the phone all the same.
        #expect(await file.addJudgement("判断", next: nil) == nil)
    }

    @Test func whatStaysOfAFailedStartIsNoProject() async throws {
        let (_, research) = try await alone()
        try FileManager.default.createDirectory(at: root.appending(path: "Local/研究项目/phone-000000000000"), withIntermediateDirectories: true)
        await research.load()
        #expect(research.projects == [] && research.problem == nil)
    }

    @Test func aBrokenLineIsLeftOutAndTheRestStays() async throws {
        let (_, research) = try await alone()
        let file = try await made(research)
        #expect(await file.addJudgement("判断", next: nil) == nil)
        let log = root.appending(path: "Local/研究项目/\(file.id)/项目.jsonl")
        let handle = try FileHandle(forWritingTo: log)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data("{半行".utf8))
        try handle.close()
        #expect(await file.addJudgement("又一条", next: nil) == nil)
        #expect(file.contents?.judgements.count == 2)
    }
}
