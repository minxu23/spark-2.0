import Foundation

/// What a new company project can begin with, and the list several projects are made from.
/// The text is the same as contracts/schemas/investment/starters.json. A test compares the two.
public enum InvestmentStarters {
    public struct Metric: Decodable, Equatable, Sendable {
        public let name, unit, span: String
        /// Counted in the currency of the company.
        public let money: Bool

        public func data(currency: String) -> InvestmentValue {
            let money = money && InvestmentStarters.currencies[currency] != nil
            return InvestmentValue.object(["name": .text(name), "scope": "consolidated", "span": .text(span),
                                           "unit": .text(money ? "亿" + (InvestmentStarters.currencies[currency] ?? "元") : unit)])
                .setting("currency", money ? .text(currency) : nil)
        }
    }

    private struct Table: Decodable { let metrics: [Metric] }

    public static let metrics: [Metric] = (try? decode(Data(source.utf8))) ?? []
    public static func decode(_ data: Data) throws -> [Metric] { try JSONDecoder().decode(Table.self, from: data).metrics }

    static let currencies = ["CNY": "元", "HKD": "港元", "USD": "美元"]
    private static let markets = ["内地": "CNY", "香港": "HKD", "美国": "USD"]
    private static let regions = ["A股": "内地", "港股": "香港", "美股": "美国"]

    /// A market can be named by its place or by its shares, so both names count as the same one.
    public static func region(_ market: String) -> String { regions[market] ?? market }

    public struct Company: Equatable, Sendable {
        public let line: Int
        public let name, code, market, currency: String

        public var subject: InvestmentValue {
            .object(["name": name, "code": code, "market": market, "currency": currency].filter { !$0.value.isEmpty }.mapValues { .text($0) })
        }
    }

    public static let companies = 50

    /// Reads lines of「名称，代码，市场，币种」, as typed or copied from a spreadsheet. Lines that can't be used are named, not dropped in silence.
    public static func companies(in text: String) -> (found: [Company], problems: [String]) {
        var found: [Company] = [], problems: [String] = []
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let cells = cells(raw)
            guard cells.contains(where: { !$0.isEmpty }) else { continue }
            func cell(_ n: Int) -> String { cells.indices.contains(n) ? cells[n] : "" }
            if found.isEmpty, problems.isEmpty, ["名称", "公司", "公司名称", "name"].contains(cell(0).lowercased()) { continue }
            let market = cell(2).replacingOccurrences(of: " ", with: ""), currency = cell(3).isEmpty ? markets[region(market)] ?? "" : cell(3).uppercased()
            let company = Company(line: index + 1, name: cell(0), code: cell(1), market: market, currency: currency)
            guard (try? InvestmentSchema.validProject(["name": .text(company.name), "timezone": "UTC", "subjects": [company.subject]])) != nil else {
                problems.append("第 \(index + 1) 行没有名称，或内容太长。")
                continue
            }
            guard company.currency.isEmpty || company.currency.wholeMatch(of: /[A-Z]{3}/) != nil else {
                problems.append("第 \(index + 1) 行的币种不是三个字母的代码。名称里有逗号时，请给名称加上引号。")
                continue
            }
            guard cells.count <= 4 || cells.dropFirst(4).allSatisfy(\.isEmpty) else { problems.append("第 \(index + 1) 行超过四列。"); continue }
            guard !found.contains(where: { $0.name == company.name && $0.code == company.code && $0.market == company.market }) else { continue }
            guard found.count < companies else { problems.append("一次最多 \(companies) 家，第 \(index + 1) 行以后没有读取。"); break }
            found.append(company)
        }
        return (found, problems)
    }

    /// The cells of one line. A line from a spreadsheet is split at its tabs only, and quotes keep commas together.
    private static func cells(_ line: Substring) -> [String] {
        let marks = line.contains("\t") ? "\t" : ",，;；"
        var cells = [""], quoted = false
        for character in line {
            if character == "\"" { quoted.toggle() }
            else if marks.contains(character), !quoted { cells.append("") }
            else if character != "\u{FEFF}" { cells[cells.count - 1].append(character) }
        }
        return cells.map(SparkText.trimECMAScriptWhitespace)
    }

    private static let source = """
    {
      "version": 1,
      "metrics": [
        {"name": "营业收入", "unit": "亿元", "money": true, "span": "single"},
        {"name": "毛利率", "unit": "%", "money": false, "span": "single"},
        {"name": "净利润", "unit": "亿元", "money": true, "span": "single"},
        {"name": "经营活动现金流", "unit": "亿元", "money": true, "span": "single"},
        {"name": "资本开支", "unit": "亿元", "money": true, "span": "single"},
        {"name": "研发费用率", "unit": "%", "money": false, "span": "single"},
        {"name": "存货周转天数", "unit": "天", "money": false, "span": "single"},
        {"name": "资产负债率", "unit": "%", "money": false, "span": "instant"}
      ]
    }
    """
}
