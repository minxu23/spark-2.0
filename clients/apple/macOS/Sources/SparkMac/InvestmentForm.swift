import SparkCore
import SwiftUI

/// How one field of a record is filled in. What it accepts comes from the shared schema.
struct InvestmentField {
    enum Control {
        case line, text, decimal, choice, date, flag, period, member, subject
        /// A member, or nobody.
        case someone
        case one(String), many(String)
    }
    let key: String
    let label: String
    let control: Control
    var hint = ""
    var shown: @Sendable (InvestmentValue) -> Bool = { _ in true }

    init(_ key: String, _ label: String, _ control: Control, _ hint: String = "",
         shown: @escaping @Sendable (InvestmentValue) -> Bool = { _ in true }) {
        self.key = key
        self.label = label
        self.control = control
        self.hint = hint
        self.shown = shown
    }

    static func all(_ type: String, editing: Bool) -> [InvestmentField] {
        let fields: [InvestmentField] = switch type {
        case "thesis": [
            .init("statement", "判断", .text, "写成以后可以证实或推翻的一句话"),
            .init("status", "状态", .choice), .init("owner", "责任人", .member),
            .init("conditions", "推翻或复核条件", .many("condition")),
            .init("nextReview", "下次复核日", .date), .init("due", "验证期限", .date),
            .init("reason", "这次修改的理由", .text, shown: { _ in editing })
        ]
        case "condition": [
            .init("text", "条件", .text, "例如：单季毛利率连续两季低于 40%"), .init("kind", "类型", .choice),
            .init("purpose", "用途", .choice), .init("owner", "责任人", .member),
            .init("blocking", "未满足时阻断决议", .flag),
            .init("met", "已确认满足", .flag, shown: { _ in editing }),
            .init("metReason", "确认的依据", .text, shown: { $0["met"]?.flag == true })
        ]
        case "metric": [
            .init("name", "名称", .line, "例如：毛利率"), .init("unit", "单位", .line, "例如：%、亿元、万片"),
            .init("currency", "币种", .line, "金额类指标填写，例如 CNY"),
            .init("scope", "口径", .choice), .init("span", "期间口径", .choice, "累计数和单季数分成两个指标"),
            .init("subject", "属于哪个对象", .subject, "选择后会出现在「对象对照」里"),
            .init("note", "备注", .text)
        ]
        case "observation": [
            .init("metric", "指标", .one("metric")), .init("period", "期间", .period), .init("kind", "类别", .choice),
            .init("scenario", "情景名称", .line, shown: { $0.text("kind") == "scenario" }),
            .init("value", "数值", .decimal, "只填数字，单位在指标里", shown: { $0["missing"] == nil }),
            .init("missing", "没有数值的原因", .choice, shown: { $0["value"] == nil }),
            .init("scope", "口径不同时填写", .choice), .init("span", "期间口径不同时填写", .choice),
            .init("confirmed", "已核对原文，确认无误", .flag, "只有已确认的实际数值参与条件计算"),
            .init("correction", "更正原因", .text, "改动已确认的数值时必须填写", shown: { _ in editing }),
            .init("note", "备注", .text)
        ]
        case "evidence": [
            .init("nature", "性质", .choice), .init("informant", "访谈来源", .choice, "来自访谈时填写。没买的客户和前员工常常说得最直接"),
            .init("subject", "对象", .line, "例如：客户甲。计数条件按对象去重"),
            .init("verdict", "核实结果", .choice), .init("published", "发布日期", .date),
            .init("origin", "归为同一来源", .line, "几条证据填相同的名称，就只算一个独立来源"), .init("note", "备注", .text)
        ]
        case "outlook": [
            .init("title", "标题", .line, "例如：独立发展的情形"), .init("subject", "对象", .subject), .init("option", "对应方案", .one("option")),
            .init("strength", "最突出的强项", .text, "只写一项。没有突出的强项，也请写明"),
            .init("upside", "做成了会怎样", .text, "能有多大，凭什么这样估计"), .init("premises", "要同时成立的判断", .many("thesis")),
            .init("downside", "最坏会怎样", .text, "会损失多少，能不能承受"), .init("calculation", "依据的测算", .one("calculation")), .init("note", "备注", .text)
        ]
        case "tranche": [
            .init("name", "名称", .line, "例如：第一期，设备采购"), .init("amount", "金额", .decimal, "只填数字，写全额，例如 30000000"), .init("currency", "币种", .line, "例如 CNY"),
            .init("status", "状态", .choice), .init("conditions", "要先满足的条件", .many("condition")), .init("due", "预计投出日", .date, "到这一天会提醒"),
            .init("paidOn", "实际投出日", .date, shown: { $0.text("status") == "paid" }),
            .init("override", "条件没有满足仍投出的理由", .text, shown: { $0.text("status") == "paid" }),
            .init("correction", "更正原因", .text, "改动已投出的金额、币种、日期或状态时必须填写", shown: { _ in editing }), .init("note", "备注", .text)
        ]
        case "option": [
            .init("name", "方案", .line), .init("baseline", "这是「维持现状或暂缓」方案", .flag),
            .init("investment", "投入", .text), .init("funding", "资金来源", .text), .init("timing", "时间", .text),
            .init("benefits", "预期效益", .text), .init("risks", "风险", .text), .init("exit", "退出方式", .text)
        ]
        case "task": [
            .init("question", "待核实的问题", .text), .init("evidence", "需要什么证据", .text), .init("owner", "负责人", .member),
            .init("due", "期限", .date), .init("blocking", "未关闭时阻断决议", .flag),
            .init("state", "状态", .choice, shown: { _ in editing }),
            .init("closing", "关闭说明", .text, shown: { $0.text("state") == "closed" })
        ]
        case "event": [
            .init("title", "事件", .line, "例如：第三季度财报"), .init("date", "日期", .date), .init("status", "状态", .choice), .init("note", "备注", .text)
        ]
        case "decision": [
            .init("action", "动作", .choice, shown: { $0.text("kind") == "diary" }),
            .init("conclusion", "结论", .choice, shown: { $0.text("kind") == "resolution" }),
            .init("proposer", "提出人", .someone, shown: { $0.text("kind") == "resolution" }),
            .init("owner", "担责人", .someone, "对这项决议的结果负责。录入的人不一定是担责人", shown: { $0.text("kind") == "resolution" }),
            .init("reason", "理由", .text), .init("dissent", "不同意见", .text, shown: { $0.text("kind") == "resolution" }),
            .init("conditions", "附带条件", .many("condition"), shown: { ["diary", "resolution"].contains($0.text("kind")) }),
            .init("tasks", "后续待办", .many("task"), shown: { $0.text("kind") == "resolution" }),
            .init("date", "决定日期", .date),
            .init("nextReview", "下次复核日", .date, "到这一天会提醒回看", shown: { ["diary", "resolution", "outcome"].contains($0.text("kind")) }),
            .init("external", "外部审批编号", .line, shown: { $0.text("kind") == "resolution" }),
            .init("stands", "当时的理由现在还成立吗", .choice, shown: { $0.text("kind") == "outcome" }),
            .init("process", "当时的过程", .choice, "只看当时能知道的信息和该做的核实，不看结果好坏", shown: { $0.text("kind") == "outcome" }),
            .init("memo", "依据的决策材料", .one("memo"), shown: { $0.text("kind") == "resolution" }),
            .init("cause", "和预想不同的主要原因", .choice, "结果符合预想时不填", shown: { $0.text("kind") == "outcome" }),
            .init("lesson", "以后可以沿用的经验", .text, "会出现在「组合与复盘」里", shown: { $0.text("kind") == "outcome" })
        ]
        case "promise": [
            .init("topic", "主题", .line, "例如：毛利率"), .init("statement", "承诺的内容", .text, "写明做到什么、到什么时候"),
            .init("speaker", "谁说的", .line, "例如：首席财务官，第二季度说明会"), .init("due", "兑现期限", .date, "到期后会出现在日历里"),
            .init("status", "状态", .choice), .init("reason", "这样判断的依据", .text, shown: { $0.text("status") != "open" })
        ]
        case "memo": [
            .init("title", "标题", .line, "例如：第二版，补充了客户访谈"), .init("request", "决策请求", .text, "请决策人决定什么"),
            .init("amount", "金额及用途", .text), .init("option", "建议的方案", .one("option")), .init("strategy", "战略依据", .text),
            .init("worst", "最坏情景", .text, "会损失多少，能不能承受"), .init("plan", "执行计划", .text),
            .init("summary", "摘要", .text, "反对意见会另外逐字列出，不需要在这里概括")
        ]
        case "variance": [
            .init("metric", "指标", .one("metric")), .init("period", "期间", .period), .init("cause", "主要原因", .choice),
            .init("reason", "说明", .text), .init("owner", "负责人", .member), .init("action", "措施", .text), .init("due", "期限", .date)
        ]
        default: []
        }
        return fields
    }

