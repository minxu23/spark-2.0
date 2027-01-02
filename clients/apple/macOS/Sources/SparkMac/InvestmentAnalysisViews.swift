import SparkCore
import SwiftUI

extension InvestmentLabel {
    private static let results = [
        "npv": "净现值", "irr": "内部回报率", "payback": "回收期", "discountedPayback": "折现回收期", "flows": "预测期现值", "terminal": "终值现值",
        "enterprise": "企业价值", "terminalShare": "终值占企业价值", "equity": "扣除净负债后的价值", "perShare": "每份价值",
        "multipleLow": "可比倍数（最低）", "multipleMedian": "可比倍数（中位）", "multipleHigh": "可比倍数（最高）",
        "equityLow": "扣除净负债后的价值（按最低）", "equityMedian": "扣除净负债后的价值（按中位）", "equityHigh": "扣除净负债后的价值（按最高）",
        "perShareLow": "每份价值（按最低）", "perShareMedian": "每份价值（按中位）", "perShareHigh": "每份价值（按最高）"
    ]
    /// The order results are read in.
    static let resultKeys = ["npv", "irr", "payback", "discountedPayback", "flows", "terminal", "enterprise", "terminalShare", "equity", "perShare",
                             "multipleLow", "multipleMedian", "multipleHigh", "equityLow", "equityMedian", "equityHigh", "perShareLow", "perShareMedian", "perShareHigh"]
    static func result(_ key: String) -> String { results[key] ?? key }

    static func input(_ key: String, method: String) -> String {
        if let year = InvestmentAnalysis.flowNumber(key) { return year == 0 ? "期初现金流" : "第\(year)年现金流" }
        return switch key {
        case "rate": "折现率"
        case "growth": "永续增长率"
        case "scale": "现金流系数"
        case "base": method == "dcf" ? "末年基数" : "公司自己的基数"
        case "multiple": "退出倍数"
        case "debt": "净负债"
        case "shares": "份数"
        default: key
        }
    }

    /// One value along the edge of a sensitivity table.
    static func input(_ key: String, value: String) -> String {
        value + (["rate", "growth", "scale"].contains(key) ? "%" : key == "multiple" ? " 倍" : "")
    }

    /// A figure shows two decimals at most. The full one is in the export.
    static func short(_ value: String, places: Int = 2) -> String {
        guard let number = InvestmentSchema.decimal(value) else { return value }
        return number.formatted(.number.precision(.fractionLength(0...places)).locale(Locale(identifier: "en_US_POSIX")))
    }

    static func shown(_ key: String, _ value: InvestmentValue, unit: String) -> String {
        if case .list(let items) = value { return items.compactMap(\.string).map { short($0) + "%" }.joined(separator: "、") }
        let text = short(value.string ?? "")
        return switch key {
        case "payback", "discountedPayback": text + "年"
        case "terminalShare": text + "%"
        case _ where key.hasPrefix("multiple"): text + "倍"
        case _ where key.hasPrefix("perShare"): text
        default: text + (unit.first?.isASCII == false ? "" : " ") + unit
        }
    }

    /// Why something was not calculated, in a full sentence.
    static func problem(_ text: String, method: String) -> String {
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.count > 1 ? input(parts[1], method: method) : ""
        return switch parts[0] {
        case "missing": "缺少\(name)，没有当作零。"
        case "undisclosed", "incomparable", "absent": "\(name)引用的数值" + value("missing", parts[0]) + "。"
        case "unconfirmed": "\(name)引用的数值还没有确认。"
        case "withdrawn": "\(name)依据的材料已撤回，或你无权查看。"
        case "irr_none": "现金流没有由负转正或由正转负，算不出内部回报率。"
        case "irr_range": "内部回报率不在 −90% 到1000% 之间，没有给出。"
        case "irr_multiple": "现金流不止一次变号，有多个内部回报率，不能只看其中一个。"
        case "not_recovered": (parts.last == "payback" ? "" : "折现后") + "在预测期内没有收回投入。"
        case "growth_too_high": "永续增长率不低于折现率，终值没有意义。"
        case "terminal_not_positive": "末年数值不是正数，不能用来推算终值。"
        case "base_not_positive": "基数不是正数，这种倍数不适用。"
        case "shares_not_positive": "份数不是正数，没有计算每份价值。"
        case "too_large": "\(result(parts.last ?? ""))超出可以显示的范围。"
        default: text
        }
    }

    static func known(_ cell: InvestmentKnown, _ metric: InvestmentRecord?) -> String {
        if let text = cell.value { return amount(text, metric) }
        return switch cell.state {
        case "unrecorded": "未录入"
        case "unconfirmed": "未确认"
        default: value("cell", cell.state)
        }
    }

