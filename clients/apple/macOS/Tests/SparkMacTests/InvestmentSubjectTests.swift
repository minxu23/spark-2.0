import AppKit
import Foundation
import SparkCore
import SwiftUI
import Testing
@testable import SparkMac

struct InvestmentSubjectTests {
    @MainActor private struct Fixture {
        let root: LibraryLocation
        let store = InvestmentStore()
        let id: String
        init(_ kind: String = "enterprise") async throws {
            root = try InvestmentFilesTests.library()
            store.attach(try await LocalLibrary.load(LocalLibrary.scan(root)))
            id = try await store.create(kind: kind, data: ["name": "封装产线", "timezone": "Asia/Shanghai", "subjects": [
                ["id": "s1", "name": "云川半导体", "currency": "CNY", "standing": "focus"], ["id": "s2", "name": "海成电子", "currency": "USD"]]])
        }
        func close() { try? FileManager.default.removeItem(at: root.folder) }
        var entry: InvestmentStore.Entry { get throws { try #require(store.entry(id)) } }
        var project: InvestmentProject { get throws { try entry.project } }
        func write(_ changes: InvestmentChange...) async throws { try await store.write(id, changes) }
    }

    private static func metric(_ subject: String?, _ name: String = "毛利率", _ more: InvestmentValue = .object([:])) -> InvestmentValue {
        var data: InvestmentValue = ["name": .text(name), "unit": "%", "scope": "consolidated", "span": "single"]
        for (key, value) in more.fields { data = data.setting(key, value) }
        return data.setting("subject", subject.map { .text($0) })
    }

    private static func figure(_ metric: String, _ year: Int, _ n: Int, _ value: String, _ more: InvestmentValue = .object([:])) -> InvestmentValue {
        var data: InvestmentValue = ["metric": .text(metric), "period": InvestmentPeriodField.make("quarter", year, n), "kind": "actual", "value": .text(value), "confirmed": true]
        for (key, value) in more.fields { data = data.setting(key, value) }
        return data
    }

    private static let outlook: InvestmentValue = ["title": "独立发展", "subject": "s1", "strength": "迁移成本高", "upside": "占三成份额", "downside": "投入全部损失", "premises": ["t1"]]

    // MARK: Side by side

    @MainActor @Test func subjectsAreComparedInTheLatestPeriodTheyShare() async throws {
        let f = try await Fixture("competition")
        defer { f.close() }
        try await f.write(.init("metric", "m1", Self.metric("s1")), .init("metric", "m2", Self.metric("s2", "毛利率 ")), .init("metric", "m3", Self.metric(nil)))
        #expect(try f.project.comparison().map(\.cells.count) == [2])
        try await f.write(.init("observation", "a1", Self.figure("m1", 2026, 1, "38")), .init("observation", "a2", Self.figure("m1", 2026, 2, "39")),
                          .init("observation", "a3", Self.figure("m1", 2026, 3, "40", ["confirmed": false])), .init("observation", "a4", Self.figure("m1", 2026, 4, "41", ["kind": "forecast"])),
                          .init("observation", "a5", Self.figure("m1", 2026, 3, "42", ["scope": "parent"])),
                          .init("observation", "b1", Self.figure("m2", 2026, 1, "30")), .init("observation", "c1", Self.figure("m3", 2026, 1, "99")))
        var row = try #require(try f.project.comparison().first)
        #expect(row.cells.map { $0.observation?.text("value") } == ["38", "30"] && row.warning.isEmpty)
        #expect(row.cells[0].newer == InvestmentLabel.period(InvestmentPeriodField.make("quarter", 2026, 2)) && row.cells[1].newer.isEmpty)

        // The same quarter of two different business years.
        let late = InvestmentPeriodField.make("quarter", 2026, 2).setting("end", "2026-08-31")
        try await f.write(.init("observation", "b2", Self.figure("m2", 2026, 2, "31", ["period": late])))
        row = try #require(try f.project.comparison().first)
        #expect(row.cells.map { $0.observation?.id } == ["a2", "b2"] && row.differ == [.end] && row.warning == "截止日不同，不能直接比较")

        // No period in common: each in its own latest, and that says so.
        try await f.write(.init("metric", "m4", Self.metric("s1", "收入", ["unit": "亿元", "currency": "CNY"])), .init("metric", "m5", Self.metric("s2", "收入", ["unit": "亿美元", "currency": "USD", "span": "cumulative"])),
                          .init("observation", "a6", Self.figure("m4", 2026, 2, "5")), .init("observation", "b6", Self.figure("m5", 2026, 1, "7")))
        row = try #require(try f.project.comparison().last)
        #expect(row.differ == [.period, .span, .unit, .currency] && row.warning == "期间、期间口径、单位、币种不同，不能直接比较")
        #expect(row.cells.allSatisfy { $0.newer.isEmpty })
    }

    /// The cases of the web page's test: a second metric of one subject and an undisclosed figure don't hide what can be compared.
    @MainActor @Test func theSharedPeriodIsFoundBySubject() async throws {
        let f = try await Fixture("competition")
        defer { f.close() }
        let year: InvestmentValue = ["period": InvestmentPeriodField.make("year", 2025, 1)]
        try await f.write(.init("metric", "m1", Self.metric("s1")), .init("metric", "m2", Self.metric("s1", "毛利率", ["span": "cumulative"])), .init("metric", "m3", Self.metric("s2")),
                          .init("observation", "o1", Self.figure("m1", 2026, 1, "40")), .init("observation", "o2", Self.figure("m1", 2026, 2, "41")),
                          .init("observation", "o3", Self.figure("m2", 2025, 1, "39", year)), .init("observation", "o4", Self.figure("m3", 2026, 1, "36")),
                          .init("observation", "o5", Self.figure("m3", 2026, 3, "0").setting("value", nil).setting("missing", "undisclosed")))
        var row = try #require(try f.project.comparison().first)
        #expect(row.cells.map { $0.observation?.id } == ["o1", "o3", "o4"] && !row.twins && row.differ == [.period, .span])
        #expect(row.cells.map(\.newer) == [InvestmentLabel.period(InvestmentPeriodField.make("quarter", 2026, 2)), "", InvestmentLabel.period(InvestmentPeriodField.make("quarter", 2026, 3)) + "未披露"])

        try await f.write(.init("metric", "m4", Self.metric("s1")), .init("observation", "o6", Self.figure("m4", 2026, 1, "44")))
        row = try #require(try f.project.comparison().first)
        #expect(row.twins && row.cells.map { $0.observation?.id } == ["o1", "o3", "o4", "o6"])
        try await f.write(.init("observation", "o6", base: 1, Self.figure("m4", 2026, 1, "40").setting("correction", "录入有误")))
        #expect(try f.project.comparison().first?.twins == false)
    }

    @MainActor @Test func aMetricIsNamedWithItsSubjectEverywhere() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.write(.init("metric", "m1", Self.metric("s1")), .init("metric", "m2", Self.metric(nil)), .init("observation", "a1", Self.figure("m1", 2026, 1, "38")),
                          .init("condition", "c1", ["text": "毛利率低", "kind": "metric", "purpose": "refute", "owner": "local",
                                                    "rule": ["metric": "m1", "op": "lt", "threshold": "40", "periods": 1, "period": "quarter"]]))
        let project = try f.project
        #expect(project.metricName("m1") == "毛利率（云川半导体）" && project.metricName("m2") == "毛利率" && project.metricName("gone") == "指标")
        #expect(project.label("observation:a1").contains("毛利率（云川半导体）"))
        #expect(InvestmentLabel.rule(try #require(project.record("condition", "c1")), in: project).hasPrefix("毛利率（云川半导体）（"))
        // Another name takes the metrics along.
        let info = project.info, renamed = info.data.setting("subjects", [["id": "s1", "name": "云川集团"], ["id": "s2", "name": "海成电子"]])
        try await f.store.save(f.id, base: info.seq, data: renamed)
        #expect(try f.project.metricName("m1") == "毛利率（云川集团）")
        #expect(InvestmentHistory.differences(try #require(try f.project.record("metric", "m1")), nil, in: try f.entry).contains("属于哪个对象：云川集团"))
    }

