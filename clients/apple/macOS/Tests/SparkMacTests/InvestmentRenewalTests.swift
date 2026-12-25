import AppKit
import Foundation
import SparkCore
import SwiftUI
import Testing
@testable import SparkMac

/// Who answers for a resolution, who argues against it, looking back on a no, and deciding afresh.
@Suite(.serialized)
@MainActor
struct InvestmentRenewalTests {
    private struct Refused: Error {}

    @MainActor private struct Fixture {
        let root: LibraryLocation
        let store = InvestmentStore()
        let id: String
        init(_ kind: String = "enterprise") async throws {
            root = try InvestmentFilesTests.library()
            store.attach(try await LocalLibrary.load(LocalLibrary.scan(root)))
            id = try await store.create(kind: kind, data: ["name": "封装产线投资", "timezone": "Asia/Shanghai"])
        }
        func close() { try? FileManager.default.removeItem(at: root.folder) }
        var entry: InvestmentStore.Entry { get throws { try #require(store.entry(id)) } }
        func write(_ changes: InvestmentChange...) async throws { try await store.write(id, changes) }
        func decision(_ key: String) throws -> InvestmentRecord { try #require(try entry.project.record("decision", key)) }
        /// Turned down while the thesis was still open.
        func rejected() async throws {
            try await write(.init("option", "a1", ["name": "暂缓一年", "baseline": true]))
            try await write(.init("thesis", "t1", ["statement": "扩产后毛利率回到 40%", "status": "pending", "owner": "local", "due": "2026-12-01"]),
                            .init("thesis", "t2", ["statement": "客户会签长期协议", "status": "pending", "owner": "local"]))
            try await write(.init("decision", "d1", ["kind": "resolution", "conclusion": "rejected", "reason": "客户只有意向书", "date": "2026-06-30", "nextReview": "2026-09-30"]))
        }
    }

    /// The same project as two people of a service see it.
    private static func shared(_ project: InvestmentProject, renewal: Bool, duties: [String] = ["recorder"]) throws -> InvestmentStore.Entry {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) { _ in throw Refused() }
        let info = """
        {"version":1,"workspace":"team","service":"team","member":"local","role":"member","paired":false,"episode":false,"remaining":0,
        "investment":{"version":1,"projects":true,"participants":true,"tracking":true,"review":true\(renewal ? ",\"renewal\":true" : "")}}
        """
        var entry = InvestmentStore.Entry(id: "team/p", project: project)
        entry.members = ["local": "甲", "b": "乙"]
        entry.remote = .init(link: ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8))), key: "p", access: "lead", readonly: false,
                             loaded: true, participants: [.init(member: "local", access: "lead", duties: duties), .init(member: "b", access: "edit")])
        return entry
    }

    private static func fields(_ entry: InvestmentStore.Entry, _ draft: InvestmentValue) -> [String] {
        let all = InvestmentField.all("decision", editing: false), form = InvestmentFields(type: "decision", fields: all, draft: .constant(draft), entry: entry)
        return all.filter { $0.shown(draft) && !form.hidden($0) }.map(\.key)
    }

    // MARK: Decisions

    @Test func anOlderServiceIsNeitherShownNorSentAnythingNew() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.rejected()
        let project = try f.entry.project, new = try Self.shared(project, renewal: true), old = try Self.shared(project, renewal: false)
        let resolution: InvestmentValue = ["kind": "resolution", "conclusion": "deferred"], outcome: InvestmentValue = ["kind": "outcome", "about": "d1"]
        #expect(new.renewal && !old.renewal )
        #expect(try f.entry.renewal)
        #expect(Set(Self.fields(new, resolution)).isSuperset(of: ["proposer", "owner", "nextReview"]))
        #expect(Set(Self.fields(new, outcome)).isSuperset(of: ["stands", "process", "nextReview"]))
        #expect(Set(Self.fields(old, resolution)).isDisjoint(with: ["proposer", "owner"]) && Self.fields(old, resolution).contains("nextReview"))
        #expect(Set(Self.fields(old, outcome)).isDisjoint(with: ["stands", "process", "nextReview"]))
        #expect(InvestmentRoundForm.choices(new).contains("challenger") && !InvestmentRoundForm.choices(old).contains("challenger"))
        // Other forms keep asking who is responsible.
        let thesis = InvestmentFields(type: "thesis", fields: [], draft: .constant([:]), entry: old)
        #expect(!thesis.hidden(.init("owner", "负责人", .member)))
        // One person alone has nobody to name, but can still look back.
        let alone = try f.entry
        #expect(Set(Self.fields(alone, resolution)).isDisjoint(with: ["proposer", "owner"]) && Self.fields(alone, outcome).contains("stands"))
        #expect(!InvestmentRoundForm.choices(alone).contains("challenger"))
    }

    /// What the form would send, from the buttons on the page to the write.
    @Test func theFormSendsNothingNewToAnOlderService() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.rejected()
        let project = try f.entry.project
        func sent(_ request: InvestmentForm.Request, _ entry: InvestmentStore.Entry, _ filled: InvestmentValue) -> InvestmentValue {
            var draft = InvestmentForm.opening(request, entry)
            for (key, value) in filled.fields { draft = draft.setting(key, value) }
            return InvestmentForm.cleaned(draft, request)
        }
        let old = try Self.shared(project, renewal: false), new = try Self.shared(project, renewal: true), fresh: Set = ["proposer", "owner", "stands", "process", "renews", "afresh"]
        let resolution = InvestmentForm.Request(type: "decision", preset: ["kind": "resolution", "action": .null, "conclusion": "deferred"])
        let outcome = InvestmentForm.Request(type: "decision", preset: ["kind": "outcome", "about": "d1", "action": .null])
        for request in [resolution, outcome] {
            let data = sent(request, old, ["reason": "等订单"])
            #expect(fresh.isDisjoint(with: data.fields.keys) && data["nextReview"] == nil)
            try InvestmentSchema.validate("decision", data)
        }
        let named = sent(resolution, new, ["reason": "等订单", "proposer": "b", "owner": "local"])
        #expect(named.text("proposer") == "b" && named.text("owner") == "local")
        let looked = sent(outcome, new, ["reason": "等到了", "stands": "no", "process": "sound", "nextReview": "2027-01-31"])
        #expect(looked.text("stands") == "no" && looked.text("process") == "sound" && looked.text("nextReview") == "2027-01-31" && looked.text("about") == "d1")
        let renewed = sent(InvestmentRenewForm.request(try f.decision("d1"), "会先做一期"), new, ["reason": "再等一个季度"])
        #expect(renewed.text("renews") == "d1" && renewed.text("afresh") == "会先做一期" && renewed.text("kind") == "resolution" && renewed["action"] == nil)
        for data in [named, looked, renewed] { try InvestmentSchema.validate("decision", data) }
    }

    @Test func onlyTheRecorderDecidesAfresh() async throws {
        let f = try await Fixture()
        defer { f.close() }
        #expect(try f.entry.canResolve)
        #expect(try Self.shared(f.entry.project, renewal: true).canResolve)
        #expect(try !Self.shared(f.entry.project, renewal: true, duties: ["sponsor"]).canResolve)
    }

    /// Looking back again is about the decision, never about the last look back.
    @Test func aLookBackCanSetTheNextOne() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.rejected()
        try await f.write(.init("decision", "d2", ["kind": "outcome", "about": "d1", "reason": "还是意向书", "stands": "yes", "process": "flawed", "nextReview": "2026-10-31"]))
        let outcome = try f.decision("d2")
        #expect(outcome.lookedBack() == ["当时的理由：仍然成立", "当时的过程：有疏漏", "下次回看：2026-10-31"])
        #expect(outcome.lookedBack(next: false).count == 2)
        #expect(try f.decision("d1").lookedBack().isEmpty)
        let due = try f.entry.project.due(on: "2026-11-01", viewer: "local").filter { $0.record.type == "decision" }
        #expect(due.map(\.record.id) == ["d2"] && due.map(\.record.decisionID) == ["d1"])
        #expect(try f.decision("d1").decisionID == "d1")
    }

    // MARK: Objections on request

    @Test func aChallengerWritesNoConclusionAndNoModelIsOne() async throws {
        let points: [InvestmentValue] = [["kind": "failure", "text": "订单可能不来"]]
        let asked = InvestmentOpinionForm.opinion("r1", "challenger", "submitted", stance: "oppose", points)
        #expect(asked["stance"] == nil && asked.text("role") == "challenger")
        #expect((try? InvestmentSchema.validate("opinion", asked)) != nil)
        #expect(InvestmentOpinionForm.opinion("r1", "finance", "submitted", stance: "oppose", points).text("stance") == "oppose")
        #expect(InvestmentOpinionForm.kinds("challenger") == ["failure"] && InvestmentOpinionForm.kinds("finance") == ["reason"] && InvestmentOpinionForm.kinds("risk").count > 1)
        #expect(!InvestmentCritique.roles.contains("challenger") && InvestmentCritique.roles.contains("risk"))
        #expect(!InvestmentRoundForm.reviewed(["a": "challenger"]) && !InvestmentRoundForm.reviewed([:]) && InvestmentRoundForm.reviewed(["a": "challenger", "b": "risk"]))
    }

    /// Two people reviewed and one objected on request.
    private static func reviewed(_ project: InvestmentProject) -> InvestmentProject {
        var next = project
        func add(_ type: String, _ id: String, _ author: String, _ data: InvestmentValue) {
            let record = InvestmentRecord(type: type, id: id, rev: 1, at: InvestmentStore.today, author: author, seq: next.seq + 1, data: data)
            next.apply(.init(at: InvestmentStore.today, items: [.init(record: record)]))
        }
        add("round", "r1", "local", ["question": "要不要扩产？", "materials": [], "due": "2020-01-01", "timezone": "Asia/Shanghai",
                                     "reviewers": [["member": "b", "role": "challenger"], ["member": "local", "role": "finance"], ["member": "c", "role": "risk"]]])
        add("opinion", "o1", "b", InvestmentOpinionForm.opinion("r1", "challenger", "submitted", stance: "", [["kind": "failure", "text": "订单可能不来"]]))
        add("opinion", "o2", "local", InvestmentOpinionForm.opinion("r1", "finance", "submitted", stance: "oppose", [["kind": "reason", "text": "回报太低"]]))
        return next
    }

    @Test func objectionsOnRequestAreCountedAndListedApart() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.write(.init("option", "a1", ["name": "暂缓一年", "baseline": true]))
        let project = Self.reviewed(try f.entry.project), entry = try Self.shared(project, renewal: true)
        let round = try #require(project.record("round", "r1")), state = project.state(of: round, at: InvestmentStore.today), tally = try #require(state.tally)
        let lines = InvestmentTallyView(tally: tally, total: state.total).lines.map(\.text)
        #expect(lines.first?.hasPrefix("评审人 1 / 2　") == true && lines.contains("反方 1 / 1，由评审发起时指定，不计入上面的人数"))
        #expect(lines.contains("有 1 人没有在截止前提交。") && !lines.contains { $0.hasPrefix("指定的反方没有") })
        #expect(InvestmentRoundView.ordered(project.firstOpinions("r1")).map(\.id) == ["o2", "o1"])

        let stored = InvestmentRecord(type: "memo", id: "b1", rev: 1, at: InvestmentStore.today, author: "local", seq: project.seq + 1,
                                      data: ["title": "第一版", "request": "批准", "snapshot": ["seq": .int(project.seq), "materials": [], "records": .list(project.currentRecords.map { [.text($0.type), .text($0.id), .int($0.rev)] })]])
        let sections = InvestmentMemoText.sections(entry, stored)
        let own = try #require(sections.first { $0.title == "反对意见和无法回答的问题" }?.lines), asked = try #require(sections.first { $0.title == "指定反方的意见" }?.lines)
        #expect(own.count == 1 && own[0].contains("回报太低") && !own[0].contains("订单可能不来"))
        #expect(asked.count == 2 && asked[0] == "由评审发起时指定的人专门提出，不代表本人的结论。" && asked[1].contains("订单可能不来"))
        #expect(asked[1].hasPrefix("反方　乙\n"))
        let markdown = InvestmentMemoText.markdown(entry, stored)
        #expect(markdown.contains("## 指定反方的意见"))
        let closed = InvestmentMemoText.sections(entry, stored, hidden: ["o1"]).first { $0.title == "指定反方的意见" }?.lines
        #expect(closed?.last == "反方　乙\n依据的材料不允许导出")
    }

    @Test func aMissingObjectionIsSaid() throws {
        let tally = try JSONDecoder().decode(InvestmentTally.self, from: Data(#"{"people":2,"models":0,"stances":{"support":[2,0]},"evidence":0,"sources":0,"late":[],"challenged":[0,1]}"#.utf8))
        #expect(InvestmentTallyView(tally: tally, total: 3).lines.filter { $0.tone == .warning }.map(\.text) == ["指定的反方没有在截止前提交，这一轮缺少专门的反对意见。"])
        let older = try JSONDecoder().decode(InvestmentTally.self, from: Data(#"{"people":2,"models":0,"stances":{"support":[2,0]},"evidence":0,"sources":0,"late":[]}"#.utf8))
        #expect(InvestmentTallyView(tally: older, total: 3).lines.filter { $0.tone == .warning }.map(\.text) == ["有 1 人没有在截止前提交。"])
        #expect(!InvestmentTallyView(tally: older, total: 3).lines.contains { $0.text.hasPrefix("反方") })
    }

    // MARK: Deciding afresh

    @Test func decidingAfreshShowsWhatChangedSince() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.rejected()
        #expect(try f.entry.changes(since: f.decision("d1")).isEmpty)
        // A new day to check it says nothing about whether it holds.
        try await f.write(.init("thesis", "t2", base: 1, ["statement": "客户会签长期协议", "status": "pending", "owner": "local", "due": "2027-01-01", "reason": "改期"]))
        #expect(try f.entry.changes(since: f.decision("d1")).isEmpty)
        try await f.write(.init("thesis", "t1", base: 1, ["statement": "扩产后毛利率回到 38%", "status": "supported", "owner": "local", "due": "2026-12-01", "reason": "实际数值"]),
                          .init("option", "a2", ["name": "分两期建成"]))
        try await f.write(.init("thesis", "t2", base: 2, nil))
        let lines = try f.entry.changes(since: f.decision("d1"))
        #expect(lines.count == 3)
        // Named as it read then, with both versions of what changed.
        let changed = try #require(lines.first { $0.contains("毛利率") })
        #expect(changed.hasPrefix("判断「扩产后毛利率回到 40%」\n") && changed.contains("扩产后毛利率回到 40% → 扩产后毛利率回到 38%") && !changed.contains("实际数值"))
        #expect(lines.contains { $0.hasSuffix("「客户会签长期协议」：后来删除") } && lines.last == "后来新增：" + InvestmentLabel.type("option") + " 1")

        #expect(InvestmentRenewForm.problem(" \n") == "请先写自己的看法。" && InvestmentRenewForm.problem("会") == nil)
        #expect(InvestmentRenewForm.problem(String(repeating: "长", count: 4001)) != nil)
        let request = InvestmentRenewForm.request(try f.decision("d1"), " 会，客户已经签约。\n")
        #expect(request.preset["afresh"] == "会，客户已经签约。" && request.preset["renews"] == "d1")
        var data: InvestmentValue = ["reason": "客户签了长期协议", "conclusion": "conditional"]
        for (key, value) in request.preset where key != "conclusion" && value != .null { data = data.setting(key, value) }
        try await f.write(.init("decision", "d2", data))
        // Later changes don't reach back into what was seen then.
        try await f.write(.init("option", "a3", ["name": "只租不建"]))
        let entry = try f.entry
        #expect(try entry.changes(since: f.decision("d1"), until: f.decision("d2")) == lines)
        #expect(try entry.changes(since: f.decision("d1")).last == "后来新增：" + InvestmentLabel.type("option") + " 2")
        let history = InvestmentHistory.differences(try f.decision("d2"), nil, in: entry)
        #expect(history.contains { $0.hasPrefix("重新论证的决议：") && $0.contains("客户只有意向书") } && history.contains("如果今天第一次看：会，客户已经签约。"))
    }

    // MARK: Looking back on a no

    @Test func projectsThatWereTurnedDownAreListed() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.rejected()
        try await f.write(.init("decision", "d2", ["kind": "correction", "about": "d1", "reason": "其实有两家客户"]))
        let later = try await f.store.create(kind: "enterprise", data: ["name": "海外工厂", "timezone": "Asia/Shanghai"])
        try await f.store.write(later, [.init("option", "a1", ["name": "不建", "baseline": true])])
        try await f.store.write(later, [.init("decision", "d1", ["kind": "resolution", "conclusion": "deferred", "reason": "等关税", "date": "2026-07-01"])])
        let approved = try await f.store.create(kind: "enterprise", data: ["name": "已经通过的", "timezone": "Asia/Shanghai"])
        try await f.store.write(approved, [.init("option", "a1", ["name": "不建", "baseline": true])])
        try await f.store.write(approved, [.init("decision", "d1", ["kind": "resolution", "conclusion": "approved", "reason": "可以", "date": "2026-07-01"])])
        // An older no that is entered later doesn't turn the project down again.
        try await f.store.write(approved, [.init("decision", "d2", ["kind": "resolution", "conclusion": "rejected", "reason": "第一次没有通过", "date": "2026-01-01"])])
        try await f.store.save(f.id, base: f.entry.project.info.seq, state: "archived")

        let passed = await f.store.lessons().passed
        #expect(passed.map(\.name) == ["封装产线投资", "海外工厂"])
        let first = try #require(passed.first)
        #expect(first.due && first.archived && first.corrections == ["其实有两家客户"] && first.outcome == nil)
        #expect(InvestmentPassedList.schedule(first) == "应在 2026-09-30 回看。项目已归档，先恢复才能记录")
        #expect(InvestmentPassedList.schedule(passed[1]) == "没有定回看日期")
    }

    @Test func turnedDownProjectsStandInOrder() {
        func item(_ id: String, at: Int, next: String = "", due: Bool = false) -> InvestmentStore.Passed {
            .init(id: id, name: id, zone: .gmt, archived: false, decision: .init(type: "decision", id: "d", rev: 1, at: at, author: "local", seq: 1, data: ["kind": "resolution"]),
                  corrections: [], memo: "", outcome: nil, next: next, due: due)
        }
        let items = [item("无日期-旧", at: 1), item("以后", at: 2, next: "2030-01-01"), item("无日期-新", at: 3), item("到期-晚", at: 4, next: "2026-02-01", due: true), item("到期-早", at: 5, next: "2026-01-01", due: true)]
        #expect(InvestmentStore.sorted(items).map(\.id) == ["到期-早", "到期-晚", "以后", "无日期-新", "无日期-旧"])
    }

    @Test func whatAServiceSaysAboutAProjectIsRead() throws {
        let text = #"{"id":"p","name":"甲","kind":"enterprise","state":"archived","timezone":"Asia/Shanghai","found":[]"#
        let passed = #","passed":{"record":{"type":"decision","id":"d1","rev":1,"at":1,"author":"a","seq":2,"data":{"kind":"resolution","conclusion":"rejected","reason":"太贵"}},"corrections":[{"reason":"其实不贵"}],"memo":"第一版","outcome":null,"next":"2026-09-30","due":true}"#
        let new = try JSONDecoder().decode(InvestmentLessons.self, from: Data((text + passed + "}").utf8)), old = try JSONDecoder().decode(InvestmentLessons.self, from: Data((text + "}").utf8))
        #expect(new.passed?.due == true && new.passed?.memo == "第一版" && new.passed?.outcome == nil && new.passed?.corrections.first?.reason == "其实不贵")
        #expect(old.passed == nil)
    }

    // MARK: Pictures

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_RENEWAL_SNAPSHOT"] != nil))
    func capturesTheBatch() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_RENEWAL_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await Fixture(), suite = "Spark.Renewal." + UUID().uuidString
        defer { f.close(); UserDefaults.standard.removePersistentDomain(forName: testSuite(suite)) }
        try await f.rejected()
        try await f.write(.init("thesis", "t1", base: 1, ["statement": "扩产后毛利率回到 38%，前提是主要客户在明年上半年之前签下三年以上的供货协议", "status": "supported", "owner": "local", "reason": "实际数值"]), .init("option", "a2", ["name": "分两期建成"]))
        try await f.write(.init("decision", "d2", ["kind": "correction", "about": "d1", "reason": "其实有两家客户给了书面承诺"]))
        try await f.write(.init("decision", "d3", ["kind": "outcome", "about": "d1", "reason": "两家客户都续了意向书，还没有正式订单", "stands": "partly", "process": "flawed", "nextReview": "2026-10-31"]))
        // With everything a row can hold, as the next resolution leaves it without a look back.
        let passed = await f.store.lessons().passed
        try await f.write(.init("decision", "d4", ["kind": "resolution", "conclusion": "deferred", "reason": "再等一个季度的订单", "renews": "d1", "afresh": "会先做第一期，第二期等客户签约。", "nextReview": "2027-03-31"]))
        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(f.root)), defaults: try #require(UserDefaults(suiteName: testSuite(suite))))
        await workspace.research.load()
        await workspace.research.loadPortfolio()
        try await workspace.research.save(.init())
        let prefs = ReaderPreferences(defaults: nil, selection: .app), first = try f.decision("d1")
        for dark in [false, true] {
            let tail = dark ? "-深色" : ""
            workspace.research.tabs[f.id] = .reports
            workspace.open(project: f.id, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: 1100), folder, "决议" + tail, dark: dark)
            try await ShelfTests().capture(VStack(alignment: .leading, spacing: 0) { InvestmentPassedList(items: passed) { _ in } }.padding(24).frame(width: 760, alignment: .leading).background(Theme.paper).environment(prefs),
                                           CGSize(width: 760, height: 360), folder, "没有推进的项目" + tail, dark: dark)
            workspace.open(project: InvestmentPortfolioPage.route, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: 1300), folder, "跨项目复盘" + tail, dark: dark)
            let looked = InvestmentForm.Request(type: "decision", preset: ["kind": "outcome", "about": "d1", "action": .null], title: "记录后来的结果")
            for (name, sheet) in [("重新论证第一步", InvestmentSheet.renew(first)), ("重新论证第二步", .form(InvestmentRenewForm.request(first, "会先做第一期，第二期等客户签约。"))),
                                  ("当时的变化", .renewed(try f.decision("d4"))), ("当时的依据", .snapshot(first)), ("记录结果", .form(looked))] {
                try await ShelfTests().capture(InvestmentSheetView(workspace: workspace, project: f.id, sheet: sheet) { _ in }.environment(prefs), CGSize(width: 860, height: 900), folder, name + tail, dark: dark)
            }
        }
    }
}
