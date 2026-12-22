import AppKit
import SparkCore
import SwiftUI
import Testing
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
            UserDefaults.standard.removePersistentDomain(forName: suite)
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
        return Fixture(root: root, workspace: Workspace(local: library, defaults: try #require(UserDefaults(suiteName: suite))), suite: suite)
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

    @Test func withdrawingLocksTheFiguresItBacked() async throws {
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
        try await f.store.withdraw(id, "m1")
        let project = try #require(f.store.entry(id)?.project)
        #expect(project.record("observation", "q3").map(project.isLocked) == true)
        #expect(project.openSignals.first?.text("result") == "unverified")
        #expect(project.record("evidence", "e1").flatMap { f.store.quote(id, $0) } == nil)
        #expect(project.record("thesis", "t1") != nil)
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
        try await ShelfTests().capture(InvestmentInfoForm(store: f.store, entry: nil) { _ in }.environment(prefs), CGSize(width: 520, height: 660), folder, "表单-新建项目")
        try await ShelfTests().capture(InvestmentProfile(workspace: f.workspace).padding(30).environment(prefs), CGSize(width: 740, height: 500), folder, "我的-研究项目")
        let capture = InvestmentCapture(articles: [article], part: 0, quote: "上年同期为 41%")
        try await ShelfTests().capture(InvestmentCaptureSheet(workspace: f.workspace, capture: capture).environment(prefs), CGSize(width: 600, height: 660), folder, "加入研究项目")
        f.store.tabs[id] = .judgement
        f.workspace.open(project: id, fresh: true)
        try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 860, height: 820), folder, "窄窗-判断与证据")
    }
}
