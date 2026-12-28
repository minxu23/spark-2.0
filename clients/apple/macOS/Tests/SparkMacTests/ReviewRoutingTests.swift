import Foundation
import Testing
@testable import SparkMac

@MainActor struct ReviewRoutingTests {
    private let model = "shared-model-name"

    private func fixture() -> Article {
        var article = Article(id: "fixture", kind: "信息", source: "合成资料", title: "Quasar",
                              summary: "Quasar 合成摘要", sections: ["Quasar 合成正文"])
        article.documents = [.init(path: "Spark/信息/fixture.md", markdown: article.sections[0])]
        return article
    }

    private func scope(_ targets: ReviewScope.Targets, generation: UUID) -> ReviewScope.Confirmation {
        .init(generation: generation, selection: ["fixture"], materials: [.init(fixture(), localLibrary: true)],
              targets: targets, question: "Quasar", previous: nil, history: "")
    }

    private func workspace() throws -> Workspace {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("review-routing-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReviewRoutingTests.\(UUID())")))
        let library = LocalLibrary(location: try LibraryLocation(root), articles: [fixture()], skipped: 0)
        let workspace = Workspace(local: library, defaults: defaults)
        workspace.selection = ["fixture"]
        return workspace
    }

    @Test func answerAndResearchKeepProviderIdentityAndRepairUsesAnswerStage() async throws {
        let workspace = try workspace()
        let jobs = try #require(workspace.jobs)
        jobs.setProvider(.local, for: .answer)
        jobs.setModel(model, for: .answer)
        jobs.setProvider(.router, for: .planner)
        jobs.setModel(model, for: .planner)
        jobs.setProvider(.claude, for: .report)
        jobs.setModel(model, for: .report)

        for deepResearch in [false, true] {
            let route = ReviewScope.Targets.review(in: jobs, deepResearch: deepResearch)
            let planner = try #require(route.planner)
            #expect(route.usesCloud)
            #expect(route.isConfigured)
            #expect(planner.provider == .router)
            #expect(route.response.provider == (deepResearch ? .claude : .local))
            #expect(planner.model == route.response.model)
            var requests: [ModelConnection] = []

            let result = try await ReviewAgent.answer("Quasar", workspace: workspace,
                selection: workspace.selectedMaterials, discoverLocally: true, usesCloud: route.usesCloud,
                deepResearch: deepResearch, plan: { _, context in
                    #expect(context.isEmpty)
                    requests.append(planner)
                    return "Quasar"
                }, progress: { _ in }) { prompt, context in
                    #expect(context.contains("Quasar 合成正文"))
                    requests.append(route.response)
                    if requests.count == 2 {
                        #expect(prompt.contains("结构化研究分析") == deepResearch)
                        return "引用错误 [9]"
                    }
                    return "已修正 [1]"
                }
            #expect(requests == [planner, route.response, route.response])
            #expect(result.1.map(\.id) == ["fixture"])
        }
    }

    @Test func structuredPlannerRepliesReachOneEvidencePass() async throws {
        let workspace = try workspace()
        var article = fixture()
        article.sections = ["Alpha 段落", "Beta 段落", "Gamma 段落"]
        let cases = [
            (#"{"tools":[{"name":"search","args":{"query":"Alpha"}}]}"#, "Alpha"),
            (#"{"reply":"我先去查 Gamma","tools":[{"name":"search","args":{"query":"Beta Beta"}}]}"#, "Beta"),
            (#"{"tools":[{"name":"search","args":{"query":"Alpha"}}],"plans":[{"action":"query","query":"Gamma"}]}"#, "Gamma")
        ]

        for (reply, expected) in cases {
            var requests = [String]()
            var progress = [String]()
            let result = try await ReviewAgent.answer("比较证据", workspace: workspace, selection: [article],
                usesCloud: false, plan: { _, context in
                    #expect(context.isEmpty)
                    requests.append("规划")
                    return reply
                }, progress: { progress.append($0) }) { _, context in
                    requests.append("综合")
                    #expect(context.contains("[1] " + expected + " 段落"))
                    for excluded in ["Alpha", "Beta", "Gamma"] where excluded != expected {
                        #expect(!context.contains(excluded + " 段落"))
                    }
                    return "已核对 [1]"
                }
            #expect(requests == ["规划", "综合"])
            #expect(progress.filter { $0.hasPrefix("2 / 4") }.count == 1)
            #expect(result.0 == "已核对 [1]")
        }
    }

    @Test func providerChangeAfterPlanningBlocksEvidenceTransport() async throws {
        let workspace = try workspace()
        let jobs = try #require(workspace.jobs)
        jobs.setProvider(.router, for: .answer)
        jobs.setModel(model, for: .answer)
        jobs.setProvider(.local, for: .planner)
        jobs.setModel(model, for: .planner)
        let generation = try #require(workspace.local?.generation)

        func current() -> ReviewScope.Confirmation {
            scope(.review(in: jobs, deepResearch: false), generation: generation)
        }

        let approval = current()
        var calls: [ModelService] = []
        do {
            _ = try await ReviewAgent.answer("Quasar", workspace: workspace, selection: workspace.selectedMaterials,
                usesCloud: approval.targets.usesCloud, plan: { _, _ in
                    try await ReviewScope.send(approval, current: { current() }) {
                        calls.append(.local)
                        jobs.setProvider(.claude, for: .answer)
                        jobs.setModel(model, for: .answer)
                        return "Quasar"
                    }
                }, progress: { _ in }) { _, _ in
                    try await ReviewScope.send(approval, current: { current() }) {
                        calls.append(.claude)
                        return "未经重核 [1]"
                    }
                }
            Issue.record("问答模型同名切换服务商后仍继续发送")
        } catch is LibraryWriter.Failure {}
        #expect(calls == [.local])
        #expect(current().targets.response.model == approval.targets.response.model)
    }

    @Test func reportEndpointChangeRequiresNewApproval() async throws {
        let first = ModelConnection(provider: .compatible, model: model, base: "https://one.example.invalid/v1")
        let second = ModelConnection(provider: .compatible, model: model, base: "https://two.example.invalid/v1")
        let generation = UUID()
        let approved = scope(.init(planner: nil, response: first), generation: generation)
        let changed = scope(.init(planner: nil, response: second), generation: generation)
        #expect(approved.canSend && changed.canSend)
        #expect(first.description.contains(first.base))
        var sends = 0
        do {
            _ = try await ReviewScope.send(approved, current: { changed }) {
                sends += 1
                return "旧批准"
            }
            Issue.record("接口地址变化后仍接受了旧批准")
        } catch is LibraryWriter.Failure {}
        #expect(sends == 0)
        let context = try await ReviewScope.send(changed, current: { changed }) {
            sends += 1
            return ReviewReport.modelContext(changed.materials)
        }
        #expect(sends == 1)
        #expect(context.contains("[资料1] Quasar"))
    }
}
