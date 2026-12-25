import AppKit
import Foundation
import SparkCore
import SwiftUI
import Testing
@testable import SparkMac

/// Money of a proposal in stages: the form, the lists, the reminders and the totals across projects.
@Suite(.serialized)
@MainActor
struct InvestmentFundingTests {
    private struct Refused: Error {}
    private static let today = InvestmentClock.day(InvestmentStore.today, in: TimeZone(identifier: "Asia/Shanghai")!)

    @MainActor private struct Fixture {
        let root: LibraryLocation
        let store = InvestmentStore()
        let id: String
        init() async throws {
            root = try InvestmentFilesTests.library()
            store.attach(try await LocalLibrary.load(LocalLibrary.scan(root)))
            id = try await store.create(kind: "enterprise", data: ["name": "封装产线投资", "timezone": "Asia/Shanghai"])
        }
        func close() { try? FileManager.default.removeItem(at: root.folder) }
        var entry: InvestmentStore.Entry { get throws { try #require(store.entry(id)) } }
        func write(_ changes: InvestmentChange...) async throws { try await store.write(id, changes) }
        func tranche(_ key: String) throws -> InvestmentRecord { try #require(try entry.project.record("tranche", key)) }
        func conditions() async throws {
            try await write(.init("condition", "k1", ["text": "设备验收", "kind": "manual", "purpose": "prerequisite", "owner": "local"]),
                            .init("condition", "k2", ["text": "客户少于三家", "kind": "manual", "purpose": "refute", "owner": "local"]))
        }
        func confirm(_ base: Int = 1) async throws {
            try await write(.init("condition", "k1", base: base, ["text": "设备验收", "kind": "manual", "purpose": "prerequisite", "owner": "local", "met": true, "metReason": "验收单"]))
        }
    }

    private static func tranche(_ name: String, _ amount: String, _ currency: String = "CNY", _ status: String = "planned", _ more: [String: InvestmentValue] = [:]) -> InvestmentValue {
        var data: InvestmentValue = ["name": .text(name), "amount": .text(amount), "currency": .text(currency), "status": .text(status)]
        for (key, value) in more { data = data.setting(key, value) }
        return data
    }

    private static func link(_ funding: Bool, _ answer: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse) = { _ in throw Refused() }) throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32), transport: { try answer($0) })
        let info = """
        {"version":1,"workspace":"team","service":"team","member":"local","role":"member","paired":false,"episode":false,"remaining":0,
        "investment":{"version":1,"projects":true,"participants":true,"tracking":true,"review":true\(funding ? ",\"funding\":true" : "")}}
        """
        return ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8)))
    }

    private static func shown(_ entry: InvestmentStore.Entry, _ draft: InvestmentValue, saved: InvestmentValue? = nil) -> [String] {
        let all = InvestmentField.all("tranche", editing: saved != nil), form = InvestmentFields(type: "tranche", fields: all, draft: .constant(draft), entry: entry, saved: saved)
        return all.filter { $0.shown(draft) && !form.hidden($0) }.map(\.key)
    }

    // MARK: The form

    @Test func theFormAsksOnlyForWhatApplies() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.conditions()
        let entry = try f.entry, plan = Self.tranche("第一期", "100", "CNY", "planned", ["conditions": ["k1"]]), paid = plan.setting("status", "paid")
        #expect(Self.shown(entry, plan) == ["name", "amount", "currency", "status", "conditions", "due", "note"])
        #expect(Self.shown(entry, paid).contains("paidOn") && Self.shown(entry, paid).contains("override"))
        #expect(!Self.shown(entry, paid.setting("conditions", nil)).contains("override"))
        // Also when it is about to be cancelled, which needs a reason as well. And only for one that was paid.
        #expect(Self.shown(entry, plan.setting("status", "cancelled"), saved: paid).contains("correction"))
        #expect(!Self.shown(entry, paid, saved: plan).contains("correction"))
        try await f.confirm()
        #expect(try !Self.shown(f.entry, paid).contains("override"))
        // A reason that was written stays in sight.
        #expect(try Self.shown(f.entry, paid.setting("override", "先付定金")).contains("override"))

        // Only prerequisites can be chosen, and what a tranche already waits for stays in sight.
        func offered(_ draft: InvestmentValue, saved: InvestmentValue? = nil) throws -> [String] {
            try InvestmentFields(type: "tranche", fields: [], draft: .constant(draft), entry: f.entry, saved: saved).offered("conditions", "condition").map(\.id)
        }
        #expect(try offered(["status": "planned"]) == ["k1"])
        #expect(try offered(["status": "planned"], saved: ["conditions": ["k2"]]) == ["k1", "k2"])
        #expect(try InvestmentFields(type: "thesis", fields: [], draft: .constant([:]), entry: f.entry).offered("conditions", "condition").count == 2)
        await #expect(throws: InvestmentProblem.self) { try await f.write(.init("tranche", "n1", Self.tranche("第一期", "100", "CNY", "planned", ["conditions": ["k2"]]))) }
    }

    @Test func theFormSendsWhatTheRulesExpect() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let new = InvestmentForm.Request(type: "tranche")
        #expect(try InvestmentForm.opening(new, f.entry).text("currency") == "CNY")
        let draft = Self.tranche(" 第一期 ", "30,000，000 .5", "usd", "planned", ["paidOn": "2026-01-01", "override": "不该发送", "due": ""])
        let sent = InvestmentForm.cleaned(draft, new)
        #expect(sent == Self.tranche("第一期", "30000000.5", "USD"))
        try await f.write(.init("tranche", "n1", sent))
        #expect(try InvestmentForm.opening(new, f.entry).text("currency") == "USD")

        try await f.write(.init("tranche", "n1", base: 1, Self.tranche("第一期", "30", "USD", "paid", ["paidOn": .text(Self.today)])))
        do {
            try await f.write(.init("tranche", "n1", base: 2, Self.tranche("第一期", "40", "USD", "paid", ["paidOn": .text(Self.today)])))
            Issue.record("应当拒绝")
        } catch { #expect((error as? InvestmentProblem)?.reason == "correction_required") }
        try await f.write(.init("tranche", "n1", base: 2, Self.tranche("第一期", "40", "USD", "paid", ["paidOn": .text(Self.today), "correction": "少记了一笔"])))
        // The next change needs a reason of its own.
        let opened = try InvestmentForm.opening(.init(type: "tranche", record: f.tranche("n1")), f.entry)
        #expect(opened["correction"] == nil && opened.text("amount") == "40")
        do { try await f.write(.init("tranche", "n1", base: 3, nil)); Issue.record("应当拒绝") } catch {
            #expect((error as? InvestmentProblem)?.reason == "tranche_paid" && InvestmentMessage.text(error, try? f.entry.project).contains("改为已取消"))
        }
        let problem = InvestmentProblem(400, "invalid_request", field: "amount")
        #expect(InvestmentMessage.text(problem, nil, type: "tranche").hasPrefix("「金额」"))
        #expect(InvestmentMessage.text(.init(400, "invalid_request", field: "due"), nil, type: "tranche").hasPrefix("「预计投出日」"))
    }

    // MARK: Lists and reminders

    @Test func aTrancheReadsTheSameEverywhere() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.conditions()
        let day = InvestmentClock.day(InvestmentStore.today + 40 * 86_400, in: .gmt)
        try await f.write(.init("tranche", "n1", Self.tranche("第一期", "30000000", "CNY", "planned", ["conditions": ["k1"], "due": .text(day)])), .init("tranche", "n2", Self.tranche("第二期", "5", "USD", "cancelled")))
        var entry = try f.entry
        let line = "第一期　30,000,000 CNY　计划中　预计 \(day)　条件：设备验收"
        #expect(try entry.project.trancheLine(f.tranche("n1")) == line)
        #expect(entry.project.label("tranche:n1") == "投入计划「第一期」" && InvestmentLabel.type("tranche") == "投入计划")
        #expect(entry.project.due(on: Self.today, viewer: "local").isEmpty && entry.project.upcoming(after: Self.today).map(\.record.id) == ["n1"])

        try await f.write(.init("option", "a1", ["name": "暂缓", "baseline": true]))
        try await f.write(.init("memo", "b1", ["title": "第一版", "request": "批准第一期"]))
        // The memo keeps what it was submitted with, and leaves out what was cancelled.
        try await f.write(.init("tranche", "n1", base: 1, Self.tranche("第一期", "20000000", "CNY", "reserved", ["conditions": ["k1"], "due": .text(day)])))
        entry = try f.entry
        let sections = InvestmentMemoText.sections(entry, try #require(entry.project.record("memo", "b1"))), titles = sections.map(\.title)
        #expect(sections.first { $0.title == "投入计划" }?.lines == [line])
        #expect(titles.firstIndex(of: "投入计划") == titles.firstIndex(of: "执行计划").map { $0 + 1 })
        #expect(InvestmentMemoText.markdown(entry, try #require(entry.project.record("memo", "b1"))).contains("第一期　30,000,000 CNY"))
        try await f.write(.init("memo", "b2", ["title": "第二版", "request": "批准第一期"]))
        let second = InvestmentMemoText.sections(try f.entry, try #require(f.entry.project.record("memo", "b2")))
        #expect(second.first { $0.title == "和上一版相比" }?.lines.contains { $0.hasPrefix("改动投入计划：") && $0.contains("第一期") } == true)
        let brief = InvestmentBrief(try f.entry.project, on: Self.today).sections.first { $0.title == "待办、事件、方案与设想" }
        #expect(brief?.lines.contains("第一期（已预留）") == true && brief?.lines.contains("第二期（已取消）") == true)

        // Confirming the condition reminds at once, and says why.
        try await f.confirm()
        let due = try #require(try f.entry.project.due(on: Self.today, viewer: "local").first)
        #expect(try due.record.id == "n1" && due.date == Self.today && f.entry.project.isReady(due))
        // Changed since: no more reminder.
        try await f.write(.init("tranche", "n1", base: 2, Self.tranche("第一期", "20000000", "CNY", "committed", ["conditions": ["k1"], "due": .text(day)])))
        #expect(try f.entry.project.due(on: Self.today, viewer: "local").isEmpty)
        // On its day it reminds of the day.
        let later = try #require(try f.entry.project.due(on: day, viewer: "local").first)
        #expect(try later.date == day && !f.entry.project.isReady(later))
        // A condition that is gone was never confirmed.
        #expect(try f.entry.project.waiting(["conditions": ["k1", "gone"]]) == ["gone"])
    }

    @Test func anOlderServiceIsNotOfferedAPlan() async throws {
        let f = try await Fixture()
        defer { f.close() }
        #expect(try f.entry.funding)
        for known in [true, false] {
            var entry = try f.entry
            entry.remote = .init(link: try Self.link(known), key: "p", access: "lead", readonly: false, loaded: true, participants: [])
            #expect(entry.funding == known)
        }
        let store = InvestmentStore()
        store.connect([try Self.link(false)])
        #expect(await store.remoteFunding() == InvestmentFundingSummary())
        #expect(!store.hasFunding)
        // One that knows of plans but can't be reached is named, although it has no projects to show.
        store.connect([try Self.link(true)])
        #expect(store.hasFunding && store.entries.isEmpty)
        #expect(await store.remoteFunding().missing.count == 1)
    }

    // MARK: Totals

    @Test func totalsAreExactAndNeverConverted() async throws {
        let f = try await Fixture()
        defer { f.close() }
        func number(_ text: String) throws -> Decimal { try #require(Decimal(string: text)) }
        try await f.write(.init("tranche", "n1", Self.tranche("一", "999999999999999.9999")), .init("tranche", "n2", Self.tranche("二", "0.0001")),
                          .init("tranche", "n3", Self.tranche("三", "7", "USD", "committed")), .init("tranche", "n4", Self.tranche("四", "9", "EUR", "cancelled")))
        let second = try await f.store.create(kind: "enterprise", data: ["name": "已归档的项目", "timezone": "Asia/Shanghai"])
        try await f.store.write(second, [.init("tranche", "n1", Self.tranche("一", "50")), .init("tranche", "n2", Self.tranche("二", "0.1", "USD", "committed")),
                                         .init("tranche", "n3", Self.tranche("三", "0.2", "USD", "paid", ["paidOn": .text(Self.today)]))])
        let third = try await f.store.create(kind: "enterprise", data: ["name": "只有计划", "timezone": "Asia/Shanghai"])
        try await f.store.write(third, [.init("tranche", "n1", Self.tranche("一", "50"))])
        for id in [second, third] {
            let info = try #require(f.store.entry(id)?.project.info)
            try await f.store.save(id, base: info.seq, data: info.data, state: "archived")
        }
        let summary = InvestmentFundingSummary(items: f.store.localFunding)
        #expect(Set(summary.items.map(\.name)) == ["封装产线投资", "已归档的项目"])
        #expect(try summary.totals == [.init(currency: "CNY", planned: number("1000000000000000")), .init(currency: "USD", committed: number("7.1"), paid: number("0.2"))])
        #expect(InvestmentLabel.money("999999999999999.9999") == "999,999,999,999,999.9999")
    }

    @Test func aServiceIsReadToTheLastPageOrNamed() async throws {
        @Sendable func page(_ items: String, _ next: String) -> (Data, URLResponse) {
            (Data("{\"items\":[\(items)],\"next\":\(next)}".utf8), HTTPURLResponse(url: URL(string: "https://fixture.invalid")!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        @Sendable func item(_ id: String, _ state: String, _ committed: String) -> String {
            #"{"id":"\#(id)","name":"\#(id)","state":"\#(state)","funding":[{"currency":"CNY","planned":"0","reserved":"0","committed":"\#(committed)","paid":"0.1"}]}"#
        }
        let store = InvestmentStore()
        store.connect([try Self.link(true) { request in
            String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("p1") ? page(item("p2", "archived", "0.2"), "null") : page(item("p1", "active", "999999999999999.9999"), "\"p1\"")
        }])
        let all = await store.remoteFunding()
        #expect(all.missing.isEmpty && all.items.map(\.archived) == [false, true] && all.items.allSatisfy { $0.id.hasSuffix("/" + $0.name) })
        #expect(all.totals.first?.committed == Decimal(string: "1000000000000000.1999") && all.totals.first?.paid == Decimal(string: "0.2"))

        // Half a total would look like a whole one.
        for broken in [item("p1", "active", "1e5"), item("p1", "active", "")] {
            store.connect([try Self.link(true) { _ in page(broken, "null") }])
            let found = await store.remoteFunding()
            #expect(found.items.isEmpty && found.missing.count == 1)
        }
        store.connect([try Self.link(true) { _ in page(item("p1", "active", "1"), "\"\"") }])
        #expect(await store.remoteFunding().missing.count == 1)
    }

    // MARK: Pictures

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_FUNDING_SNAPSHOT"] != nil))
    func capturesTheBatch() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_FUNDING_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await Fixture(), suite = "Spark.Funding." + UUID().uuidString
        defer { f.close(); UserDefaults.standard.removePersistentDomain(forName: testSuite(suite)) }
        try await f.conditions()
        try await f.write(.init("option", "a1", ["name": "暂缓一年", "baseline": true]), .init("option", "a2", ["name": "分两期建成"]))
        try await f.write(.init("tranche", "n1", Self.tranche("第一期，设备采购", "30000000", "CNY", "paid", ["paidOn": .text(Self.today), "conditions": ["k1"], "override": "供应商要求先付定金，验收放在下个月"])),
                          .init("tranche", "n2", Self.tranche("第二期，厂房改造", "1200000.5", "CNY", "reserved", ["due": "2027-03-31", "conditions": ["k1"], "note": "金额按最新报价"])),
                          .init("tranche", "n3", Self.tranche("海外认证", "80000", "USD")))
        try await f.write(.init("memo", "b1", ["title": "第一版", "request": "批准第一期"]))
        try await f.write(.init("decision", "d1", ["kind": "resolution", "conclusion": "deferred", "reason": "等验收"]))
        try await f.confirm()
        try await f.write(.init("tranche", "n1", base: 1, Self.tranche("第一期，设备采购", "28000000", "CNY", "paid", ["paidOn": .text(Self.today), "conditions": ["k1"], "correction": "合同减价", "override": "供应商要求先付定金，验收放在下个月"])))
        let second = try await f.store.create(kind: "enterprise", data: ["name": "旧厂搬迁", "timezone": "Asia/Shanghai"])
        try await f.store.write(second, [.init("tranche", "n1", Self.tranche("一", "5000000", "CNY", "committed"))])
        let info = try #require(f.store.entry(second)?.project.info)
        try await f.store.save(second, base: info.seq, data: info.data, state: "archived")
        await f.store.loadPortfolio()
        var portfolio = InvestmentPortfolio()
        portfolio.holdings = [.init(id: "h1", name: "云川半导体", currency: "CNY", quantity: "100", cost: "10"), .init(id: "h2", name: "海外基金份额", currency: "USD", quantity: "1", cost: "500")]
        try await f.store.save(portfolio)
        var worth = InvestmentWorth()
        worth.valuations = [.init(id: "v1", date: "2025-12-31", value: "900", currency: "CNY", method: "cost"), .init(id: "v2", date: "2026-03-31", value: "1000", currency: "CNY", method: "round", source: "增资协议"),
                            .init(id: "v3", date: "2026-06-30", value: "1200.5", currency: "CNY", method: "round", source: "第三方评估报告", note: "按最近一次增资的价格估算")]
        worth.proceeds = [.init(id: "c1", date: "2026-05-01", amount: "300", currency: "CNY", note: "分红"), .init(id: "c2", date: "2026-08-01", amount: "20", currency: "USD", note: "部分转让")]
        try await f.store.save(worth, of: "h1", in: f.store.library)

        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(f.root)), defaults: try #require(UserDefaults(suiteName: testSuite(suite))))
        await workspace.research.load()
        await workspace.research.loadPortfolio()
        let prefs = ReaderPreferences(defaults: nil, selection: .app), store = workspace.research, entry = try #require(store.entry(f.id))
        for dark in [false, true] {
            let tail = dark ? "-深色" : ""
            store.tabs[f.id] = .judgement
            workspace.open(project: f.id, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: 1500), folder, "判断与证据" + tail, dark: dark)
            store.tabs[f.id] = .overview
            workspace.open(project: f.id, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: 1100), folder, "概览" + tail, dark: dark)
            workspace.open(project: InvestmentPortfolioPage.route, fresh: true)
            try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: 1700), folder, "组合与复盘" + tail, dark: dark)
            for (name, sheet) in [("新增一期", InvestmentSheet.form(.init(type: "tranche"))), ("修改已投出", .form(.init(type: "tranche", record: entry.project.record("tranche", "n1")))),
                                  ("当时的依据", .snapshot(try #require(entry.project.record("decision", "d1"))))] {
                try await ShelfTests().capture(InvestmentSheetView(workspace: workspace, project: f.id, sheet: sheet) { _ in }.environment(prefs), CGSize(width: 860, height: 800), folder, name + tail, dark: dark)
            }
            for (name, draft) in [("估价记录", nil), ("修改估价", InvestmentWorthSheet.Draft.valuation(worth.valuations[2])), ("新增收回", .proceeds(.init(id: "new", date: Self.today, amount: "", currency: "CNY")))] {
                try await ShelfTests().capture(InvestmentWorthSheet(store: store, holding: portfolio.holdings[0], draft: draft).environment(prefs), CGSize(width: 760, height: 700), folder, name + tail, dark: dark)
            }
        }
    }
}