    /// 「+1.2 个百分点」or「+3.5（+4.1%）」
    static func change(_ change: String?, _ ratio: String?, _ metric: InvestmentRecord?) -> String {
        guard let change else { return "" }
        func signed(_ text: String) -> String { text.hasPrefix("-") ? "−" + text.dropFirst() : text == "0" ? "0" : "+" + text }
        if metric?.text("unit") == "%" { return signed(short(change)) + "个百分点" }
        return signed(short(change)) + (ratio.map { "（" + signed(short($0)) + "%）" } ?? "")
    }
}

// MARK: Data sources

struct InvestmentDataSources: View {
    let context: InvestmentContext
    var body: some View {
        HStack(spacing: 10) {
            Text("美国公司可从 SEC 导入，内地和香港的公司请手工录入，或从 CSV 导入。").foregroundStyle(Theme.muted)
            Button("各市场的数据…") { context.present(.sources) }.buttonStyle(.link).foregroundStyle(Theme.accent)
            Spacer()
            if context.editable {
                Button("从文件夹导入…") { context.present(.intake) }
                Button("从 SEC 导入…") { context.present(.importing) }
            }
        }.padding(.top, 6)
        if context.current, let news = context.store.newFiling(context.entry) {
            HStack {
                Text(news).foregroundStyle(Theme.gold)
                Spacer()
                if context.editable { Button("查看并导入…") { context.present(.importing) } }
            }.padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
                // Some light themes have almost the same color behind it.
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.field, lineWidth: 1)).padding(.top, 10)
        }
    }
}

// MARK: Expectations beside results

struct InvestmentPreviews: View {
    let context: InvestmentContext
    var body: some View {
        let project = context.project
        let previews = project.current("preview").sorted { ($0.data?["period"]?.text("end") ?? "", $0.seq) > ($1.data?["period"]?.text("end") ?? "", $1.seq) }
        InvestmentHeading("预期对照") {
            if context.editable { Button("写下预期…") { context.present(.preview) }.disabled(project.current("metric").isEmpty) }
        }
        if previews.isEmpty {
            Text("数据发布前写下指引、自己的预期和要看的问题。保存后不能改，实际数值录入后自动对照。").foregroundStyle(Theme.muted)
        }
        ForEach(previews) { preview in
            let rows = project.compare(preview), items = preview.data?["items"]?.array ?? []
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(preview.text("title")).fontWeight(.semibold)
                    Text(InvestmentLabel.period(preview.data?["period"]) + "　保存于 " + InvestmentLabel.date(preview.at, in: context.zone)).foregroundStyle(Theme.muted)
                    Spacer()
                    InvestmentRecordMenu(context: context, record: preview)
                }
                if let note = preview.data?["note"]?.string { Text(note).textSelection(.enabled) }
                if rows.contains(where: \.late) {
                    Text("这份预期是在录入实际数值之后写的，不能当作事前的判断。").font(.callout).foregroundStyle(Theme.gold)
                }
                ScrollView(.horizontal) {
                    Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 10) {
                        GridRow {
                            ForEach(["指标", "去年同期", "上一期", "公司指引", "我的预期", "实际"], id: \.self) { Text($0).font(.caption).foregroundStyle(Theme.muted) }
                        }
                        ForEach(Array(zip(rows, items).enumerated()), id: \.offset) { _, pair in
                            let (row, item) = pair, metric = project.record("metric", row.metric)
                            GridRow {
                                Text(project.metricName(row.metric)).frame(width: 110, alignment: .leading)
                                cell(row.yearAgo, metric)
                                cell(row.previous, metric)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(guidance(item, metric))
                                    if let place = row.guidance { note("实际" + (["below": "低于指引", "above": "高于指引", "within": "在指引内"][place] ?? ""), strong: place == "below") }
                                }.frame(width: 120, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item["expected"]?.string.map { InvestmentLabel.amount($0, metric) } ?? "—")
                                    if let gap = row.expected { note("实际 " + InvestmentLabel.change(gap.change, gap.ratio, metric)) }
                                }.frame(width: 130, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(InvestmentLabel.known(row.actual, metric)).fontWeight(.semibold)
                                    if context.editable, row.actual.state == "unrecorded" {
                                        Button("录入…") { context.form("observation", preset: ["metric": .text(row.metric), "period": preview.data?["period"] ?? .null]) }.buttonStyle(.link).foregroundStyle(Theme.accent)
                                    }
                                }.frame(width: 120, alignment: .leading)
                            }.font(.callout).monospacedDigit()
                        }
                    }.padding(.bottom, 8)
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    if let question = item["question"]?.string { Text("要看的问题（" + name(item) + "）：" + question).font(.callout).textSelection(.enabled) }
                    if let words = item["guidance"]?.string { Text("公司的说法（" + name(item) + "）：" + words).font(.callout).textSelection(.enabled) }
                }
            }.padding(.vertical, 12)
            Theme.rule.frame(height: 1)
        }
    }

    private func name(_ item: InvestmentValue) -> String { context.project.metricName(item.text("metric")) }

    private func note(_ text: String, strong: Bool = false) -> some View { Text(text).font(.caption).foregroundStyle(strong ? Theme.gold : Theme.muted) }

    private func guidance(_ item: InvestmentValue, _ metric: InvestmentRecord?) -> String {
        switch (item["low"]?.string, item["high"]?.string) {
        case (let low?, let high?): low == high ? InvestmentLabel.amount(low, metric) : low + " 到 " + InvestmentLabel.amount(high, metric)
        case (let low?, nil): "不低于 " + InvestmentLabel.amount(low, metric)
        case (nil, let high?): "不高于 " + InvestmentLabel.amount(high, metric)
        default: "—"
        }
    }

    private func cell(_ known: InvestmentKnown, _ metric: InvestmentRecord?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(InvestmentLabel.known(known, metric))
            if let change = known.change { note("实际 " + InvestmentLabel.change(change, known.ratio, metric)) }
            if let revised = known.revised { note("公司后来更新为 " + InvestmentLabel.amount(revised, metric), strong: true) }
        }.frame(width: 130, alignment: .leading)
    }
}

