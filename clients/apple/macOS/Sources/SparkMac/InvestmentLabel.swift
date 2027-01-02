import Foundation
import SparkCore

enum InvestmentTab: String, CaseIterable {
    case overview = "概览", judgement = "判断", metrics = "指标", review = "评审", calendar = "日历", reports = "报告"
}

/// Words shown for the values kept in research records.
enum InvestmentLabel {
    private static let types = [
        "thesis": "判断", "condition": "条件", "metric": "指标", "observation": "数值", "evidence": "证据", "link": "关联",
        "option": "方案", "task": "待办", "event": "事件", "decision": "决策", "signal": "提醒", "suggestion": "模型建议", "report": "报告",
        "preview": "发布前预期", "promise": "管理层承诺", "variance": "偏差说明", "calculation": "测算", "investigation": "调查", "finding": "调查结果",
        "project": "项目信息", "round": "评审轮次", "opinion": "评审意见", "memo": "决策材料", "outlook": "成败设想", "tranche": "投入计划"
    ]
    static let unseen = "存在你无权查看的材料"
    static func type(_ value: String) -> String { types[value] ?? value }

    /// An amount as typed or pasted, without separators and spaces.
    static func digits(_ text: String) -> String { text.filter { !$0.isWhitespace && !",，".contains($0) } }

    /// Keyed by field, then by stored value.
    private static let values: [String: [String: String]] = [
        "status": ["pending": "待验证", "partial": "部分支持", "supported": "获得支持", "challenged": "受到挑战", "refuted": "已证伪",
                   "retired": "不再适用", "expected": "预计", "confirmed": "已确认", "postponed": "已推迟", "cancelled": "已取消", "occurred": "已发生"],
        "kind": ["metric": "指标条件", "count": "计数条件", "manual": "人工条件", "actual": "实际", "forecast": "预测", "scenario": "情景",
                 "diary": "研究日记", "resolution": "决议", "correction": "更正", "outcome": "后来的结果",
                 "security": "个人研究", "competition": "竞争与行业分析", "enterprise": "方案建议",
                 "document": "文稿", "transcript": "文字记录", "pdf": "PDF"],
        "purpose": ["refute": "推翻判断", "review": "提醒复核", "prerequisite": "前提条件"],
        "scope": ["consolidated": "合并", "parent": "母公司", "segment": "分部", "entity": "单体"],
        "span": ["single": "单期", "cumulative": "累计", "instant": "时点"],
        "missing": ["undisclosed": "未披露", "incomparable": "不可比", "absent": "缺失"],
        "nature": ["disclosed": "公司披露", "party": "当事方说法", "third": "第三方", "computed": "计算得出", "inferred": "推断"],
        "verdict": ["valid": "有效", "insufficient": "不足"],
        "relation": ["supports": "支持", "opposes": "反驳", "context": "背景"],
        "state": ["open": "未关闭", "closed": "已关闭", "pending": "待处理", "accepted": "已接受", "modified": "修改后接受", "dismissed": "已驳回"],
        "action": ["follow": "关注", "buy": "投入", "add": "追加投入", "reduce": "减少投入", "sell": "退出", "hold": "维持不变",
                   "track": "继续跟踪", "adjust": "调整判断", "respond": "建议应对"],
        "conclusion": ["approved": "通过", "conditional": "附条件通过", "diligence": "补充调查", "deferred": "暂缓", "rejected": "否决"],
        "op": ["lt": "低于", "le": "不高于", "gt": "高于", "ge": "不低于"],
        "type": ["year": "年度", "half": "半年", "quarter": "季度", "month": "月度"],
        "period": ["year": "年", "half": "半年", "quarter": "季度", "month": "个月"],
        "cycle": ["weekly": "每周", "monthly": "每月", "quarterly": "每季度", "semiannual": "每半年", "yearly": "每年"],
        "standing": ["current": "待处理", "superseded": "已有更新的提醒", "withdrawn": "已不再成立", "resolved": "已处理",
                     "watch": "关注中", "focus": "重点", "paused": "暂缓", "excluded": "已排除"],
        "informant": ["customer": "已买的客户", "prospect": "没买的客户", "former": "前员工", "peer": "同行", "expert": "专家", "company": "公司自己"],
        "result": ["triggered": "已触发", "unverified": "待核实", "ready": "数量已够，等待确认", "untriggered": "未触发",
                   "counting": "数量还不够", "empty": "还没有数值", "manual": "由责任人判断"],
        "cell": ["meets": "符合条件", "fails": "不符合条件", "unrecorded": "未录入", "undisclosed": "未披露", "incomparable": "不可比",
                 "absent": "缺失", "withdrawn": "材料已撤回，或你无权查看", "restricted": "写条件的人无权查看", "basis": "口径不同"],
        "model": ["none": "不允许", "local": "仅本机模型", "external": "允许外部模型"],
        "promise": ["open": "跟踪中", "kept": "已兑现", "missed": "未兑现", "revised": "已调整", "dropped": "已放弃"],
        "cause": ["information": "信息不足", "judgement": "判断有误", "execution": "执行偏差", "external": "外部变化"],
        "method": ["cashflow": "项目现金流", "dcf": "现金流折现", "multiple": "可比倍数"],
        "valuation": ["market": "市场价格", "round": "最近一轮价格", "comparable": "可比公司", "cashflow": "现金流测算", "cost": "成本", "other": "其他"],
        "terminal": ["growth": "永续增长", "multiple": "退出倍数"],
        "basis": ["equity": "扣除净负债后价值的倍数", "enterprise": "企业价值倍数"],
        "investigation": ["draft": "草稿", "approved": "已批准", "running": "运行中", "paused": "已暂停", "completed": "已完成", "stopped": "已停止"],
        "step": ["pending": "等待", "running": "进行中", "done": "完成", "failed": "没有完成", "skipped": "已跳过"],
        "finding": ["fact": "事实", "counter": "反证", "inference": "推断", "unknown": "未知项", "next": "后续行动"],
        "role": ["industry": "行业", "technology": "技术", "customer": "客户", "finance": "财务", "strategy": "战略协同", "risk": "风险", "challenger": "反方"],
        "stands": ["yes": "仍然成立", "partly": "部分成立", "no": "不再成立"],
        "process": ["sound": "到位", "flawed": "有疏漏"],
        "stance": ["support": "支持", "conditional": "附条件支持", "oppose": "反对", "undecided": "暂不能判断"],
        "point": ["reason": "理由", "failure": "失败路径", "indicator": "预警指标", "mitigation": "缓释措施", "residual": "剩余风险", "question": "无法回答的问题"],
        "reply": ["accept": "接受", "partly": "部分接受", "reject": "不接受"],
        "opinion": ["draft": "草稿", "submitted": "已提交"],
        "tranche": ["planned": "计划中", "reserved": "已预留", "committed": "已承诺", "paid": "已投出", "cancelled": "已取消"]
    ]

