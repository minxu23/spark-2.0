import SparkCore
import SwiftUI

extension InvestmentWorth {
    /// 「未收回 1,200 CNY（2026-09-30，最近一轮价格）」
    var remaining: String? {
        latest.map { "未收回 " + InvestmentLabel.money($0.value) + " " + $0.currency + "（" + $0.date + "，" + InvestmentLabel.value("valuation", $0.method) + "）" }
    }

    /// Each currency for itself.
    var received: String? {
        proceeds.isEmpty ? nil : "已收回 " + totals.map { InvestmentLabel.money($0.amount) + " " + $0.currency }.joined(separator: "，")
    }

    /// What a valuation says next to the one before it.
    func compared(_ item: InvestmentValuation) -> String? {
        switch comparison(item.id) {
        case .first: nil
        case .method: "换了估价方法，不比较"
        case .currency: "和上一次的币种不同，不比较"
        case .difference(let value, let day):
            "比 \(day) " + (value == 0 ? "没有变化" : (value > 0 ? "多 " : "少 ") + InvestmentLabel.money(abs(value)) + " " + item.currency)
        }
    }
}

/// Below a holding. The two amounts stand apart, since adding them up would hide what is only an estimate.
struct InvestmentWorthLines: View {
    let worth: InvestmentWorth
    var today = InvestmentClock.day(InvestmentStore.today, in: .current)

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            if let remaining = worth.remaining {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(remaining)
                    if let latest = worth.latest, InvestmentWorth.isOld(latest, on: today) { InvestmentChip(text: "较旧", strong: true).help("最近一次估价已经超过 90 天") }
                }
            }
            if let received = worth.received { Text(received) }
            Spacer(minLength: 0)
        }.font(.callout).foregroundStyle(Theme.muted).monospacedDigit()
    }
}

/// Valuations of one holding and the cash it returned.
struct InvestmentWorthSheet: View {
    enum Draft: Equatable {
        case valuation(InvestmentValuation), proceeds(InvestmentProceeds)
    }

    private struct Removal {
        let name: String
        let remove: (inout InvestmentWorth) -> Void
    }

    let store: InvestmentStore
    let holding: InvestmentHolding
    @State private var library: InvestmentStore.Library?
    @State var draft: Draft?
    /// What the editor started with.
    @State private var opened: Draft?
    @State private var error = ""
    @State private var saving = false
    @State private var removing: Removal?
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs
    private var today: String { InvestmentClock.day(InvestmentStore.today, in: .current) }

    init(store: InvestmentStore, holding: InvestmentHolding, draft: Draft? = nil) {
        self.store = store
        self.holding = holding
        _library = State(initialValue: store.library)
        _draft = State(initialValue: draft)
        _opened = State(initialValue: draft)
    }