/// Written once, before the results are known.
struct InvestmentPreviewForm: View {
    let store: InvestmentStore
    let project: String
    private struct Row: Identifiable, Equatable {
        let id = UUID()
        var data: InvestmentValue = ["metric": ""]
    }
    @State private var title = ""
    @State private var period: InvestmentValue = .null
    @State private var date = ""
    @State private var note = ""
    @State private var rows = [Row()]
    @State private var error = ""
    @State private var saving = false
    @State private var key = InvestmentStore.newID("p")
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        if let entry = store.entry(project) {
            InvestmentFrame("写下预期", width: 640, error: error) {
                Text("保存后不能修改，并记下当时项目里的全部数值。写错时可以另存一份，两份都会留下。").foregroundStyle(Theme.muted)
                InvestmentLabelled("标题") { TextField("标题", text: $title, prompt: Text("例如：第三季度财报")).textFieldStyle(.roundedBorder).labelsHidden() }
                InvestmentLabelled("期间") { InvestmentPeriodField(value: $period) }
                InvestmentLabelled("预计发布日期") { InvestmentDateField(label: "预计发布日期", value: $date) }
                ForEach($rows) { $row in
                    let unit = entry.project.record("metric", row.data.text("metric"))?.text("unit") ?? ""
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Picker("指标", selection: text($row, "metric")) {
                                Text("请选择指标").tag("")
                                ForEach(entry.project.current("metric")) { Text(entry.project.label($0) + "（" + $0.text("unit") + "）").tag($0.id) }
                            }.secondaryPicker().labelsHidden()
                            Spacer()
                            if rows.count > 1 { Button("去掉") { rows.removeAll { $0.id == row.id } }.buttonStyle(.link).foregroundStyle(Theme.accent) }
                        }
                        HStack {
                            field("指引下限", $row, "low", unit)
                            field("指引上限", $row, "high", unit)
                            field("我的预期", $row, "expected", unit)
                        }
                        TextField("公司的说法", text: text($row, "guidance"), prompt: Text("公司的说法，例如：毛利率大致持平")).textFieldStyle(.roundedBorder).labelsHidden()
                        TextField("要看的问题", text: text($row, "question"), prompt: Text("要看的问题，例如：降价影响有多大？")).textFieldStyle(.roundedBorder).labelsHidden()
                    }.padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
                }
                Button("再加一个指标") { rows.append(Row()) }.disabled(rows.count >= 30)
                InvestmentLabelled("备注") { TextField("备注", text: $note, prompt: Text("可不填")).textFieldStyle(.roundedBorder).labelsHidden() }
            } actions: {
                Button("保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                    .disabled(saving || !SparkText.hasVisibleText(title))
            }
            .interactiveDismissDisabled()
        }
    }

    private func text(_ row: Binding<Row>, _ key: String) -> Binding<String> {
        Binding(get: { row.wrappedValue.data.text(key) }, set: { row.wrappedValue.data = row.wrappedValue.data.setting(key, .text($0)) })
    }

    private func field(_ label: String, _ row: Binding<Row>, _ key: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label + (unit.isEmpty ? "" : "（\(unit)）")).font(.caption).foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField(label, text: text(row, key), prompt: Text("可不填")).textFieldStyle(.roundedBorder).labelsHidden()
        }
    }

    private func save() {
        let data: InvestmentValue = ["title": .text(title), "period": period, "date": .text(date), "note": .text(note),
                                     "items": .list(rows.map { $0.data.tidied }.filter { !$0.fields.isEmpty })]
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do { try await store.write(project, [.init("preview", key, data.tidied)]); dismiss() }
            catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) }
        }
    }
}

// MARK: Promises and plans