    /// Offered when a project is made. Any other name can be typed.
    static let topics = InvestmentQuestions.topics.map(\.name)

    /// What the project studies, or how it is kept when nobody said.
    static func topic(_ info: InvestmentInfo) -> String {
        info.data["topic"]?.string.map(InvestmentQuestions.current) ?? value("kind", info.kind)
    }

    static func value(_ field: String, _ value: String) -> String { values[field]?[value] ?? value }

    /// Some records use a field name of their own for other words, such as the status of a promise.
    static func value(_ field: String, _ value: String, of type: String) -> String {
        let own = [["promise", "status"], ["investigation", "state"], ["finding", "kind"], ["opinion", "state"], ["tranche", "status"]].contains([type, field])
        return self.value(own ? type : field, value)
    }

    static func period(_ value: InvestmentValue?) -> String { InvestmentPeriod(value).map { InvestmentPeriod.label($0.key) } ?? "" }

    static func date(_ moment: Int, in zone: TimeZone = .current) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "zh_CN"))
        style.timeZone = zone
        return Date(timeIntervalSince1970: TimeInterval(moment)).formatted(style)
    }

    static func figure(_ observation: InvestmentRecord, metric: InvestmentRecord?) -> String {
        if let missing = observation.data?["missing"]?.string { return value("missing", missing) }
        return amount(observation.text("value"), metric)
    }

    static func amount(_ value: String, _ metric: InvestmentRecord?) -> String {
        let unit = metric?.text("unit") ?? ""
        return value + (unit == "%" || unit.first?.isASCII != true ? unit : " " + unit)
    }

    /// 「单季毛利率连续 2 个季度低于 40%」
    static func rule(_ condition: InvestmentRecord, in project: InvestmentProject) -> String {
        guard let rule = condition.data?["rule"] else { return "由责任人判断" }
        if condition.text("kind") == "count" {
            return "需要 " + String(rule["needed"]?.integer ?? 0) + " " + (rule["unit"]?.string ?? "份") + "有效证据"
        }
        let metric = project.record("metric", rule.text("metric"))
        let count = rule["periods"]?.integer ?? 1
        let span = count == 1 ? "最近一期" : "连续\(count) " + (["half": "个半年", "month": "个月", "year": "年"][rule.text("period")] ?? "个季度")
        let basis = metric.map { value("scope", $0.text("scope")) + value("span", $0.text("span")) } ?? ""
        return (metric.map(project.label) ?? "指标") + "（" + basis + "）" + span + value("op", rule.text("op")) + " " + amount(rule.text("threshold"), metric)
    }

    static func position(_ value: InvestmentValue?) -> String {
        if let page = value?["page"]?.integer { return "第\(page)页" }
        var text = ""
        if let ms = value?["ms"]?.integer { text = String(format: "%d:%02d　", ms / 60_000, ms / 1000 % 60) }
        guard let index = value?["paragraph"]?.integer else { return text }
        let section = value?.text("section") == "summary" ? "小结" : "正文"
        return text + section + "第" + String(index + 1) + (value?["through"]?.integer.map { "至\($0 + 1)" } ?? "") + "段"
    }
}
