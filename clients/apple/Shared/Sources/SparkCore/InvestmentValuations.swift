import Foundation

/// What a holding as a whole was thought to be worth on one day.
public struct InvestmentValuation: Codable, Equatable, Identifiable, Sendable {
    /// In the order they are offered. Kept as text, so that a method added later doesn't make the file unreadable.
    public static let methods = ["market", "round", "comparable", "cashflow", "cost", "other"]
    public var id: String
    public var date: String
    public var value: String
    /// That of the holding when this was written. It stays when the holding changes to another one.
    public var currency: String
    public var method: String
    public var source: String
    public var note: String

    public init(id: String, date: String, value: String, currency: String, method: String = "market", source: String = "", note: String = "") {
        (self.id, self.date, self.value, self.currency, self.method, self.source, self.note) = (id, date, value, currency, method, source, note)
    }
}

/// Cash that came back from a holding.
public struct InvestmentProceeds: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var date: String
    public var amount: String
    public var currency: String
    public var note: String

    public init(id: String, date: String, amount: String, currency: String, note: String = "") {
        (self.id, self.date, self.amount, self.currency, self.note) = (id, date, amount, currency, note)
    }
}

/// Valuations of one holding and the cash it returned. The two are never added to each other, and count in no share, concentration or gain.
public struct InvestmentWorth: Codable, Equatable, Sendable {
    public var valuations: [InvestmentValuation] = []
    public var proceeds: [InvestmentProceeds] = []
    public var isEmpty: Bool { valuations.isEmpty && proceeds.isEmpty }

    public init() {}

    /// Newest first. Of two on the same day, the one entered later counts as the newer one.
    public var ordered: [InvestmentValuation] { Self.newest(valuations, \.date) }
    public var returned: [InvestmentProceeds] { Self.newest(proceeds, \.date) }
    public var latest: InvestmentValuation? { ordered.first }

    private static func newest<Item>(_ items: [Item], _ date: (Item) -> String) -> [Item] {
        items.enumerated().sorted { (date($0.element), $0.offset) > (date($1.element), $1.offset) }.map(\.element)
    }

    /// Cash per currency, by the name of the currency.
    public var totals: [(currency: String, amount: Decimal)] {
        Dictionary(grouping: proceeds, by: \.currency).mapValues { $0.reduce(Decimal(0)) { $0 + (InvestmentSchema.decimal($1.amount) ?? 0) } }
            .sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    public enum Comparison: Equatable, Sendable {
        case first, method, currency
        case difference(Decimal, since: String)
    }

    /// Against the valuation before it, and only when both were made the same way in the same currency.
    public func comparison(_ id: String) -> Comparison {
        let items = ordered
        guard let index = items.firstIndex(where: { $0.id == id }), items.indices.contains(index + 1) else { return .first }
        let new = items[index], old = items[index + 1]
        if new.method != old.method { return .method }
        guard new.currency == old.currency, let value = InvestmentSchema.decimal(new.value), let before = InvestmentSchema.decimal(old.value) else { return .currency }
        return .difference(value - before, since: old.date)
    }

    /// More than 90 days before today. Exactly 90 is not old yet.
    public static func isOld(_ item: InvestmentValuation, on today: String) -> Bool {
        func moment(_ day: String) -> Date? {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            return parts.count == 3 ? InvestmentClock.utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) : nil
        }
        guard let from = moment(item.date), let to = moment(today) else { return false }
        return (InvestmentClock.utc.dateComponents([.day], from: from, to: to).day ?? 0) > 90
    }

    /// Why it can't be saved, as the name of the field.
    public static func problem(_ item: InvestmentValuation, on today: String) -> String? {
        if !InvestmentSchema.isDate(item.date) || item.date > today { return "日期" }
        if (InvestmentSchema.decimal(item.value) ?? -1) < 0 { return "总价值" }
        if !SparkText.hasVisibleText(item.method) { return "方法" }
        return nil
    }

    public static func problem(_ item: InvestmentProceeds, on today: String) -> String? {
        if !InvestmentSchema.isDate(item.date) || item.date > today { return "日期" }
        return (InvestmentSchema.decimal(item.amount) ?? -1) < 0 ? "金额" : nil
    }
}

/// One saved state of all valuations, by holding. It has a file of its own, because an older Mac writes the holdings without what it doesn't know.
public struct InvestmentWorthLine: Codable, Equatable, Sendable {
    public let version: Int
    public let at: Int
    public let holdings: [String: InvestmentWorth]

    public init(at: Int, holdings: [String: InvestmentWorth]) {
        version = 1
        self.at = at
        self.holdings = holdings
    }
}
