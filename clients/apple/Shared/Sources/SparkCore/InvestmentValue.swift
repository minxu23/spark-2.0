import Foundation

/// Research records keep unknown fields, so newer files survive a round trip through an older app.
public enum InvestmentValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case number(Double)
    case text(String)
    case list([InvestmentValue])
    case object([String: InvestmentValue])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let item = try? value.decode(Bool.self) { self = .bool(item) }
        else if let item = try? value.decode(Int.self) { self = .int(item) }
        else if let item = try? value.decode(Double.self) { self = .number(item) }
        else if let item = try? value.decode(String.self) { self = .text(item) }
        else if let item = try? value.decode([InvestmentValue].self) { self = .list(item) }
        else { self = .object(try value.decode([String: InvestmentValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let item): try value.encode(item)
        case .int(let item): try value.encode(item)
        case .number(let item): try value.encode(item)
        case .text(let item): try value.encode(item)
        case .list(let item): try value.encode(item)
        case .object(let item): try value.encode(item)
        }
    }

    public subscript(_ key: String) -> InvestmentValue? {
        guard case .object(let fields) = self, let value = fields[key], value != .null else { return nil }
        return value
    }

    public var string: String? { if case .text(let value) = self { value } else { nil } }
    public var integer: Int? { if case .int(let value) = self { value } else { nil } }
    public var flag: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var array: [InvestmentValue] { if case .list(let value) = self { value } else { [] } }
    public var fields: [String: InvestmentValue] { if case .object(let value) = self { value } else { [:] } }

    public func text(_ key: String) -> String { self[key]?.string ?? "" }
    public func strings(_ key: String) -> [String] { self[key]?.array.compactMap(\.string) ?? [] }

    public func setting(_ key: String, _ value: InvestmentValue?) -> InvestmentValue {
        var result = fields
        result[key] = value
        return .object(result)
    }
}

extension InvestmentValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
                           ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(arrayLiteral elements: InvestmentValue...) { self = .list(elements) }
    public init(dictionaryLiteral elements: (String, InvestmentValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }
}

public struct InvestmentProblem: Error, Equatable, LocalizedError, Sendable {
    public let code: Int
    public let reason: String
    public let field: String
    /// `type:id` of the records that caused a conflict.
    public let records: [String]

    public init(_ code: Int, _ reason: String, field: String = "", records: [String] = []) {
        self.code = code
        self.reason = reason
        self.field = field
        self.records = records
    }

    public var errorDescription: String? {
        switch reason {
        case "invalid_request": "有内容没有填写完整或格式不正确，请检查后再保存。"
        case "missing_reference": "引用的记录或材料已不在这个项目里，请重新选择。"
        case "revision_conflict": "这条记录已被修改。请对照两个版本后再保存。"
        case "reason_required": "请写明这次修改的理由。"
        case "correction_required": "已确认的数值不能直接改写，请写明更正原因。"
        case "conditions_open": "还有条件没有确认满足。仍要标为已投出时，请写明理由。"
        case "tranche_paid": "已投出的一期不能删除。记错时请改为已取消，并写明更正原因。"
        case "duplicate_observation": "这一期已有相同口径的数值，请更正原来的那条。"
        case "duplicate_link": "这条证据已经和它关联。"
        case "metric_in_use": "这个指标已有数值，不能再改单位和口径。请另建一个指标。"
        case "blocking_open": "还有阻断项没有关闭，不能标为已满足或通过。"
        case "evidence_insufficient": "有效证据的数量还不够，不能标为已满足。"
        case "still_referenced": "还有其他记录引用它，不能删除。"
        case "subject_in_use": "还有指标或成败设想属于这个对象，不能移除。请先把它们改到别的对象，或删除它们。"
        case "baseline_required": "企业项目要保留一条「维持现状或暂缓」的方案。"
        case "append_only": "决策、发布前预期、决策材料、评审轮次和已提交的意见都不能修改。可以追加更正，或另存一份。"
        case "round_sealed": "这一轮评审还没有公开，暂时不能回应。"
        case "round_closed": "这一轮评审已经公开或取消，不能再这样操作。"
        case "duplicate_opinion": "你在这一轮已有一份意见，请接着写那一份。"
        case "not_reviewer": "你不是这一轮的评审人。"
        case "material_restricted": "这条记录用到你无权查看的材料，你看到的不完整，所以不能修改。"
        case "duplicate_variance": "这一期已有偏差说明，请修改原来的那条。"
        case "unit_mismatch": "引用的数值和测算的单位或币种不同。请换算后手工填写，并注明汇率和日期。"
        case "investigation_state": "调查的状态已变化，不能这样操作。请刷新后再试。"
        case "investigation_running": "这次调查正在另一台 Mac 上运行。请在那台 Mac 上暂停，或等它结束。"
        case "plan_locked": "批准后不能再改计划。请停止这次调查，另建一个。"
        case "external_off": "项目设置里没有允许外部查询。"
        case "secret_in_query": "查询内容含有项目的保密词，没有发出。"
        case "source_closed": "这个来源的条款不允许把内容交给模型。"
        case "system_only": "信号只能由系统生成。"
        case "not_responsible": "只有负责人或这一项的责任人能做这个修改。"
        case "project_limit": "已达到项目的容量上限，这次没有保存。已有内容不受影响。"
        case "storage_full": "服务器的存储空间不足，这次没有保存。请联系管理员。"
        case "project_readonly": "项目的负责人已离开团队，指定新的负责人之前只能查看。"
        case "archived": "项目已归档。恢复后才能修改。"
        case "material_withdrawn": "材料已撤回。"
        case "read_only": "你在这个项目里没有这项权限。"
        case "not_recorder": "只有指定的决议记录人能录入或更正决议。"
        case "not_owner": "只有放入这份资料的人能做这个修改。"
        case "not_found": "项目或资料已不可用，或者你已不在这个项目里。"
        case "source_not_found": "没有找到这个订阅来源。"
        case "unknown_member": "这位参与人已不在团队里，请重新选择。"
        case "export_too_large": "导出内容超过 8 MB，无法打包。"
        default: "无法完成这次操作（\(reason)）。"
        }
    }
}