    static func starting(_ type: String, me: String, info: InvestmentInfo) -> InvestmentValue {
        switch type {
        case "thesis": ["statement": "", "status": "pending", "owner": .text(me)]
        case "condition": ["text": "", "kind": "metric", "purpose": "refute", "owner": .text(me)]
        case "metric": ["name": "", "unit": "", "scope": "consolidated", "span": "single"]
        case "observation": ["kind": "actual", "confirmed": false]
        case "evidence": ["nature": "disclosed"]
        case "task": ["question": "", "owner": .text(me), "blocking": false, "state": "open"]
        case "event": ["title": "", "status": "expected", "date": .text(InvestmentClock.day(InvestmentStore.today, in: info.zone))]
        case "tranche": ["name": "", "amount": "", "status": "planned", "currency": "CNY"]
        case "promise": ["topic": "", "statement": "", "status": "open"]
        case "variance": ["cause": "information", "reason": "", "owner": .text(me)]
        case "decision": ["kind": "diary", "action": .text(info.actions[0]), "reason": "", "date": .text(InvestmentClock.day(InvestmentStore.today, in: info.zone))]
        default: .object([:])
        }
    }
}

extension InvestmentStore {
    nonisolated static var today: Int { Int(Date().timeIntervalSince1970) }
}

extension InvestmentValue {
    /// Leaves out fields the person never filled in.
    var tidied: InvestmentValue {
        guard case .object(let fields) = self else { return self }
        return .object(fields.compactMapValues { value in
            if case .text(let text) = value { return SparkText.hasVisibleText(text) ? .text(SparkText.trimECMAScriptWhitespace(text)) : nil }
            if case .list(let items) = value { return items.isEmpty ? nil : value }
            if case .object = value { return value.tidied }
            return value == .null ? nil : value
        })
    }
}

