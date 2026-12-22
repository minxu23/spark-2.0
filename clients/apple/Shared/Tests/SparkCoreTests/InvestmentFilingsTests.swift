import Foundation
import Testing
@testable import SparkCore

struct InvestmentFilingsTests {
    private static func row(_ start: String?, _ end: String, _ value: String, _ filing: String, _ fy: Int, _ fp: String, _ form: String, _ filed: String) -> String {
        "{" + (start.map { "\"start\":\"\($0)\"," } ?? "") + """
        "end":"\(end)","val":\(value),"accn":"\(filing)","fy":\(fy),"fp":"\(fp)","form":"\(form)","filed":"\(filed)"}
        """
    }

    /// A company whose fiscal year 2026 ends in September. Each filing repeats the figures of a year ago under its own `fy`.
    private static let revenue = Data("""
    {"cik":1,"taxonomy":"us-gaap","tag":"Revenues","label":"R","description":"","entityName":"Example Inc.","units":{"USD":[\([
        row("2024-12-29", "2025-03-29", "9000000000", "A1", 2025, "Q2", "10-Q", "2025-05-02"),
        row("2024-09-29", "2025-03-29", "21000000000", "A1", 2025, "Q2", "10-Q", "2025-05-02"),
        row("2025-03-30", "2025-06-28", "9400000000", "A2", 2025, "Q3", "10-Q", "2025-08-01"),
        row("2024-09-29", "2025-09-27", "41600000000", "K1", 2025, "FY", "10-K", "2025-10-31"),
        row("2023-10-01", "2024-09-28", "39100000000", "K1", 2025, "FY", "10-K", "2025-10-31"),
        row("2024-12-29", "2025-03-29", "9100000000", "B1", 2026, "Q2", "10-Q", "2026-05-01"),
        row("2025-12-28", "2026-03-28", "9512345678", "B1", 2026, "Q2", "10-Q", "2026-05-01"),
        row("2025-12-28", "2026-03-28", "7", "X1", 2026, "Q2", "8-K", "2026-05-02")
    ].joined(separator: ","))]}}
    """.utf8)

    @Test func quartersKeepTheirOwnFiscalPlace() throws {
        let series = try #require(try InvestmentFilings.series(Self.revenue, kind: "quarter"))
        #expect(series.figures.map { InvestmentPeriod($0.period)?.key } == ["2026Q2", "2025Q3", "2025Q2"])
        #expect(series.figures.map(\.value) == ["95.12345678", "94", "91"])
        #expect(series.figures.map(\.first) == [nil, nil, "90"])
        #expect(series.cumulative.isEmpty)
        #expect(series.figures.last?.accession == "B1" && series.unit == "亿美元" && series.currency == "USD")
        let years = try #require(try InvestmentFilings.series(Self.revenue, kind: "year"))
        // Fiscal 2024 only appears inside the report of 2025, so its place is not stated.
        #expect(years.figures.map(\.value) == ["416"] && years.unclear == 1)
    }

    @Test func amountsPerShareStayAsReported() throws {
        let data = Data("""
        {"cik":1,"taxonomy":"us-gaap","tag":"EarningsPerShareDiluted","entityName":"E","units":{"USD/shares":[
        \(Self.row("2025-03-30", "2025-06-28", "1.57", "A2", 2025, "Q3", "10-Q", "2025-08-01"))]}}
        """.utf8)
        let series = try #require(try InvestmentFilings.series(data, kind: "quarter"))
        #expect(series.figures.first?.value == "1.57" && series.unit == "美元/股")
    }

