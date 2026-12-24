import Foundation
import Testing
@testable import SparkCore

struct InvestmentImportTests {
    private func category(_ folders: [String] = [], _ file: String = "文件", _ text: String = "") -> String {
        InvestmentSorting.category(folders: ["所选"] + folders, file: file, text: text).category
    }

    @Test func namesOfFoldersAndFilesDecideTheCategory() {
        for (folder, wanted) in [("公告", "disclosure"), ("3 研报", "research"), ("媒体报道", "news"), ("专家访谈", "interview"), ("政策法规", "policy"), ("产品手册", "technical"),
                                 ("2. 数据", "data"), ("Annual Reports", "other"), ("Research", "research"), ("News", "news"), ("Interviews", "interview"), ("standards", "policy"), ("datasheet", "technical")] {
            #expect(category(["资料", folder]) == wanted, "\(folder)")
        }
        for (file, wanted) in [("示例科技2026年第三季度报告", "disclosure"), ("Example 10-K 2026", "disclosure"), ("行业深度报告", "research"), ("新闻稿", "news"), ("第三季度业绩会纪要", "interview"),
                               ("征求意见稿", "policy"), ("封装技术白皮书", "technical"), ("行业数据 2026", "data")] {
            #expect(category([], file) == wanted, "\(file)")
        }
        // The folder nearest to the file counts first, and a file name only when no folder says anything.
        #expect(category(["研报", "公告"], "访谈纪要") == "disclosure")
        // The longer word is the kind, the shorter one the subject.
        #expect(category([], "产业政策研究报告") == "research")
        let guess = InvestmentSorting.category(folders: ["资料", "研报"], file: "甲", text: "")
        #expect(guess.basis == "文件夹名：研报")
        // The chosen folder says less than the file.
        #expect(InvestmentSorting.category(folders: ["Research"], file: "2025年度报告", text: "").category == "disclosure")
        #expect(InvestmentSorting.category(folders: ["Research"], file: "甲", text: "") == .init(category: "research", basis: "所选文件夹名：Research"))
    }

