import Foundation

/// What the person says they hold. Kept only in the local library, never on a service and never given to a model.
public struct InvestmentHolding: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var code = ""
    public var market = ""
    /// The company behind it. Two listings of one company carry the same name here, and count as one risk.
    public var issuer = ""
    public var currency: String
    public var quantity: String
    /// Per unit, in the currency of the holding.
    public var cost: String
    /// The latest price the person entered, and its date.
    public var price = ""
    public var priced = ""
    public var industry = ""
    /// Risks shared with other holdings, for example「美元利率」.
    public var factors: [String] = []
    /// The research project about this company, when there is one.
    public var project = ""

    public init(id: String, name: String, currency: String, quantity: String, cost: String) {
        self.id = id
        self.name = name
        self.currency = currency
        self.quantity = quantity
        self.cost = cost
    }

    /// The same company under two accounts, or listed in two places, is one risk.
    var company: String { !issuer.isEmpty ? "issuer:" + issuer.lowercased() : code.isEmpty ? "name:" + name.lowercased() : "code:" + market.lowercased() + ":" + code.uppercased() }
}

public struct InvestmentPortfolio: Codable, Equatable, Sendable {
    /// Amounts are added up in this currency.
    public var base = "CNY"
    /// What one unit of another currency is worth in the base currency, as the person entered it.
    public var rates: [String: String] = [:]
    /// Where the rates come from, and their date.
    public var ratesSource = ""
    public var ratesDate = ""
    public var benchmark = ""
    /// Change of the benchmark in percent over the period the person chose.
    public var benchmarkChange = ""
    public var holdings: [InvestmentHolding] = []

    public init() {}

    public struct Row: Equatable, Identifiable, Sendable {
        public let holding: InvestmentHolding
        /// Price times quantity, or cost times quantity when no price was entered. In the base currency.
        public let amount: Decimal?
        public let cost: Decimal?
        /// Only from a price the person entered.
        public let gain: Decimal?
        /// Percent of everything that could be added up.
        public var share: Decimal?
        /// Why it isn't part of the total: rate or number.
        public let missing: String
        public var id: String { holding.id }
        public var priced: Bool { gain != nil }
    }

    public struct Group: Equatable, Identifiable, Sendable {
        public let name: String
        public let amount: Decimal
        public let share: Decimal
        public let count: Int
        public var id: String { name }
    }

    public struct Exposure: Equatable, Sendable {
        public let rows: [Row]
        public let total: Decimal
        public let companies: [Group]
        public let industries: [Group]
        /// One holding can carry several factors, so these add up to more than the total.
        public let factors: [Group]
        /// Gain and return over the holdings that have a price. Nil when none has.
        public let gain: Decimal?
        public let change: Decimal?
        public var unpriced: Int { rows.filter { $0.amount != nil && !$0.priced }.count }
        public var excluded: [Row] { rows.filter { $0.amount == nil } }
    }

    private func rate(_ currency: String) -> Decimal? {
        currency == base ? 1 : rates[currency].flatMap(InvestmentSchema.decimal).flatMap { $0 > 0 ? $0 : nil }
    }

    public func exposure() -> Exposure {
        var rows = holdings.map { item -> Row in
            guard let quantity = InvestmentSchema.decimal(item.quantity), let unit = InvestmentSchema.decimal(item.cost) else {
                return Row(holding: item, amount: nil, cost: nil, gain: nil, share: nil, missing: "number")
            }
            guard let rate = rate(item.currency) else { return Row(holding: item, amount: nil, cost: nil, gain: nil, share: nil, missing: "rate") }
            let cost = quantity * unit * rate, value = InvestmentSchema.decimal(item.price).map { quantity * $0 * rate }
            return Row(holding: item, amount: value ?? cost, cost: cost, gain: value.map { $0 - cost }, share: nil, missing: "")
        }
        let total = rows.compactMap(\.amount).reduce(0, +)
        for index in rows.indices { rows[index].share = total > 0 ? rows[index].amount.map { $0 / total * 100 } : nil }

        func groups(_ keys: (InvestmentHolding) -> [(id: String, name: String)]) -> [Group] {
            var sums: [String: (name: String, amount: Decimal, count: Int)] = [:]
            for row in rows {
                guard let amount = row.amount else { continue }
                for key in keys(row.holding) { sums[key.id] = (sums[key.id]?.name ?? key.name, (sums[key.id]?.amount ?? 0) + amount, (sums[key.id]?.count ?? 0) + 1) }
            }
            return sums.values.map { Group(name: $0.name, amount: $0.amount, share: total > 0 ? $0.amount / total * 100 : 0, count: $0.count) }
                .sorted { ($1.amount, $0.name) < ($0.amount, $1.name) }
        }
        let priced = rows.filter(\.priced), gain = priced.compactMap(\.gain).reduce(0, +), cost = priced.compactMap(\.cost).reduce(0, +)
        return Exposure(rows: rows, total: total, companies: groups { [($0.company, $0.issuer.isEmpty ? $0.name : $0.issuer)] },
                        industries: groups { [($0.industry, $0.industry.isEmpty ? "没有填写行业" : $0.industry)] },
                        factors: groups { Set($0.factors).map { ($0, $0) } },
                        gain: priced.isEmpty ? nil : gain, change: priced.isEmpty || cost <= 0 ? nil : gain / cost * 100)
    }

    /// Why a holding can't be saved, as the name of the field.
    public static func problem(_ item: InvestmentHolding) -> String? {
        if !SparkText.hasVisibleText(item.name) { return "名称" }
        if item.currency.count != 3 { return "币种" }
        if (InvestmentSchema.decimal(item.quantity) ?? 0) <= 0 { return "数量" }
        if (InvestmentSchema.decimal(item.cost) ?? -1) < 0 { return "成本" }
        if !item.price.isEmpty, (InvestmentSchema.decimal(item.price) ?? -1) < 0 { return "最新价格" }
        return nil
    }
}

/// One saved state of the holdings. Every save adds a line, so an earlier state can be found again.
public struct InvestmentPortfolioLine: Codable, Equatable, Sendable {
    public let version: Int
    public let at: Int
    public let portfolio: InvestmentPortfolio

    public init(at: Int, portfolio: InvestmentPortfolio) {
        version = 1
        self.at = at
        self.portfolio = portfolio
    }
}
