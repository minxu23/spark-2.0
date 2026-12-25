import AppKit
import SparkCore
import SwiftUI
import Testing
import Vision
@testable import SparkMac

@Suite(.serialized)
@MainActor
struct InvestmentStoreTests {
    @MainActor private struct Fixture {
        let root: LibraryLocation
        let workspace: Workspace
        let suite: String
        var store: InvestmentStore { workspace.research }
        func close() {
            UserDefaults.standard.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: root.folder)
        }
    }

    private static let notice = "# 第三季度业绩公告\n\n云川半导体公布第三季度业绩。\n\n本季**综合毛利率**为 38%，上年同期为 41%。\n\n- 收入 12.4 亿元\n- 存货周转 96 天\n"

    private func fixture() async throws -> Fixture {
        let root = try InvestmentFilesTests.library()
        let notes = root.folder.appendingPathComponent("Spark/信息", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try Data(("---\npublished: 2026-10-28\nurl: https://example.com/q3?utm_source=a\nnote: 私人备注\n---\n" + Self.notice).utf8)
            .write(to: notes.appendingPathComponent("第三季度业绩公告.md"))
        let suite = "Spark.Investment." + UUID().uuidString
        let library = try await LocalLibrary.load(LocalLibrary.scan(root))
        return Fixture(root: root, workspace: Workspace(local: library, defaults: try #require(UserDefaults(suiteName: testSuite(suite)))), suite: suite)
    }

    private func project(_ store: InvestmentStore, kind: String = "security") async throws -> String {
        try await store.create(kind: kind, data: ["name": "云川半导体", "question": "新品能否改善毛利率", "timezone": "Asia/Shanghai"])
    }

    @Test func templateQuestionsBecomeOrdinaryToDosOnce() async throws {
        let f = try await fixture()
        defer { f.close() }
        let store = f.workspace.research, id = try await project(store)
        let topic = try #require(InvestmentQuestions.topic("公司研究"))
        let core = InvestmentQuestionList.core(topic)
        #expect(!core.isEmpty && core.count < topic.questions.count)
        try await store.ask(id, topic, core)
        let tasks = try #require(store.entry(id)?.project.current("task"))
        #expect(Set(tasks.map { $0.text("question") }) == core)
        #expect(tasks.allSatisfy { !$0.text("evidence").isEmpty && $0.text("state") == "open" && $0.text("owner") == InvestmentStore.localAuthor })
        // Asking for all of them adds only the ones that are missing.
        #expect(InvestmentQuestionList.core(topic, without: store.questions(id)).isEmpty)
        try await store.ask(id, topic, Set(topic.questions.map(\.question)))
        #expect(store.entry(id)?.project.current("task").count == topic.questions.count)
    }

    private func figure(_ n: Int, _ value: String, base: Int = 0, correction: String? = nil) -> InvestmentChange {
        let data: InvestmentValue = ["metric": "gm", "kind": "actual", "period": InvestmentPeriodField.make("quarter", 2026, n),
                                     "value": .text(value), "confirmed": true]
        return .init("observation", "q\(n)", base: base, data.setting("correction", correction.map { .text($0) }))
    }

    private static let basics: [InvestmentChange] = [
        .init("metric", "gm", ["name": "毛利率", "unit": "%", "scope": "consolidated", "span": "single"]),
        .init("condition", "c1", ["text": "单季毛利率连续两季低于 40%", "kind": "metric", "purpose": "refute", "owner": "local",
                                  "rule": ["metric": "gm", "op": "lt", "threshold": "40", "periods": 2, "period": "quarter"]]),
        .init("thesis", "t1", ["statement": "毛利率稳定在 40% 以上", "status": "pending", "owner": "local", "conditions": ["c1"]])
    ]

    @Test func aLibraryWithoutProjectsStaysAsItWas() async throws {
        let f = try await fixture()
        defer { f.close() }
        let before = try FileManager.default.subpathsOfDirectory(atPath: f.root.folder.path).sorted()
        await f.store.load()
        #expect(f.store.entries.isEmpty && f.store.failure.isEmpty)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: f.root.folder.path).sorted() == before)
    }

    @Test func aSelectedPassageKeepsItsExactPlace() async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store)
        let article = try #require(f.workspace.articles.first { $0.title == "第三季度业绩公告" })
        let source = try #require(InvestmentSource.all(article).first)
        let material = try await source.freeze(article, in: #require(f.workspace.local))
        #expect(material.published == "2026-10-28" && material.origin.hasPrefix("https://example.com/q3"))
        #expect(!material.text.frozen.contains("私人备注"))

        // Selected text has no Markdown marks. The place still covers only the selected words, with the marks between them.
        let bold = try #require(InvestmentPassage.locate("本季综合毛利率为 38%", in: material.text))
        #expect(material.text.quote(bold) == "本季**综合毛利率**为 38%" && InvestmentPassage.shown("本季**综合毛利率**为 38%") == "本季综合毛利率为 38%")
        let listed = InvestmentText(body: "- 第一点\n- **第二点**很重要\n\n见[公告](https://example.com)里的说明")
        #expect(InvestmentPassage.locate("第二点很重", in: listed).flatMap(listed.quote) == "第二点**很重")
        #expect(InvestmentPassage.locate("公告里的说明", in: listed)?["start"] == nil)
        let exact = try #require(InvestmentPassage.locate("上年同期为 41%", in: material.text))
        #expect(material.text.quote(exact) == "上年同期为 41%")
        #expect(InvestmentPassage.locate("收入 12.4 亿元", in: material.text) != nil)
        #expect(InvestmentPassage.locate("本季综合毛利率为 39%", in: material.text) == nil)
        let twice = InvestmentText(body: "相同的话。前一段。\n\n相同的话。后一段。")
        #expect(InvestmentPassage.locate("相同的话。", in: twice) == nil)
        #expect(InvestmentPassage.locate("相同的话。", after: "后一段。", in: twice)?["paragraph"] == 1)

        let first = try await f.store.write(id, [.init("evidence", "e1", ["material": "m1", "position": exact, "nature": "disclosed"])],
                                            material: material, materialID: "m1")
        let again = try await f.store.write(id, [.init("evidence", "e2", ["material": "m1", "position": bold, "nature": "disclosed"])],
                                            material: material, materialID: "m2")
        #expect(first == "m1" && again == "m1")
        let entry = try #require(f.store.entry(id))
        #expect(entry.project.materials.count == 1)
        let evidence = try #require(entry.project.record("evidence", "e1"))
        #expect(f.store.quote(id, evidence) == "上年同期为 41%")

        // The original changes, then disappears. The quotation stays what it was.
        let kept = try #require(entry.project.materials["m1"])
        guard case .same = await f.store.original(of: kept, project: id, in: f.workspace) else { Issue.record("原文应与放入时一致"); return }
        let file = f.root.folder.appendingPathComponent("Spark/信息/第三季度业绩公告.md")
        try Data("# 第三季度业绩公告\n\n上年同期为 42%。\n".utf8).write(to: file)
        f.workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(f.root)))
        guard case .changed = await f.store.original(of: kept, project: id, in: f.workspace) else { Issue.record("应提示原文已更新"); return }
        try FileManager.default.removeItem(at: file)
        f.workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(f.root)))
        #expect(await f.store.original(of: kept, project: id, in: f.workspace) == .missing)
        #expect(f.store.quote(id, evidence) == "上年同期为 41%")
    }

    @Test func aConditionIsReviewedOnceAndReturnsAfterACorrection() async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store)
        try await f.store.write(id, Self.basics)
        try await f.store.write(id, [figure(2, "39")])
        #expect(f.store.entry(id)?.project.openSignals.first?.text("result") == "unverified")
        try await f.store.write(id, [figure(3, "38")])
        let signal = try #require(f.store.entry(id)?.project.openSignals.first)
        #expect(signal.text("result") == "triggered")

        let thesis = try #require(f.store.entry(id)?.project.record("thesis", "t1"))
        try await f.store.write(id, [
            .init("thesis", "t1", base: 1, thesis.data?.setting("status", "challenged").setting("reason", "连续两季低于 40%").setting("signal", .text(signal.id))),
            .init("decision", "d1", ["kind": "diary", "action": "reduce", "reason": "毛利率没有改善"])
        ])
        #expect(f.store.entry(id)?.project.openSignals.isEmpty == true)
        try await f.store.write(id, [figure(3, "37.5", base: 1, correction: "公司更正公告")])
        let project = try #require(f.store.entry(id)?.project)
        #expect(project.openSignals.count == 1 && project.openSignals.first?.data?["corrected"] == true)
        let decision = try #require(project.record("decision", "d1"))
        #expect(project.snapshotRecords(of: decision).first { $0.id == "q3" }?.text("value") == "38")

        let brief = InvestmentBrief(project, on: "2026-12-22")
        #expect(brief.sections.contains { $0.title == "条件提醒" } && brief.sections.contains { $0.title == "改动的判断" })
        try await f.store.mark(id, seen: project.seq)
        #expect(f.store.entry(id).map { InvestmentBrief($0.project, on: "2026-12-22").isEmpty } == false)
        try await f.store.mark(id, confirmed: project.seq)
        #expect(f.store.entry(id).map { InvestmentBrief($0.project, on: "2026-12-22").isEmpty } == true)
    }

    @Test func dueItemsCanWaitUntilTomorrow() async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store)
        try await f.store.write(id, [.init("task", "k1", ["question": "核对存货", "owner": "local", "blocking": false, "state": "open", "due": "2026-01-02"])])
        let today = InvestmentClock.day(InvestmentStore.today, in: .current)
        let due = try #require(f.store.entry(id)?.project.review(on: today).due.first)
        try await f.store.mark(id, hide: (due.id, "2999-01-01"))
        #expect(f.store.entry(id)?.project.review(on: today).isEmpty == true)
        await f.store.load()
        #expect(f.store.entry(id)?.project.review(on: today).isEmpty == true)
    }

    @Test func anOlderVersionIsRefusedAndNothingIsLost() async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store)
        try await f.store.write(id, Self.basics)
        // A second window with its own copy of the project.
        let other = InvestmentStore()
        other.attach(f.workspace.local)
        await other.load()
        let old = try #require(other.entry(id)?.project.record("thesis", "t1"))
        try await f.store.write(id, [.init("thesis", "t1", base: 1, old.data?.setting("reason", "先改"))])
        await #expect(throws: InvestmentProblem.self) {
            try await other.write(id, [.init("thesis", "t1", base: 1, old.data?.setting("reason", "后改"))])
        }
        await other.load()
        #expect(other.entry(id)?.project.record("thesis", "t1")?.text("reason") == "先改")
    }

    @Test func withdrawingKeepsTheFiguresItBacked() async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store)
        try await f.store.write(id, Self.basics)
        let text = InvestmentText(body: "第三季度毛利率 38%。")
        try await f.store.write(id, [
            figure(2, "39"), figure(3, "38"),
            .init("evidence", "e1", ["material": "m1", "position": ["section": "body", "paragraph": 0], "nature": "disclosed"]),
            .init("link", "l1", ["evidence": "e1", "target": ["type": "observation", "id": "q3"], "relation": "supports"])
        ], material: .init(kind: "manual", resource: "", title: "摘录", text: text), materialID: "m1")
        #expect(f.store.entry(id)?.project.openSignals.first?.text("result") == "triggered")
        #expect(f.store.entry(id)?.project.resting(on: "m1") == 1)
        try await f.store.withdraw(id, "m1")
        let project = try #require(f.store.entry(id)?.project)
        #expect(project.record("observation", "q3").map(project.isLocked) == false)
        #expect(project.openSignals.first?.text("result") == "triggered")
        #expect(project.materials["m1"]?.title == "摘录" && !project.isReadable("m1"))
        let evidence = try #require(project.record("evidence", "e1"))
        #expect(f.store.quote(id, evidence) == nil && project.excerpt(evidence) == "第三季度毛利率 38%。")
        // The passage is still there when the library is read again.
        let other = InvestmentStore()
        other.attach(f.workspace.local)
        await other.load()
        #expect(other.entry(id)?.project.excerpt(evidence) == "第三季度毛利率 38%。")
        #expect(project.record("thesis", "t1") != nil)
    }

    /// Every file below a folder that holds these words, hidden ones included.
    private func files(in folder: URL, with words: String) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter {
            var directory: ObjCBool = false
            let path = folder.appendingPathComponent($0).path
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue else { return false }
            return try Data(contentsOf: URL(fileURLWithPath: path)).range(of: Data(words.utf8)) != nil
        }
    }

    @Test(arguments: [false, true]) func refusingPassagesClearsThoseOfReportsMadeFromIt(keep: Bool) async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store), quoted = "报告转述的原话", text = InvestmentText(body: quoted + "。")
        try await f.store.write(id, [], material: .init(kind: "manual", resource: "", title: "渠道访谈", text: InvestmentText(body: "访谈")), materialID: "m1")
        try await f.store.write(id, [
            .init("report", "r1", ["title": "季度报告", "material": "m2", "materials": ["m1"], "asOf": "2026-11-01"]),
            .init("evidence", "e1", ["material": "m2", "position": #require(InvestmentPassage.locate(quoted, in: text)), "nature": "disclosed"])
        ], material: .init(kind: "manual", resource: "", title: "季度报告", text: text), materialID: "m2")
        try await f.store.withdraw(id, "m2")
        #expect(f.store.entry(id)?.project.keptReports(from: "m1").map(\.id) == ["m2"])
        try await f.store.withdraw(id, "m1", excerpts: keep)
        #expect((f.store.entry(id)?.project.materials["m2"]?.excerpts != nil) == keep)
        #expect(try files(in: f.root.folder, with: quoted).isEmpty == !keep)

        // The rest of the project is still there, and can still be written to.
        try await f.store.write(id, [.init("thesis", "t9", ["statement": "撤回后写的判断", "status": "pending", "owner": "local"])])
        let other = InvestmentStore()
        other.attach(f.workspace.local)
        await other.load()
        let project = try #require(other.entry(id)?.project)
        #expect(project.record("thesis", "t9") != nil && project.record("report", "r1") != nil && project.materials.values.allSatisfy { !$0.available })
        #expect((project.materials["m2"]?.excerpts != nil) == keep && other.entry(id)?.damaged == 0)
    }

    @Test(arguments: [false, true]) func withdrawingKeepsOnlyThePassagesAskedFor(keep: Bool) async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store)
        let quoted = "访谈称第三季度毛利率 38%", rest = "访谈的其余内容", derived = "据访谈写成的报告正文"
        let text = InvestmentText(body: rest + "。\n\n" + quoted + "，假设销量增长 10%。")
        try await f.store.write(id, Self.basics)
        try await f.store.write(id, [
            figure(3, "38"),
            .init("evidence", "e1", ["material": "m1", "position": #require(InvestmentPassage.locate("毛利率 38%", in: text)), "nature": "disclosed"]),
            .init("link", "l1", ["evidence": "e1", "target": ["type": "observation", "id": "q3"], "relation": "supports"])
        ], material: .init(kind: "manual", resource: "", title: "渠道访谈", text: text), materialID: "m1")
        try await f.store.write(id, [
            .init("report", "r1", ["title": "季度报告", "material": "m2", "materials": ["m1"], "asOf": "2026-11-01"])
        ], material: .init(kind: "manual", resource: "", title: "季度报告", text: InvestmentText(body: derived)), materialID: "m2")
        let before = try #require(f.store.entry(id)?.project)
        #expect(try before.isReadable("m2") && f.store.text(id, #require(before.materials["m2"])) != nil)
        #expect(try !files(in: f.root.folder, with: quoted).isEmpty && !files(in: f.root.folder, with: rest).isEmpty)

        try await f.store.withdraw(id, "m1", excerpts: keep)
        #expect(try files(in: f.root.folder, with: rest).isEmpty)
        #expect(try files(in: f.root.folder, with: quoted).isEmpty == !keep)

        // The same when the library is read again.
        let other = InvestmentStore()
        other.attach(f.workspace.local)
        await other.load()
        for store in [f.store, other] {
            let project = try #require(store.entry(id)?.project)
            let figure = try #require(project.record("observation", "q3")), evidence = try #require(project.record("evidence", "e1"))
            #expect(!project.isLocked(figure) && figure.text("value") == "38")
            #expect(project.materials["m1"]?.title == "渠道访谈" && store.quote(id, evidence) == nil)
            #expect(project.excerpt(evidence) == (keep ? quoted + "，假设销量增长 10%。" : nil))
            // A report made from it can't be opened either.
            #expect(try !project.isReadable("m2") && store.text(id, #require(project.materials["m2"])) == nil)
        }
    }

    @Test func enterpriseProjectsKeepABaselineAndArchiveReadOnly() async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store, kind: "enterprise")
        let entry = try #require(f.store.entry(id))
        let baseline = try #require(entry.project.current("option").first)
        #expect(baseline.data?["baseline"] == true)
        await #expect(throws: InvestmentProblem.self) { try await f.store.write(id, [.init("option", baseline.id, base: 1, nil)]) }
        try await f.store.save(id, base: entry.project.info.seq, state: "archived")
        #expect(f.store.active.isEmpty && f.store.archived.count == 1)
        await #expect(throws: InvestmentProblem.self) { try await f.store.write(id, Self.basics) }
    }

    @Test func openingAProjectCanBeUndone() async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await project(f.store)
        f.workspace.go(.today)
        f.workspace.open(project: id)
        #expect(f.workspace.route.project == id && f.workspace.canGoBack)
        f.workspace.open(try #require(f.workspace.articles.first))
        f.workspace.back()
        #expect(f.workspace.route.project == id)
        f.workspace.back()
        #expect(f.workspace.route == Destination(space: .today))
    }

    @Test func aReviewIsSavedInTheProject() async throws {
        let f = try await fixture()
        defer { f.close() }
        let id = try await f.store.create(kind: "security", data: ["name": "示例研究", "timezone": "Asia/Shanghai"])
        try await f.store.write(id, [.init("thesis", "t1", ["statement": "毛利率会回升", "status": "pending", "owner": "local"])])
        var review = f.store.review(of: try #require(f.store.entry(id)?.project.record("thesis", "t1")), in: id)
        (review.status, review.reason) = ("partial", "第三季度略有回升")
        f.store.keep(review, in: id)
        try await f.store.save(review, in: id)
        let saved = try #require(f.store.entry(id)?.project.record("thesis", "t1"))
        #expect(saved.text("status") == "partial" && saved.text("reason") == "第三季度略有回升")
        #expect(f.store.reviews.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesThePages() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await fixture()
        let palette = PaletteSelection.app.value
        defer { f.close(); PaletteSelection.app.value = palette }
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        let id = try await project(f.store)
        let article = try #require(f.workspace.articles.first { $0.title == "第三季度业绩公告" })
        let material = try await #require(InvestmentSource.all(article).first).freeze(article, in: #require(f.workspace.local))
        try await f.store.write(id, Self.basics)
        try await f.store.write(id, [
            figure(2, "39"), figure(3, "38"),
            .init("evidence", "e1", ["material": "m1", "position": #require(InvestmentPassage.locate("上年同期为 41%", in: material.text)), "nature": "disclosed"]),
            .init("link", "l1", ["evidence": "e1", "target": ["type": "observation", "id": "q3"], "relation": "supports"]),
            .init("link", "l2", ["evidence": "e1", "target": ["type": "thesis", "id": "t1"], "relation": "opposes"]),
            .init("event", "v1", ["title": "第四季度财报", "date": "2027-02-20", "status": "expected"]),
            .init("task", "k1", ["question": "核对存货跌价准备", "owner": "local", "blocking": true, "state": "open", "due": "2026-12-01"]),
            .init("decision", "d1", ["kind": "diary", "action": "hold", "reason": "等第四季度数据", "date": "2026-11-01"])
        ], material: material, materialID: "m1")
        for choice in AppPalette.allCases {
            PaletteSelection.app.value = choice
            for tab in InvestmentTab.allCases {
                f.store.tabs[id] = tab
                f.workspace.open(project: id, fresh: true)
                try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1260, height: 1000), folder, "\(choice.title)-\(tab.rawValue)")
            }
            f.workspace.open(project: id, thesis: "t1", fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1440, height: 900), folder, "\(choice.title)-判断页")
            f.workspace.open(project: ProjectsPage.route, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1440, height: 900), folder, "\(choice.title)-研究项目")
            f.workspace.open(project: SourcesPage.route, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1440, height: 900), folder, "\(choice.title)-来源")
            f.workspace.go(.today)
            try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1260, height: 820), folder, "\(choice.title)-今天")
        }
        try await f.store.track(id, source: "gone", name: "行业新闻", keywords: ["云川"], enabled: true)
        try await f.store.write(id, [.init("suggestion", "g1", [
            "proposal": ["type": "thesis", "statement": "降价会持续压低毛利率"], "material": "m1", "state": "pending", "model": "模拟模型", "cost": "$0.002",
            "position": #require(InvestmentPassage.locate("上年同期为 41%", in: material.text))
        ])])
        for choice in AppPalette.allCases {
            PaletteSelection.app.value = choice
            for tab in [InvestmentTab.overview, .judgement, .reports] {
                f.store.tabs[id] = tab
                f.workspace.open(project: id, fresh: true)
                try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1260, height: 1000), folder, "\(choice.title)-深色-\(tab.rawValue)", dark: true)
            }
        }
        PaletteSelection.app.value = palette
        let project = try #require(f.store.entry(id)?.project)
        let sheets: [(String, InvestmentSheet)] = [
            ("判断", .form(.init(type: "thesis", record: project.record("thesis", "t1")))), ("数值", .form(.init(type: "observation", record: project.record("observation", "q3")))),
            ("条件", .form(.init(type: "condition", record: project.record("condition", "c1")))), ("处理提醒", .review(try #require(project.openSignals.first))),
            ("修改历史", .history("", "")), ("决策复盘", .snapshot(try #require(project.record("decision", "d1")))), ("项目信息", .info), ("手工录入", .manual),
            ("引文", .quote(try #require(project.record("evidence", "e1")))), ("撤回", .withdraw(try #require(project.materials["m1"]))), ("跟踪来源", .track(project.tracks["gone"])),
            ("模型建议", .suggest)
        ]
        for (name, sheet) in sheets {
            for dark in [false, true] {
                try await ShelfTests().capture(InvestmentSheetView(workspace: f.workspace, project: id, sheet: sheet) { _ in }.environment(prefs),
                                               CGSize(width: name == "决策复盘" ? 800 : 720, height: 660), folder, "表单-\(name)" + (dark ? "-深色" : ""), dark: dark)
            }
        }
        try await ShelfTests().capture(InvestmentInfoForm(store: f.store, entry: nil) { _ in }.environment(prefs), CGSize(width: 600, height: 660), folder, "表单-新建项目")
        try await ShelfTests().capture(InvestmentProfile(workspace: f.workspace).padding(30).environment(prefs), CGSize(width: 740, height: 500), folder, "我的-研究项目")
        let capture = InvestmentCapture(articles: [article], part: 0, quote: "上年同期为 41%")
        try await ShelfTests().capture(InvestmentCaptureSheet(workspace: f.workspace, capture: capture).environment(prefs), CGSize(width: 600, height: 660), folder, "加入研究项目")
        f.store.tabs[id] = .judgement
        f.workspace.open(project: id, fresh: true)
        try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 860, height: 820), folder, "窄窗-判断与证据")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesTheAnalysis() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await fixture()
        let palette = PaletteSelection.app.value
        defer { f.close(); PaletteSelection.app.value = palette }
        f.store.defaults = try #require(UserDefaults(suiteName: testSuite(f.suite)))
        f.store.contact = "research@example.com"
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        let id = try await f.store.create(kind: "enterprise", data: ["name": "封装产线投资", "question": "要不要扩产", "timezone": "Asia/Shanghai", "external": true, "secrets": ["星云计划"],
                                                                     "subjects": [["name": "Example Inc.", "code": "EXM", "market": "美股", "currency": "USD", "cik": "0000320193"]]])
        let text = InvestmentText(body: Self.notice)
        func forecast(_ key: String, _ n: Int, _ value: String) -> InvestmentChange {
            .init("observation", key, ["metric": "gm", "kind": "forecast", "period": InvestmentPeriodField.make("quarter", 2026, n), "value": .text(value), "confirmed": true])
        }
        try await f.store.write(id, Self.basics + [
            .init("metric", "rv", ["name": "营业收入", "unit": "亿美元", "currency": "USD", "scope": "consolidated", "span": "single"]),
            .init("observation", "r2", ["metric": "rv", "kind": "actual", "period": InvestmentPeriodField.make("quarter", 2026, 2), "value": "94.93", "confirmed": true,
                                        "feed": ["provider": "sec", "cik": "0000320193", "entity": "Example Inc.", "tag": "us-gaap/Revenues", "form": "10-Q", "accession": "0000320193-26-000001", "filed": "2026-07-31", "retrieved": 1_797_926_400]]),
            figure(1, "41"), figure(2, "39"), forecast("f3", 3, "41"), forecast("f4", 4, "42")
        ], material: .init(resource: "a", title: "第三季度业绩公告", text: text), materialID: "m1")
        try await f.store.write(id, [
            .init("preview", "p1", ["title": "第三季度财报", "period": InvestmentPeriodField.make("quarter", 2026, 3), "date": "2026-10-28",
                                    "items": [["metric": "gm", "low": "39", "high": "41", "expected": "40", "guidance": "毛利率大致持平", "question": "降价影响有多大？"], ["metric": "rv", "expected": "100"]]])
        ])
        try await f.store.write(id, [
            figure(3, "38"),
            .init("promise", "r1", ["topic": "毛利率", "statement": "第四季度回到 40% 以上", "speaker": "首席财务官，第三季度业绩会", "due": "2027-02-20", "status": "open"]),
            .init("promise", "r3", ["topic": "产能", "statement": "十月底前投产", "due": "2026-10-31", "status": "missed", "reason": "公告称推迟到明年"]),
            .init("variance", "x1", ["metric": "gm", "period": InvestmentPeriodField.make("quarter", 2026, 3), "cause": "judgement", "reason": "低估了降价幅度", "owner": "local", "action": "按季度复核价格", "due": "2027-01-31"]),
            .init("calculation", "v1", ["name": "封装产线", "method": "cashflow", "unit": "亿元", "currency": "CNY", "inputs": .list(
                ["-10", "2", "3", "4", "5", "5"].enumerated().map { ["key": .text("flow-\($0.offset)"), "value": .text($0.element)] } + [["key": "rate", "value": "10"]]),
                "scenarios": [["name": "审慎", "changes": [["key": "scale", "value": "80"]]], ["name": "乐观", "changes": [["key": "rate", "value": "8"]]]],
                "sensitivity": ["row": "rate", "rows": ["8", "10", "12"], "column": "scale", "columns": ["80", "100", "120"]], "note": "折现率取自公司内部要求"]),
            .init("calculation", "v2", ["name": "Example Inc.", "method": "dcf", "terminal": "growth", "unit": "亿美元", "inputs": [["key": "flow-1", "value": "9"], ["key": "flow-2"], ["key": "rate", "value": "9"], ["key": "growth", "value": "3"]]])
        ])
        let steps: [InvestmentValue] = [
            ["key": "s1", "question": "管理层怎么解释毛利率下降？", "kind": "materials", "materials": ["m1"], "round": 1, "state": "pending"],
            ["key": "s2", "question": "毛利过去八个季度怎么变化？", "kind": "facts", "query": .text(InvestmentFilings.conceptURL("0000320193", "us-gaap/GrossProfit")), "round": 1, "state": "pending"],
            ["key": "s3", "question": "年报怎么写价格风险？（pricing pressure）", "kind": "filing", "query": .text(InvestmentFilings.filingsURL("0000320193") + "#10-K"), "round": 1, "state": "pending"]
        ]
        let plan: InvestmentValue = ["question": "毛利率能不能回升？", "state": "draft", "steps": .list(steps), "limits": ["rounds": 2, "minutes": 20, "cost": "0.5"],
                                     "model": "模拟模型", "round": 1, "elapsed": 0, "cost": "0"]
        try await f.store.write(id, [.init("investigation", "i1", plan), .init("investigation", "i2", plan)])
        try await f.store.write(id, [.init("investigation", "i1", base: 1, plan.setting("state", "approved"))])
        try await f.store.write(id, [.init("investigation", "i1", base: 2, plan.setting("state", "running"))])
        let done = [steps[0].setting("state", "done"), steps[1].setting("state", "failed").setting("note", "SEC 暂时无法访问（HTTP 503）。"), steps[2]]
        let position = try #require(InvestmentPassage.locate("上年同期为 41%", in: text))
        try await f.store.write(id, [
            .init("investigation", "i1", base: 3, plan.setting("state", "paused").setting("steps", .list(done)).setting("elapsed", 95).setting("cost", "0.0123")
                .setting("reason", "第 2 步没有完成：SEC 暂时无法访问（HTTP 503）。")),
            .init("finding", "n1", ["investigation": "i1", "step": "s1", "kind": "fact", "text": "毛利率比上年同期的 41% 低。", "material": "m1", "position": position]),
            .init("finding", "n2", ["investigation": "i1", "step": "s1", "kind": "inference", "text": "降价可能还会持续。"]),
            .init("finding", "n3", ["investigation": "i1", "step": "s1", "kind": "unknown", "text": "公告没有说明降价幅度。"]),
            .init("finding", "n4", ["investigation": "i1", "step": "s1", "kind": "next", "text": "向公司询问新合同的价格。"])
        ])
        // A synthetic answer stands for today's check, so opening the pages never reaches the SEC.
        let answer = #"{"filings":{"recent":{"accessionNumber":["0000320193-26-000002"],"filingDate":["2026-10-30"],"reportDate":["2026-09-26"],"form":["10-K"],"primaryDocument":["a.htm"]}}}"#
        f.store.setWatch(id, true)
        await f.store.checkFilings(id, sec: InvestmentSEC { _ in (Data(answer.utf8), 200) })
        #expect(try f.store.newFiling(#require(f.store.entry(id))) == "公司在 2026-10-30 向 SEC 申报了新的 10-K。")
        for choice in AppPalette.allCases {
            PaletteSelection.app.value = choice
            for dark in [false, true] {
                for tab in [InvestmentTab.metrics, .judgement] {
                    f.store.tabs[id] = tab
                    f.workspace.open(project: id, fresh: true)
                    try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1260, height: 2600), folder, "分析-\(choice.title)-\(tab.rawValue)" + (dark ? "-深色" : ""), dark: dark)
                }
            }
        }
        PaletteSelection.app.value = palette
        for dark in [false, true] {
            try await ShelfTests().capture(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .history("", "")) { _ in }.environment(prefs), CGSize(width: 760, height: 660), folder, "分析表单-修改历史" + (dark ? "-深色" : ""), dark: dark)
        }
        // Complete valuations, added after the pages and the history were taken.
        let flows: [InvestmentValue] = [["key": "flow-1", "value": "100"], ["key": "flow-2", "value": "110"], ["key": "flow-3", "value": "121"], ["key": "rate", "value": "10"],
                                        ["key": "growth", "value": "3"], ["key": "debt", "value": "200", "note": "取自年报"], ["key": "shares", "value": "50"]]
        try await f.store.write(id, [
            .init("calculation", "v3", ["name": "Example Inc.", "method": "dcf", "terminal": "growth", "unit": "亿美元", "currency": "USD", "inputs": .list(flows),
                                        "scenarios": [["name": "审慎", "changes": [["key": "scale", "value": "85"], ["key": "growth", "value": "2"]]]],
                                        "sensitivity": ["row": "rate", "rows": ["9", "10"], "column": "growth", "columns": ["2", "3", "9"]]]),
            .init("calculation", "v4", ["name": "Example Inc.", "method": "multiple", "basis": "equity", "unit": "亿美元", "currency": "USD", "inputs": [["key": "base", "value": "12"], ["key": "shares", "value": "4"]],
                                        "peers": [["name": "甲公司", "multiple": "18", "note": "年报，2026-12-01"], ["name": "乙公司", "multiple": "25"], ["name": "丙公司", "multiple": "20.5"]],
                                        "scenarios": [["name": "审慎", "changes": [["key": "base", "value": "9"]]]]])
        ])
        let project = try #require(f.store.entry(id)?.project)
        let sheets: [(String, InvestmentSheet)] = [
            ("数据来源", .sources), ("SEC导入", .importing), ("常用指标", .starters), ("财报预期", .preview), ("投资现金流", .calculation(project.record("calculation", "v1"))),
            ("新建估值", .calculation(nil)), ("现金流折现", .calculation(project.record("calculation", "v3"))), ("可比倍数", .calculation(project.record("calculation", "v4"))), ("调查计划", .plan(project.record("investigation", "i2"))), ("项目信息", .info),
            ("承诺", .form(.init(type: "promise", record: project.record("promise", "r3")))), ("偏差", .form(.init(type: "variance", record: project.record("variance", "x1"))))
        ]
        for (name, sheet) in sheets {
            for dark in [false, true] {
                let view = InvestmentSheetView(workspace: f.workspace, project: id, sheet: sheet) { _ in }.environment(prefs), size = CGSize(width: 760, height: 660), title = "分析表单-\(name)" + (dark ? "-深色" : "")
                try await ShelfTests().capture(view, size, folder, title, dark: dark)
                guard case .calculation(.some) = sheet else { continue }
                // The rest of a long form, further down.
                try await ShelfTests().capture(view.defaultScrollAnchor(.center), size, folder, title + "-中段", dark: dark)
                try await ShelfTests().capture(view.defaultScrollAnchor(.bottom), size, folder, title + "-末段", dark: dark)
            }
        }
        try await ShelfTests().capture(InvestmentListSheet(store: f.store) { _ in }.environment(prefs), CGSize(width: 660, height: 560), folder, "分析表单-批量新建")
        f.store.tabs[id] = .metrics
        f.workspace.open(project: id, fresh: true)
        try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 860, height: 2600), folder, "分析-窄窗-指标")
    }

    /// A project about rivals: how it is made, its decisions page and the diary form.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesACompetitionProject() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await fixture()
        defer { f.close() }
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        let id = try await f.store.create(kind: "competition", data: ["name": "封装设备的竞争格局", "question": "对手靠什么取胜？", "topic": "竞争分析", "timezone": "Asia/Shanghai"])
        try await f.store.write(id, [
            .init("decision", "d1", ["kind": "diary", "action": "respond", "reason": "对手下调报价后，两家客户要求重新议价。", "date": "2026-11-01"]),
            .init("decision", "d2", ["kind": "diary", "action": "track", "reason": "等对手公布第四季度产能。", "date": "2026-11-20"])
        ])
        f.store.tabs[id] = .reports
        for dark in [false, true] {
            let new = SheetWindow(InvestmentInfoForm(store: f.store, entry: nil) { _ in }.environment(prefs), dark: dark)
            defer { new.window.close() }
            let topics = try await new.menu(showing: "不设定")
            topics.performActionForItem(at: try #require(topics.items.firstIndex { $0.title == "竞争分析" }))
            try await new.capture(folder, "竞争-新建项目")
            let diary = SheetWindow(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .form(.init(type: "decision", title: "写研究日记"))) { _ in }.environment(prefs), dark: dark)
            defer { diary.window.close() }
            try await diary.capture(folder, "竞争-写日记")
            #expect(try await diary.menu(showing: "继续跟踪").items.map(\.title) == ["继续跟踪", "调整判断", "建议应对"])
            f.workspace.open(project: id, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1260, height: 1000), folder, "竞争-报告与决策" + (dark ? "-深色" : ""), dark: dark)
        }
    }

    /// Records written before the wording became neutral still show, in the words used now.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesOlderRecordsInNeutralWords() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await fixture()
        defer { f.close() }
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        let id = try await f.store.create(kind: "security", data: ["name": "设备更新节奏", "topic": "投资策略", "timezone": "Asia/Shanghai"])
        try await f.store.write(id, ["buy", "add", "reduce", "sell", "hold"].enumerated().map { index, action -> InvestmentChange in
            let data: InvestmentValue = ["kind": "diary", "action": .text(action), "reason": .text("记录 \(index + 1)"), "date": .text("2026-11-0\(index + 1)")]
            return .init("decision", "d\(index)", data)
        })
        let entry = try #require(f.store.entry(id))
        #expect(InvestmentLabel.topic(entry.project.info) == "策略研究")
        f.store.tabs[id] = .reports
        for dark in [false, true] {
            let new = SheetWindow(InvestmentInfoForm(store: f.store, entry: nil) { _ in }.environment(prefs), dark: dark)
            defer { new.window.close() }
            let topics = try await new.menu(showing: "不设定")
            topics.performActionForItem(at: try #require(topics.items.firstIndex { $0.title == "策略研究" }))
            try await new.capture(folder, "中性措辞-新建策略研究")
            let info = SheetWindow(InvestmentInfoForm(store: f.store, entry: entry) { _ in }.environment(prefs), dark: dark)
            defer { info.window.close() }
            #expect(try await info.menu(showing: "策略研究").items.contains { $0.title == "策略研究" && $0.state == .on })
            try await info.capture(folder, "中性措辞-项目信息")
            let diary = SheetWindow(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .form(.init(type: "decision", title: "写研究日记"))) { _ in }.environment(prefs), dark: dark)
            defer { diary.window.close() }
            #expect(try await diary.menu(showing: "关注").items.map(\.title) == ["关注", "投入", "追加投入", "减少投入", "退出", "维持不变"])
            try await diary.capture(folder, "中性措辞-写日记")
            f.workspace.open(project: id, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1260, height: 1000), folder, "中性措辞-报告与决策" + (dark ? "-深色" : ""), dark: dark)
        }
    }

    /// Withdrawing a material, and what the pages show of it afterwards.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesAWithdrawnMaterial() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await fixture()
        defer { f.close() }
        let prefs = ReaderPreferences(defaults: nil, selection: .app), id = try await project(f.store)
        let context = "本季综合毛利率为 38%，上年同期为 41%。公司假设下半年销量增长 10%，原材料价格保持在九月底的水平，新产线在十一月投产。如果客户推迟验收，或价格继续下降超过 5%，这一预测不再成立。口径为合并报表，不含政府补助，也不含一次性的存货跌价准备。"
        let text = InvestmentText(body: "云川半导体公布第三季度业绩。\n\n" + context + "\n\n存货周转 96 天，比上季度增加 8 天。")
        func quote(_ words: String, _ material: String, _ text: InvestmentText) throws -> InvestmentValue {
            ["material": .text(material), "position": try #require(InvestmentPassage.locate(words, in: text)), "nature": "disclosed"]
        }
        let note = InvestmentText(body: "渠道访谈：上季度毛利率约为 39%。")
        try await f.store.write(id, Self.basics)
        try await f.store.write(id, [
            figure(3, "38"), .init("evidence", "e1", quote("综合毛利率为 38%", "m1", text)), .init("evidence", "e2", quote("存货周转 96 天", "m1", text)),
            .init("link", "l1", ["evidence": "e1", "target": ["type": "observation", "id": "q3"], "relation": "supports"]),
            .init("link", "l2", ["evidence": "e1", "target": ["type": "thesis", "id": "t1"], "relation": "opposes"]),
            .init("link", "l3", ["evidence": "e2", "target": ["type": "thesis", "id": "t1"], "relation": "opposes"])
        ], material: .init(resource: "a", title: "云川半导体 2026 年第三季度业绩深度报告：毛利率、存货与新产线投产进度", text: text, published: "2026-10-28"), materialID: "m1")
        try await f.store.write(id, [
            figure(2, "39"), .init("evidence", "e3", quote("上季度毛利率约为 39%", "m2", note)),
            .init("link", "l4", ["evidence": "e3", "target": ["type": "observation", "id": "q2"], "relation": "supports"]),
            .init("link", "l5", ["evidence": "e3", "target": ["type": "thesis", "id": "t1"], "relation": "opposes"])
        ], material: .init(kind: "manual", resource: "", title: "渠道访谈", text: note), materialID: "m2")
        // A report made from the first one, and a source that stays, with a title as long.
        let derived = InvestmentText(body: "据业绩报告，毛利率连续两季低于 40%。")
        try await f.store.write(id, [
            .init("report", "r1", ["title": "毛利率复核", "material": "m3", "materials": ["m1"], "asOf": "2026-11-01"]), .init("evidence", "e4", quote("连续两季低于 40%", "m3", derived)),
            .init("link", "l6", ["evidence": "e4", "target": ["type": "thesis", "id": "t1"], "relation": "opposes"])
        ], material: .init(kind: "manual", resource: "", title: "毛利率复核", text: derived), materialID: "m3")
        let kept = InvestmentText(body: "第一季度毛利率为 41%。")
        try await f.store.write(id, [
            figure(1, "41"), .init("evidence", "e5", quote("第一季度毛利率为 41%", "m4", kept)),
            .init("link", "l7", ["evidence": "e5", "target": ["type": "observation", "id": "q1"], "relation": "supports"])
        ], material: .init(kind: "manual", resource: "", title: "云川半导体 2026 年第一季度业绩深度报告：毛利率、存货与新产线投产进度", text: kept), materialID: "m4")
        let material = try #require(f.store.entry(id)?.project.materials["m1"])
        for dark in [false, true] {
            let plain = SheetWindow(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .withdraw(try #require(f.store.entry(id)?.project.materials["m2"]))) { _ in }.environment(prefs), dark: dark)
            defer { plain.window.close() }
            try await plain.capture(folder, "撤回-没有报告")
            let sheet = SheetWindow(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .withdraw(material)) { _ in }.environment(prefs), dark: dark)
            defer { sheet.window.close() }
            try await sheet.capture(folder, "撤回-保留段落")
            try await sheet.click("保留引用过", until: "保留引用过")
            try await sheet.capture(folder, "撤回-不保留段落")
        }
        // The report was withdrawn earlier, and its passage was kept.
        try await f.store.withdraw(id, "m3")
        for dark in [false, true] {
            let sheet = SheetWindow(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .withdraw(try #require(f.store.entry(id)?.project.materials["m1"]))) { _ in }.environment(prefs), dark: dark)
            defer { sheet.window.close() }
            try await sheet.capture(folder, "撤回-报告留有摘录")
        }
        try await f.store.withdraw(id, "m1")
        try await f.store.withdraw(id, "m2", excerpts: false)
        let evidence = try #require(f.store.entry(id)?.project.record("evidence", "e1"))
        for dark in [false, true] {
            let suffix = dark ? "-深色" : ""
            for tab in [InvestmentTab.metrics, .judgement] {
                f.store.tabs[id] = tab
                f.workspace.open(project: id, fresh: true)
                try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1260, height: 1000), folder, "撤回后-\(tab.rawValue)" + suffix, dark: dark)
            }
            let sheet = SheetWindow(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .excerpt(evidence)) { _ in }.environment(prefs), dark: dark)
            defer { sheet.window.close() }
            try await sheet.capture(folder, "撤回后-摘录")
        }
    }

    /// What the import shows after reading, with made-up answers. The product code is untouched and nothing reaches the SEC.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesWhatTheImportFound() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        SyntheticSEC.exchange()
        defer { SyntheticSEC.exchange() }
        try #require(URLSessionConfiguration.ephemeral.protocolClasses?.first == SyntheticSEC.self)
        let f = try await fixture()
        defer { f.close() }
        f.store.defaults = try #require(UserDefaults(suiteName: testSuite(f.suite)))
        f.store.contact = "research@example.com"
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        let id = try await f.store.create(kind: "security", data: ["name": "Example Inc.", "timezone": "Asia/Shanghai",
                                                                   "subjects": [["name": "Example Inc.", "code": "EXM", "market": "美股", "currency": "USD", "cik": "0000320193"]]])
        // An earlier import, before the company corrected the second quarter, and a figure typed by hand.
        let concept = InvestmentFilings.concepts[0], tag = concept.tags[0]
        let earlier = try #require(try InvestmentFilings.series(Data(SyntheticSEC.revenue(tag, corrected: false).utf8), kind: "quarter"))
        try await f.store.writeAll(id, InvestmentFilings.merge(earlier, concept, into: try #require(f.store.entry(id)?.project), periods: 1, confirmed: true, now: InvestmentStore.now).changes)
        try await f.store.write(id, [.init("observation", "own", ["metric": .text(InvestmentFilings.metricID(earlier)), "kind": "actual", "value": "88", "confirmed": true,
                                                                  "period": InvestmentPeriodField.make("quarter", 2026, 1)])])
        for dark in [false, true] {
            let view = InvestmentSheetView(workspace: f.workspace, project: id, sheet: .importing) { _ in }.environment(prefs)
            let sheet = SheetWindow(view, dark: dark)
            defer { sheet.window.close() }
            try await sheet.click("读取", until: "重新选择")
            try await sheet.capture(folder, "分析表单-SEC导入结果")
        }
    }

    /// What a plan sends and costs with a paid model, and what is said about an address that can't be opened. Nothing is sent.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesWhatAPlanCosts() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await fixture()
        defer { f.close() }
        f.store.defaults = try #require(UserDefaults(suiteName: testSuite(f.suite)))
        f.store.contact = "research@example.com"
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        let jobs = try #require(f.workspace.jobs)
        jobs.setProvider(.claude, for: .report)
        jobs.setModel("claude-sonnet-5-5", for: .report)
        let id = try await f.store.create(kind: "security", data: ["name": "Example Inc.", "timezone": "Asia/Shanghai", "external": true,
                                                                   "subjects": [["name": "Example Inc.", "code": "EXM", "market": "美股", "currency": "USD", "cik": "0000320193"]]])
        try await f.store.write(id, [], material: .init(resource: "a", title: "第三季度业绩公告", text: InvestmentText(body: Self.notice), model: .external), materialID: "m1")
        try await f.store.write(id, [.init("investigation", "i1", [
            "question": "毛利率能不能回升？", "state": "draft", "limits": ["rounds": 2, "minutes": 20, "cost": "0.5"], "model": .text(jobs.target(.report).description), "round": 1, "elapsed": 0, "cost": "0",
            "steps": [["key": "s1", "question": "管理层怎么解释毛利率下降？", "kind": "materials", "materials": ["m1"], "round": 1, "state": "pending"],
                      ["key": "s2", "question": "毛利过去八个季度怎么变化？", "kind": "facts", "query": .text(InvestmentFilings.conceptURL("0000320193", "us-gaap/GrossProfit")), "round": 1, "state": "pending"],
                      ["key": "s3", "question": "年报怎么写价格风险？（pricing pressure）", "kind": "filing", "query": .text(InvestmentFilings.filingsURL("0000320193") + "#10-K"), "round": 1, "state": "pending"]]
        ])])
        let plan = try #require(f.store.entry(id)?.project.record("investigation", "i1"))
        for dark in [false, true] {
            let costs = SheetWindow(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .plan(plan)) { _ in }.environment(prefs), dark: dark)
            defer { costs.window.close() }
            try await costs.capture(folder, "分析表单-调查计划费用")
            for (address, name) in [("公告第 4 页", "网址提示"), ("www.hkexnews.hk/a.pdf", "来源限制")] {
                let manual = SheetWindow(InvestmentSheetView(workspace: f.workspace, project: id, sheet: .manual) { _ in }.environment(prefs), dark: dark)
                defer { manual.window.close() }
                try await manual.type(address, into: "可不填")
                try await manual.capture(folder, "表单-手工录入" + name)
            }
        }
    }
}