    @Test func wordsWithOtherMeaningsAreNotTakenForACategory() {
        for name in ["数据中心建设", "newsletter", "公司研究", "specialist", "未命名"] { #expect(category([], name) == InvestmentSorting.other, "\(name)") }
        #expect(category([], "公告 新闻") == InvestmentSorting.other)
        #expect(InvestmentSorting.category(folders: [], file: "甲", text: "").basis == "没有找到明确的依据")
    }

    @Test func theBeginningOfTheTextDecidesWhenNamesDoNot() {
        #expect(category([], "a1", "公告编号：2026-031\n本公司及董事会全体成员保证内容真实。") == "disclosure")
        #expect(category([], "a1", "UNITED STATES SECURITIES AND EXCHANGE COMMISSION\nFORM 10-Q") == "disclosure")
        #expect(category([], "a1", "参会人员：甲、乙\n问答环节") == "interview")
        #expect(category([], "a1", "（本报记者 甲）今天") == "news")
        #expect(category([], "a1", "国务院办公厅关于……现印发给你们") == "policy")
        // One sign for each of two kinds is no answer, and neither is a sign far down.
        #expect(category([], "a1", "分析师参加了会议，参会人员") == InvestmentSorting.other)
        #expect(category([], "a1", String(repeating: "字", count: 2100) + "公告编号") == InvestmentSorting.other)
        #expect(InvestmentSorting.name(nil) == "未分类" && InvestmentSorting.name("later") == "其他")
    }

    @Test func aFileGoesToAProjectOnlyWhenOneFits() {
        func target(_ id: String, _ name: String, _ subject: String = "", _ code: String = "") -> InvestmentSorting.Target {
            let subjects: InvestmentValue = subject.isEmpty ? [] : [InvestmentValue.object(["name": .text(subject)]).setting("code", code.isEmpty ? nil : .text(code))]
            return .init(id: id, info: .init(kind: "security", lead: "local", seq: 1, data: ["name": .text(name), "timezone": "UTC", "subjects": subjects]))
        }
        let targets = [target("a", "云川半导体"), target("b", "示例科技", "Example Inc.", "EXMP"), target("c", "示例"), target("d", "丁公司研究", "丁公司", "600123.SH"), target("e", "2026 计划", "戊", "2026")]
        func find(_ folders: [String], _ file: String, _ text: String = "") -> String? { InvestmentSorting.project(among: targets, folders: folders, file: file, text: text)?.id }
        #expect(find(["资料", "云川半导体"], "年报") == "a")
        #expect(find([], "示例科技年报") == "b")
        #expect(find([], "EXMP 10-K") == "b" && find([], "EXMPLE 10-K") == nil)
        #expect(find([], "600123 年报") == "d" && find([], "1600123") == nil)
        #expect(find([], "2026 年报") == nil)
        #expect(find([], "云川半导体与示例科技对比") == nil)
        #expect(find([], "年报", "云川半导体公布业绩") == "a")
        #expect(find([], "年报") == nil)
        #expect(find(["云川半导体"], "示例科技2025年报") == nil && find(["示例"], "示例科技2025年报") == "b")
        // A code can be an ordinary word or an amount.
        let codes = [target("s", "丙公司", "丙", "COST"), target("t", "戊公司", "戊", "1810")]
        func code(_ file: String, _ text: String = "") -> String? { InvestmentSorting.project(among: codes, folders: [], file: file, text: text)?.id }
        #expect(code("COST 10-K") == "s" && code("Cost of revenue") == nil && code("a", "COST OF REVENUE") == nil && code("a", "（NASDAQ：COST）") == "s")
        #expect(code("1810 年报") == "t" && code("规模1810亿元") == nil && code("a", "收入 1810 万") == nil && code("a", "股票代码：1810") == "t")
    }

    @Test func onlyWrittenDatesAreUsed() {
        for name in ["公告 2026-10-28", "20261028公告", "2026年10月28日 公告", "2026.10.28"] { #expect(InvestmentSorting.date(in: name) == "2026-10-28", "\(name)") }
        for name in ["2026年报", "2026-13-40", "1202610281", "2026-10-28 至 2026-11-01", "2026-10"] { #expect(InvestmentSorting.date(in: name) == nil, "\(name)") }
        #expect(InvestmentSorting.published(in: "# 标题\n发布日期：2026年10月8日\n正文") == "2026-10-08")
        #expect(InvestmentSorting.published(in: "发布日期：（更正后，北京时间） 2026-12-15") == "2026-12-15")
        #expect(InvestmentSorting.published(in: "截至 2026-09-30 的三个月") == nil)
    }

    // MARK: Figures

    private func table(_ text: String) -> InvestmentTable? { InvestmentTable.read(text, today: "2026-12-24") }
    private func project(_ changes: [InvestmentChange] = []) throws -> InvestmentProject {
        var project = InvestmentProject(id: "p", info: .init(kind: "security", lead: "local", seq: 1, data: ["name": "示例", "timezone": "UTC"]))
        for change in changes { try store([change], &project) }
        return project
    }
    private func store(_ changes: [InvestmentChange], _ project: inout InvestmentProject) throws {
        var rest = changes[...]
        while !rest.isEmpty {
            let items = try project.stage(Array(rest.prefix(20)), author: "local", members: ["local"], now: 1) { _ in nil }.map { InvestmentCommit.Item(record: $0) }
            project.apply(InvestmentCommit(at: 1, items: items))
            rest = rest.dropFirst(20)
        }
    }

    @Test func aTableIsReadLineByLine() throws {
        let read = try #require(table("\u{FEFF}指标,单位,币种,期间,类型,数值,口径,单季或累计,备注,来源\r\n营业收入,亿元,cny,2026Q3,实际,\"1,234.50\",合并,单季,\"第一行\n第二行\",甲\r\n\r\n毛利率,％,,2026H1,,38.2%,,,\r\n营业收入,亿元,CNY,2027,预测,1300,母公司,累计,\r\n"))
        #expect(read.problems.isEmpty && read.unused == ["来源"])
        #expect(read.rows.map(\.line) == [2, 5, 6])
        #expect(read.rows.map(\.value) == ["1234.50", "38.2", "1300"])
        #expect(read.rows[0].currency == "CNY" && read.rows[0].note == "第一行\n第二行" && read.rows[0].span == "single")
        #expect(read.rows[1].unit == "%" && read.rows[1].scope == nil && read.rows[1].kind == "actual")
        #expect(read.rows[2].scope == "parent" && read.rows[2].span == "cumulative" && read.rows[2].kind == "forecast")
        #expect(table("名称,金额\n甲,1") == nil && table("") == nil)
        #expect(table("Metric\tUnit\tPeriod\tValue\nRevenue\tm\t2025\t1")?.rows.count == 1)
        #expect(table(InvestmentTable.template)?.rows.isEmpty == true)
    }

    @Test func linesThatCannotBeReadAreNamed() throws {
        let read = try #require(table("指标,单位,期间,类型,数值,币种,口径\n毛利率,,2026Q3,,1,,\n毛利率,%,三季度,,1,,\n毛利率,%,2026Q3,估计,1,,\n毛利率,%,2026Q3,,(12),,\n毛利率,%,2026Q3,,,,\n毛利率,%,2027Q1,,1,,\n收入,亿元,2026Q3,,1,人民币,\n收入,亿元,2026Q3,,1,,全部\n收入,亿元,2026Q3,,1,234,,,\n收入,亿元,2026Q3,,1,CNY,合并\n"))
        #expect(read.rows.count == 1)
        #expect(read.problems.map { String($0.prefix { $0 != "：" }) } == (2...10).map { "第 \($0) 行" })
        #expect(read.problems[1].contains("三季度") && read.problems[5].contains("还没有结束"))
    }

    @Test func nothingThatLooksLikeANumberIsMisread() throws {
        let read = try #require(table("指标,单位,期间,数值,备注\n毛利率,%,2025,38.2²,\n毛利率,%,2025,38.2①,\n收入,万元,2025,1,234\n收入,万元,２０２５,１２,\n收入,万元,2024,1,見第 234 页\n"))
        #expect(read.rows.map(\.value) == ["12", "1"] && read.problems.count == 3 && read.problems[2].contains("「1,234」"))
        let european = try #require(table("指标;单位;期间;数值\n毛利率;%;2025;1,234\n毛利率;%;2024;12.5\n"))
        #expect(european.rows.map(\.value) == ["12.5"] && european.problems.count == 1)
    }

    @Test func aQuoteThatIsNotClosedIsNamed() throws {
        let head = "指标,单位,期间,数值,备注\n甲,个,2025,1,\n"
        let open = try #require(table(head + "乙,个,2025,2,\"重点\n丙,个,2025,3,\n"))
        #expect(open.rows.map(\.metric) == ["甲"] && open.problems.count == 1 && open.problems[0].contains("第 3 行") && open.problems[0].contains("引号"))
        let later = try #require(table(head + "乙,个,2025,2,\"重点\n丙,个,2025,3,\"好\"\n丁,个,2025,4,\n"))
        #expect(later.rows.map(\.metric) == ["甲", "丁"] && later.problems.count == 1 && later.problems[0].contains("到第 4 行"))
    }

    @Test func whatWasChangedAfterwardsStays() throws {
        let file = try #require(table("指标,单位,期间,数值\n收入,亿元,2025,10\n")), next = try #require(table("指标,单位,期间,数值\n收入,亿元,2025,10\n收入,亿元,2024,9\n"))
        var project = try project()
        try store(InvestmentTable.merge([("甲.csv", file)], into: project, confirmed: false).changes, &project)
        let metric = try #require(project.current("metric").first), figure = try #require(project.current("observation").first)
        try store([.init("metric", metric.id, base: 1, metric.data?.setting("name", "营业收入"))], &project)
        let renamed = InvestmentTable.merge([("甲.csv", next)], into: project, confirmed: false)
        #expect(renamed.same == 1 && renamed.changes.map(\.type) == ["observation"])
        try store([.init("observation", figure.id, base: 1, figure.data?.setting("kind", "forecast"))], &project)
        let changed = InvestmentTable.merge([("甲.csv", next)], into: project, confirmed: false)
        #expect(changed.added == 1 && changed.problems.count == 1 && changed.left[0].file == 0)
    }

    @Test func aLongTableIsComparedQuickly() throws {
        let file = try #require(table("指标,单位,期间,数值\n" + (0..<2400).map { "指标\($0 / 12),个,2025-\(String(format: "%02d", $0 % 12 + 1)),\($0)" }.joined(separator: "\n")))
        var project = try project()
        for change in InvestmentTable.merge([("甲.csv", file)], into: project, confirmed: false).changes {
            project.apply(InvestmentCommit(at: 1, items: [.init(record: InvestmentRecord(type: change.type, id: change.id, rev: 1, at: 1, author: "local", seq: project.info.seq + 1, data: change.data))]))
        }
        let clock = ContinuousClock(), start = clock.now
        #expect(InvestmentTable.merge([("甲.csv", file)], into: project, confirmed: false).same == 2400)
        #expect(clock.now - start < .seconds(2))
    }

    @Test func pagesWrittenByHandKeepTheirText() {
        func text(_ html: String) -> String { InvestmentFilings.text(html: Data(html.utf8)) }
        #expect(text("<p>毛利率 < 30%，收入 5 亿元。</p>") == "毛利率 < 30%，收入 5 亿元。")
        #expect(text("<html><head><title>x</title><script>if (a<p) {}</script><body><p>正文</p>") == "正文")
        for tag in ["<script src=\"a.js\"/>", "<style/>"] {
            #expect(text("<head>\(tag)<title>x</title></head><body><p>正文</p></body>") == "正文")
        }
        #expect(text("<head><meta charset=utf-8><p>正文</p>") == "正文" && text("<head><title>x</title></head><p>正文</p>") == "正文")
    }

    @Test func periodsEndOnTheirLastDay() {
        let known = ["2026q3": "2026-09-30", "2026H1": "2026-06-30", "2026-02": "2026-02-28", "2024年2月": "2024-02-29", "2026": "2026-12-31", "2026年": "2026-12-31",
                     "2026年第三季度": "2026-09-30", "2026年下半年": "2026-12-31"]
        for (text, end) in known { #expect(InvestmentTable.period(text)?.text("end") == end, "\(text)") }
        for text in ["202609", "2026Q5", "Sep-26", "2026-13", "26Q3", ""] { #expect(InvestmentTable.period(text) == nil, "\(text)") }
        #expect(InvestmentTable.number("12.5%", percent: false) == nil && InvestmentTable.number("1,23", percent: false) == nil && InvestmentTable.number("−3", percent: false) == "-3")
    }

    @Test func importingAgainAddsNothingAndNeverOverwrites() throws {
        let file = try #require(table("指标,单位,期间,数值\n毛利率,%,2026Q3,38\n毛利率,%,2026Q2,39\n收入,亿元,2026Q3,12\n收入,万元,2026Q2,12\n毛利率,%,2026Q1,40\n毛利率,%,2026Q1,41\n收入,亿元,2025,1\n收入,亿元,2025,1.0\n"))
        var project = try project([.init("metric", "gm", ["name": "毛利率", "unit": "%", "scope": "consolidated", "span": "single"]),
                                   .init("observation", "o1", ["metric": "gm", "kind": "actual", "confirmed": true, "value": "37", "period": ["type": "quarter", "year": 2026, "n": 3, "end": "2026-09-30"]])])
        let merge = InvestmentTable.merge([("甲.csv", file)], into: project, confirmed: false)
        #expect(merge.added == 3 && merge.metrics == ["收入（亿元）"])
        #expect(merge.problems.count == 4)
        #expect(merge.problems.contains { $0.contains("第 2 行") && $0.contains("37") } && merge.problems.contains { $0.contains("第 5 行") && $0.contains("单位") })
        #expect(merge.changes.allSatisfy { $0.type == "metric" || $0.data?["confirmed"]?.flag == false })
        #expect(merge.changes.contains { $0.data?.text("note") == "从「甲.csv」第 3 行导入" })
        try store(merge.changes, &project)
        #expect(project.record("observation", "o1")?.text("value") == "37")
        let again = InvestmentTable.merge([("甲.csv", file)], into: project, confirmed: true)
        #expect(again.changes.isEmpty && again.same == 3)
        // A deleted figure can come back.
        let id = try #require(merge.changes.last?.id), old = try #require(project.record("observation", id))
        try store([.init("observation", id, base: old.rev, nil)], &project)
        let third = InvestmentTable.merge([("甲.csv", file)], into: project, confirmed: false)
        #expect(third.added == 1)
        try store(third.changes, &project)
    }

    @Test func aSmallerScopeIsAnotherFigure() throws {
        let file = try #require(table("指标,单位,期间,数值,口径\n收入,亿元,2026Q3,12,合并\n收入,亿元,2026Q3,5,母公司\n"))
        var project = try project()
        let merge = InvestmentTable.merge([("甲.csv", file)], into: project, confirmed: false)
        #expect(merge.added == 2 && merge.problems.isEmpty)
        try store(merge.changes, &project)
        #expect(project.current("observation").compactMap { $0.data?["scope"]?.string } == ["parent"])
        let other = try #require(table("指标,单位,期间,数值\n收入,亿元,2026Q3,13\n"))
        let empty = try self.project()
        #expect(InvestmentTable.merge([("甲.csv", file), ("乙.csv", other)], into: empty, confirmed: false).added == 1)
    }

    @Test func aCategoryIsKeptAndOlderFilesHaveNone() throws {
        let material = InvestmentMaterial(id: "m", owner: "local", kind: "document", resource: "file:a", digest: "d", title: "a", added: 1, model: .none, seq: 1, category: "policy")
        let data = try JSONEncoder().encode(material)
        #expect(try JSONDecoder().decode(InvestmentMaterial.self, from: data).category == "policy")
        let old = String(decoding: data, as: UTF8.self).replacing(#""category":"policy","#, with: "").replacing(#","category":"policy""#, with: "")
        let earlier = try JSONDecoder().decode(InvestmentMaterial.self, from: Data(old.utf8))
        #expect(!old.contains("category") && earlier.category == nil)
    }
}
