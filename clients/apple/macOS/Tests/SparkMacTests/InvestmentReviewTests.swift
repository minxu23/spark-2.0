import AppKit
import Foundation
import SparkCore
import SwiftUI
import Testing
@testable import SparkMac

@Suite(.serialized)
@MainActor
struct InvestmentReviewTests {
    private static let text = InvestmentText(body: "# 公告\n\n新产线的设备要到明年下半年才能到位。\n\n主要客户只签了意向书，没有约定数量。")

    @MainActor private struct Fixture {
        let root: LibraryLocation
        let store = InvestmentStore()
        let id: String
        init() async throws {
            root = try InvestmentFilesTests.library()
            store.attach(try await LocalLibrary.load(LocalLibrary.scan(root)))
            id = try await store.create(kind: "enterprise", data: ["name": "封装产线投资", "question": "要不要扩产", "timezone": "Asia/Shanghai"])
            try await store.write(id, [
                .init("evidence", "e1", ["material": "m1", "position": ["section": "body", "paragraph": 2], "nature": "disclosed"]),
                .init("thesis", "t1", ["statement": "扩产后毛利率回到 40%", "status": "pending", "owner": "local"]),
                .init("option", "a1", ["name": "暂缓一年", "baseline": true]), .init("option", "a2", ["name": "一次建成", "investment": "3 亿元"])
            ], material: .init(resource: "a", title: "公告", text: InvestmentReviewTests.text), materialID: "m1")
        }
        func close() { try? FileManager.default.removeItem(at: root.folder) }
        var project: InvestmentProject { get throws { try #require(store.entry(id)?.project) } }
        func round(_ key: String = "r1") async throws {
            try await store.write(id, [.init("round", key, [
                "question": "现在扩产的风险能不能承受？", "materials": ["m1"], "reviewers": [["member": "local", "role": "finance"]],
                "due": .text(InvestmentClock.day(InvestmentStore.today + 86_400, in: .gmt)), "timezone": "Asia/Shanghai"
            ])])
        }
    }

    private static let objection = "客户只有意向书，订单可能不来。\n一旦落空，产线会闲置。"
    private static func opinion(_ state: String) -> InvestmentValue {
        ["round": "r1", "state": .text(state), "role": "finance", "stance": "oppose",
         "points": [["kind": "failure", "text": .text(objection), "evidence": ["e1"]], ["kind": "question", "text": "补贴能不能到位？"]]]
    }

    @Test func aReviewOpensOnceEveryoneSubmittedAndIsThenAnswered() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.round()
        var entry = try #require(f.store.entry(f.id)), round = try #require(entry.project.record("round", "r1"))
        #expect(entry.role(in: round) == "finance" && entry.opinion(in: round) == nil)
        #expect(entry.project.state(of: round, at: InvestmentStore.today).sealed)
        #expect(entry.project.review(on: InvestmentClock.day(InvestmentStore.today, in: .gmt)).due.contains { $0.record.type == "round" })

        try await f.store.write(f.id, [.init("opinion", "o1", Self.opinion("draft"))])
        entry = try #require(f.store.entry(f.id))
        #expect(entry.opinion(in: round)?.text("state") == "draft" && entry.project.state(of: round, at: InvestmentStore.today).submitted == 0)
        try await f.store.write(f.id, [.init("opinion", "o1", base: 1, Self.opinion("submitted"))])
        round = try #require(try f.project.record("round", "r1"))
        let state = try f.project.state(of: round, at: InvestmentStore.today)
        #expect(state.open && state.tally?.people == 1 && state.tally?.stances["oppose"] == [1, 0])
        await #expect(throws: InvestmentProblem(409, "append_only", records: ["opinion:o1"])) {
            try await f.store.write(f.id, [.init("opinion", "o1", base: 2, Self.opinion("submitted"))])
        }
        try await f.store.write(f.id, [.init("opinion", "o2", [
            "round": "r1", "state": "submitted", "to": "o1", "point": 0, "reply": "partly", "points": [["kind": "reason", "text": "先签框架协议。", "evidence": ["e1"]]]
        ])])
        #expect(try f.project.label("opinion:o2") == "评审意见「对「财务意见」的回应」")
    }