struct InvestmentPromises: View {
    let context: InvestmentContext
    var body: some View {
        let promises = context.project.current("promise").sorted { ($0.text("status") == "open" ? 0 : 1, $0.text("due")) < ($1.text("status") == "open" ? 0 : 1, $1.text("due")) }
        InvestmentHeading("管理层承诺") { if context.editable { Button("记录承诺…") { context.form("promise") } } }
        if promises.isEmpty { Text("记下管理层说过要做到的事，到期后对照结果。").foregroundStyle(Theme.muted) }
        ForEach(promises) { promise in
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(promise.text("topic")).fontWeight(.semibold)
                    InvestmentChip(text: InvestmentLabel.value("promise", promise.text("status")), strong: promise.text("status") == "missed")
                    Spacer()
                    InvestmentRecordMenu(context: context, record: promise)
                }
                Text(promise.text("statement")).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text([promise.data?["speaker"]?.string, promise.data?["due"]?.string.map { "兑现期限 " + $0 }].compactMap { $0 }.joined(separator: "　·　"))
                    .font(.callout).foregroundStyle(Theme.muted)
                if let reason = promise.data?["reason"]?.string { Text("依据：" + reason).font(.callout).textSelection(.enabled) }
                InvestmentEvidenceList(context: context, target: promise)
            }.padding(.vertical, 10)
            Theme.rule.frame(height: 1)
        }
    }
}

struct InvestmentPlan: View {
    let context: InvestmentContext
    var body: some View {
        let project = context.project, rows = project.plan()
        if !rows.isEmpty || project.info.enterprise {
            InvestmentHeading("计划与实际")
            if rows.isEmpty { Text("录入类别为「预测」的数值后，这里会和实际数值对照。").foregroundStyle(Theme.muted) }
            else if project.info.enterprise {
                Text(rows.contains(where: \.approved) ? "标有「批准时」的计划取自最近一次通过的决议，之后改动预测不影响对照。" : "还没有通过的决议，暂时和当前的预测对照。")
                    .font(.callout).foregroundStyle(Theme.muted)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let metric = project.metric(of: row), variance = project.record("variance", row.variance)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(metric.map(project.label) ?? "指标").frame(width: 120, alignment: .leading)
                        Text(InvestmentLabel.period(row.period)).frame(width: 130, alignment: .leading)
                        Text((row.approved ? "批准时 " : "计划 ") + InvestmentLabel.known(row.plan, metric)).frame(width: 150, alignment: .leading)
                        Text("实际 " + InvestmentLabel.known(row.actual, metric)).fontWeight(.medium).frame(width: 150, alignment: .leading)
                        Text(InvestmentLabel.change(row.difference?.change, row.difference?.ratio, metric)).foregroundStyle(Theme.muted)
                        Spacer()
                        if let variance { InvestmentRecordMenu(context: context, record: variance) }
                        else if context.editable, let change = row.difference?.change, change != "0" {
                            Button("说明偏差…") { context.form("variance", preset: ["metric": .text(row.metric), "period": row.period]) }
                        }
                    }.monospacedDigit()
                    if let variance {
                        Text(InvestmentLabel.value("cause", variance.text("cause")) + "：" + variance.text("reason")
                             + (variance.data?["action"]?.string.map { "　措施：" + $0 } ?? "") + (variance.data?["due"]?.string.map { "　期限 " + $0 } ?? ""))
                            .font(.callout).foregroundStyle(Theme.muted).textSelection(.enabled)
                    }
                }.padding(.vertical, 7)
            }
        }
    }
}

// MARK: Valuations

struct InvestmentCalculations: View {
    let context: InvestmentContext
    var body: some View {
        let project = context.project
        InvestmentHeading("测算") { if context.editable { Button("新建测算…") { context.present(.calculation(nil)) } } }
        let items = project.current("calculation").reversed()
        if items.isEmpty { Text("可以算净现值、内部回报率、现金流折现和可比倍数。只用填写或引用的数值，缺一项就说明缺什么，不当作零。").foregroundStyle(Theme.muted) }
        ForEach(Array(items)) { item in
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.text("name")).fontWeight(.semibold)
                    Text([InvestmentLabel.value("method", item.text("method")), item.text("unit"), item.text("currency"),
                          project.record("option", item.text("option"))?.text("name") ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(Theme.muted)
                    Spacer()
                    InvestmentRecordMenu(context: context, record: item)
                }
                if project.isSealed(item) { Text(project.gone + "，用到它的结果不再显示。").foregroundStyle(Theme.muted) }
                else if let result = item.data?["result"] { InvestmentResult(data: item.data ?? .null, result: result) }
                if project.isOutdated(item) || project.isSealed(item) {
                    HStack {
                        Text(project.isSealed(item) ? "可以改用其他数值后重新计算。" : "引用的数值或计算方法后来有变化，上面是当时的结果。").foregroundStyle(Theme.gold)
                        if context.editable {
                            Button("重新计算") {
                                context.run { try await context.store.write(context.entry.id, [.init(item.type, item.id, base: item.rev, item.data.map(InvestmentSchema.sent))]) }
                            }
                        }
                    }.font(.callout)
                }
                if let note = item.data?["note"]?.string { Text(note).font(.callout).textSelection(.enabled) }
            }.padding(.vertical, 12)
            Theme.rule.frame(height: 1)
        }
    }
}