/// A sheet in a window of its own that can be used before its picture is taken.
@MainActor private struct SheetWindow {
    let window: NSWindow
    let view: NSView
    let suffix: String

    init(_ sheet: some View, dark: Bool) {
        let size = CGSize(width: 760, height: 660)
        view = NSHostingView(rootView: sheet.environment(\.colorScheme, dark ? .dark : .light).frame(width: size.width, height: size.height))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        suffix = dark ? "-深色" : ""
    }

    private func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    private func settle() async throws {
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
    }

    private func picture() throws -> NSBitmapImageRep {
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    /// Where a label stands, in the coordinates of the window. SwiftUI leaves controls in a scroll view out of the accessibility tree.
    private func position(_ label: String) throws -> CGPoint? {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.customWords = [label]
        try VNImageRequestHandler(cgImage: try #require(picture().cgImage)).perform([request])
        let lines = (request.results ?? []).map { line in (line.boundingBox, line.topCandidates(3).map { $0.string.filter { !$0.isWhitespace } }) }
        // The mark of a checkbox may be read as part of its label, so part of a line will do.
        guard let box = (lines.first { $0.1.contains(label) } ?? lines.first { $0.1.contains { $0.contains(label) } })?.0 else { return nil }
        return CGPoint(x: box.midX * view.bounds.width, y: box.midY * view.bounds.height)
    }

    private func press(_ label: String) throws {
        let point = try #require(try position(label), "找不到「\(label)」")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
    }

    func click(_ label: String, until done: String) async throws {
        try await settle()
        try press(label)
        for _ in 0..<20 {
            try await settle()
            if try position(done) != nil { return }
        }
        Issue.record("点击「\(label)」后没有出现「\(done)」")
    }

    /// Opens the menu that shows this value and closes it again. SwiftUI fills a menu only then.
    func menu(showing value: String) async throws -> NSMenu {
        try await settle()
        let reader = MenuReader()
        NotificationCenter.default.addObserver(reader, selector: #selector(MenuReader.opened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(reader) }
        try press(value)
        for _ in 0..<20 where reader.menu == nil { try await settle() }
        return try #require(reader.menu, "「\(value)」没有打开选单")
    }

    func type(_ text: String, into placeholder: String) async throws {
        try await settle()
        let field = try #require(views(view).compactMap { $0 as? NSTextField }.first { $0.placeholderString == placeholder || $0.placeholderAttributedString?.string == placeholder })
        window.makeFirstResponder(field)
        try #require(field.currentEditor() as? NSTextView).insertText(text, replacementRange: NSRange(location: 0, length: 0))
    }

    /// From the top of the form down to its end.
    func capture(_ folder: URL, _ name: String) async throws {
        try await settle()
        let scroll = views(view).compactMap { $0 as? NSScrollView }.max { $0.frame.height < $1.frame.height }
        let page = scroll?.contentView.bounds.height ?? 0, end = max(0, (scroll?.documentView?.frame.height ?? 0) - page)
        for (index, top) in (Array(stride(from: 0, to: end, by: max(1, page - 40))) + [end]).enumerated() {
            if let scroll {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: top))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try await settle()
            try #require(picture().representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("原生\(name)\(suffix)-\(index + 1).png"))
        }
    }
}

@MainActor private final class MenuReader: NSObject {
    var menu: NSMenu?

    @objc func opened(_ notification: Notification) {
        menu = notification.object as? NSMenu
        menu?.cancelTrackingWithoutAnimation()
    }
}

/// Answers every request to the SEC on this Mac.
private final class SyntheticSEC: URLProtocol, @unchecked Sendable {
    /// Puts this class into the sessions the import makes, and takes it out again.
    static func exchange() {
        guard let real = class_getClassMethod(URLSessionConfiguration.self, #selector(getter: URLSessionConfiguration.ephemeral)),
              let own = class_getClassMethod(URLSessionConfiguration.self, #selector(getter: URLSessionConfiguration.syntheticEphemeral)) else { return }
        method_exchangeImplementations(real, own)
    }

    private static func row(_ start: String, _ end: String, _ value: Int, _ part: String, _ filed: String, _ number: Int) -> String {
        "{\"start\":\"\(start)\",\"end\":\"\(end)\",\"val\":\(value),\"accn\":\"0000320193-26-00000\(number)\",\"fy\":2026,\"fp\":\"\(part)\",\"form\":\"10-Q\",\"filed\":\"\(filed)\"}"
    }

    private static func answer(_ tag: String, _ rows: [String]) -> String {
        let parts = tag.split(separator: "/")
        return "{\"cik\":320193,\"taxonomy\":\"\(parts[0])\",\"tag\":\"\(parts[1])\",\"entityName\":\"Example Inc.\",\"units\":{\"USD\":[" + rows.joined(separator: ",") + "]}}"
    }

    static func revenue(_ tag: String, corrected: Bool) -> String {
        var rows = [row("2026-01-01", "2026-03-31", 9_000_000_000, "Q1", "2026-05-01", 1), row("2026-04-01", "2026-06-30", 9_493_000_000, "Q2", "2026-07-31", 2)]
        if corrected { rows += [row("2026-04-01", "2026-06-30", 9_310_000_000, "Q2", "2026-08-20", 3), row("2026-07-01", "2026-09-30", 10_240_000_000, "Q3", "2026-10-30", 4)] }
        return answer(tag, rows)
    }

    private static func body(_ url: URL) -> String? {
        if url.path.hasPrefix("/submissions/") {
            return #"{"filings":{"recent":{"accessionNumber":["0000320193-26-000004","0000320193-26-000002","0000320193-26-000001","0000320193-26-000000"],"filingDate":["2026-10-30","2026-07-31","2026-05-01","2026-02-20"],"reportDate":["2026-09-30","2026-06-30","2026-03-31","2025-12-31"],"form":["10-Q","10-Q","10-Q","10-K"],"primaryDocument":["d.htm","c.htm","b.htm","a.htm"]}}}"#
        }
        if let tag = InvestmentFilings.concepts[0].tags.prefix(2).first(where: { url.path.hasSuffix("/" + $0 + ".json") }) { return revenue(tag, corrected: true) }
        let cash = "us-gaap/NetCashProvidedByUsedInOperatingActivities"
        guard url.path.hasSuffix("/" + cash + ".json") else { return nil }
        return answer(cash, [row("2026-01-01", "2026-03-31", 2_100_000_000, "Q1", "2026-05-01", 1), row("2026-01-01", "2026-06-30", 4_400_000_000, "Q2", "2026-07-31", 2),
                             row("2026-01-01", "2026-09-30", 6_900_000_000, "Q3", "2026-10-30", 4)])
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host()?.hasSuffix("sec.gov") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let body = Self.body(url)
        guard let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private extension URLSessionConfiguration {
    @objc class var syntheticEphemeral: URLSessionConfiguration {
        // The two are exchanged while this runs, so this asks for the real one.
        let config = syntheticEphemeral
        config.protocolClasses = [SyntheticSEC.self] + (config.protocolClasses ?? [])
        return config
    }
}
