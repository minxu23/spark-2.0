import Foundation
import Testing
@testable import SparkMac

@MainActor struct ReviewPagesTests {
    private func workspace(_ files: [String: String]) async throws -> Workspace {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("review-pages-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let location = try LibraryLocation(root)
        for (path, text) in files { try LibraryWriter.write(location, path: path, text: text) }
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReviewPages.\(UUID())")))
        return Workspace(local: library, defaults: defaults)
    }

    private static let files = [
        "Spark/信息/电网排队.md": "---\ntags: [\"电网\", \"机房\"]\n---\n# 电网排队\n\n接入==要等两年==，机房先到。\n\n[^note-1]: 无",
        "Spark/信息/夜间负载.md": "---\ntags: [\"电网\", \"Data Center\"]\n---\n# 夜间负载\n\n电网在夜间有余量。",
        "Spark/信息/旧桥.md": "---\ntags: [\"桥\", \"data-center\"]\n---\n# 旧桥\n\n桥面正在翻修。",
    ]

    @Test func pagesInARowReplaceEachOther() async throws {
        let workspace = try await workspace(Self.files)
        workspace.go(.review)
        #expect(workspace.reviewPlace == .page(.overview) && !workspace.canGoBack)
        workspace.show(.page(.topics))
        #expect(workspace.reviewPlace == .page(.topics) && !workspace.canGoBack)
        workspace.show(.topic("电网"))
        workspace.open(try #require(workspace.articles.first))
        workspace.back()
        #expect(workspace.reviewPlace == .topic("电网"))
        workspace.back()
        #expect(workspace.reviewPlace == .page(.topics) && !workspace.canGoBack)
        workspace.go(.library)
        workspace.show(.page(.notes), fresh: true)
        #expect(workspace.reviewPlace == .page(.notes) && !workspace.canGoBack)
    }

    @Test func factsCountTopicsAndHighlights() async throws {
        let workspace = try await workspace(Self.files)
        let facts = ReviewFacts(workspace)
        #expect(facts.topics.first == .init(name: "电网", count: 2))
        #expect(facts.noted.map(\.article.title) == ["电网排队"])
        #expect(Set(facts.marked) == [.init(name: "电网", count: 1), .init(name: "机房", count: 1)])
        #expect(facts.alike.count == 1)
        let pair = try #require(facts.alike.first), jobs = try #require(workspace.jobs)
        var state = jobs.organization
        state.merge(pair.other, into: pair.name)
        jobs.organization = state
        #expect(ReviewFacts(workspace).topics.contains(.init(name: pair.name, count: 2)))
        #expect(ReviewFacts(workspace).alike.isEmpty)
        // The file keeps its tag, and the search still finds the other name.
        #expect(workspace.articles.contains { $0.tags.contains(pair.name) && $0.tagAliases.contains(pair.other) })
        jobs.organization.separate(pair.other)
        #expect(ReviewFacts(workspace).alike.count == 1)
    }

    @Test func mergedTopicsFollowTheirNewName() {
        var state = Organization()
        state.merge("a", into: "b")
        state.merge("b", into: "c")
        #expect(state.merged == ["a": "c", "b": "c"])
        state.merge("c", into: "a")
        #expect(state.merged == ["a": "c", "b": "c"])
        state.separate("a")
        state.separate("b")
        #expect(state.merged == nil)
    }

    @Test func questionListsMaterialsBeforeAnythingIsSent() async throws {
        let workspace = try await workspace(Self.files), jobs = try #require(workspace.jobs), index = ContentRelationIndex()
        jobs.discoversRelated = false
        jobs.question = "电网"
        workspace.ask(relationIndex: index)
        #expect(workspace.reviewPlace == .ask && !workspace.askIsReady)
        for _ in 0..<200 where !workspace.askIsReady { try await Task.sleep(for: .milliseconds(10)) }
        #expect(Set(workspace.askMaterials.map(\.title)) == ["电网排队", "夜间负载"])
        #expect(jobs.answer.isEmpty && jobs.turns.isEmpty)
        let taken = try #require(workspace.askMaterials.first)
        jobs.review.ask.excluded = [taken.id]
        workspace.sendQuestion(model: false, relationIndex: index)
        await jobs.review.work?.value
        let turn = try #require(jobs.turns.first)
        #expect(!turn.sources.contains(taken.id) && turn.sources.count == 1 && turn.question == "电网")
        #expect(jobs.question.isEmpty && jobs.activeTurn == turn.id)
        workspace.reviseQuestion()
        #expect(jobs.question == "电网" && workspace.askIsReady && workspace.askMaterials.map(\.id) == turn.sources)
        // Another question needs its own list.
        jobs.question = "桥"
        #expect(!workspace.askIsReady)
    }

    @Test func reportWithoutAModelIsADraftUntilSaved() async throws {
        let workspace = try await workspace(Self.files), jobs = try #require(workspace.jobs)
        jobs.provider = .local
        jobs.model = ""
        let draft = ReportDraft(.topic, topic: "电网")
        workspace.makeReport(draft)
        #expect(workspace.reviewPlace == .report(draft.id) && workspace.reportMaterials(draft).items.count == 2)
        if jobs.target(.report).model.isEmpty {
            workspace.writeReport(draft)
            #expect(draft.stage == .draft && jobs.review.drafts.count == 1 && !workspace.unsent().isEmpty)
            workspace.saveReport(draft)
            for _ in 0..<300 where !workspace.articles.contains(where: { $0.kind == "报告" }) { try await Task.sleep(for: .milliseconds(20)) }
            let report = try #require(workspace.articles.first { $0.kind == "报告" })
            #expect(report.title == "主题来龙去脉：电网" && jobs.review.reports.isEmpty)
        }
    }

    @Test func numbersOfTheAnswerBecomeLinks() {
        #expect(CitedText.linked("甲 [1]，乙 [2.3]，丙 [9]。", numbers: ["1", "2.3"]) == "甲 [ 1](spark-cite:1)，乙 [ 2.3](spark-cite:2.3)，丙 [9]。")
        #expect(CitedText.linked("[1](https://example.com)", numbers: ["1"]) == "[1](https://example.com)")
        let blocks = CitedText.blocks("## 结果\n| 判断 | 结论 |\n|---|---|\n| 甲 [1] | 应验 |\n\n- 一\n2. 二\n正文")
        #expect(blocks == [.heading(2, "结果"), .table([["判断", "结论"], ["甲 [1]", "应验"]]), .item("•", "一"), .item("2.", "二"), .paragraph("正文")])
    }
}