    // MARK: Subjects

    @MainActor @Test func savingSubjectsKeepsNumbersAndRefusesOnesInUse() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.write(.init("metric", "m1", Self.metric("s1")))
        let project: InvestmentValue = try f.project.info.data
        var rows = (project["subjects"]?.array ?? []).map(InvestmentSubjectsForm.row) + [InvestmentSubjectsForm.row()]
        #expect(try InvestmentSubjectsForm.result(rows, in: project) == project)
        rows[0].data = rows[0].data.setting("name", "云川集团")
        #expect(try InvestmentSubjectsForm.result(rows, in: project)["subjects"]?.array[0]["id"] == "s1")
        rows[2].data = ["code": "0001"]
        #expect(throws: LibraryWriter.Failure.self) { try InvestmentSubjectsForm.result(rows, in: project) }
        rows[2].data = ["name": " 海成电子 "]
        #expect(throws: LibraryWriter.Failure.self) { try InvestmentSubjectsForm.result(rows, in: project) }
        rows[2].data = ["name": "第三家"]
        #expect(try InvestmentSubjectsForm.result(rows, in: project)["subjects"]?.array.last == ["id": .text(rows[2].id), "name": "第三家"])
        rows += (0..<18).map { InvestmentSubjectsForm.row(["name": .text("对象 \($0)")]) }
        #expect(throws: LibraryWriter.Failure.self) { try InvestmentSubjectsForm.result(rows, in: project) }