struct InvestmentFields: View {
    let type: String
    let fields: [InvestmentField]
    @Binding var draft: InvestmentValue
    let entry: InvestmentStore.Entry
    /// The version that saving would replace.
    var saved: InvestmentValue?

    var body: some View {
        ForEach(fields.filter { $0.shown(draft) && !hidden($0) }, id: \.key) { field in
            VStack(alignment: .leading, spacing: 5) {
                if case .flag = field.control {} else { Text(field.label).font(.system(size: 12, weight: .medium)).accessibilityHidden(true) }
                control(field)
                if !field.hint.isEmpty { Text(field.hint).font(.caption).foregroundStyle(Theme.muted) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if type == "metric", field.key == "name" {
                ForEach(InvestmentStarters.hints(for: draft.text("name")), id: \.self) { Text($0).font(.caption).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true) }
            }
            if type == "condition", field.key == "kind", draft.text("kind") != "manual" {
                InvestmentRuleFields(kind: draft.text("kind"), rule: value("rule"), project: entry.project)
            }
        }
    }

    /// With one person in the project there is nobody else to choose.
    /// Records the draft names that have been deleted, by a Mac that didn't know they were in use. They stay in sight, or saving would fail without a way out.
    func missing(_ key: String, _ kind: String) -> [String] {
        let named = draft[key]?.string.map { [$0] } ?? draft.strings(key), known = Set(entry.project.current(kind).map(\.id))
        return named.filter { !known.contains($0) }
    }

    /// A tranche waits for prerequisites only. The others speak against the plan once they are met. One it already waits for stays in sight.
    func offered(_ key: String, _ kind: String) -> [InvestmentRecord] {
        let items = entry.project.current(kind)
        guard type == "tranche" else { return items }
        let known = Set(draft.strings(key) + (saved?.strings(key) ?? []))
        return items.filter { $0.text("purpose") == "prerequisite" || known.contains($0.id) }
    }

    private func chosen(_ id: String, _ key: String) -> Binding<Bool> {
        Binding(get: { draft.strings(key).contains(id) }, set: { on in
            let kept = draft.strings(key).filter { $0 != id } + (on ? [id] : [])
            draft = draft.setting(key, kept.isEmpty ? nil : .list(kept.map { .text($0) }))
        })
    }

    func hidden(_ field: InvestmentField) -> Bool {
        if type == "decision", !entry.renewal {
            if ["proposer", "owner", "stands", "process"].contains(field.key) { return true }
            if field.key == "nextReview", draft.text("kind") == "outcome" { return true }
        }
        if case .member = field.control { return entry.members.count < 2 }
        if case .someone = field.control { return entry.members.count < 2 }
        // One that has been removed stays in sight, so that the record can be put right.
        if case .subject = field.control { return !entry.outlook || entry.project.subjects.isEmpty && draft[field.key] == nil }
        if field.key == "informant" { return !entry.outlook }
        if type == "outlook", field.key == "premises" { return entry.project.current("thesis").isEmpty && draft[field.key] == nil }
        if type == "outlook", field.key == "option" { return !entry.project.info.enterprise }
        if type == "tranche", field.key == "override" { return draft["override"] == nil && entry.project.waiting(draft).isEmpty }
        if type == "tranche", field.key == "correction" { return saved?.text("status") != "paid" }
        // An older service refuses what it doesn't know.
        if type == "decision", ["memo", "cause", "lesson"].contains(field.key) { return !entry.reviews || field.key == "memo" && entry.project.current("memo").isEmpty }
        return false
    }

    private func value(_ key: String) -> Binding<InvestmentValue> {
        Binding(get: { draft[key] ?? .null }, set: { draft = draft.setting(key, $0 == .null ? nil : $0) })
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { draft.text(key) }, set: { draft = draft.setting(key, $0.isEmpty ? nil : .text($0)) })
    }

    private var required: Set<String> { Set(["status", "kind", "purpose", "scope", "span", "nature", "state", "cause"])
        .union(type == "decision" ? ["action", "conclusion"] : []).subtracting(type == "decision" ? ["cause"] : []) }

