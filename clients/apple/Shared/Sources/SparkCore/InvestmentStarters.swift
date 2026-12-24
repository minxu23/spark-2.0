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

    /// What to write down so that a number means the same to everyone.
    public struct Definition: Decodable, Equatable, Sendable {
        public let words: [String]
        public let hint: String
    }

    struct Table: Decodable, Equatable { let metrics: [Metric], definitions: [Definition] }
    static let table = try? JSONDecoder().decode(Table.self, from: Data(source.utf8))

    /// Hints for a metric that goes by a name people define in different ways.
    public static func hints(for name: String) -> [String] {
        (table?.definitions ?? []).filter { $0.words.contains { name.localizedCaseInsensitiveContains($0) } }.map(\.hint)
    }


    public static let metrics: [Metric] = table?.metrics ?? []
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
      ],
      "definitions": [
        {"words": ["签约额", "订单额", "新签"], "hint": "签下的合同总额，不等于收入。收入要在交付之后分期确认，两者分成两个指标。"},
        {"words": ["ARR", "MRR", "年度经常性", "月度经常性", "经常性收入"], "hint": "只算会自动续下去的订阅收入。一次性费用、实施费和还没生效的合同不算。"},
        {"words": ["累计"], "hint": "累计数只会上升，看不出放慢。请另记每一期新增的数。"},
        {"words": ["获客成本", "CAC"], "hint": "写明是否包含自然流量带来的客户。把免费来的客户算进去，付费渠道的成本会显得偏低。"},
        {"words": ["活跃用户", "DAU", "MAU", "日活", "月活"], "hint": "写明做了什么才算活跃，按天、周还是月计算。只是打开过和真正用过差别很大。"},
        {"words": ["流失率", "留存率", "续约率"], "hint": "写明按客户数还是按金额，按月还是按年。扩容带来的收入会掩盖流失。"},
        {"words": ["GMV", "成交额", "交易额"], "hint": "平台上的成交总额，不是公司的收入。收入只是其中抽成的部分。"},
        {"words": ["毛利"], "hint": "写明成本里包括什么。客服、云服务和支付手续费不计入，毛利率会偏高。"},
        {"words": ["市场规模", "TAM", "市场空间"], "hint": "写明按客户数乘以价格算，还是引用机构的总数。只算真正可能购买的客户。"},
        {"words": ["LTV", "客户终身价值", "生命周期价值"], "hint": "用毛利而不是收入计算，并写明假设客户会留多久。"},
        {"words": ["增长率", "增速", "同比", "环比"], "hint": "写明和哪一期比。基数很小时，百分比会显得很高，请同时记录绝对数。"},
        {"words": ["现金消耗", "烧钱", "可用月数"], "hint": "写明是否扣除了收入，有没有计入一次性的融资或付款。"}
      ]
    }
    """
}