struct InvestmentResult: View {
    let data: InvestmentValue
    let result: InvestmentValue
    var body: some View {
        let cases = result["cases"]?.array ?? [], method = data.text("method"), unit = data.text("unit")
        let keys = InvestmentLabel.resultKeys.filter { key in cases.contains { $0["values"]?[key] != nil } }
        VStack(alignment: .leading, spacing: 8) {
            if !keys.isEmpty {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 7) {
                        if cases.count > 1 {
                            GridRow {
                                Text("")
                                ForEach(Array(cases.enumerated()), id: \.offset) { _, item in Text(item.text("name")).font(.caption).foregroundStyle(Theme.muted) }
                            }
                        }
                        ForEach(keys, id: \.self) { key in
                            GridRow {
                                Text(InvestmentLabel.result(key)).foregroundStyle(Theme.muted)
                                ForEach(Array(cases.enumerated()), id: \.offset) { _, item in
                                    Text(item["values"]?[key].map { InvestmentLabel.shown(key, $0, unit: unit) } ?? "—").monospacedDigit().fontWeight(.medium)
                                }
                            }
                        }
                    }.padding(.bottom, 6)
                }.textSelection(.enabled)
            }
            ForEach(Array(cases.enumerated()), id: \.offset) { _, item in
                ForEach(item.strings("problems"), id: \.self) { problem in
                    Text((cases.count > 1 ? item.text("name") + "：" : "") + InvestmentLabel.problem(problem, method: method)).font(.callout).foregroundStyle(Theme.gold)
                }
            }
            if let share = cases.first?["values"]?["terminalShare"]?.string.flatMap(InvestmentSchema.decimal), share > 75 {
                Text("企业价值的四分之三以上来自终值，结果主要取决于终值的假设。").font(.callout).foregroundStyle(Theme.gold)
            }
            if let table = data["sensitivity"], let grid = result["grid"]?.array, let measure = result["measure"]?.string { sensitivity(table, grid, measure, method) }
            Text(method == "multiple" ? "倍数由你填写，请在备注里写明来源和日期。" : "各年现金流按年末发生计算。结果只反映填写的假设。").font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func sensitivity(_ table: InvestmentValue, _ grid: [InvestmentValue], _ measure: String, _ method: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(InvestmentLabel.result(measure))的敏感性：纵向为\(InvestmentLabel.input(table.text("row"), method: method))，横向为\(InvestmentLabel.input(table.text("column"), method: method))")
                .font(.caption).foregroundStyle(Theme.muted)
            ScrollView(.horizontal) {
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Text("")
                        ForEach(table.strings("columns"), id: \.self) { Text(InvestmentLabel.input(table.text("column"), value: $0)).foregroundStyle(Theme.muted) }
                    }
                    ForEach(Array(zip(table.strings("rows"), grid).enumerated()), id: \.offset) { _, row in
                        GridRow {
                            Text(InvestmentLabel.input(table.text("row"), value: row.0)).foregroundStyle(Theme.muted)
                            ForEach(Array(row.1.array.enumerated()), id: \.offset) { _, cell in
                                Text(cell.string.map { $0.isEmpty ? "不适用" : InvestmentLabel.short($0) } ?? "").fontWeight(.medium)
                            }
                        }
                    }
                }.monospacedDigit().padding(.bottom, 6)
            }
        }
    }
}

/// Fills in one valuation. The result is shown while typing and calculated again when it is stored.
struct InvestmentCalculationForm: View {
    private struct Input: Equatable {
        var value = ""
        var observation = ""
        var note = ""
    }
    private struct Change: Identifiable, Equatable {
        let id = UUID()
        var key = "scale"
        var value = ""
        /// Kept when the change refers to a recorded figure.
        var observation = ""
    }
    private struct Scenario: Identifiable, Equatable {
        let id = UUID()
        var name = ""
        var changes = [Change()]
    }
    private struct Peer: Identifiable, Equatable {
        let id = UUID()
        var name = "", multiple = "", note = ""
    }

    let store: InvestmentStore
    let project: String
    let record: InvestmentRecord?
    @State private var data: InvestmentValue = .null
    @State private var inputs: [String: Input] = [:]
    @State private var years = 5
    @State private var scenarios: [Scenario] = []
    @State private var peers: [Peer] = []
    @State private var sensitive = false
    @State private var row = "rate"
    @State private var rows = ""
    @State private var column = "scale"
    @State private var columns = ""
    @State private var error = ""
    @State private var saving = false
    /// The version this form began with, or the one stored elsewhere that the person has been told about.
    @State private var base = 0
    @State private var key = InvestmentStore.newID("v")
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    private var method: String { data.text("method") }
    private var first: Int { method == "dcf" ? 1 : 0 }
    private var parameters: [String] {
        // A multiple of the equity value never takes net debt off.
        InvestmentSchema.inputs(method: method, terminal: data.text("terminal")).filter { $0 != "debt" || data.text("basis") != "equity" }
    }
    private var flows: [String] { method == "multiple" ? [] : (first...max(first, years)).map { "flow-\($0)" } }

