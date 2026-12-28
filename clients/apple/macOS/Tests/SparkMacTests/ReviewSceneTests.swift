import Foundation
import Testing
@testable import SparkMac

@MainActor struct ReviewSceneTests {
    private func article(_ path: String = "Spark/信息/合成材料.md") -> Article {
        var result = Article(id: "fixture", kind: "信息", source: "样例", title: "合成材料",
                             summary: "合成摘要", sections: ["第一个可供核验的合成段落。"])
        result.documents = [.init(path: path, markdown: result.sections[0])]
        return result
    }

    private func scope(_ items: [ReviewScope.Material], generation: UUID, question: String = "样例问题",
                       provider: ModelService = .router, selection: Set<String> = ["fixture"]) -> ReviewScope.Confirmation {
        .init(generation: generation, selection: selection, materials: items, provider: provider,
              planner: "fixture/planner", model: "fixture/model", question: question, previous: nil, history: "")
    }

    @Test func limitsRecalculateAfterRemovingSharedMaterial() {
        let owned = ReviewScope.Material(article(), localLibrary: true)
        let shared = ReviewScope.Material(Article.podcast, localLibrary: false)
        let hidden = ReviewScope.Material(article("Spark/保险箱/样例.md"), localLibrary: true)
        let generation = UUID()
        #expect(shared.permission == .localOnly)
        #expect(hidden.permission == .readOnly)
        #expect(!scope([owned, shared], generation: generation).canSend)
        #expect(!scope([owned, hidden], generation: generation).canSend)
        #expect(scope([owned], generation: generation).canSend)
        #expect(!scope([], generation: generation).canSend)
        #expect(!scope([owned], generation: generation, provider: .local).canSend)
    }

    @Test func changedOrDisallowedScopeDoesNotReachTheTransport() async throws {
        let generation = UUID()
        let source = article()
        let approved = scope([.init(source, localLibrary: true)], generation: generation)
        var edited = source
        edited.sections.append("未经确认新增的段落。")
        let alteredBody = scope([.init(edited, localLibrary: true)], generation: generation)
        let alteredNotes = scope([.init(source, localLibrary: true, excerpts: [.init(text: "刚新增的批注")])],
                                 generation: generation)
        let alteredSelection = scope(approved.materials, generation: generation, selection: ["fixture", "new"])
        let alteredQuestion = scope(approved.materials, generation: generation, question: "另一问题")
        let switchedLibrary = scope(approved.materials, generation: UUID())
        let restricted = scope([.init(Article.podcast, localLibrary: false)], generation: generation)
        var requests = 0

        func request() async -> String {
            requests += 1
            return "合成响应"
        }

        for changed in [alteredBody, alteredNotes, alteredSelection, alteredQuestion, switchedLibrary, restricted] {
            do {
                _ = try await ReviewScope.send(approved, current: { changed }, request: request)
                Issue.record("范围发生变化，却调用了传输替身")
            } catch is LibraryWriter.Failure {}
        }
        #expect(requests == 0)
        let response = try await ReviewScope.send(approved, current: { approved }, request: request)
        #expect(response == "合成响应")
        #expect(requests == 1)
    }

    @Test func followUpRequiresEveryIncludedTurnToStayInScope() throws {
        let parent = ReviewTurn(text: "旧轮", sources: ["older"])
        let child = ReviewTurn(text: "当前轮", sources: ["current"], parent: parent.id)
        let turns = [child, parent]
        #expect(ReviewScope.history(from: child, in: turns, allowed: ["current"]) == nil)
        #expect(ReviewScope.history(from: child, in: [child], allowed: ["current", "older"]) == nil)
        #expect(ReviewScope.history(from: child, in: turns, allowed: ["current", "older"]) == "旧轮\n\n当前轮")
    }

