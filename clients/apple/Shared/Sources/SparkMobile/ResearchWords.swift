import Foundation
import SparkCore

/// Something to choose, by the name that the service has for it.
public struct ResearchChoice: Identifiable, Hashable, Sendable {
    public let id, name: String
    public init(_ id: String, _ name: String) { (self.id, self.name) = (id, name) }
}

/// The words for what the records keep. They are those of `InvestmentLabel.swift` on the Mac.
public enum ResearchWords {
    public static let kinds = [ResearchChoice("security", "个人研究"), .init("competition", "竞争与行业分析"), .init("enterprise", "方案建议")]
    public static let statuses = [ResearchChoice("pending", "待验证"), .init("partial", "部分支持"), .init("supported", "获得支持"), .init("challenged", "受到挑战"),
                                  .init("refuted", "已证伪"), .init("retired", "不再适用")]
    public static let relations = [ResearchChoice("supports", "支持"), .init("opposes", "反驳"), .init("context", "背景")]
    public static let periods = [ResearchChoice("quarter", "季度"), .init("month", "月"), .init("half", "半年"), .init("year", "年")]
    private static let actions = ["follow": "关注", "buy": "投入", "add": "追加投入", "reduce": "减少投入", "sell": "退出", "hold": "维持不变",
                                  "track": "继续跟踪", "adjust": "调整判断", "respond": "建议应对"]
    private static let missing = ["undisclosed": "未披露", "incomparable": "不可比", "absent": "缺失"]
    private static let events = ["expected": "预计", "confirmed": "已确认", "postponed": "已推迟", "cancelled": "已取消", "occurred": "已发生"]
    /// What counts as a change, in the order in which it is told.
    static let types = [ResearchChoice("thesis", "判断"), .init("evidence", "证据"), .init("observation", "数值"), .init("task", "待办"), .init("event", "事件"),
                        .init("condition", "条件"), .init("metric", "指标"), .init("option", "方案"), .init("decision", "日记与决议"), .init("report", "报告"),
                        .init("preview", "预期"), .init("promise", "承诺"), .init("variance", "偏差说明"), .init("calculation", "测算"), .init("investigation", "调查"),
                        .init("round", "评审"), .init("memo", "决策材料"), .init("outlook", "设想"), .init("tranche", "投入计划")]

    public static func kind(_ id: String) -> String { name(id, in: kinds, or: "研究项目") }
    public static func status(_ id: String) -> String { name(id, in: statuses, or: id) }
    public static func relation(_ id: String) -> String { name(id, in: relations, or: id) }
    public static func action(_ id: String) -> String { actions[id] ?? id }
    static func missing(_ id: String) -> String { missing[id] ?? id }
    static func event(_ id: String) -> String { events[id] ?? id }

    private static func name(_ id: String, in all: [ResearchChoice], or other: String) -> String { all.first { $0.id == id }?.name ?? other }

    /// A judgement in one of these is not reviewed again.
    public static func isSettled(_ status: String) -> Bool { ["refuted", "retired"].contains(status) }

    /// 「正文第 3 段」
    public static func place(_ position: InvestmentValue?) -> String {
        if let page = position?["page"]?.integer { return "第 \(page) 页" }
        let time = (position?["ms"]?.integer).map { String(format: "%d:%02d", $0 / 60_000, $0 / 1000 % 60) }
        guard let first = position?["paragraph"]?.integer else { return time ?? "" }
        let last = position?["through"]?.integer ?? first
        let place = (position?.text("section") == "summary" ? "摘要" : "正文") + "第 \(first + 1)" + (last == first ? "" : " 至 \(last + 1)") + " 段"
        return [time, place].compactMap { $0 }.joined(separator: "，")
    }
}

extension ResearchProject {
    /// What it is about, or else what kind of project it is.
    public var topic: String { data.text("topic").isEmpty ? ResearchWords.kind(kind) : data.text("topic") }
    /// The others keep decisions, which nobody makes on a phone.
    public var hasDiary: Bool { kind != "enterprise" }
    /// What an entry in the diary can end in.
    public var actions: [ResearchChoice] {
        (kind == "competition" ? ["track", "adjust", "respond"] : ["follow", "hold", "buy", "add", "reduce", "sell"]).map { ResearchChoice($0, ResearchWords.action($0)) }
    }
}

/// A span of time that a figure stands for.
public struct ResearchPeriod: Hashable, Sendable {
    public let type: String
    public let year, number: Int

    public init(type: String, year: Int, number: Int) { (self.type, self.year, self.number) = (type, year, number) }

    init?(_ value: InvestmentValue?) {
        guard let value, let year = value["year"]?.integer, let number = value["n"]?.integer else { return nil }
        self.init(type: value.text("type"), year: year, number: number)
    }

    private static func count(_ type: String) -> Int { ["half": 2, "quarter": 4, "month": 12][type] ?? 1 }

    var field: InvestmentValue {
        let month = number * 12 / Self.count(type), isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = month == 2 ? (isLeap ? 29 : 28) : [4, 6, 9, 11].contains(month) ? 30 : 31
        return ["type": .text(type), "year": .int(year), "n": .int(number), "end": .text(String(format: "%04d-%02d-%02d", year, month, days))]
    }

    /// 「2026 年第 3 季度」
    public var title: String {
        switch type {
        case "half": "\(year) 年" + (number == 1 ? "上半年" : "下半年")
        case "quarter": "\(year) 年第 \(number) 季度"
        case "month": "\(year) 年 \(number) 月"
        default: "\(year) 年"
        }
    }

    public func stepped(_ by: Int) -> ResearchPeriod {
        let count = Self.count(type), index = year * count + number - 1 + by
        return ResearchPeriod(type: type, year: index / count, number: index % count + 1)
    }

    /// The last one that is over on a day such as 「2026-02-10」.
    public static func last(_ type: String, before day: String) -> ResearchPeriod {
        let parts = day.split(separator: "-").compactMap { Int($0) }, year = parts.first ?? 2026, month = parts.count > 1 ? parts[1] : 1
        return ResearchPeriod(type: type, year: year, number: (month - 1) * count(type) / 12 + 1).stepped(-1)
    }
}