    var body: some View {
        if let entry = store.entry(project) {
            InvestmentFrame(record == nil ? "新建测算" : "修改测算", width: 700, error: error) {
                if data != .null { form(entry) }
            } actions: {
                Button("保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                    .disabled(saving || !SparkText.hasVisibleText(data.text("name")))
            }
            .interactiveDismissDisabled()
            .onAppear(perform: begin)
            .onChange(of: data) { error = "" }
        }
    }

    @ViewBuilder private func form(_ entry: InvestmentStore.Entry) -> some View {
        InvestmentLabelled("方法") {
            Picker("方法", selection: Binding(get: { method }, set: change)) {
                ForEach(InvestmentSchema.choices("calculation", "method"), id: \.self) { Text(InvestmentLabel.value("method", $0)).tag($0) }
            }.secondaryPicker().pickerStyle(.segmented).labelsHidden()
        }
        InvestmentLabelled("名称") { line("名称", "name", method == "cashflow" ? "例如：封装产线" : "例如：云川半导体") }
        HStack {
            InvestmentLabelled("金额单位") { line("金额单位", "unit", "例如：亿元") }
            InvestmentLabelled("币种") { line("币种", "currency", "例如 CNY") }
        }
        if entry.project.info.enterprise, !entry.project.current("option").isEmpty {
            InvestmentLabelled("对应方案") {
                Picker("对应方案", selection: text("option")) {
                    Text("不指定").tag("")
                    ForEach(entry.project.current("option")) { Text($0.text("name")).tag($0.id) }
                }.secondaryPicker().labelsHidden().fixedSize()
            }
        }
        if method == "dcf" {
            InvestmentLabelled("终值") {
                Picker("终值", selection: text("terminal")) {
                    Text("不计终值").tag("")
                    Text("永续增长").tag("growth")
                    Text("退出倍数").tag("multiple")
                }.secondaryPicker().labelsHidden().fixedSize()
            }
        }
        if method == "multiple" { comparable(entry) } else {
            Stepper("预测到第\(years)年", value: $years, in: first...InvestmentAnalysis.lastPeriod).fixedSize()
            Text(method == "cashflow" ? "投入填负数，收回填正数。确实没有现金流的一年填0。" : "填写每年的自由现金流。确实没有的一年填0。").font(.caption).foregroundStyle(Theme.muted)
        }
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            ForEach(flows + parameters.filter { $0 != "scale" }, id: \.self) { key in input(key, entry) }
        }
        if parameters.contains("shares") { Text("份数的单位要和金额对应，例如金额用亿元，份数就用亿份。").font(.caption).foregroundStyle(Theme.muted) }
        if method != "multiple" { variations(entry) } else { scenarioList(entry) }
        InvestmentLabelled("备注") { line("备注", "note", "假设的依据、汇率和日期") }
        Theme.rule.frame(height: 1)
        Text("试算").font(.headline)
        let draft = assembled()
        if (try? InvestmentSchema.validate("calculation", draft.setting("name", "x"))) != nil {
            InvestmentResult(data: draft, result: entry.project.calculate(draft))
        } else { Text("填写的内容还不完整或格式不对，暂时不能试算。").foregroundStyle(Theme.muted) }
    }