    @ViewBuilder private func control(_ field: InvestmentField) -> some View {
        switch field.control {
        case .line, .decimal:
            TextField(field.label, text: text(field.key), prompt: Text("")).textFieldStyle(.roundedBorder).labelsHidden()
                .accessibilityLabel(field.label)
        case .text:
            TextEditor(text: text(field.key)).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 54, maxHeight: 110).padding(4)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel(field.label)
        case .choice:
            Picker(field.label, selection: text(field.key)) {
                if !required.contains(field.key) || type == "observation" && ["scope", "span"].contains(field.key) { Text("不填").tag("") }
                ForEach(field.key == "action" ? entry.project.info.actions : InvestmentSchema.choices(type, field.key), id: \.self) { Text(InvestmentLabel.value(field.key, $0, of: type)).tag($0) }
            }.secondaryPicker().labelsHidden().fixedSize().accessibilityLabel(field.label)
        case .date: InvestmentDateField(label: field.label, value: text(field.key), required: field.key == "date" && type == "event")
        case .flag:
            Toggle(field.label, isOn: Binding(get: { draft[field.key]?.flag == true }, set: { draft = draft.setting(field.key, .bool($0)) }))
        case .period: InvestmentPeriodField(value: value(field.key))
        case .member, .someone:
            Picker(field.label, selection: text(field.key)) {
                if case .someone = field.control { Text("不填").tag("") }
                ForEach(entry.members.sorted { $0.value < $1.value }, id: \.key) { Text($0.value).tag($0.key) }
            }.secondaryPicker().labelsHidden().fixedSize().accessibilityLabel(field.label)
        case .one(let kind):
            let items = entry.project.current(kind)
            Picker(field.label, selection: text(field.key)) {
                Text(type == "outlook" ? "不填" : "请选择").tag("")
                ForEach(items) { Text(entry.project.label($0)).tag($0.id) }
                ForEach(missing(field.key, kind), id: \.self) { Text("已删除的记录").tag($0) }
            }.secondaryPicker().labelsHidden().accessibilityLabel(field.label)
        case .subject:
            let subjects = entry.project.subjects, chosen = draft.text(field.key)
            Picker(field.label, selection: text(field.key)) {
                Text("不填").tag("")
                ForEach(subjects) { Text($0.name).tag($0.id) }
                if !chosen.isEmpty, !subjects.contains(where: { $0.id == chosen }) { Text(entry.project.subjectName(chosen)).tag(chosen) }
            }.secondaryPicker().labelsHidden().accessibilityLabel(field.label)
        case .many(let kind):
            let items = offered(field.key, kind), gone = missing(field.key, kind)
            if items.isEmpty, gone.isEmpty {
                Text(type == "tranche" ? "还没有可选的。先新增一项条件，用途选「前提条件」。" : "项目里还没有\(InvestmentLabel.type(kind))。").foregroundStyle(Theme.muted)
            }
            ForEach(items) { Toggle(entry.project.label($0), isOn: chosen($0.id, field.key)) }
            if !gone.isEmpty {
                ForEach(gone, id: \.self) { Toggle("已删除的记录", isOn: chosen($0, field.key)) }
                Text("取消勾选「已删除的记录」后才能保存。").font(.caption).foregroundStyle(Theme.gold)
            }
        }
    }
}

struct InvestmentDateField: View {
    let label: String
    @Binding var value: String
    var required = false

    private static func parse(_ text: String) -> Date? {
        guard InvestmentSchema.isDate(text) else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
    static func text(_ date: Date) -> String { InvestmentClock.day(Int(date.timeIntervalSince1970), in: .current) }

    var body: some View {
        HStack {
            if !required {
                Toggle("设定" + label, isOn: Binding(get: { !value.isEmpty }, set: { value = $0 ? Self.text(.now) : "" })).labelsHidden()
            }
            if let date = Self.parse(value) {
                DatePicker(label, selection: Binding(get: { date }, set: { value = Self.text($0) }), displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.field).environment(\.locale, Locale(identifier: "zh_CN")).accessibilityLabel(label)
            } else { Text("不设定").foregroundStyle(Theme.muted) }
        }
    }
}

struct InvestmentPeriodField: View {
    @Binding var value: InvestmentValue
    nonisolated private static let sizes = ["year": 1, "half": 2, "quarter": 4, "month": 12]