    @Test func retryDropsOnlyAssistantRefusalAndRechecksAccess() async throws {
        let question = "这个我做不了，请帮我查。"
        let normal = ReviewTurn(text: "最初问题\n\n已有资料 [1]", sources: ["fixture"], question: "最初问题")
        let refusal = ReviewTurn(text: question + "\n\n 这个我做不了。旧权限不足。",
                                 sources: ["fixture"], parent: normal.id, question: question)
        let turns = [refusal, normal]
        let history = try #require(ReviewScope.history(from: refusal, in: turns, allowed: ["fixture"]))
        #expect(history == "最初问题\n\n已有资料 [1]\n\n" + question)
        #expect(refusal.text.contains("旧权限不足"))
        #expect(ReviewScope.history(from: refusal, in: turns, allowed: []) == nil)

        let generation = UUID()
        let targets = ReviewScope.Targets(planner: nil, response: .init(provider: .router, model: "fixture/model"))
        let approved = ReviewScope.Confirmation(generation: generation, selection: ["fixture"],
            materials: [.init(article(), localLibrary: true)], targets: targets,
            question: "权限恢复后再查一次", previous: refusal.id, history: history)
        var sends = 0
        do {
            _ = try await ReviewScope.send(approved, current: { nil }) {
                sends += 1
            }
            Issue.record("当前权限检查失败后仍发送历史")
        } catch is LibraryWriter.Failure {}
        let answer = try await ReviewScope.send(approved, current: { approved }) {
            sends += 1
            #expect(!approved.history.contains("旧权限不足"))
            return "重新检索后的回答 [1]"
        }
        #expect(sends == 1)
        #expect(answer == "重新检索后的回答 [1]")
    }

    @Test func sampleReportKeepsAnswerSourcesWhenSelectionChanges() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReviewSceneTests.\(UUID())")))
        let workspace = Workspace(defaults: defaults)
        workspace.go(.review)
        let used = [workspace.evidence, Article.samples[4]]
        workspace.selection = [Article.podcast.id]
        workspace.saveSampleReview(.init(question: "合成问题", text: "回答 [1]。\n\n回答 [2]。", sources: used))
        let report = try #require(workspace.selected)
        #expect(workspace.reportSources[report.id]?.map(\.id) == used.map(\.id))
        workspace.back()
        #expect(workspace.route.space == .review)
        #expect(workspace.selection == [Article.podcast.id])
    }

    @Test func reportRejectsEmptyOrUnavailableMaterials() {
        let restricted = article("Spark/保险箱/合成材料.md")
        let report = Article(id: "target", kind: "报告", source: "样例", title: "合成报告",
                             summary: "", sections: [])
        for ids in [[], ["missing"], [restricted.id]] {
            let error = #expect(throws: LibraryWriter.Failure.self) {
                try ReviewReport.materials(ids: ids, in: [restricted], excluding: nil)
            }
            #expect(error?.localizedDescription == "没有可用的报告选材。请从书架选择可用于复盘的资料后重试。")
        }
        let error = #expect(throws: LibraryWriter.Failure.self) {
            try ReviewReport.materials(ids: [report.id, restricted.id, "missing"],
                                             in: [report, restricted], excluding: report.id)
        }
        #expect(error?.localizedDescription == "没有可用的报告选材。请另选至少一篇可用于复盘的资料后重试。")
    }

    @Test func reportUsesCurrentMaterialsInSourceOrder() throws {
        var first = article()
        first.sections = ["刷新后的合成段落。"]
        var second = Article(id: "another", kind: "信息", source: "样例", title: "第二篇",
                             summary: "", sections: ["第二篇合成段落。"])
        second.documents = [.init(path: "Spark/信息/另一篇.md", markdown: second.sections[0])]
        let restricted = Article(id: "restricted", kind: "信息", source: "样例", title: "仅阅读",
                                 summary: "", sections: [])
        let materials = try ReviewReport.materials(ids: [second.id, "missing", restricted.id, first.id],
                                                         in: [first, second, restricted], excluding: nil)
        #expect(materials.map(\.id) == [second.id, first.id])
        #expect(materials.last?.sections == first.sections)
        let append = try ReviewReport.materials(ids: [second.id, first.id],
                                                      in: [first, second], excluding: second.id)
        #expect(append.map(\.id) == [first.id])
    }

    @Test func localAssistantKeepsArticleAnchorDraftAndJointSelection() throws {
        let current = article()
        let other = Article(id: "another", kind: "随手记", source: "样例", title: "另一篇", summary: "", sections: [])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("review-scene-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LocalLibrary(location: try LibraryLocation(root), articles: [current, other], skipped: 0)
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReviewAssistantTests.\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)
        workspace.selection = [other.id]
        workspace.open(current, paragraph: 0)
        workspace.discussionDraft = "仍在编辑的问题"
        workspace.activateReviewAssistant()
        #expect(workspace.route.inspector == .assistant)
        #expect(workspace.route.space == .library)
        #expect(workspace.route.paragraph == 0)
        #expect(workspace.selected?.id == current.id)
        #expect(workspace.selection == [other.id])
        workspace.toggleInspector(.notes)
        workspace.activateReviewAssistant()
        #expect(workspace.discussionDraft == "仍在编辑的问题")
        workspace.activateReviewAssistant()
        #expect(workspace.route.inspector == nil)
    }
}