    @Test func figuresJoinAProjectOnce() throws {
        var project = InvestmentProject(id: "p", info: .init(kind: "security", lead: "me", seq: 1, data: ["name": "E", "timezone": "UTC"]))
        func write(_ changes: [InvestmentChange]) throws {
            let records = try project.stage(changes, author: "me", members: ["me"], now: 5) { _ in nil }
            project.apply(.init(at: 5, items: records.map { .init(record: $0) }))
        }
        let concept = InvestmentFilings.concepts[0], series = try #require(try InvestmentFilings.series(Self.revenue, kind: "quarter"))
        var merge = InvestmentFilings.merge(series, concept, into: project, periods: 8, confirmed: true, now: 5)
        #expect(merge.added == 3 && merge.changes.count == 4)
        try write(merge.changes)
        merge = InvestmentFilings.merge(series, concept, into: project, periods: 8, confirmed: true, now: 6)
        #expect(merge.changes.isEmpty && merge.same == 3)

        // The company restates one quarter.
        let restated = try #require(try InvestmentFilings.series(Data(String(decoding: Self.revenue, as: UTF8.self)
            .replacingOccurrences(of: "9400000000", with: "9300000000").utf8), kind: "quarter"))
        merge = InvestmentFilings.merge(restated, concept, into: project, periods: 8, confirmed: true, now: 7)
        #expect(merge.restated.map(\.before) == ["94"] && merge.restated.map(\.reported) == ["93"] && merge.same == 2)
        try write(merge.changes)
        let id = try #require(project.current("observation").first { $0.text("value") == "93" }?.id)
        #expect(project.versions("observation", id).map { $0.text("value") } == ["94", "93"])

        // What the person typed is shown beside the report, not replaced.
        try write([.init("metric", "own", ["name": "收入", "unit": "亿美元", "currency": "USD", "scope": "consolidated", "span": "single"]),
                   .init("observation", "o1", ["metric": "own", "period": series.figures[0].period, "kind": "actual", "value": "96", "confirmed": true])])
        merge = InvestmentFilings.merge(series, concept, into: project, metric: "own", periods: 1, confirmed: true, now: 8)
        #expect(merge.changes.isEmpty && merge.differing.first?.own == "96" && merge.differing.first?.reported == "95.12345678")
    }

    @Test func companiesAndUnitsStayApart() throws {
        var project = InvestmentProject(id: "p", info: .init(kind: "security", lead: "me", seq: 1, data: ["name": "E", "timezone": "UTC"]))
        func write(_ changes: [InvestmentChange]) throws {
            let records = try project.stage(changes, author: "me", members: ["me"], now: 5) { _ in nil }
            project.apply(.init(at: 5, items: records.map { .init(record: $0) }))
        }
        func answer(_ changes: [String: String]) throws -> InvestmentFilings.Series {
            let text = changes.reduce(String(decoding: Self.revenue, as: UTF8.self)) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
            let found = try InvestmentFilings.series(Data(text.utf8), kind: "quarter")
            return try #require(found)
        }
        let concept = InvestmentFilings.concepts[0], first = try answer([:]), other = try answer(["\"cik\":1": "\"cik\":2", "Example": "Other"])
        let euros = try answer(["USD": "EUR"]), metric = InvestmentFilings.metricID(first)
        try write(InvestmentFilings.merge(first, concept, into: project, periods: 8, confirmed: false, now: 5).changes)
        #expect(InvestmentFilings.home(first, concept, in: project) == metric && InvestmentFilings.home(other, concept, in: project) == nil)

        // Another company, or another currency, never replaces what is there.
        var merge = InvestmentFilings.merge(other, concept, into: project, metric: metric, periods: 8, confirmed: true, now: 6)
        #expect(merge.refusal == .company("Example Inc.") && merge.changes.isEmpty)
        merge = InvestmentFilings.merge(euros, concept, into: project, metric: metric, periods: 8, confirmed: true, now: 6)
        #expect(merge.refusal == .basis && merge.changes.isEmpty)
        merge = InvestmentFilings.merge(other, concept, into: project, periods: 8, confirmed: true, now: 6)
        #expect(merge.added == 3 && InvestmentFilings.metricID(other) != metric && InvestmentFilings.metricID(euros) != metric)

        // Importing again with the box ticked confirms what was only looked at before.
        merge = InvestmentFilings.merge(first, concept, into: project, periods: 8, confirmed: true, now: 7)
        #expect(merge.confirmed == 3 && merge.same == 0 && merge.added == 0)
        try write(merge.changes)

        // A figure the person corrected is theirs from then on.
        let item = try #require(project.current("observation").first), own = item.data?.setting("value", "1").setting("correction", "录错了").setting("feed", nil)
        #expect(throws: InvestmentProblem.self) { try write([.init("observation", item.id, base: item.rev, own?.setting("feed", item.data?["feed"]))]) }
        try write([.init("observation", item.id, base: item.rev, own)])
        merge = InvestmentFilings.merge(first, concept, into: project, periods: 8, confirmed: true, now: 8)
        #expect(merge.changes.isEmpty && merge.differing.map(\.own) == ["1"])
    }

    @Test func quartersReportedOnlyInTotalsAreNamed() throws {
        let data = Data("""
        {"cik":1,"taxonomy":"us-gaap","tag":"X","entityName":"E","units":{"USD":[
        \(Self.row("2025-09-28", "2025-12-27", "1000000000", "A1", 2026, "Q1", "10-Q", "2026-01-30")),
        \(Self.row("2025-09-28", "2026-03-28", "2500000000", "A2", 2026, "Q2", "10-Q", "2026-05-01")),
        \(Self.row("2025-09-28", "2026-06-27", "3000000000", "A3", 2026, "Q3", "10-Q", "2026-07-31"))]}}
        """.utf8)
        let found = try InvestmentFilings.series(data, kind: "quarter"), series = try #require(found)
        #expect(series.figures.count == 1 && series.cumulative.map { InvestmentPeriod($0)?.key } == ["2026Q3", "2026Q2"])
    }

    @Test func filingsNameTheNextReport() throws {
        let data = Data("""
        {"filings":{"recent":{"accessionNumber":["0000000001-26-000003","0000000001-26-000002","0000000001-25-000009","0000000001-25-000005","bad"],
        "filingDate":["2026-05-01","2026-04-20","2025-08-01","2025-05-02","2025-01-01"],"reportDate":["2026-03-28","","2025-06-28","2025-03-29",""],
        "form":["10-Q","8-K","10-Q","10-Q","10-Q"],"primaryDocument":["q2.htm","../../x","q3.htm","q2.htm","a.htm"]}}}
        """.utf8)
        let filings = try InvestmentFilings.filings(data, cik: "0000000001")
        #expect(filings.map(\.form) == ["10-Q", "10-Q", "10-Q"])
        #expect(filings.first?.url == "https://www.sec.gov/Archives/edgar/data/1/000000000126000003/q2.htm")
        let next = try #require(InvestmentFilings.nextReport(filings, after: "2026-05-10"))
        #expect(next.form == "10-Q" && next.date == "2026-07-31")
        #expect(InvestmentFilings.nextReport(filings, after: "2026-08-10") == nil)
    }

    @Test func companiesAreFoundByTickerOrName() throws {
        let data = Data(#"{"1":{"cik_str":789019,"ticker":"MSFT","title":"MICROSOFT CORP"},"0":{"cik_str":320193,"ticker":"AAPL","title":"Apple Inc."},"2":{"cik_str":5,"ticker":"APPL","title":"Aapl Copy"}}"#.utf8)
        let companies = try InvestmentFilings.companies(data)
        #expect(InvestmentFilings.search(companies, "aapl").map(\.cik) == ["0000320193", "0000000005"])
        #expect(InvestmentFilings.search(companies, "microsoft").first?.ticker == "MSFT")
        #expect(InvestmentFilings.search(companies, "320193").first?.ticker == "AAPL" && InvestmentFilings.search(companies, " ").isEmpty)
        #expect(InvestmentFilings.cik("+5") == nil && InvestmentFilings.cik("5") == "0000000005")
    }

    @Test func filingTextLeavesOutWhatIsHidden() {
        let html = """
        <html><head><title>x</title></head><body><ix:header><ix:hidden>秘密</ix:hidden></ix:header><!-- a > b --><p>Gross&nbsp;margin
        was <b>38</b>%&#8217;s</p><table><tr><td><p>Net sales</p></td><td>$</td><td>94.9</td></tr><tr><td>Cost</td><td>&#x24;</td><td>60</td></tr></table>
        <div>Next<br>line</div><SCRIPT>if (a < b) { x = "<p>" }</SCRIPT><p>End</p></body></html>
        """
        #expect(InvestmentFilings.text(html: Data(html.utf8)) == "Gross margin was 38%’s\n\nNet sales $ 94.9\nCost $ 60\n\nNext\nline\n\nEnd")
    }

    @Test func aLongTextIsNarrowedToTheQuestion() {
        let filler = (0..<200).map { "Paragraph \($0) talks about the company and its people." }
        let text = InvestmentText(body: (filler + ["Gross margin fell because of pricing."] + filler + ["毛利率下降主要来自降价。"]).joined(separator: "\n\n"))
        let found = text.passages(for: "毛利率为什么下降？（gross margin, pricing）", limit: 200)
        #expect(found.contains("Gross margin fell because of pricing.\n\n毛利率下降主要来自降价。") && found.count <= 200)
        #expect(InvestmentText(body: "短").passages(for: "x", limit: 10) == "短")
        #expect(text.passages(for: "zzz", limit: 20).count == 20)
        // A PDF often comes as one paragraph.
        let line = "The company describes its people and places here.\n", single = InvestmentText(body: String(repeating: line, count: 400) + "Gross margin fell to 38% because of pricing.\n" + String(repeating: line, count: 400))
        let part = single.passages(for: "gross margin, pricing", limit: 1200)
        #expect(part.contains("Gross margin fell to 38% because of pricing.") && part.count <= 1200 && single.body.contains(part))
    }

    /// Real answers of the SEC, saved to a folder beforehand: tickers.json, submissions.json, concept-*.json and filing.htm.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SEC_SAMPLES"] != nil))
    func realAnswersAreRead() throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_SEC_SAMPLES"]), isDirectory: true)
        func read(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name)) }
        let companies = try InvestmentFilings.companies(read("tickers.json")), company = try #require(InvestmentFilings.search(companies, "AAPL").first)
        #expect(company.cik == "0000320193")
        let filings = try InvestmentFilings.filings(read("submissions.json"), cik: company.cik)
        #expect(filings.contains { $0.form == "10-K" } && filings.contains { $0.form == "10-Q" })
        print("next report:", InvestmentFilings.nextReport(filings, after: InvestmentClock.day(Int(Date().timeIntervalSince1970), in: .gmt)) as Any, filings.first as Any)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() where name.hasPrefix("concept-") {
            for kind in ["quarter", "year"] {
                let found = try InvestmentFilings.series(read(name), kind: kind), series = try #require(found)
                #expect(!series.figures.isEmpty)
                print(name, kind, series.unit, "unclear", series.unclear)
                for figure in series.figures.prefix(9) { print("  ", figure.period, figure.value, figure.form, figure.filed, figure.first ?? "") }
            }
        }
        let start = ContinuousClock.now
        let text = InvestmentText(body: InvestmentFilings.text(html: try read("filing.htm")))
        print("filing:", text.body.count, "characters in", ContinuousClock.now - start)
        let found = text.passages(for: "毛利率为什么变化？（gross margin percentage, products, services）", limit: 6000)
        #expect(text.body.count > 50_000 && !text.body.contains("<td") && found.localizedCaseInsensitiveContains("gross margin"))
        print(found.prefix(3000))
    }
}