    @ViewBuilder private func input(_ key: String, _ entry: InvestmentStore.Entry) -> some View {
        let item = inputs[key] ?? Input()
        let percent = ["rate", "growth"].contains(key)
        GridRow {
            Text(InvestmentLabel.input(key, method: method) + (percent ? "（%）" : key == "multiple" ? "（倍）" : "")).frame(width: 140, alignment: .leading)
            if item.observation.isEmpty {
                TextField(InvestmentLabel.input(key, method: method), text: Binding(get: { item.value }, set: { inputs[key, default: Input()].value = $0 }), prompt: Text(""))
                    .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 150)
            } else {
                Text(entry.project.label("observation:" + item.observation)).font(.callout).frame(width: 220, alignment: .leading)
            }
            if !percent, key != "multiple" {
                if item.observation.isEmpty {
                    Menu("引用数值") {
                        let found = candidates(key, entry.project)
                        if found.isEmpty { Text("没有单位和币种相同的数值") }
                        ForEach(found) { figure in
                            Button(entry.project.label(figure) + "　" + InvestmentLabel.value("kind", figure.text("kind")) + "　"
                                   + InvestmentLabel.figure(figure, metric: entry.project.record("metric", figure.text("metric")))) {
                                inputs[key] = Input(observation: figure.id, note: item.note)
                            }
                        }
                    }.fixedSize()
                } else { Button("改为手工填写") { inputs[key] = Input(note: item.note) }.buttonStyle(.link).foregroundStyle(Theme.accent) }
            } else { Text("") }
            TextField("说明", text: Binding(get: { item.note }, set: { inputs[key, default: Input()].note = $0 }), prompt: Text("说明，可不填"))
                .textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(InvestmentLabel.input(key, method: method) + "的说明")
        }
    }

    private func candidates(_ key: String, _ project: InvestmentProject) -> [InvestmentRecord] {
        project.current("observation").filter { item in
            guard !project.isLocked(item), item.data?["value"] != nil else { return false }
            let metric = project.record("metric", item.text("metric"))
            return key == "shares" || metric?.text("unit") == data.text("unit") && (metric?.text("currency") ?? "") == data.text("currency")
        }.sorted { ($0.data?["period"]?.text("end") ?? "") > ($1.data?["period"]?.text("end") ?? "") }
    }

    @ViewBuilder private func comparable(_ entry: InvestmentStore.Entry) -> some View {
        InvestmentLabelled("倍数的口径") {
            Picker("倍数的口径", selection: Binding(get: { data.text("basis") }, set: { data = data.setting("basis", .text($0)); dropUnused() })) {
                Text("扣除净负债后价值的倍数，例如价格与净利润、净资产之比").tag("equity")
                Text("企业价值倍数，例如 EV/EBITDA").tag("enterprise")
            }.secondaryPicker().labelsHidden().fixedSize()
        }
        InvestmentLabelled("可比公司") {
            ForEach($peers) { $peer in
                HStack {
                    TextField("公司", text: $peer.name, prompt: Text("公司")).textFieldStyle(.roundedBorder).labelsHidden()
                    TextField("倍数", text: $peer.multiple, prompt: Text("倍数")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 80)
                    TextField("来源和日期", text: $peer.note, prompt: Text("来源和日期")).textFieldStyle(.roundedBorder).labelsHidden()
                    Button("去掉") { peers.removeAll { $0.id == peer.id } }.buttonStyle(.link).foregroundStyle(Theme.accent).disabled(peers.count < 2)
                }
            }
            Button("再加一家") { peers.append(Peer()) }.disabled(peers.count >= 20)
        }
    }

    @ViewBuilder private func scenarioList(_ entry: InvestmentStore.Entry) -> some View {
        InvestmentLabelled("情景") {
            Text("以上面的数值为基准，每个情景只写改动的部分。").font(.caption).foregroundStyle(Theme.muted)
            ForEach($scenarios) { $scenario in
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        TextField("情景名称", text: $scenario.name, prompt: Text("例如：审慎")).textFieldStyle(.roundedBorder).labelsHidden()
                        Button("去掉") { scenarios.removeAll { $0.id == scenario.id } }.buttonStyle(.link).foregroundStyle(Theme.accent)
                    }
                    ForEach($scenario.changes) { $change in
                        HStack {
                            keyPicker("改动的项目", $change.key)
                            if change.observation.isEmpty {
                                TextField("改为", text: $change.value, prompt: Text(change.key == "scale" ? "例如85，表示八五折" : "改为")).textFieldStyle(.roundedBorder).labelsHidden()
                            } else { Text(entry.project.label("observation:" + change.observation)).font(.callout) }
                            Button("去掉") { scenario.changes.removeAll { $0.id == change.id } }.buttonStyle(.link).foregroundStyle(Theme.accent).disabled(scenario.changes.count < 2)
                        }
                    }
                    Button("再改一项") { scenario.changes.append(Change(key: parameters.first ?? "base")) }.buttonStyle(.link).foregroundStyle(Theme.accent)
                }.padding(10).background(Theme.soft, in: .rect(cornerRadius: 8))
            }
            Button("新增情景") { scenarios.append(Scenario(changes: [Change(key: method == "multiple" ? "base" : "scale")])) }.disabled(scenarios.count >= 5)
        }
    }

    @ViewBuilder private func variations(_ entry: InvestmentStore.Entry) -> some View {
        scenarioList(entry)
        Toggle("计算敏感性", isOn: $sensitive)
        if sensitive {
            HStack { keyPicker("纵向", $row); TextField("纵向取值", text: $rows, prompt: Text("例如8, 10, 12")).textFieldStyle(.roundedBorder).labelsHidden() }
            HStack { keyPicker("横向", $column); TextField("横向取值", text: $columns, prompt: Text("例如80, 100, 120")).textFieldStyle(.roundedBorder).labelsHidden() }
            Text("每个方向最多7个取值，用逗号隔开。现金流系数100表示不变。").font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func keyPicker(_ label: String, _ value: Binding<String>) -> some View {
        Picker(label, selection: value) {
            ForEach(parameters + flows, id: \.self) { Text(InvestmentLabel.input($0, method: method) + (["rate", "growth", "scale"].contains($0) ? "（%）" : "")).tag($0) }
        }.secondaryPicker().labelsHidden().fixedSize().accessibilityLabel(label)
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { data.text(key) }, set: { data = data.setting(key, $0.isEmpty ? nil : .text($0)) })
    }

    private func line(_ label: String, _ key: String, _ hint: String) -> some View {
        TextField(label, text: text(key), prompt: Text(hint)).textFieldStyle(.roundedBorder).labelsHidden()
    }

    private func change(_ method: String) {
        data = data.setting("method", .text(method)).setting("terminal", method == "dcf" ? "growth" : nil).setting("basis", method == "multiple" ? "equity" : nil)
        if method == "multiple", peers.isEmpty { peers = [Peer(), Peer()] }
        dropUnused()
    }

    /// A scenario can only change what the form still asks for.
    private func dropUnused() {
        for index in scenarios.indices {
            for change in scenarios[index].changes.indices where !(parameters + flows).contains(scenarios[index].changes[change].key) {
                scenarios[index].changes[change] = Change(key: parameters.last ?? "base")
            }
        }
    }

    private func begin() {
        guard data == .null, let entry = store.entry(project) else { return }
        base = record?.rev ?? 0
        guard let old = record?.data.map(InvestmentSchema.sent) else {
            let currency = entry.project.info.data["subjects"]?.array.first?.text("currency") ?? ""
            data = InvestmentValue.object(["name": "", "method": .text(entry.project.info.enterprise ? "cashflow" : "dcf"), "unit": "亿元"])
                .setting("currency", currency.isEmpty ? nil : .text(currency))
            change(method)
            return
        }
        data = old
        func input(_ item: InvestmentValue) -> Input { Input(value: item.text("value"), observation: item.text("observation"), note: item.text("note")) }
        let given = old["inputs"]?.array ?? []
        inputs = Dictionary(given.map { ($0.text("key"), input($0)) }, uniquingKeysWith: { a, _ in a })
        years = given.compactMap { InvestmentAnalysis.flowNumber($0.text("key")) }.max() ?? years
        scenarios = (old["scenarios"]?.array ?? []).map { item in
            Scenario(name: item.text("name"), changes: (item["changes"]?.array ?? []).map { Change(key: $0.text("key"), value: $0.text("value"), observation: $0.text("observation")) })
        }
        peers = (old["peers"]?.array ?? []).map { Peer(name: $0.text("name"), multiple: $0.text("multiple"), note: $0.text("note")) }
        if let table = old["sensitivity"] {
            sensitive = true
            (row, column) = (table.text("row"), table.text("column"))
            (rows, columns) = (table.strings("rows").joined(separator: ", "), table.strings("columns").joined(separator: ", "))
        }
    }

    private func assembled() -> InvestmentValue {
        func entry(_ key: String, _ item: Input) -> InvestmentValue {
            InvestmentValue.object(["key": .text(key), "value": .text(item.observation.isEmpty ? item.value : ""), "observation": .text(item.observation), "note": .text(item.note)]).tidied
        }
        func numbers(_ text: String) -> InvestmentValue {
            .list(text.split { ",，、 ".contains($0) }.map { .text(String($0)) })
        }
        // A year left empty is stored without a value, so the result can name it.
        let shown = flows + parameters.filter { $0 != "scale" || inputs["scale"] != nil }
        var result = data.setting("inputs", .list(shown.filter { flows.contains($0) || inputs[$0] != nil }.map { entry($0, inputs[$0] ?? Input()) }))
        result = result.setting("scenarios", scenarios.isEmpty ? nil : .list(scenarios.map { item in
            ["name": .text(item.name), "changes": .list(item.changes.map { entry($0.key, Input(value: $0.value, observation: $0.observation)) })]
        }))
        result = result.setting("peers", method == "multiple" ? .list(peers.map {
            InvestmentValue.object(["name": .text($0.name), "multiple": .text($0.multiple), "note": .text($0.note)]).tidied
        }) : nil)
        result = result.setting("sensitivity", sensitive && method != "multiple"
            ? ["row": .text(row), "rows": numbers(rows), "column": .text(column), "columns": numbers(columns)] : nil)
        return result
    }

    private func save() {
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do { try await store.write(project, [.init("calculation", record?.id ?? key, base: base, assembled())]); dismiss() }
            catch {
                self.error = InvestmentMessage.text(error, store.entry(project)?.project)
                guard (error as? InvestmentProblem)?.reason == "revision_conflict" else { return }
                await store.load(open: project)
                guard let entry = store.entry(project), let other = entry.project.versions("calculation", record?.id ?? key).last, other.rev != base else { return }
                base = other.rev
                self.error = "这份测算已在别处改过（" + entry.name(other.author) + "，" + InvestmentLabel.date(other.at, in: entry.project.info.zone) + "）：\n"
                    + InvestmentHistory.differences(other, record, in: entry).joined(separator: "\n") + "\n再次保存会以你的内容为准，对方那一版仍留在历史里。"
            }
        }
    }
}
