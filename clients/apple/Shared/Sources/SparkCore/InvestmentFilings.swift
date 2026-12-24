import Foundation

/// Reads the public data of the U.S. Securities and Exchange Commission. Nothing here uses the network.
public enum InvestmentFilings {
    public struct Company: Equatable, Identifiable, Sendable {
        /// Ten digits, as the addresses need it.
        public let cik: String
        public let ticker: String
        public let name: String
        public var id: String { cik + ticker }
    }

    /// One kind of figure, with the tags companies report it under.
    public struct Concept: Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
        public let tags: [String]
        /// A balance at one moment instead of a total over a period.
        public let instant: Bool

        init(_ id: String, _ name: String, _ tags: [String], instant: Bool = false) {
            self.id = id
            self.name = name
            self.tags = tags
            self.instant = instant
        }
    }

    /// What a company study starts with. The names of the tags are those of the US GAAP and IFRS taxonomies.
    public static let concepts = [
        Concept("revenue", "营业收入", ["us-gaap/RevenueFromContractWithCustomerExcludingAssessedTax", "us-gaap/Revenues", "us-gaap/SalesRevenueNet", "ifrs-full/Revenue"]),
        Concept("gross", "毛利润", ["us-gaap/GrossProfit", "ifrs-full/GrossProfit"]),
        Concept("operating", "营业利润", ["us-gaap/OperatingIncomeLoss", "ifrs-full/ProfitLossFromOperatingActivities"]),
        Concept("net", "净利润", ["us-gaap/NetIncomeLoss", "us-gaap/ProfitLoss", "ifrs-full/ProfitLossAttributableToOwnersOfParent", "ifrs-full/ProfitLoss"]),
        Concept("eps", "稀释每股收益", ["us-gaap/EarningsPerShareDiluted", "ifrs-full/DilutedEarningsLossPerShare"]),
        Concept("cash-flow", "经营活动现金流", ["us-gaap/NetCashProvidedByUsedInOperatingActivities", "ifrs-full/CashFlowsFromUsedInOperatingActivities"]),
        Concept("capex", "资本开支", ["us-gaap/PaymentsToAcquirePropertyPlantAndEquipment", "us-gaap/PaymentsToAcquireProductiveAssets"]),
        Concept("research", "研发费用", ["us-gaap/ResearchAndDevelopmentExpense", "ifrs-full/ResearchAndDevelopmentExpense"]),
        Concept("cash", "现金及等价物", ["us-gaap/CashAndCashEquivalentsAtCarryingValue", "ifrs-full/CashAndCashEquivalents"], instant: true),
        Concept("inventory", "存货", ["us-gaap/InventoryNet", "ifrs-full/Inventories"], instant: true),
        Concept("assets", "总资产", ["us-gaap/Assets", "ifrs-full/Assets"], instant: true),
        Concept("equity", "归属母公司股东权益", ["us-gaap/StockholdersEquity", "ifrs-full/EquityAttributableToOwnersOfParent"], instant: true)
    ]

    public static let tickersURL = "https://www.sec.gov/files/company_tickers.json"
    public static func conceptURL(_ cik: String, _ tag: String) -> String { "https://data.sec.gov/api/xbrl/companyconcept/CIK\(cik)/\(tag).json" }
    public static func filingsURL(_ cik: String) -> String { "https://data.sec.gov/submissions/CIK\(cik).json" }
    public static func pageURL(_ cik: String, _ accession: String) -> String {
        folder(cik, accession) + accession + "-index.htm"
    }
    private static func folder(_ cik: String, _ accession: String) -> String {
        "https://www.sec.gov/Archives/edgar/data/\(Int(cik) ?? 0)/\(accession.replacingOccurrences(of: "-", with: ""))/"
    }

    public static func cik(_ text: String) -> String? {
        guard (1...10).contains(text.utf8.count), let number = Int(text), number > 0, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return String(repeating: "0", count: 10 - String(number).count) + String(number)
    }

    // MARK: Companies

    public static func companies(_ data: Data) throws -> [Company] {
        struct Row: Decodable { let cik_str: Int, ticker: String, title: String }
        return try JSONDecoder().decode([String: Row].self, from: data).sorted { Int($0.key) ?? 0 < Int($1.key) ?? 0 }.compactMap { _, row in
            cik(String(row.cik_str)).map { Company(cik: $0, ticker: row.ticker, name: row.title) }
        }
    }

    /// Exact tickers first, then names that contain the words.
    public static func search(_ companies: [Company], _ query: String, limit: Int = 12) -> [Company] {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        let exact = companies.filter { $0.ticker.lowercased() == query || $0.cik == cik(query) }
        let rest = companies.filter { $0.ticker.lowercased().hasPrefix(query) || $0.name.lowercased().contains(query) }
        return Array((exact + rest.filter { !exact.contains($0) }).prefix(limit))
    }

    // MARK: Figures

    public struct Figure: Equatable, Sendable {
        /// The fiscal period as the company counts it, with its real last day.
        public let period: InvestmentValue
        public let value: String
        public let form: String
        public let accession: String
        public let filed: String
        /// What the company first reported, when a later filing says something else.
        public let first: String?
    }

    public struct Series: Equatable, Sendable {
        public let cik: String
        public let entity: String
        public let tag: String
        public let unit: String
        public let currency: String?
        /// Latest period first.
        public let figures: [Figure]
        /// Periods whose place in the fiscal year the filings leave unclear. They are left out, not guessed.
        public let unclear: Int
        /// Quarters the company only reported as part of a total since the start of its year. Latest first.
        public let cumulative: [InvestmentValue]
    }

    private struct Answer: Decodable {
        struct Row: Decodable {
            let start: String?, end: String, val: Decimal, accn: String, fy: Int?, fp: String?, form: String, filed: String
        }
        let cik: Int
        let entityName: String
        let tag: String
        let taxonomy: String
        let units: [String: [Row]]
    }

    private static let forms: Set = ["10-Q", "10-Q/A", "10-K", "10-K/A", "20-F", "20-F/A", "40-F", "40-F/A"]

    /// `kind` is quarter or year. A fourth quarter appears only when the company reported it on its own.
    public static func series(_ data: Data, kind: String) throws -> Series? {
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        // One company can report in several currencies. The one with the latest figures is current.
        let candidates = answer.units.map { ($0.key, $0.value.filter { forms.contains($0.form) && InvestmentSchema.isDate($0.end) && $0.fy != nil }) }
        guard let (unit, rows) = candidates.max(by: { ($0.1.map(\.end).max() ?? "", $1.0) < ($1.1.map(\.end).max() ?? "", $0.0) }), !rows.isEmpty,
              let scale = scale(unit) else { return nil }

        // `fy` and `fp` describe the filing, not the row. They only fit the latest day the filing reports.
        var places: [String: Set<[Int]>] = [:]
        for (_, filing) in Dictionary(grouping: rows, by: \.accn) {
            guard let last = filing.max(by: { $0.end < $1.end }), let year = last.fy else { continue }
            let number = ["Q1": 1, "Q2": 2, "Q3": 3, "FY": 4][last.fp ?? ""]
            if let number { places[last.end, default: []].insert([year, number]) }
        }
        let owners = Dictionary(grouping: places.flatMap { end, found in found.map { ($0, end) } }, by: \.0)
        func place(_ end: String) -> [Int]? {
            guard let found = places[end], found.count == 1, let only = found.first, owners[only]?.count == 1 else { return nil }
            return only
        }

        var figures: [Figure] = [], unclear = 0
        for (end, group) in Dictionary(grouping: rows.filter { fits($0, kind) }, by: \.end) {
            guard let place = place(end) else { unclear += 1; continue }
            guard kind == "quarter" || place[1] == 4 else { continue }
            let versions = group.sorted { ($0.filed, $0.accn) < ($1.filed, $1.accn) }
            guard let first = versions.first, let last = versions.last else { continue }
            let value = InvestmentAnalysis.text(last.val / scale.divisor, places: 12), before = InvestmentAnalysis.text(first.val / scale.divisor, places: 12)
            guard InvestmentSchema.decimal(value) != nil else { continue }
            figures.append(Figure(period: ["type": .text(kind), "year": .int(place[0]), "n": .int(kind == "year" ? 1 : place[1]), "end": .text(end)],
                                  value: value, form: last.form, accession: last.accn, filed: last.filed, first: before == value ? nil : before))
        }
        let alone = Set(figures.map { $0.period.text("end") })
        let cumulative = kind != "quarter" ? [] : Set(rows.filter { row in
            guard !alone.contains(row.end), let start = row.start.flatMap(days), let end = days(row.end) else { return false }
            return (150...290).contains(end - start + 1)
        }.map(\.end)).sorted(by: >).compactMap { end -> InvestmentValue? in
            place(end).map { ["type": "quarter", "year": .int($0[0]), "n": .int($0[1]), "end": .text(end)] }
        }
        return Series(cik: cik(String(answer.cik)) ?? "", entity: answer.entityName, tag: answer.taxonomy + "/" + answer.tag, unit: scale.unit,
                      currency: scale.currency, figures: figures.sorted { $0.period.text("end") > $1.period.text("end") }, unclear: unclear, cumulative: cumulative)
    }

    /// Totals since the start of the year are left out, so that a quarter is never mixed with nine months.
    private static func fits(_ row: Answer.Row, _ kind: String) -> Bool {
        guard let start = row.start else { return true }
        guard let from = days(start), let to = days(row.end) else { return false }
        return (kind == "year" ? 350...380 : 80...120).contains(to - from + 1)
    }

    static func days(_ text: String) -> Int? {
        guard InvestmentSchema.isDate(text), let date = InvestmentClock.utc.date(from: DateComponents(
            year: Int(text.prefix(4)), month: Int(text.dropFirst(5).prefix(2)), day: Int(text.suffix(2)))) else { return nil }
        return Int((date.timeIntervalSince1970 / 86_400).rounded())
    }

    private static func scale(_ unit: String) -> (unit: String, currency: String?, divisor: Decimal)? {
        let names = ["USD": "美元", "CNY": "人民币", "HKD": "港元", "EUR": "欧元", "JPY": "日元", "GBP": "英镑", "TWD": "新台币", "CAD": "加元"]
        let parts = unit.split(separator: "/").map(String.init)
        guard let code = parts.first, code.count == 3, code == code.uppercased() else { return nil }
        let name = names[code] ?? code
        if parts.count == 1 { return ("亿" + name, code, 100_000_000) }
        return parts[1] == "shares" ? (name + "/股", code, 1) : nil
    }

    // MARK: Filings

    public struct Filing: Equatable, Sendable {
        public let form: String
        public let accession: String
        public let filed: String
        /// The last day of the period it covers.
        public let report: String
        public let url: String
        public var periodic: Bool { InvestmentFilings.forms.contains(form) && !form.hasSuffix("/A") }
    }

    /// Latest first.
    public static func filings(_ data: Data, cik: String) throws -> [Filing] {
        struct Answer: Decodable {
            struct Filings: Decodable { let recent: Recent }
            struct Recent: Decodable { let accessionNumber, filingDate, reportDate, form, primaryDocument: [String] }
            let filings: Filings
        }
        let recent = try JSONDecoder().decode(Answer.self, from: data).filings.recent
        let count = [recent.accessionNumber, recent.filingDate, recent.reportDate, recent.form, recent.primaryDocument].map(\.count).min() ?? 0
        return (0..<count).compactMap { index in
            let number = recent.accessionNumber[index], name = recent.primaryDocument[index]
            guard number.wholeMatch(of: /[0-9]{10}-[0-9]{2}-[0-9]{6}/) != nil,
                  name.isEmpty || name.wholeMatch(of: /[A-Za-z0-9_.\-]+(?:\/[A-Za-z0-9_.\-]+)?/) != nil && !name.contains("..") else { return nil }
            return Filing(form: recent.form[index], accession: number, filed: recent.filingDate[index], report: recent.reportDate[index],
                          url: name.isEmpty ? "" : folder(cik, number) + name)
        }.sorted { ($0.filed, $0.accession) > ($1.filed, $1.accession) }
    }

    /// When the next regular report may come: the same report a year ago, 52 weeks later. The company has not announced it.
    public static func nextReport(_ filings: [Filing], after today: String) -> (form: String, date: String)? {
        let regular = filings.filter { $0.periodic && days($0.report) != nil }.sorted { $0.report < $1.report }
        guard let last = regular.last, let ended = days(last.report),
              let twin = regular.last(where: { days($0.report).map { (345...385).contains(ended - $0) } ?? false }),
              let next = regular.first(where: { $0.report > twin.report }), let filed = days(next.filed) else { return nil }
        let date = InvestmentClock.day((filed + 364) * 86_400, in: .gmt)
        return date > today ? (next.form, date) : nil
    }

    // MARK: Taking figures into a project

    public struct Merge: Sendable {
        public var changes: [InvestmentChange] = []
        /// Already recorded with the same value.
        public var same = 0
        /// Recorded by hand with another value. Never overwritten.
        public var differing: [(period: InvestmentValue, own: String, reported: String)] = []
        public var added = 0
        /// Imported earlier, and reported differently since.
        public var restated: [(period: InvestmentValue, before: String, reported: String)] = []
        /// Imported earlier without being checked, and checked now.
        public var confirmed = 0
        /// Why nothing can go into the chosen metric.
        public var refusal: Refusal?

        public init() {}
    }

    public enum Refusal: Equatable, Sendable {
        /// The metric holds figures of another company.
        case company(String)
        /// Its unit, currency, scope or kind of period is another one.
        case basis
    }

    /// One metric for each company, tag and unit, so that no import mixes two of them.
    public static func metricID(_ series: Series) -> String {
        "sec-" + InvestmentText.digest([series.cik, series.tag, series.unit].joined(separator: "|")).prefix(24)
    }

    /// Whether figures of this series fit a metric: the same unit, over the same kind of period, of the whole group.
    public static func fits(_ series: Series, _ concept: Concept, _ metric: InvestmentRecord) -> Bool {
        metric.text("unit") == series.unit && metric.data?["currency"]?.string == series.currency && metric.text("scope") == "consolidated"
            && metric.text("span") == (concept.instant ? "instant" : "single")
    }

    /// Where earlier imports of this company put the same concept, so that a new import goes on there.
    public static func home(_ series: Series, _ concept: Concept, in project: InvestmentProject) -> String? {
        let ids = project.current("observation").filter {
            guard let feed = $0.data?["feed"] else { return false }
            return feed.text("cik") == series.cik && concept.tags.contains(feed.text("tag"))
        }.map { $0.text("metric") }
        return Set(ids).sorted().first { project.record("metric", $0).map { fits(series, concept, $0) } ?? false }
    }

    /// `metric` is an existing metric, or nil to use the one that belongs to the company and the tag.
    public static func merge(_ series: Series, _ concept: Concept, into project: InvestmentProject, metric chosen: String? = nil,
                             periods: Int, confirmed: Bool, now: Int) -> Merge {
        var result = Merge()
        let metric = chosen ?? metricID(series)
        let known = project.current("observation").filter { $0.text("metric") == metric && $0.text("kind") == "actual" }
        if let other = known.compactMap({ $0.data?["feed"] }).first(where: { $0.text("cik") != series.cik }) {
            result.refusal = .company(other.text("entity"))
            return result
        }
        if let old = project.record("metric", metric), !fits(series, concept, old) {
            result.refusal = .basis
            return result
        }
        if project.record("metric", metric) == nil {
            result.changes.append(.init("metric", metric, base: project.versions("metric", metric).last?.rev ?? 0, InvestmentValue.object([
                "name": .text(concept.name), "unit": .text(series.unit), "scope": "consolidated", "span": concept.instant ? "instant" : "single",
                "note": .text("美国证监会 EDGAR 数据，科目 " + series.tag.replacingOccurrences(of: "/", with: ":"))
            ]).setting("currency", series.currency.map { .text($0) })))
        }
        for figure in series.figures.prefix(periods) {
            let feed: InvestmentValue = ["provider": "sec", "cik": .text(series.cik), "entity": .text(String(series.entity.prefix(200))), "tag": .text(series.tag),
                                         "form": .text(figure.form), "accession": .text(figure.accession), "filed": .text(figure.filed), "retrieved": .int(now)]
            var data: InvestmentValue = ["metric": .text(metric), "period": figure.period, "kind": "actual", "value": .text(figure.value),
                                         "confirmed": .bool(confirmed), "feed": feed]
            if let first = figure.first { data = data.setting("note", .text("首次申报为 " + first + "，后来重述。")) }
            guard let old = known.first(where: { InvestmentPeriod($0.data?["period"]) == InvestmentPeriod(figure.period) }) else {
                let id = "sec-" + InvestmentText.digest(metric + (InvestmentPeriod(figure.period)?.key ?? "")).prefix(24)
                result.changes.append(.init("observation", id, base: project.versions("observation", id).last?.rev ?? 0, data))
                result.added += 1
                continue
            }
            if InvestmentSchema.decimal(old.text("value")) == InvestmentSchema.decimal(figure.value) {
                if confirmed, old.data?["feed"] != nil, old.data?["confirmed"]?.flag != true, !project.isLocked(old) {
                    result.changes.append(.init("observation", old.id, base: old.rev, old.data?.setting("confirmed", true)))
                    result.confirmed += 1
                } else { result.same += 1 }
                continue
            }
            guard old.data?["feed"] != nil else {
                let own = project.isLocked(old) ? "依据的材料你无权查看" : old.data?["value"]?.string ?? "没有数值"
                result.differing.append((figure.period, own, figure.value))
                continue
            }
            result.changes.append(.init("observation", old.id, base: old.rev,
                                        data.setting("correction", .text("公司在 \(figure.filed) 的 \(figure.form) 里更新了这个数值"))))
            result.restated.append((figure.period, old.data?["value"]?.string ?? "没有数值", figure.value))
        }
        return result
    }

    // MARK: Text of a filing

    /// The visible text of a filing. A table row stays on one line and a table stays one paragraph.
    public static func text(html data: Data) -> String {
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count / 4)
        var index = 0, table = 0, skipping = ""
        func newline(_ count: Int) { output.append(contentsOf: repeatElement(10, count: count)) }
        while index < bytes.count {
            if ["script", "style"].contains(skipping) {
                // Inside these, `<` may be a comparison. Only the closing tag counts.
                index = find("</" + skipping, in: bytes, from: index)
                index = find(">", in: bytes, from: index) + 1
                skipping = ""
                continue
            }
            // `<` before anything but a name, as in 「毛利率 < 30%」, is only a sign.
            let next = index + 1 < bytes.count ? bytes[index + 1] : 32
            guard bytes[index] == 60, next == 47 || next == 33 || next == 63 || (65...90).contains(next) || (97...122).contains(next) else {
                if skipping.isEmpty { output.append([9, 10, 13].contains(bytes[index]) ? 32 : bytes[index]) }
                index += 1
                continue
            }
            if bytes[index...].starts(with: Array("<!--".utf8)) {
                index = find("-->", in: bytes, from: index + 4) + 3
                continue
            }
            let end = find(">", in: bytes, from: index)
            let tag = bytes[(index + 1)..<min(end, bytes.count)]
            let closing = tag.first == 47
            let name = String(decoding: tag.dropFirst(closing ? 1 : 0).prefix { $0 != 32 && $0 != 47 && $0 != 10 && $0 != 13 && $0 != 9 }, as: UTF8.self).lowercased()
            index = end + 1
            if !skipping.isEmpty {
                if closing && name == skipping { skipping = ""; continue }
                if !closing, name == "script" || name == "style" {
                    if tag.last == 47 { continue }
                    index = find(">", in: bytes, from: find("</" + name, in: bytes, from: index)) + 1
                    continue
                }
                // The closing tag of a head may be left out. Anything that belongs on the page ends it.
                guard skipping == "head", !closing, !["title", "meta", "link", "base", "noscript", "template"].contains(name), tag.first != 33, tag.first != 63 else { continue }
                skipping = ""
            }
            switch name {
            case "script", "style", "head", "ix:header", "ix:hidden": if !closing && tag.last != 47 { skipping = name }
            case "table":
                table = max(0, table + (closing ? -1 : 1))
                newline(2)
            case "tr": if closing { newline(1) }
            case "td", "th": if closing { output.append(32) }
            case "p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "hr": if table > 0 { output.append(32) } else { newline(2) }
            case "br": if table > 0 { output.append(32) } else { newline(1) }
            default: break
            }
        }
        let lines = entities(String(decoding: output, as: UTF8.self)).split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.split { $0 == " " || $0 == "\u{A0}" }.joined(separator: " ")
        }
        var result: [String] = [], blank = true
        for line in lines {
            if line.isEmpty { if !blank { result.append("") }; blank = true } else { result.append(line); blank = false }
        }
        while result.last == "" { result.removeLast() }
        return result.joined(separator: "\n")
    }

    private static func find(_ text: String, in bytes: [UInt8], from start: Int) -> Int {
        let wanted = Array(text.utf8)
        var index = start
        while index + wanted.count <= bytes.count {
            if bytes[index] == wanted[0], bytes[index..<(index + wanted.count)].elementsEqual(wanted, by: { $0 == $1 || (65...90).contains($0) && $0 + 32 == $1 }) { return index }
            index += 1
        }
        return bytes.count
    }

    private static func entities(_ text: String) -> String {
        let names = ["nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“",
                     "mdash": "—", "ndash": "–", "bull": "•", "middot": "·", "sect": "§", "reg": "®", "trade": "™", "copy": "©", "cent": "¢",
                     "pound": "£", "euro": "€", "yen": "¥", "hellip": "…", "times": "×", "emsp": " ", "ensp": " ", "thinsp": " "]
        return text.replacing(/&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});/) { match in
            let name = match.output.1
            guard name.first == "#" else { return names[String(name)] ?? String(match.output.0) }
            let digits = name.dropFirst()
            let code = digits.first?.lowercased() == "x" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            guard let scalar = code.flatMap(Unicode.Scalar.init), scalar.value >= 32 else { return " " }
            return scalar.value == 160 ? " " : String(Character(scalar))
        }
    }
}