    var body: some View {
        let worth = store.library == library ? store.worth[holding.id] ?? .init() : .init()
        InvestmentFrame(title(worth), width: 640, error: error, cancels: false) {
            switch draft {
            case .valuation(let item): fields(item)
            case .proceeds(let item): fields(item)
            case nil: list(worth)
            }
        } actions: {
            if draft != nil {
                Button("取消", role: .cancel) { open(nil) }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control).disabled(saving)
            } else { Button("关闭", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving) }
        }
        .interactiveDismissDisabled(draft != nil)
        .keepsUnsaved("没有保存的估价记录", when: draft != opened)
        .onChange(of: draft) { error = "" }
        .confirmationDialog("删除这条记录？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("删除", role: .destructive) { change(item.remove) }
            Button("取消", role: .cancel) {}
        } message: { item in Text("将删除「\(item.name)」，删除后不能恢复。") }
    }

    private func title(_ worth: InvestmentWorth) -> String {
        switch draft {
        case .valuation(let item): holding.name + "：" + (worth.valuations.contains { $0.id == item.id } ? "修改估价" : "新增估价")
        case .proceeds(let item): holding.name + "：" + (worth.proceeds.contains { $0.id == item.id } ? "修改收回的现金" : "新增收回的现金")
        case nil: holding.name
        }
    }

    @ViewBuilder private func list(_ worth: InvestmentWorth) -> some View {
        Text("只保存在这台 Mac 的资料库里，不会发送给任何服务或模型。不计入资产的合计、占比和增减。").font(.callout).foregroundStyle(Theme.muted)
        if !worth.isEmpty { InvestmentWorthLines(worth: worth, today: today) }
        InvestmentHeading("估价") {
            Button("新增估价…") { open(.valuation(.init(id: InvestmentStore.newID("v"), date: today, value: "", currency: holding.currency, method: worth.latest?.method ?? "market"))) }
        }
        if worth.valuations.isEmpty { Text("还没有估价。填写这项资产整体值多少，以及是怎么估出来的。").foregroundStyle(Theme.muted) }
        ForEach(worth.ordered) { item in
            row(item.date, InvestmentLabel.money(item.value) + " " + item.currency, [InvestmentLabel.value("valuation", item.method), item.source],
                [worth.compared(item), item.note], edit: .valuation(item)) { $0.valuations.removeAll { $0.id == item.id } }
        }
        InvestmentHeading("收回的现金") {
            Button("新增收回…") { open(.proceeds(.init(id: InvestmentStore.newID("c"), date: today, amount: "", currency: holding.currency))) }
        }
        if worth.proceeds.isEmpty { Text("还没有收回现金的记录。").foregroundStyle(Theme.muted) }
        ForEach(worth.returned) { item in
            row(item.date, InvestmentLabel.money(item.amount) + " " + item.currency, [item.note], [], edit: .proceeds(item)) { $0.proceeds.removeAll { $0.id == item.id } }
        }
    }

    private func open(_ next: Draft?) { (draft, opened) = (next, next) }

    @ViewBuilder private func row(_ date: String, _ amount: String, _ facts: [String], _ notes: [String?], edit: Draft,
                                  remove: @escaping (inout InvestmentWorth) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(date)
                Text(amount).fontWeight(.medium).textSelection(.enabled)
                Text(facts.filter { !$0.isEmpty }.joined(separator: "　·　")).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                Menu("更多", systemImage: "ellipsis") {
                    Button("修改…") { open(edit) }
                    Button("删除…", role: .destructive) { removing = .init(name: date + "　" + amount, remove: remove) }
                }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(nil).disabled(saving)
                    .accessibilityLabel("更多：" + date + " " + amount)
            }.monospacedDigit()
            ForEach(Array(notes.compactMap { $0 }.filter { !$0.isEmpty }.enumerated()), id: \.offset) { _, note in
                Text(note).font(.callout).foregroundStyle(Theme.muted).textSelection(.enabled)
            }
        }.fixedSize(horizontal: false, vertical: true)
        Theme.rule.frame(height: 1)
    }

    // MARK: Editing

    private func field(_ label: String, _ text: String, _ prompt: String, _ set: @escaping (String) -> Void) -> some View {
        InvestmentLabelled(label) { TextField(label, text: Binding(get: { text }, set: set), prompt: Text(prompt)).textFieldStyle(.roundedBorder).labelsHidden() }
    }

    private func day(_ date: String, _ set: @escaping (String) -> Void) -> some View {
        InvestmentLabelled("日期") { InvestmentDateField(label: "日期", value: Binding(get: { date }, set: set), required: true) }
    }

    private func edit(_ key: WritableKeyPath<InvestmentValuation, String>, _ text: String) {
        guard case .valuation(var item) = draft else { return }
        item[keyPath: key] = text
        draft = .valuation(item)
    }

    private func edit(_ key: WritableKeyPath<InvestmentProceeds, String>, _ text: String) {
        guard case .proceeds(var item) = draft else { return }
        item[keyPath: key] = text
        draft = .proceeds(item)
    }

    @ViewBuilder private func fields(_ item: InvestmentValuation) -> some View {
        HStack(alignment: .top) {
            day(item.date) { day in edit(\InvestmentValuation.date, day) }
            field("总价值（\(item.currency)）", item.value, "整项资产值多少，只填数字") { text in edit(\InvestmentValuation.value, text) }
        }
        InvestmentLabelled("方法") {
            Picker("方法", selection: Binding(get: { item.method }, set: { method in edit(\InvestmentValuation.method, method) })) {
                ForEach(InvestmentValuation.methods + (InvestmentValuation.methods.contains(item.method) ? [] : [item.method]), id: \.self) { Text(InvestmentLabel.value("valuation", $0)).tag($0) }
            }.secondaryPicker().labelsHidden().fixedSize()
        }
        field("来源", item.source, "可不填，例如：第三方评估报告") { text in edit(\InvestmentValuation.source, text) }
        field("备注", item.note, "可不填") { text in edit(\InvestmentValuation.note, text) }
    }

    @ViewBuilder private func fields(_ item: InvestmentProceeds) -> some View {
        HStack(alignment: .top) {
            day(item.date) { day in edit(\InvestmentProceeds.date, day) }
            field("金额（\(item.currency)）", item.amount, "只填数字") { text in edit(\InvestmentProceeds.amount, text) }
        }
        field("说明", item.note, "可不填，例如：收回部分投入") { text in edit(\InvestmentProceeds.note, text) }
    }

    /// What is saved, or the name of the field that can't be.
    static func cleaned(_ draft: Draft, on today: String) -> (draft: Draft, problem: String?) {
        func trim(_ text: String) -> String { SparkText.trimECMAScriptWhitespace(text) }
        switch draft {
        case .valuation(var item):
            (item.value, item.source, item.note) = (InvestmentLabel.digits(item.value), trim(item.source), trim(item.note))
            return (.valuation(item), InvestmentWorth.problem(item, on: today))
        case .proceeds(var item):
            (item.amount, item.note) = (InvestmentLabel.digits(item.amount), trim(item.note))
            return (.proceeds(item), InvestmentWorth.problem(item, on: today))
        }
    }

    private func change(_ body: @escaping (inout InvestmentWorth) -> Void, then done: @escaping () -> Void = {}) {
        var next = store.worth[holding.id] ?? .init()
        body(&next)
        (saving, error) = (true, "")
        Task {
            defer { saving = false }
            do { try await store.save(next, of: holding.id, in: library); done() } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let draft else { return }
        let (item, problem) = Self.cleaned(draft, on: today)
        if let problem {
            error = "「\(problem)」没有填写或格式不正确。" + (problem == "日期" ? "日期不能晚于今天。" : "只填大于或等于 0 的数字。")
            return
        }
        change({ worth in
            switch item {
            case .valuation(let item):
                if let index = worth.valuations.firstIndex(where: { $0.id == item.id }) { worth.valuations[index] = item } else { worth.valuations.append(item) }
            case .proceeds(let item):
                if let index = worth.proceeds.firstIndex(where: { $0.id == item.id }) { worth.proceeds[index] = item } else { worth.proceeds.append(item) }
            }
        }, then: { open(nil) })
    }
}