        rows = Array(rows.prefix(2))
        rows[0].data = rows[0].data.setting("name", nil)
        let less = try InvestmentSubjectsForm.result(rows, in: project), base = try f.project.info.seq
        #expect(less["subjects"]?.array.map { $0.text("id") } == ["s2"])
        do {
            try await f.store.save(f.id, base: base, data: less)
            Issue.record("应当拒绝")
        } catch {
            let text = InvestmentMessage.text(error, try f.project)
            #expect(text.hasPrefix("还有指标或成败设想属于这个对象，不能移除。") && text.contains("毛利率（云川半导体）"))
        }
        try await f.write(.init("metric", "m1", base: 1, nil))
        try await f.store.save(f.id, base: base, data: less)
        #expect(try f.project.subjects.map(\.id) == ["s2"])
    }

    @MainActor @Test func theNumberAtTheSECStaysWithTheCompany() throws {
        let project: InvestmentValue = ["name": "甲", "timezone": "UTC", "subjects": [["name": "Example", "code": "exm", "class": "A", "cik": "0000320193"]]]
        var rows = (project["subjects"]?.array ?? []).map(InvestmentSubjectsForm.row)
        rows[0].data = rows[0].data.setting("name", "Example Inc").setting("code", "EXM")
        var saved = try #require(try InvestmentSubjectsForm.result(rows, in: project)["subjects"]?.array.first)
        #expect(saved["cik"] == "0000320193" && saved["class"] == "A" && saved.text("id") == rows[0].id)
        rows[0].data = rows[0].data.setting("code", "OTH")
        saved = try #require(try InvestmentSubjectsForm.result(rows, in: project)["subjects"]?.array.first)
        #expect(saved["cik"] == nil)
    }