extension InvestmentText {
    /// The parts that share the most words with a question, in their own order, within a number of characters.
    /// A text that fits is taken whole. A long paragraph, as a PDF without blank lines gives, is taken in pieces.
    public func passages(for question: String, limit: Int) -> String {
        guard body.count > limit else { return body }
        let wanted = Self.words(question), size = max(200, limit / 6)
        let blocks = paragraphs("body").enumerated().flatMap { number, text in Self.pieces(text, size: size).map { (paragraph: number, text: $0) } }
        let found = blocks.map { Self.words($0.text).intersection(wanted) }
        var spread: [String: Int] = [:]
        for word in found.joined() { spread[word, default: 0] += 1 }
        // A word that stands everywhere says little about where the answer is.
        let scores = found.map { $0.reduce(0.0) { $0 + log(1 + Double(blocks.count) / Double(spread[$1] ?? 1)) } }
        guard scores.contains(where: { $0 > 0 }) else { return String(body.prefix(limit)) }
        var room = limit, chosen: Set<Int> = []
        for index in blocks.indices.sorted(by: { (scores[$1], $0) < (scores[$0], $1) }) where scores[index] > 0 {
            let size = blocks[index].text.count + 2
            guard size <= room else { continue }
            chosen.insert(index)
            room -= size
        }
        guard !chosen.isEmpty else { return String(body.prefix(limit)) }
        var result = "", last: Int?
        for index in chosen.sorted() {
            // Neighbouring pieces of one paragraph go back together, so that a sentence across them stays whole.
            if let last { result += last == index - 1 && blocks[last].paragraph == blocks[index].paragraph ? "" : "\n\n" }
            result += blocks[index].text
            last = index
        }
        return result
    }

