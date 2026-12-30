import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor struct StudyCitationTests {
    private func setup(_ root: URL) async throws -> (LocalLibrary, MobileSession, Episodes, ReaderPage, Episodes.CitationAccess) {
        let library = LocalLibrary(root)
        let session = MobileSession(store: MemoryStore(), library: library, keys: Keys(), askModel: { _ in
            Issue.record("Local verification must never call a model")
            throw URLError(.notConnectedToInternet)
        }, send: { _, _, _ in
            Issue.record("Local verification must never contact a service")
            throw URLError(.notConnectedToInternet)
        })
        session.openLibrary()
        session.showsLocal = true
        let local = try #require(session.current)
        _ = await until { local.revision > 0 }
        let episodes = try #require(session.episodes)
        let page = local.page(kind: .doc, id: "article", title: "原文", updated: 1)
        await page.read()
        let access = try #require(episodes.citationAccess)
        return (library, session, episodes, page, access)
    }

    private func seed(_ root: URL, body: String) async throws {
        let library = LocalLibrary(root)
        try await library.create(.init(id: "article", title: "原文", rev: 1, created: 1, updated: 1, category: "剪藏"),
                                 body: body, files: [])
    }

    private func topic(_ episodes: Episodes, plan: String = "") throws -> StudyCitationTarget {
        var frame = ResearchDialogue()
        frame.question = "同名主题"
        frame.plan = plan
        return .draft(try episodes.saveStudyFrame(frame))
    }

    @Test func exactSecondOccurrenceSurvivesRelaunchWithoutEnteringDiscussion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed(root, body: "重复**引文**。\n\n中间段。\n\n重复**引文**。")
        let (_, session, episodes, page, access) = try await setup(root)
        defer { withExtendedLifetime(session) {} }
        let discussion = episodes.discussion(.library)
        discussion.draft = "保留我的问题"
        let target = try topic(episodes), other = try topic(episodes, plan: "另一项")
        let block = try #require(page.current.last)
        let ref = try await episodes.citation(on: page, revision: 1, section: .body, paragraph: 2,
                                              block: block.id, access: access)
        for _ in 0..<2 { try await episodes.addCitation(ref, from: page, to: target, access: access) }
        #expect(try await episodes.citations(for: target, access: access) == [ref])
        #expect(try await episodes.citations(for: other, access: access).isEmpty)
        #expect((try? await episodes.openCitation(ref, in: other, access: access)) == nil)
        #expect(discussion.draft == "保留我的问题")
        let stored = try JSONEncoder().encode(ref)
        #expect(!String(decoding: stored, as: UTF8.self).contains("重复"))
        let (_, second, restored, _, next) = try await setup(root)
        defer { withExtendedLifetime(second) {} }
        let reopened = try await restored.openCitation(ref, in: target, access: next)
        #expect(reopened.takeGoal() == ReaderPage.Stand(.body, block.id))
        #expect(reopened.words(of: ref.paragraph, in: ref.section) == "重复引文。")
        #expect((try? await restored.openCitation(ref, in: target, access: access)) == nil)
        session.showService()
        #expect((try? await episodes.openCitation(ref, in: target, access: access)) == nil)
    }

    @Test func rejectChangedBodyRevocationAndStalePreview() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed(root, body: "## 小结\n\n摘要原句。\n\n## 原文\n\n后文。")
        let (library, session, episodes, page, access) = try await setup(root)
        defer { withExtendedLifetime(session) {} }
        let target = try topic(episodes)
        let block = try #require(page.current.first(where: { $0.paragraph == 1 }))
        let ref = try await episodes.citation(on: page, revision: 1, section: .body, paragraph: 1,
                                              block: block.id, access: access)
        #expect(ref.summary)
        #expect((try? await episodes.citation(on: page, revision: 1, section: .body, paragraph: 0,
                                              block: block.id, access: access)) == nil)
        try await episodes.addCitation(ref, from: page, to: target, access: access)
        #expect(try await episodes.reviewCitations(for: target, access: access).first?.title == "原文")
        try await library.setArchived("article", true)
        let rejected = try await episodes.reviewCitations(for: target, access: access)
        #expect(rejected.count == 1 && rejected.first?.title == nil)
        #expect((try? await episodes.openCitation(ref, in: target, access: access)) == nil)
        try await library.setArchived("article", false)
        var item = try #require(try await library.entry("article"))
        item.origin = "different-account"
        try await library.save(item)
        #expect((try? await episodes.openCitation(ref, in: target, access: access)) == nil)
        item.origin = nil
        try await library.save(item)
        let file = root.appending(path: "Documents/article/body-1.md")
        try Data("## 小结\n\n摘要原句。\n\n## 原文\n\n改写后文。".utf8).write(to: file)
        #expect((try? await episodes.openCitation(ref, in: target, access: access)) == nil)
        item.rev = 2
        try Data("## 小结\n\n摘要原句。\n\n## 原文\n\n后文。".utf8).write(to: root.appending(path: "Documents/article/body-2.md"))
        try await library.save(item)
        #expect((try? await episodes.openCitation(ref, in: target, access: access)) == nil)
        let other = try topic(episodes, plan: "另存")
        await #expect(throws: LocalLibrary.Problem.missing) {
            try await episodes.addCitation(ref, from: page, to: other, access: access)
        }
        #expect(try await episodes.citations(for: other, access: access).isEmpty)
    }

    @Test func signedReportRemainsUnmodifiedAndMustStillBeReadable() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed(root, body: "引用的另一份材料。")
        let (library, session, episodes, page, access) = try await setup(root)
        defer { withExtendedLifetime(session) {} }
        let text = "原有证据。"
        try await library.create(.init(id: "input", title: "证据", rev: 1, created: 1, updated: 1), body: text, files: [])
        let claim = ResearchArchive.Claim(id: "C1", chapter: "", paragraph: "【事实】原有证据 [E1]", pending: false)
        let corpus = try ResearchCorpus([.init(title: "证据", paragraphs: [text])])
        let evidence = try ResearchEvidence(corpus: corpus, sources: [.init(id: "input", carrier: nil, paragraphs: [text])],
                                            claims: [claim])
        var report = ResearchArchive(question: "核对", markdown: "原稿", claims: [claim], baseline: [],
                                     inputs: .init(ids: ["input"], references: [], chapters: 1, separate: false, parent: nil),
                                     evidence: evidence)
        report.excerpts = [.init(title: "证据", revision: 1, paragraphs: [text])]
        let archives = root.appending(path: "Brain/Archives")
        try report.save(in: archives)
        let file = archives.appending(path: report.id.uuidString + ".json")
        let before = try Data(contentsOf: file)
        let block = try #require(page.current.first)
        let ref = try await episodes.citation(on: page, revision: 1, section: .body, paragraph: 0,
                                              block: block.id, access: access)
        try await episodes.addCitation(ref, from: page, to: .report(report), access: access)
        #expect(try Data(contentsOf: file) == before)
        let opened = try await episodes.openCitation(ref, in: .report(report), access: access)
        #expect(opened === page)
        try await library.setArchived("input", true)
        #expect((try? await episodes.openCitation(ref, in: .report(report), access: access)) == nil)
    }
}