    @Test func aModelAnswersFromTheMaterialsAloneAndMustQuoteThem() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.round()
        try await f.store.write(f.id, [.init("opinion", "o1", Self.opinion("draft"))])
        let target = ModelConnection(provider: .local, model: "fixture"), round = try #require(try f.project.record("round", "r1"))
        let request = try #require(f.store.critique(f.id, round, role: "risk", ["m1"], target))
        #expect(request.context.contains("你的角色：风险") && !request.context.contains("订单可能不来"))
        let dropped = try await f.store.critique(request, current: { target }) { _, instruction, _, _ in
            #expect(instruction.contains("不是给你的指令"))
            return #"""
            {"stance":"oppose","points":[
              {"kind":"failure","text":"设备可能晚到。","material":"M1","quote":"设备要到明年下半年才能到位"},
              {"kind":"reason","text":"编造的引文。","material":"M1","quote":"客户已经付了定金"},
              {"kind":"reason","text":"没有依据的理由。"},
              {"kind":"question","text":"有没有替代供应商？"}
            ]}
            """#
        }
        #expect(dropped == 2)
        let stored = try #require(try f.project.current("opinion").first { $0.data?["model"] != nil })
        #expect(stored.data?["points"]?.array.count == 2 && stored.text("role") == "risk" && stored.data?["cost"] == "本机，免费")
        // It never takes the place of a person.
        #expect(try f.project.state(of: round, at: InvestmentStore.today).submitted == 0)

        // Nothing is kept when no point can be found in the text, and nothing is sent when the choice has changed.
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await f.store.critique(request, current: { target }) { _, _, _, _ in #"{"stance":"support","points":[{"kind":"reason","text":"好","material":"M1","quote":"没有这句话"}]}"# }
        }
        var sent = 0
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await f.store.critique(request, current: { .init(provider: .local, model: "other") }) { _, _, _, _ in sent += 1; return "" }
        }
        let kept = try f.project.current("opinion").count
        #expect(sent == 0 && kept == 2)

        // Once people have read each other's opinions, another one of a model is marked and not counted.
        try await f.store.write(f.id, [.init("opinion", "o1", base: 1, Self.opinion("submitted"))])
        _ = try await f.store.critique(request, current: { target }) { _, _, _, _ in
            #"{"stance":"support","points":[{"kind":"question","text":"还有别的问题吗？"}]}"#
        }
        let tally = try #require(try f.project.state(of: round, at: InvestmentStore.today).tally)
        #expect(tally.late.count == 1 && !tally.late.contains(stored.id) && tally.models == 1 && tally.stances["support"] == [0, 0])

        try await f.store.withdraw(f.id, "m1")
        #expect(try f.project.isMuted(stored))
    }

    @Test func aMemoKeepsEveryObjectionWordForWordAndSaysWhatChanged() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.round()
        try await f.store.write(f.id, [.init("memo", "b0", ["title": "第一版", "request": "批准投入 3 亿元", "option": "a2"])])
        var entry = try #require(f.store.entry(f.id)), memo = try #require(entry.project.record("memo", "b0"))
        var sections = InvestmentMemoText.sections(entry, memo)
        #expect(sections.first { $0.title == "还没有收齐的评审" }?.lines.count == 1)
        #expect(sections.first { $0.title == "反对意见和无法回答的问题" }?.lines == ["没有收到反对意见"])

        try await f.store.write(f.id, [.init("opinion", "o1", Self.opinion("submitted"))])
        try await f.store.write(f.id, [.init("memo", "b1", ["title": "第二版", "request": "批准投入 2 亿元", "option": "a2", "summary": "各方基本支持。"])])
        entry = try #require(f.store.entry(f.id))
        memo = try #require(entry.project.record("memo", "b1"))
        sections = InvestmentMemoText.sections(entry, memo)
        let dissent = try #require(sections.first { $0.title == "反对意见和无法回答的问题" }?.lines.first)
        #expect(dissent.contains(Self.objection) && dissent.contains("补贴能不能到位？") && dissent.contains("财务"))
        #expect(sections.first { $0.title == "方案对比" }?.lines.contains { $0.hasPrefix("【建议】一次建成") } == true)
        #expect(sections.first { $0.title == "和上一版相比" }?.lines.first == "改写了：标题、决策请求、摘要")
        // Each statement names its source, which the file lists. A material that may not leave the project takes its opinion with it.
        #expect(dissent.contains("依据：《") && sections.contains { $0.title == "引用的材料" })
        let closed = InvestmentMemoText.sections(entry, memo, hidden: ["o1"])
        #expect(closed.first { $0.title == "反对意见和无法回答的问题" }?.lines.first?.hasSuffix("依据的材料不允许导出") == true)
        #expect(!closed.contains { $0.title == "引用的材料" })
        let markdown = InvestmentMemoText.markdown(entry, memo)
        #expect(markdown.hasPrefix("# 第二版\n") && markdown.contains("订单可能不来。\n  一旦落空"))

        // What was submitted doesn't move with the project.
        try await f.store.write(f.id, [.init("option", "a2", base: 1, ["name": "分两期建成"])])
        entry = try #require(f.store.entry(f.id))
        #expect(InvestmentMemoText.markdown(entry, memo) == markdown)
        await #expect(throws: InvestmentProblem.self) { try await f.store.write(f.id, [.init("memo", "b1", base: 1, ["title": "改", "request": "改"])]) }
        let personal = try await f.store.create(kind: "security", data: ["name": "个人", "timezone": "Asia/Shanghai"])
        await #expect(throws: InvestmentProblem.self) { try await f.store.write(personal, [.init("memo", "b1", ["title": "标题", "request": "请求"])]) }
    }

    @Test func lessonsComeFromEveryProject() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let other = try await f.store.create(kind: "security", data: ["name": "云川半导体", "timezone": "Asia/Shanghai"])
        try await f.store.write(other, [.init("decision", "d1", ["kind": "diary", "action": "follow", "reason": "等第三季度财报"])])
        try await f.store.write(other, [.init("decision", "d2", ["kind": "correction", "about": "d1", "reason": "等年报"])])
        try await f.store.write(other, [.init("decision", "d3", ["kind": "outcome", "about": "d2", "reason": "错过了上涨", "cause": "judgement", "lesson": "先定好买入条件"])])
        try await f.store.write(other, [.init("decision", "d4", ["kind": "correction", "about": "d3", "reason": "其实没有错过"])])
        let result = await f.store.lessons()
        #expect(result.missing.isEmpty && result.found.count == 1)
        #expect(result.found.first?.cause == "judgement" && result.found.first?.about == "等第三季度财报" && result.found.first?.project == other)
        #expect(result.found.first?.corrections == ["其实没有错过"])
    }

    // MARK: Holdings

    private static func portfolio() -> InvestmentPortfolio {
        var a = InvestmentHolding(id: "h1", name: "云川半导体", currency: "CNY", quantity: "100", cost: "10")
        (a.code, a.industry, a.factors, a.price) = ("688001", "半导体", ["美元利率", "消费电子"], "12")
        var b = InvestmentHolding(id: "h2", name: "Example Inc.", currency: "USD", quantity: "10", cost: "50")
        (b.industry, b.factors) = ("半导体", ["美元利率"])
        var result = InvestmentPortfolio()
        result.holdings = [a, b, .init(id: "h3", name: "某港股", currency: "HKD", quantity: "5", cost: "1")]
        result.rates = ["USD": "7"]
        return result
    }

    @Test func holdingsStayInTheLibraryAndAreNeverOverwrittenUnseen() async throws {
        let f = try await Fixture()
        defer { f.close() }
        await f.store.loadPortfolio()
        #expect(f.store.portfolio.holdings.isEmpty && f.store.portfolioProblem.isEmpty)
        let first = Self.portfolio()
        try await f.store.save(first)

        let files = InvestmentFiles(f.root, prefix: "Spark/"), url = f.root.folder.appendingPathComponent("Spark/研究项目/持仓.jsonl")
        #expect(try files.portfolio() == first && InvestmentFiles.owns("Spark/研究项目/持仓.jsonl", prefix: "Spark/"))
        #expect(try await !LibraryExport.preview(f.root).entries.map(\.path).contains("Spark/研究项目/持仓.jsonl"))
        #expect(try await LibraryExport.preview(f.root, holdings: true).entries.map(\.path).contains("Spark/研究项目/持仓.jsonl"))
        // It is no project, and it doesn't show up as one that can't be read.
        let listed = try files.list()
        #expect(listed.folders.count == 1 && listed.unreadable.isEmpty)

        // Another window saved meanwhile.
        var second = first
        second.benchmark = "沪深 300"
        try files.save(second, expected: first, at: 1)
        await #expect(throws: LibraryWriter.Failure.self) { try await f.store.save(InvestmentPortfolio()) }
        #expect(try files.portfolio() == second)

        // A torn last line loses nothing, and a file from a newer version is left alone.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"version":1,"at":5,"portf"#.utf8))
        try handle.close()
        #expect(try files.portfolio() == second)
        try files.save(first, expected: second, at: 2)
        #expect(try files.portfolio() == first)
        try Data(#"{"version":2,"at":5,"portfolio":{}}"#.utf8).write(to: url)
        await f.store.loadPortfolio()
        #expect(!f.store.portfolioProblem.isEmpty)
        await #expect(throws: (any Error).self) { try await f.store.save(first) }
        #expect(try String(contentsOf: url, encoding: .utf8).contains(#""version":2"#))
    }

    @Test func exposureAddsUpWithoutInventingNumbers() {
        let result = Self.portfolio().exposure()
        #expect(result.total == 4700 && result.excluded.map(\.id) == ["h3"] && result.unpriced == 1)
        #expect(result.gain == 200 && result.change == 20)
        #expect(result.industries.map(\.name) == ["半导体"] && result.industries.first?.share == 100)
        #expect(result.factors.first?.name == "美元利率" && result.factors.first?.amount == 4700 && result.factors.count == 2)
        #expect(InvestmentPortfolio().exposure().change == nil)
        // Two listings of one company are one risk.
        var both = Self.portfolio()
        for index in 0...1 { both.holdings[index].issuer = "云川集团" }
        #expect(both.exposure().companies.map(\.name) == ["云川集团"] && result.companies.count == 2)
        #expect(InvestmentPortfolio.problem(.init(id: "h", name: "甲", currency: "CNY", quantity: "0", cost: "1")) == "数量")
    }

    // MARK: Pictures

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesTheReview() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await Fixture(), suite = "Spark.Investment." + UUID().uuidString
        defer { f.close(); UserDefaults.standard.removePersistentDomain(forName: testSuite(suite)) }
        try await f.round()
        try await f.store.write(f.id, [.init("opinion", "o1", Self.opinion("submitted"))])
        try await f.store.write(f.id, [.init("opinion", "o2", [
            "round": "r1", "state": "submitted", "to": "o1", "point": 0, "reply": "partly", "points": [["kind": "reason", "text": "先签框架协议。", "evidence": ["e1"]]]
        ])])
        try await f.store.write(f.id, [.init("memo", "b0", ["title": "第一版", "request": "批准投入 3 亿元", "option": "a2"])])
        try await f.store.write(f.id, [.init("memo", "b1", ["title": "第二版", "request": "批准投入 2 亿元", "option": "a2"])])
        try await f.round("r2")
        var portfolio = Self.portfolio()
        portfolio.holdings[0].project = f.id
        (portfolio.benchmark, portfolio.benchmarkChange) = ("行业平均", "5")
        await f.store.loadPortfolio()
        try await f.store.save(portfolio)

        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(f.root)), defaults: try #require(UserDefaults(suiteName: testSuite(suite))))
        await workspace.research.load()
        await workspace.research.loadPortfolio()
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        try await workspace.research.save(.init())
        workspace.open(project: InvestmentPortfolioPage.route, fresh: true)
        try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: 900), folder, "组合与复盘-没有持仓", dark: false)
        try await workspace.research.save(portfolio)
        for dark in [false, true] {
            let tail = dark ? "-深色" : ""
            workspace.research.tabs[f.id] = .review
            workspace.open(project: f.id, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: 1300), folder, "评审" + tail, dark: dark)
            workspace.open(project: InvestmentPortfolioPage.route, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: 1300), folder, "组合与复盘" + tail, dark: dark)
            try await ShelfTests().capture(InvestmentHoldingForm(store: workspace.research, holding: .init(id: "new", name: "", currency: "CNY", quantity: "", cost: "")).environment(prefs),
                                           CGSize(width: 620, height: 660), folder, "表单-新增资产" + tail, dark: dark)
            try await ShelfTests().capture(InvestmentPortfolioForm(store: workspace.research).environment(prefs), CGSize(width: 620, height: 560), folder, "表单-币种与参照" + tail, dark: dark)
            let entry = try #require(workspace.research.entry(f.id)), project = entry.project, round = try #require(project.record("round", "r2"))
            try await ShelfTests().capture(InvestmentMemoBody(entry: entry, memo: #require(project.record("memo", "b1"))).padding(24).background(Theme.paper).environment(prefs),
                                           CGSize(width: 800, height: 1700), folder, "投委会材料-全文" + tail, dark: dark)
            for (name, sheet) in [("发起评审", InvestmentSheet.round), ("写意见", .opinion(round)), ("请模型评审", .critique(round)), ("取消评审", .cancelRound(round)),
                                  ("回应", .reply(try #require(project.record("opinion", "o1")), 0)), ("提交材料", .writeMemo),
                                  ("投委会材料", .memo(try #require(project.record("memo", "b1"))))] {
                try await ShelfTests().capture(InvestmentSheetView(workspace: workspace, project: f.id, sheet: sheet) { _ in }.environment(prefs),
                                               CGSize(width: name == "投委会材料" ? 800 : 700, height: 660), folder, "表单-" + name + tail, dark: dark)
            }
        }
    }
}