    /// Cuts a text after a line, a sentence or a word, so that the pieces together are the text again.
    private static func pieces(_ text: String, size: Int) -> [String] {
        var rest = text[...], result: [String] = []
        while let end = rest.index(rest.startIndex, offsetBy: size, limitedBy: rest.endIndex), end < rest.endIndex {
            let half = rest.index(rest.startIndex, offsetBy: size / 2), tail = rest[half..<end]
            let cut = ["\n\u{C}", "。！？；", " "].lazy.compactMap { marks in tail.lastIndex { marks.contains($0) } }.first
            let stop = cut.map(rest.index(after:)) ?? end
            result.append(String(rest[..<stop]))
            rest = rest[stop...]
        }
        if !rest.isEmpty { result.append(String(rest)) }
        return result
    }

    /// Words of alphabetic scripts, and pairs of neighbouring characters for Chinese.
    private static func words(_ text: String) -> Set<String> {
        var result: Set<String> = [], word = "", previous: Character?
        for character in text.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber { word.append(character) } else {
                if word.count > 2 { result.insert(word) }
                word = ""
            }
            let ideograph = character.unicodeScalars.first.map { (0x3400...0x9FFF).contains($0.value) } ?? false
            if ideograph, let previous { result.insert(String([previous, character])) }
            previous = ideograph ? character : nil
        }
        if word.count > 2 { result.insert(word) }
        return result
    }
}