    /// Last day of the period in a calendar year. A company with another fiscal year can change it.
    nonisolated static func end(_ type: String, _ year: Int, _ n: Int) -> String {
        let month = 12 / (sizes[type] ?? 4) * n
        let days = [31, year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return String(format: "%04d-%02d-%02d", year, month, days[month - 1])
    }

    nonisolated static func make(_ type: String, _ year: Int, _ n: Int) -> InvestmentValue {
        ["type": .text(type), "year": .int(year), "n": .int(n), "end": .text(end(type, year, n))]
    }

    private func set(_ type: String? = nil, year: Int? = nil, n: Int? = nil) {
        let kind = type ?? value.text("type")
        value = Self.make(kind, min(max(year ?? value["year"]?.integer ?? 2026, 1900), 2200), min(n ?? value["n"]?.integer ?? 1, Self.sizes[kind] ?? 4))
    }

    private func part(_ n: Int) -> String {
        switch value.text("type") {
        case "half": n == 1 ? "上半年" : "下半年"
        case "month": "\(n) 月"
        default: "第 \(n) 季度"
        }
    }

    var body: some View {
        HStack {
            Picker("期间类型", selection: Binding(get: { value.text("type") }, set: { set($0) })) {
                ForEach(InvestmentSchema.choices("period", "type"), id: \.self) { Text(InvestmentLabel.value("type", $0)).tag($0) }
            }.secondaryPicker().labelsHidden().fixedSize()
            TextField("年份", value: Binding(get: { value["year"]?.integer ?? 2026 }, set: { set(year: $0) }), format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).frame(width: 64)
            if value.text("type") != "year" {
                Picker("第几期", selection: Binding(get: { value["n"]?.integer ?? 1 }, set: { set(n: $0) })) {
                    ForEach(1...(Self.sizes[value.text("type")] ?? 4), id: \.self) { Text(part($0)).tag($0) }
                }.secondaryPicker().labelsHidden().fixedSize()
            }
            Text("截至").foregroundStyle(Theme.muted)
            InvestmentDateField(label: "期末日期", value: Binding(get: { value.text("end") }, set: { value = value.setting("end", .text($0)) }), required: true)
        }
        .onAppear {
            guard value["type"] == nil else { return }
            let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: .now)
            let quarter = ((parts.month ?? 1) - 1) / 3
            value = quarter == 0 ? Self.make("quarter", (parts.year ?? 2026) - 1, 4) : Self.make("quarter", parts.year ?? 2026, quarter)
        }
    }
}

private struct InvestmentRuleFields: View {
    let kind: String
    @Binding var rule: InvestmentValue
    let project: InvestmentProject

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { rule.text(key) }, set: { rule = rule.setting(key, $0.isEmpty ? nil : .text($0)) })
    }
    private func number(_ key: String) -> Binding<Int> {
        Binding(get: { rule[key]?.integer ?? 1 }, set: { rule = rule.setting(key, .int($0)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if kind == "metric" {
                if project.current("metric").isEmpty { Text("请先在「指标」里建一个指标。").foregroundStyle(Theme.gold) }
                Picker("指标", selection: text("metric")) {
                    Text("请选择").tag("")
                    ForEach(project.current("metric")) { Text(project.label($0)).tag($0.id) }
                }.secondaryPicker()
                HStack {
                    Stepper("连续 \(number("periods").wrappedValue) 期", value: number("periods"), in: 1...12).fixedSize()
                    Picker("每期", selection: text("period")) {
                        ForEach(InvestmentSchema.choices("period", "type"), id: \.self) { Text(InvestmentLabel.value("type", $0)).tag($0) }
                    }.secondaryPicker().labelsHidden().fixedSize()
                }
                HStack {
                    Picker("比较", selection: text("op")) {
                        ForEach(InvestmentSchema.choices("rule", "op"), id: \.self) { Text(InvestmentLabel.value("op", $0)).tag($0) }
                    }.secondaryPicker().labelsHidden().fixedSize()
                    TextField("阈值", text: text("threshold")).textFieldStyle(.roundedBorder).frame(width: 110)
                    Text(project.record("metric", rule.text("metric"))?.text("unit") ?? "").foregroundStyle(Theme.muted)
                }
            } else {
                HStack {
                    Stepper("需要 \(number("needed").wrappedValue)", value: number("needed"), in: 1...100).fixedSize()
                    TextField("单位，例如：家客户", text: text("unit")).textFieldStyle(.roundedBorder).frame(width: 170)
                }
                Text("只计核实为有效的证据，同一对象只算一次。数量够了仍要责任人确认。").font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
        .onChange(of: kind, initial: true) { old, new in
            guard old != new || rule == .null else { return }
            rule = new == "metric" ? ["op": "lt", "periods": 1, "period": "quarter"] : ["needed": 1]
        }
    }
}

/// Edits one record. A version saved elsewhere in the meantime is shown beside this one, never overwritten.
struct InvestmentForm: View {
    struct Request: Identifiable {
        let id = UUID()
        let type: String
        var record: InvestmentRecord?
        var preset: [String: InvestmentValue] = [:]
        var title: String?
        /// Records saved together with this one.
        var also: @MainActor (String) -> [InvestmentChange] = { _ in [] }
    }

    let store: InvestmentStore
    let project: String
    let request: Request
    @State private var draft: InvestmentValue = .null
    @State private var opened: InvestmentValue = .null
    @State private var base = 0
    @State private var error = ""
    @State private var other: InvestmentRecord?
    @State private var saving = false
    @State private var newID = ""
    /// What became different since the resolution that is decided afresh.
    @State private var changes: [String] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    private var title: String {
        request.title ?? (request.record == nil ? "新增" : "修改") + InvestmentLabel.type(request.type)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader).padding(.bottom, 14)
            if let entry = store.entry(project), draft != .null {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let other { comparison(other, entry) }
                        if request.type == "decision" { earlier(entry) }
                        InvestmentFields(type: request.type, fields: InvestmentField.all(request.type, editing: request.record != nil),
                                         draft: $draft, entry: entry, saved: (other ?? request.record)?.data)
                        if request.type == "decision" {
                            Text("保存时会记下项目里每条记录和材料的当前版本。决策保存后不能修改，写错时追加更正。")
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                    }.padding(.trailing, 12)
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(Theme.gold).textSelection(.enabled).padding(.top, 10) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(other == nil ? "保存" : "仍按我的内容保存", action: save).keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(prefs.control).disabled(saving)
            }.padding(.top, 16)
        }
        .padding(24).frame(width: 520).frame(minHeight: 320, maxHeight: 640)
        .background(Theme.paper).foregroundStyle(Theme.ink)
        .interactiveDismissDisabled()
        .keepsUnsaved("没有保存的" + InvestmentLabel.type(request.type), when: draft != opened)
        .onAppear(perform: begin)
        // The message was about what has just been changed.
        .onChange(of: draft) { error = "" }
    }

    private func begin() {
        guard draft == .null, let entry = store.entry(project) else { return }
        newID = InvestmentStore.newID(String(request.type.prefix(1)))
        base = request.record?.rev ?? 0
        let value = Self.opening(request, entry)
        draft = value
        // Written in the step before this one, so it isn't saved yet.
        opened = value.setting("afresh", nil)
        if let renewed = entry.project.record("decision", value.text("renews")) { changes = entry.changes(since: renewed) }
    }

    /// What the form starts with.
    static func opening(_ request: Request, _ entry: InvestmentStore.Entry) -> InvestmentValue {
        var value = request.record?.data ?? InvestmentField.starting(request.type, me: entry.me, info: entry.project.info)
        // These belong to one version, not to the next.
        for key in ["reason", "signal"] where request.record != nil && request.type == "thesis" { value = value.setting(key, nil) }
        if ["observation", "tranche"].contains(request.type) { value = value.setting("correction", nil) }
        if request.type == "tranche", request.record == nil, let last = entry.project.current("tranche").last { value = value.setting("currency", .text(last.text("currency"))) }
        // A figure that is no longer shown must not come back through the form.
        if let record = request.record, record.type == "observation", entry.project.isLocked(record) { value = value.setting("value", nil) }
        for (key, field) in request.preset { value = value.setting(key, field) }
        return value
    }

    /// Shown before anything is written, so that it is judged by what was known then.
    @ViewBuilder private func earlier(_ entry: InvestmentStore.Entry) -> some View {
        if let renewed = entry.project.record("decision", draft.text("renews")) {
            InvestmentRenewal(entry: entry, afresh: draft.text("afresh"), decision: renewed, changes: changes)
            Theme.rule.frame(height: 1)
        } else if entry.renewal, draft.text("kind") == "outcome", let decision = entry.project.record("decision", draft.text("about")) {
            InvestmentReasoned(entry: entry, decision: decision)
        }
    }

    private func comparison(_ other: InvestmentRecord, _ entry: InvestmentStore.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("这条\(InvestmentLabel.type(request.type))已在别处改过").font(.headline)
            Text(entry.name(other.author) + "　" + InvestmentLabel.date(other.at, in: entry.project.info.zone)).foregroundStyle(Theme.muted)
            ForEach(InvestmentHistory.differences(other, request.record, in: entry), id: \.self) { Text($0).textSelection(.enabled) }
            Text("下面是你正在写的版本。保存后，对方那一版仍留在历史里。").font(.caption).foregroundStyle(Theme.muted)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8))
    }

    /// What is sent: without fields that don't belong to the kind that was chosen, and without empty ones.
    static func cleaned(_ draft: InvestmentValue, _ request: Request) -> InvestmentValue {
        var value = draft
        let shown = Set(InvestmentField.all(request.type, editing: true).filter { $0.shown(value) }.map(\.key))
        for field in InvestmentField.all(request.type, editing: true) where !shown.contains(field.key) { value = value.setting(field.key, nil) }
        if request.type == "condition", value.text("kind") == "manual" { value = value.setting("rule", nil) }
        if request.type == "tranche" {
            value = value.setting("amount", .text(value.text("amount").filter { !$0.isWhitespace && !",，".contains($0) })).setting("currency", .text(value.text("currency").uppercased()))
        }
        // A figure changed by hand no longer comes from the SEC.
        if request.type == "observation", let old = request.record?.data, ["metric", "period", "value", "missing"].contains(where: { value.tidied[$0] != old[$0] }) {
            value = value.setting("feed", nil)
        }
        return value.tidied
    }

    private func save() {
        saving = true
        error = ""
        let id = request.record?.id ?? newID
        Task {
            defer { saving = false }
            do {
                try await store.write(project, [.init(request.type, id, base: base, Self.cleaned(draft, request))] + request.also(id))
                dismiss()
            } catch let problem as InvestmentProblem {
                error = InvestmentMessage.text(problem, store.entry(project)?.project, type: request.type)
                if problem.reason == "revision_conflict" {
                    await store.load(open: project)
                    if let current = store.entry(project)?.project.versions(request.type, id).last, current.rev != base {
                        other = current
                        base = current.rev
                    }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

enum InvestmentMessage {
    /// Adds the names of the records behind a refusal.
    static func text(_ problem: InvestmentProblem, _ project: InvestmentProject?) -> String { text(problem, project, type: "") }

    /// Without a default for the type: the version for any error would then call itself.
    static func text(_ problem: InvestmentProblem, _ project: InvestmentProject?, type: String) -> String {
        var text = problem.localizedDescription
        if problem.reason == "invalid_request" {
            let names = ["value": "数值", "rule": "条件规则", "threshold": "阈值", "metric": "指标", "period": "期间", "statement": "判断", "name": "名称", "title": "标题",
                         "items": "指标和预期", "low": "指引下限", "high": "指引上限", "expected": "我的预期", "inputs": "填写的数值", "peers": "可比公司", "multiple": "倍数",
                         "scenarios": "情景", "changes": "情景里的改动", "rows": "敏感性取值", "columns": "敏感性取值", "unit": "单位", "currency": "币种",
                         "limits": "上限", "cost": "费用上限", "steps": "步骤", "materials": "步骤的材料", "query": "步骤的数据", "question": "问题", "secrets": "保密词",
                         "reviewers": "评审人", "due": "截止日期", "points": "意见", "text": "内容", "stance": "结论", "request": "决策请求", "subject": "对象", "subjects": "研究对象"]
            let key = problem.field.split(separator: ".").last.map(String.init) ?? ""
            // The form names its own fields. The same key can mean something else in another record.
            let label = InvestmentField.all(type, editing: true).first { $0.key == key }?.label ?? names[key] ?? InvestmentSchema.recordTypes.lazy.flatMap { InvestmentField.all($0, editing: true) }.first { $0.key == key }?.label
            if key == "observation" { return "选中的数值已不能使用，请重新选择。" }
            if let label { text = "「\(label)」没有填写或格式不正确，请检查后再保存。" }
        }
        if let project, !problem.records.isEmpty, problem.reason != "revision_conflict" {
            text += "\n" + problem.records.prefix(5).map(project.label).joined(separator: "、")
        }
        return text
    }

    /// For a sheet that edits what it showed when it was opened, and has no second version to show.
    static func reopening(_ error: Error, _ project: InvestmentProject?) -> String {
        (error as? InvestmentProblem)?.reason == "revision_conflict" ? "打开这个窗口后，内容又被改过，这次没有保存。请取消，再重新打开查看和修改。" : text(error, project)
    }

    static func text(_ error: Error, _ project: InvestmentProject?) -> String {
        (error as? InvestmentProblem).map { text($0, project) } ?? error.localizedDescription
    }
}

enum InvestmentHistory {
    private static let names = [
        "conditions": "条件", "tasks": "待办", "signal": "对应提醒", "rule": "规则", "metric": "指标", "material": "材料", "position": "位置",
        "metReason": "确认的依据", "about": "针对的决策", "target": "关联对象", "evidence": "证据", "snapshot": "快照", "relation": "关系", "question": "问题",
        "kind": "类型", "state": "状态", "model": "模型", "cost": "费用", "proposal": "建议", "title": "标题", "path": "文件", "document": "文稿",
        "feed": "数据来源", "items": "指标和预期", "method": "方法", "unit": "单位", "currency": "币种", "year": "基准年", "option": "对应方案", "terminal": "终值",
        "basis": "倍数的口径", "inputs": "填写的数值", "peers": "可比公司", "scenarios": "情景", "sensitivity": "敏感性", "note": "备注", "name": "名称", "date": "日期",
        "steps": "步骤", "limits": "上限", "entity": "对象", "round": "轮次", "elapsed": "用时（秒）", "reason": "说明", "text": "内容", "step": "步骤",
        "investigation": "调查", "used": "已采用", "materials": "引用的材料", "asOf": "资料截至", "period": "期间", "timezone": "时区",
        "reviewers": "评审人", "due": "截止日期", "cancelled": "取消原因", "points": "意见", "stance": "结论", "role": "角色", "to": "针对的意见", "point": "第几条", "reply": "回应",
        "memo": "决策材料", "cause": "主要原因", "lesson": "经验", "request": "决策请求", "amount": "金额及用途", "strategy": "战略依据", "worst": "最坏情景", "plan": "执行计划", "summary": "摘要",
        "subject": "对象", "calculation": "测算", "renews": "重新论证的决议", "afresh": "如果今天第一次看"
    ]

    /// Describes what one version says differently from an earlier one.
    static func differences(_ new: InvestmentRecord, _ old: InvestmentRecord?, in entry: InvestmentStore.Entry) -> [String] {
        guard let data = new.data else { return ["已删除"] }
        return changed(new, old).map { key, title in title + "：" + (data[key].map { show(key, $0, new, entry) } ?? "清除") }
    }

    /// The same with both versions side by side, by field.
    static func compared(_ new: InvestmentRecord, _ old: InvestmentRecord, in entry: InvestmentStore.Entry) -> [(key: String, line: String)] {
        changed(new, old).map { key, title in
            let texts = [old, new].map { item in item.data?[key].map { show(key, $0, item, entry) } ?? "—" }
            // A figure this person may not see reads the same in both.
            return (key, title + "：" + (texts[0] == texts[1] ? texts[1] : texts.joined(separator: " → ")))
        }
    }

    private static func changed(_ new: InvestmentRecord, _ old: InvestmentRecord?) -> [(key: String, title: String)] {
        let keys = Set(new.data?.fields.keys.map { $0 } ?? []).union(old?.data?.fields.keys.map { $0 } ?? []).subtracting(["snapshot", "result", "device", "lease"])
        let order = InvestmentField.all(new.type, editing: true).map(\.key)
        let labels = Dictionary(InvestmentField.all(new.type, editing: true).map { ($0.key, $0.label) }, uniquingKeysWith: { a, _ in a })
        return keys.filter { new.data?[$0] != old?.data?[$0] }
            .sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
            .map { ($0, labels[$0] ?? names[$0] ?? $0) }
    }

    /// One entry of a list, such as an input of a valuation or a step of a plan.
    private static func summary(_ item: InvestmentValue, _ record: InvestmentRecord, _ project: InvestmentProject) -> String {
        if record.type == "investigation" { return item.text("question") + "（" + InvestmentLabel.value("step", item.text("state")) + "）" }
        if let metric = item["metric"]?.string {
            let numbers = ["low": "下限", "high": "上限", "expected": "预期"].sorted { $0.key > $1.key }.compactMap { pair in item[pair.key]?.string.map { pair.value + " " + $0 } }
            return project.metricName(metric) + " " + (numbers + [item.text("guidance"), item.text("question")].filter { !$0.isEmpty }).joined(separator: "，")
        }
        if record.type == "opinion" { return InvestmentLabel.value("point", item.text("kind")) + "：" + (project.isMuted(record) ? project.gone : item.text("text")) }
        if let changes = item["changes"]?.array { return item.text("name") + "（" + changes.map { summary($0, record, project) }.joined(separator: "，") + "）" }
        if let multiple = item["multiple"]?.string { return item.text("name") + " " + multiple + " 倍" }
        if item["key"] == nil { return item.text("name") }
        return InvestmentLabel.input(item.text("key"), method: record.text("method")) + " " + (item["value"]?.string.map { InvestmentLabel.input(item.text("key"), value: $0) } ?? item["observation"]?.string.map { project.label("observation:" + $0) } ?? "没有填写")
    }

    private static func show(_ key: String, _ value: InvestmentValue, _ record: InvestmentRecord, _ entry: InvestmentStore.Entry) -> String {
        let project = entry.project
        switch value {
        case .bool(let on): return on ? "是" : "否"
        case .int(let number): return String(key == "point" ? number + 1 : number)
        case .text(let text):
            if ["owner", "proposer"].contains(key) { return entry.name(text) }
            if key == "value", record.type == "observation", project.isLocked(record) { return project.withheld(record) }
            if key == "metric" { return project.metricName(text) }
            if key == "subject", ["metric", "outlook"].contains(record.type) { return project.subjectName(text) }
            if ["about", "renews"].contains(key) { return project.label("decision:" + text) }
            if key == "signal" { return project.label("signal:" + text) }
            if key == "evidence", record.type == "link" { return project.label("evidence:" + text) }
            if key == "material" { return project.materials[text]?.title ?? InvestmentLabel.unseen }
            if key == "round" { return project.label("round:" + text) }
            if key == "to" { return project.label("opinion:" + text) }
            if key == "memo" { return project.label("memo:" + text) }
            if ["option", "calculation"].contains(key) { return project.label(key + ":" + text) }
            if key == "investigation" { return project.versions("investigation", text).last { $0.data != nil }?.text("question") ?? "调查" }
            if key == "step", record.type == "finding" {
                let steps = project.record("investigation", record.text("investigation"))?.data?["steps"]?.array ?? []
                return steps.first { $0.text("key") == text }?.text("question") ?? "已不在计划里"
            }
            if key == "text", record.type == "finding", !project.isShown(record) { return project.gone }
            return InvestmentLabel.value(key, text, of: record.type)
        case .list(let items):
            if key == "reviewers" {
                return items.map { entry.name($0.text("member")) + "（" + InvestmentLabel.value("role", $0.text("role")) + "）" }.joined(separator: "、")
            }
            if items.contains(where: { !$0.fields.isEmpty }) { return items.map { summary($0, record, project) }.joined(separator: "；") }
            let type = key == "premises" ? "thesis" : String(key.dropLast())
            return items.compactMap(\.string).map { project.label(type + ":" + $0) }.joined(separator: "、")
        case .object:
            if key == "rule" { return InvestmentLabel.rule(record, in: project) }
            if key == "feed" { return "SEC " + value.text("tag") + "，" + value.text("filed") + " 申报" }
            if key == "limits" { return "\(value["rounds"]?.integer ?? 1) 轮，\(value["minutes"]?.integer ?? 0) 分钟，$" + value.text("cost") }
            if key == "sensitivity" {
                return ["row", "column"].map { side in InvestmentLabel.input(value.text(side), method: record.text("method")) + " " + value.strings(side + "s").map { InvestmentLabel.input(value.text(side), value: $0) }.joined(separator: "、") }.joined(separator: "，")
            }
            if key == "period" { return InvestmentLabel.period(value) }
            if key == "position" { return InvestmentLabel.position(value) }
            if key == "proposal" { return project.label(record) }
            if key == "target" { return project.label(value.text("type") + ":" + value.text("id")) }
            return ""
        default: return ""
        }
    }
}
