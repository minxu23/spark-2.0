import Foundation
import SparkCore
import SparkMobile
import Testing
@testable import SparkMac

/// Stands in for the models of a long report and keeps what was asked. No request leaves the test.
@MainActor final class LongReportModel {
    private(set) var sent = [(target: ModelConnection, prompt: String)]()

    var ask: LongReportAsk {
        { target, prompt, _ in
            self.sent.append((target, prompt))
            return Self.answer(prompt)
        }
    }

    private static func answer(_ prompt: String) -> String {
        if prompt.contains("报告关注点") { return "覆盖接入排队与扩容的分歧。" }
        if prompt.contains("你是检索助手") { return "含义|A|电网|电网扩容|-\n近期|-\nA|3|电网\nA|3|接入" }
        if prompt.contains("你是检索筛选助手") {
            // One line for each candidate, by its title.
            return prompt.matches(of: /\[(\d+)\] 标题：([^\n]+)/).map { "\($0.1)|\($0.2.contains("旧桥") ? 2 : 5)|合成理由" }.joined(separator: "\n")
        }
        if prompt.contains("设计一份洞察报告的骨架") {
            return "## 报告标题\n接入决定进度\n\n## 副标题\n电网先成为约束\n\n## 主题簇\n### T1. 接入排队\n- 概括：排队变长\n- 相关资料：[1][2]\n- 核心张力：扩容是否跟得上"
        }
        if prompt.contains("的收尾部分") {
            return "## 关键判断\n判断1：接入排队会持续到明年。\n判断2：机房会先于电网建成。\n\n## 可观测信号\n- 季度接入批复数量\n- 变压器交货周期"
        }
        if prompt.contains("摘要卡") && !prompt.contains("洞察报告的") { return "## 一句话主旨\n合成摘要卡" }
        return "## 一节\n接入要排队 [1]，机房先到 [2]。"
    }
}