    @MainActor @Test func commonMetricsAreAddedForEachSubject() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.store.start(f.id, ["营业收入", "毛利率"], for: "s2")
        try await f.store.start(f.id, ["毛利率"], for: "s2")
        try await f.store.start(f.id, ["毛利率"], for: "s1")
        try await f.store.start(f.id, ["毛利率"])
        let metrics = try f.project.current("metric")
        #expect(metrics.map { $0.text("subject") }.sorted() == ["", "s1", "s2", "s2"])
        #expect(metrics.first { $0.text("name") == "营业收入" }?.text("currency") == "USD")
    }

    /// A CSV file doesn't say whose figures it holds, so the preview names the subject of the metric they go into.
    @MainActor @Test func anImportNamesTheSubjectItsFiguresGoTo() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.write(.init("metric", "m1", Self.metric("s1")))
        let table = try #require(InvestmentTable.read("指标,单位,期间,数值\n毛利率,%,2026Q1,38\n净利率,%,2026Q1,9\n", today: "2026-12-24"))
        let merge = InvestmentTable.merge([("数值.csv", table)], into: try f.project, confirmed: false)
        #expect(merge.added == 2 && merge.metrics == ["净利率（%）"])
        #expect(try f.project.owned(merge) == ["毛利率（云川半导体）"])
    }

    /// Someone else saved while the sheet was open. Their change stays, and the message says what to do.
    @MainActor @Test func aSheetOpenedBeforeAnotherChangeSavesNothing() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let info = try f.project.info
        try await f.store.save(f.id, base: info.seq, data: info.data.setting("question", "要不要扩产？"))
        do {
            try await f.store.save(f.id, base: info.seq, data: info.data)
            Issue.record("应当拒绝")
        } catch { #expect(InvestmentMessage.reopening(error, try f.project).contains("重新打开")) }
        #expect(try f.project.info.data.text("question") == "要不要扩产？")
    }

    // MARK: Outlooks and interviews

    @MainActor @Test func aMemoKeepsTheOutlookItWasSubmittedWith() async throws {
        let f = try await Fixture()
        defer { f.close() }
        func section(_ memo: String, _ title: String) throws -> [String]? {
            InvestmentMemoText.sections(try f.entry, try #require(try f.project.record("memo", memo))).first { $0.title == title }?.lines
        }
        try await f.write(.init("thesis", "t1", ["statement": "需求持续", "status": "pending", "owner": "local"]))
        try await f.write(.init("memo", "b0", ["title": "第一版", "request": "批准投入"]))
        #expect(try section("b0", "成败设想") == ["尚未填写"] && section("b0", "最坏情景") == ["尚未填写"])
        try await f.write(.init("outlook", "u1", Self.outlook))
        try await f.write(.init("memo", "b1", ["title": "第二版", "request": "批准投入"]), .init("decision", "d1", ["kind": "resolution", "conclusion": "approved", "reason": "可以承受", "date": "2026-12-01"]))
        try await f.write(.init("thesis", "t1", base: 1, ["statement": "需求下滑", "status": "refuted", "owner": "local", "reason": "订单减少"]),
                          .init("outlook", "u1", base: 1, Self.outlook.setting("downside", "投入损失一半")))
        let kept = "独立发展（云川半导体）\n最突出的强项：迁移成本高\n做成了会怎样：占三成份额\n要同时成立：「需求持续」（待验证）\n最坏会怎样：投入全部损失"
        #expect(try section("b1", "成败设想") == [kept] && section("b1", "最坏情景") == ["见上面的「成败设想」"])
        #expect(try f.project.outlookLines(try #require(try f.project.record("outlook", "u1"))).contains("要同时成立：「需求下滑」（已证伪）"))
        #expect(try section("b1", "和上一版相比")?.contains { $0.hasPrefix("新增成败设想：") } == true)
        let project = try f.project, decision = try #require(project.record("decision", "d1"))
        #expect(project.outlookLines(try #require(project.snapshotRecords(of: decision).first { $0.type == "outlook" }), then: project.frozen(decision)).joined(separator: "\n") == kept)
        #expect(InvestmentHistory.differences(try #require(project.record("outlook", "u1")), nil, in: try f.entry).contains { $0.hasPrefix("要同时成立的判断：") && $0.contains("需求下滑") })
        #expect(InvestmentBrief(project, on: "2026-12-24").sections.first { $0.title == "待办、事件、方案与设想" }?.lines.contains { $0.contains("独立发展") } == true)
        // The metric has since been given to another subject. The decision still says whose figure it was.
        try await f.write(.init("metric", "m1", Self.metric("s1")), .init("observation", "a1", Self.figure("m1", 2026, 1, "38")))
        try await f.write(.init("decision", "d2", ["kind": "resolution", "conclusion": "approved", "reason": "可以承受", "date": "2026-12-02"]))
        try await f.write(.init("metric", "m1", base: 1, Self.metric("s2")))
        let later = try f.project, then = later.frozen(try #require(later.record("decision", "d2")))
        #expect(then.records["metric:m1"].map { later.owned($0.text("name"), $0, then: then) } == "毛利率（云川半导体）" && later.metricName("m1") == "毛利率（海成电子）")
        // Subjects are renamed without a version, so the memo keeps the name it was submitted with.
        let info = try f.project.info
        #expect(try f.project.record("memo", "b1")?.data?["snapshot"]?["subjects"] == [["s1", "云川半导体"], ["s2", "海成电子"]])
        try await f.store.save(f.id, base: info.seq, data: info.data.setting("subjects", [["id": "s1", "name": "云川集团"], ["id": "s2", "name": "海成电子"]]))
        #expect(try section("b1", "成败设想") == [kept])
        #expect(try f.project.outlookLines(try #require(try f.project.record("outlook", "u1"))).first == "独立发展（云川集团）")
        await #expect(throws: InvestmentProblem.self) { try await f.write(.init("outlook", "u2", Self.outlook.setting("downside", nil))) }
    }

    @MainActor @Test func oneTalkCountsOnce() async throws {
        let f = try await Fixture()
        defer { f.close() }
        #expect(try f.project.interviews == nil)
        for (key, category) in [("m1", "filing"), ("m2", "interview")] {
            try await f.store.write(f.id, [], material: .init(resource: key, title: key, text: InvestmentText(body: "第一段\n\n第二段 " + key), category: category), materialID: key)
        }
        func from(_ id: String, _ material: String, _ more: InvestmentValue = .object([:])) -> InvestmentChange {
            var data: InvestmentValue = ["material": .text(material), "position": ["section": "body", "paragraph": 0], "nature": "party"]
            for (key, value) in more.fields { data = data.setting(key, value) }
            return .init("evidence", id, data)
        }
        try await f.write(from("e0", "m1"))
        #expect(try f.project.interviews == nil)
        try await f.write(from("e1", "m1", ["informant": "customer"]), from("e2", "m1", ["informant": "customer"]), from("e3", "m1", ["informant": "customer", "subject": "客户乙"]), from("e4", "m2"))
        #expect(try f.project.interviews == "访谈来源　已买的客户 2 · 没买的客户 0 · 前员工 0 · 同行 0 · 专家 0 · 公司自己 0 · 未注明 1")
    }

    /// A Mac from before this batch can delete what an outlook names, or the only subject. What is left has to stay readable.
    @MainActor @Test func missingRecordsAreNamedAsMissing() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let item = InvestmentRecord(type: "outlook", id: "u1", rev: 1, at: 0, author: "local", seq: 1, data: Self.outlook.setting("subject", "gone"))
        #expect(try f.project.outlookLines(item).prefix(1) == ["独立发展（已移除的对象）"] && f.project.outlookLines(item).contains("要同时成立：已删除的记录"))
    }

    /// The same, from the file such a Mac leaves behind. The form still shows what is gone, so it can be taken out and saved.
    @MainActor @Test func aDeletedPremiseCanBeTakenOut() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try await f.write(.init("thesis", "t1", ["statement": "需求持续", "status": "pending", "owner": "local"]))
        try await f.write(.init("outlook", "u1", Self.outlook))
        await #expect(throws: InvestmentProblem.self) { try await f.write(.init("thesis", "t1", base: 1, nil)) }
        let log = try #require(FileManager.default.enumerator(at: f.root.folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.first { $0.pathExtension == "jsonl" })
        let gone = InvestmentRecord(type: "thesis", id: "t1", rev: 2, at: InvestmentStore.today, author: "local", seq: try f.project.seq + 1, data: nil)
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: JSONEncoder().encode(InvestmentCommit(at: InvestmentStore.today, items: [.init(record: gone)])) + Data([0x0A]))
        try handle.close()
        await f.store.load()
        await f.store.load(open: f.id)
        #expect(try f.project.current("thesis").isEmpty)

        let fields = InvestmentField.all("outlook", editing: true), premises = try #require(fields.first { $0.key == "premises" })
        var draft = Self.outlook.setting("downside", "损失一半")
        func form() throws -> InvestmentFields { .init(type: "outlook", fields: fields, draft: .constant(draft), entry: try f.entry) }
        #expect(try form().missing("premises", "thesis") == ["t1"] && !form().hidden(premises))
        await #expect(throws: InvestmentProblem.self) { try await f.write(.init("outlook", "u1", base: 1, draft)) }
        draft = draft.setting("premises", nil)
        #expect(try form().hidden(premises))
        try await f.write(.init("outlook", "u1", base: 1, draft))
        #expect(try f.project.record("outlook", "u1")?.text("downside") == "损失一半")
    }

    // MARK: Pictures

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SUBJECT_SNAPSHOT"] != nil)) func capturesTheBatch() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_SUBJECT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await Fixture(), suite = "Spark.Subjects." + UUID().uuidString
        defer { f.close(); UserDefaults.standard.removePersistentDomain(forName: testSuite(suite)) }
        try await f.store.save(f.id, base: f.project.info.seq, data: f.project.info.data.setting("subjects", [
            ["id": "s1", "name": "云川半导体", "currency": "CNY", "standing": "focus"], ["id": "s2", "name": "海成电子科技（苏州）股份有限公司", "currency": "USD", "standing": "watch"], ["id": "s3", "name": "未上市的第三家", "standing": "excluded"]]))
        try await f.store.write(f.id, [], material: .init(resource: "m1", title: "客户访谈纪要", text: InvestmentText(body: "毛利率为 38%。\n\n我们没有买，因为迁移太贵。"), category: "interview"), materialID: "m1")
        try await f.write(.init("thesis", "t1", ["statement": "需求持续", "status": "pending", "owner": "local"]), .init("outlook", "u1", Self.outlook),
                          .init("outlook", "u2", ["title": "价格战", "subject": "s2", "upside": "靠低价拿到两成份额", "downside": "现金在一年内用完，只能折价出售产线，前期投入大部分收不回来"]),
                          .init("evidence", "e1", ["material": "m1", "position": ["section": "body", "paragraph": 1], "nature": "party", "informant": "prospect", "subject": "客户甲"]),
                          .init("link", "l1", ["evidence": "e1", "target": ["type": "thesis", "id": "t1"], "relation": "opposes"]))
        try await f.write(.init("metric", "m1", Self.metric("s1")), .init("metric", "m2", Self.metric("s2")), .init("metric", "m3", Self.metric("s1", "营业收入", ["unit": "亿元", "currency": "CNY"])),
                          .init("metric", "m4", Self.metric("s2", "营业收入", ["unit": "亿美元", "currency": "USD"])), .init("metric", "m5", Self.metric(nil, "市场占有率")),
                          .init("observation", "a1", Self.figure("m1", 2026, 1, "38")), .init("observation", "a2", Self.figure("m1", 2026, 2, "39")), .init("observation", "b1", Self.figure("m2", 2026, 1, "30")),
                          .init("observation", "a3", Self.figure("m3", 2026, 2, "12.5")), .init("observation", "b3", Self.figure("m4", 2026, 1, "1.6")))
        try await f.write(.init("memo", "b1", ["title": "第一版", "request": "批准投入"]), .init("decision", "d1", ["kind": "resolution", "conclusion": "conditional", "reason": "可以承受", "date": "2026-12-01"]))
        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(f.root)), defaults: try #require(UserDefaults(suiteName: testSuite(suite))))
        await workspace.research.load()
        let prefs = ReaderPreferences(defaults: nil, selection: .app), entry = try #require(workspace.research.entry(f.id)), project = entry.project
        for dark in [false, true] {
            let tail = dark ? "-深色" : ""
            for (tab, height) in [(InvestmentTab.metrics, 1500), (.judgement, 1900)] {
                workspace.research.tabs[f.id] = tab
                workspace.open(project: f.id, fresh: true)
                try await ShelfTests().capture(WorkspaceView(workspace: workspace).environment(prefs), CGSize(width: 1260, height: CGFloat(height)), folder, tab.rawValue + tail, dark: dark)
            }
            try await ShelfTests().capture(InvestmentMemoBody(entry: entry, memo: #require(project.record("memo", "b1"))).padding(24).background(Theme.paper).environment(prefs),
                                           CGSize(width: 800, height: 1000), folder, "决策材料" + tail, dark: dark)
            for (name, sheet) in [("管理对象", InvestmentSheet.subjects), ("指定指标的对象", .assign), ("常用指标", .starters), ("项目信息", .info), ("当时的依据", .snapshot(try #require(project.record("decision", "d1")))),
                                  ("成败设想", .form(.init(type: "outlook", record: project.record("outlook", "u1")))), ("新增指标", .form(.init(type: "metric", preset: ["name": "季度 GMV"]))),
                                  ("证据", .form(.init(type: "evidence", record: project.record("evidence", "e1"))))] {
                try await ShelfTests().capture(InvestmentSheetView(workspace: workspace, project: f.id, sheet: sheet) { _ in }.environment(prefs),
                                               CGSize(width: 780, height: 680), folder, "表单-" + name + tail, dark: dark)
            }
        }
    }
}