@MainActor struct LongReportFlowTests {
    @Test nonisolated func aCutAnswerIsNotTakenForAWholeOne() async throws {
        let target = ModelConnection(provider: .router, model: "fixture")
        func reply(_ text: String, _ reason: String) throws -> (Data, Int) {
            (try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text], "finish_reason": reason]]]), 200)
        }
        var bodies = [[String: Any]]()
        var question = "问"
        func ask(_ answers: [(Data, Int)]) async throws -> String {
            bodies = []
            return try await target.piece(question, most: 6000, send: { request in
                let body = try #require(request.httpBody)
                bodies.append(try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any]))
                return answers[min(bodies.count, answers.count) - 1]
            }, credentials: { _ in "fixture" })
        }
        #expect(try await ask([reply("半", "length"), reply("整篇", "stop")]) == "整篇")
        #expect(bodies.map { $0["max_tokens"] as? Int } == [6000, 20_000])
        #expect(bodies.allSatisfy { ($0["reasoning"] as? [String: String]) == ["effort": "none"] })
        await #expect(throws: LibraryWriter.Failure.self) { _ = try await ask([reply("半", "length")]) }
        #expect(bodies.count == 2)
        // A model that cannot be told not to think is asked again, with room for it.
        #expect(try await ask([(Data(), 400), reply("整篇", "stop")]) == "整篇")
        #expect(bodies.last?["reasoning"] == nil && bodies.last?["max_tokens"] as? Int == 20_000)
    }

    private func finish(_ jobs: LibraryJobs) async { await jobs.review.work?.value }

    @Test func aReviewLongReportIsFoundByTopicWrittenAndSaved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("long-report-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try LibraryLocation(root)
        for (path, text) in [
            "Spark/信息/电网排队.md": "# 电网排队\n\n电网接入要等两年。",
            "Spark/信息/夜间负载.md": "# 夜间负载\n\n电网在夜间有余量，接入仍然排队。",
            "Spark/信息/旧桥.md": "# 旧桥\n\n桥面翻修时顺带改了电网管线。",
            "Spark/信息/食谱.md": "# 食谱\n\n番茄炒蛋。",
        ] { try LibraryWriter.write(location, path: path, text: text) }
        // A report that was saved before is no material of a new one.
        let empty = try await LocalLibrary.load(LocalLibrary.scan(location))
        try LibraryWriter.write(location, path: LibraryWriter.path(empty, kind: "报告", title: "旧报告"),
                                text: "# 旧报告\n\n电网接入的旧结论：不应再发送。")
        let defaults = try #require(UserDefaults(suiteName: testSuite("LongReport.\(UUID())")))
        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)), defaults: defaults)
        let jobs = try #require(workspace.jobs)
        jobs.provider = .claude
        jobs.model = "fixture-writer"
        #expect(workspace.articles.contains { $0.title == "旧报告" && $0.kind == "报告" })

        let model = LongReportModel()
        let draft = ReportDraft(.long, topic: "电网")
        workspace.makeReport(draft)
        workspace.searchLongReport(draft, ask: model.ask)
        await finish(jobs)
        #expect(draft.error.isEmpty && !draft.searching && draft.searched == "电网")
        let titles = Dictionary(uniqueKeysWithValues: workspace.articles.map { ($0.id, $0.title) })
        #expect(Set(draft.found.compactMap { titles[$0.id] }) == ["电网排队", "夜间负载", "旧桥"])
        // What is only mentioned in passing is listed and not taken.
        #expect(draft.excluded.compactMap { titles[$0] } == ["旧桥"])
        #expect(model.sent.allSatisfy { $0.target == jobs.target(.summary) })

        #expect(draft.focus == "覆盖接入排队与扩容的分歧。" && draft.autoFocus == draft.focus)
        #expect(draft.trail?.judged.count == 3)
        let searched = model.sent.count
        workspace.writeLongReport(draft, ask: model.ask)
        await finish(jobs)
        #expect(draft.error.isEmpty && draft.stage == .draft)
        #expect(draft.title == "洞察报告：接入决定进度" && draft.writer == "fixture-writer")
        #expect(draft.text.contains("## 阅读地图") && draft.text.contains("判断1：接入排队会持续到明年。"))
        #expect(Set(draft.used.map(\.title)) == ["电网排队", "夜间负载"])
        // Two cards by the small model, then by the other the outline, the opening, one chapter, the end
        // and a check of each of the two articles.
        let writing = model.sent.dropFirst(searched)
        #expect(writing.count { $0.target == jobs.target(.summary) } == 2)
        #expect(writing.count { $0.target == jobs.target(.report) } == 6)
        #expect(!model.sent.contains { $0.prompt.contains("不应再发送") || $0.prompt.contains("番茄炒蛋") })
        #expect(!writing.contains { $0.prompt.contains("桥面翻修") })

        workspace.saveReport(draft)
        for _ in 0..<500 where draft.saving || !workspace.articles.contains(where: { $0.title == draft.title }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(draft.error.isEmpty && jobs.review.reports.isEmpty)
        let saved = try #require(workspace.articles.first { $0.title == "洞察报告：接入决定进度" })
        #expect(saved.kind == "报告")
        let path = try #require(saved.documents.first?.path)
        let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        #expect(text.contains("### 资料怎么选的") && text.contains("- 旧桥（相关度2：合成理由）"))
        #expect(text.contains("report_type: 专题研究") && text.contains("## 出处") && text.contains("[2] "))
    }

    @MainActor private struct Project {
        let root: LibraryLocation
        let store = InvestmentStore()
        let jobs: LibraryJobs
        let id: String
        init() async throws {
            root = try InvestmentFilesTests.library()
            store.attach(try await LocalLibrary.load(LocalLibrary.scan(root)))
            jobs = LibraryJobs(root, defaults: try #require(UserDefaults(suiteName: testSuite("LongReport.\(UUID())"))))
            jobs.provider = .claude
            jobs.model = "fixture-writer"
            id = try await store.create(kind: "enterprise", data: ["name": "电网接入", "timezone": "Asia/Shanghai"])
            for (key, title, level) in [("m1", "公告", InvestmentMaterial.Processing.external), ("m2", "纪要", .external),
                                        ("m3", "只许本机", .local), ("m4", "不许给模型", .none)] {
                try await store.write(id, [], material: .init(resource: key, title: title, text: .init(body: "\(title)的正文：电网接入排队。"), model: level), materialID: key)
            }
        }
        func close() { try? FileManager.default.removeItem(at: root.folder) }
        var project: InvestmentProject { get throws { try #require(store.entry(id)?.project) } }
    }

    @Test nonisolated func aQuestionOfALongReportArrivesWhole() async throws {
        let question = String(repeating: "字", count: 120_000)
        var sent = 0
        _ = try await ModelConnection(provider: .router, model: "fixture").piece(question, most: 100, send: { request in
            let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
            sent = ((body?["messages"] as? [[String: Any]])?.first?["content"] as? String)?.count ?? 0
            return (try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": "答"], "finish_reason": "stop"]]]), 200)
        }, credentials: { _ in "fixture" })
        #expect(sent == 120_000)
    }

    @Test func aFocusMadeForATopicGoesWithItAndATypedOneStays() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("long-report-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try LibraryLocation(root)
        try LibraryWriter.write(location, path: "Spark/信息/电网排队.md", text: "# 电网排队\n\n电网接入排队变长。")
        let defaults = try #require(UserDefaults(suiteName: testSuite("LongReportFocus.\(UUID())")))
        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)), defaults: defaults)
        let jobs = try #require(workspace.jobs)
        jobs.provider = .claude
        jobs.model = "fixture-writer"
        var answer: String? = "第一段关注点。"
        let model = LongReportModel()
        let ask: LongReportAsk = { target, prompt, most in
            guard prompt.contains("报告关注点") else { return try await model.ask(target, prompt, most) }
            guard let answer else { throw LongReport.Problem("超时") }
            return answer
        }
        let draft = ReportDraft(.long, topic: "电网")
        workspace.makeReport(draft)
        func search(_ topic: String) async {
            draft.topic = topic
            workspace.searchLongReport(draft, ask: ask)
            await finish(jobs)
        }
        await search("电网")
        #expect(draft.focus == "第一段关注点。")
        answer = "第二段关注点。"
        await search("接入")
        #expect(draft.focus == "第二段关注点。")
        answer = nil
        await search("电网")
        #expect(draft.focus.isEmpty && draft.error.isEmpty)
        draft.focus = "我自己写的"
        answer = "第三段关注点。"
        await search("接入")
        #expect(draft.focus == "我自己写的")
    }

    @Test func materialsAModelMayNotReadAreNotSentToIt() async throws {
        let f = try await Project()
        defer { f.close() }
        let targets = [f.jobs.target(.summary), f.jobs.target(.report)]
        #expect(targets[0].provider == .local && targets[1].provider == .claude)
        #expect(Set(f.store.longReportMaterials(try f.project, targets).map(\.id)) == ["m1", "m2"])

        // Even when one is asked for all the same, one closed to every model stops it before anything is sent.
        let model = LongReportModel(), report = InvestmentLongReport()
        f.store.writeLongReport(f.id, ["m1", "m4"], report, jobs: f.jobs, ask: model.ask)
        await f.jobs.review.work?.value
        #expect(model.sent.isEmpty && report.stage == .choosing && report.error == "材料、授权或模型已变化，请重新确认。")

        // One that only a model on this Mac may read does not reach the other one, not even as a card.
        let second = InvestmentLongReport()
        f.store.writeLongReport(f.id, ["m1", "m3"], second, jobs: f.jobs, ask: model.ask)
        await f.jobs.review.work?.value
        #expect(second.stage == .choosing && !second.error.isEmpty)
        #expect(!model.sent.contains { $0.target.provider != .local })
    }

    @Test func aProjectLongReportIsKeptAndItsJudgementsAndSignalsAreTaken() async throws {
        let f = try await Project()
        defer { f.close() }
        let model = LongReportModel(), report = f.store.longReport(f.id)
        #expect(report.topic == "电网接入")
        f.store.writeLongReport(f.id, ["m1", "m2"], report, jobs: f.jobs, ask: model.ask)
        await f.jobs.review.work?.value
        #expect(report.error.isEmpty && report.stage == .draft && report.used == ["m1", "m2"])
        #expect(report.title == "洞察报告：接入决定进度" && report.text.contains("## 出处\n\n- [1] 公告\n- [2] 纪要"))
        #expect(!model.sent.contains { $0.prompt.contains("只许本机的正文") || $0.prompt.contains("不许给模型的正文") })

        await f.store.saveLongReport(f.id, report)
        #expect(report.error.isEmpty && report.stage == .saved)
        let record = try #require(try f.project.current("report").first)
        #expect(record.data?.strings("materials") == ["m1", "m2"] && record.text("title") == report.title)
        let material = try #require(try f.project.materials[record.text("material")])
        #expect(material.title == report.title && material.category == "research" && material.model == .external && !material.export)

        report.judgements = Set(LongReport.judgements(in: report.text))
        report.signals = Set(LongReport.signals(in: report.text))
        #expect(report.judgements.count == 2 && report.signals.count == 2)
        await f.store.takeFromLongReport(f.id, report)
        #expect(report.error.isEmpty && report.taken == "已记下2条判断、2条待办。" && report.judgements.isEmpty && report.signals.isEmpty)
        #expect(Set(try f.project.current("thesis").map { $0.text("statement") }) == ["接入排队会持续到明年。", "机房会先于电网建成。"])
        #expect(Set(try f.project.current("task").map { $0.text("question") }) == ["季度接入批复数量", "变压器交货周期"])
    }
}
