import SparkCore
import SwiftUI

/// What is due and what earlier decisions taught, across all projects. Research need not be about securities, so holdings come last.
struct InvestmentPortfolioPage: View {
    /// Can't be the id of a project, which starts with a name or a workspace.
    static let route = "#portfolio"
    let workspace: Workspace
    @State private var editing: InvestmentHolding?
    @State private var settings = false
    @State private var removing: InvestmentHolding?
    @State private var valuing: InvestmentHolding?
    /// Where the holding that is about to be deleted was shown.
    @State private var library: InvestmentStore.Library?
    @State private var lessons: [InvestmentStore.Lesson]?
    @State private var passed: [InvestmentStore.Passed] = []
    @State private var missing: [String] = []
    @State private var error = ""
    @Environment(ReaderPreferences.self) private var prefs
    private var store: InvestmentStore { workspace.research }

    var body: some View {
        let portfolio = store.portfolio, exposure = portfolio.exposure()
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("组合与复盘").font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if store.active.contains(where: \.editable) { Button("从文件夹导入材料…") { store.intaking = true } }
                }.padding(.bottom, 14)
                if !error.isEmpty { InvestmentNotice(text: error, warning: true) }
                events(portfolio)
                InvestmentFundingSection(workspace: workspace)
                review
                holdings(portfolio, exposure)
                if !portfolio.holdings.isEmpty {
                    concentration(exposure)
                    results(portfolio)
                }
            }
            .padding(.horizontal, 44).padding(.vertical, 32)
            .frame(maxWidth: 980, alignment: .leading).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("investment.portfolio")
        // Again after a scan. The file on this Mac doesn't wait for a service.
        .task(id: store.libraryTurn) { await store.loadPortfolio() }
        .task {
            await store.reloadIfOld()
            (lessons, passed, missing) = await store.lessons()
        }
        .confirmationDialog("删除这项资产记录？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("删除「" + item.name + "」", role: .destructive) { remove(item) }
            Button("取消", role: .cancel) {}
        } message: { item in Text((store.worth[item.id] == nil ? "" : "它的估价记录和收回的现金记录会一起删除。") + "删除后不能在 Spark 里恢复。") }
        .sheet(item: $editing) { item in InvestmentHoldingForm(store: store, holding: item) }
        .sheet(item: $valuing) { item in InvestmentWorthSheet(store: store, holding: item) }
        .sheet(isPresented: $settings) { InvestmentPortfolioForm(store: store) }
    }

    // MARK: Holdings

    @ViewBuilder private func holdings(_ portfolio: InvestmentPortfolio, _ exposure: InvestmentPortfolio.Exposure) -> some View {
        InvestmentHeading("资产记录（选填）") {
            if store.hasLibrary && store.portfolioLoaded && store.portfolioProblem.isEmpty {
                if !portfolio.holdings.isEmpty { Button("币种与参照…") { settings = true } }
                Button("新增资产…") { editing = .init(id: InvestmentStore.newID("h"), name: "", currency: portfolio.base, quantity: "", cost: "") }
            }
        }
        if !store.hasLibrary { Text("请先打开本机资料库。资产记录只保存在本机。").foregroundStyle(Theme.muted) }
        else if !store.portfolioProblem.isEmpty { InvestmentNotice(text: store.portfolioProblem, warning: true) }
        else if !store.portfolioLoaded { ProgressView().controlSize(.small) }
        else if portfolio.holdings.isEmpty { Text("研究涉及你持有的资产时，可以在这里记录，查看占比和集中度。只保存在这台 Mac 的资料库里，不会发送给任何服务或模型。").foregroundStyle(Theme.muted) }
        else {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text(money(exposure.total) + " " + portfolio.base).font(.system(size: 22, weight: .semibold)).monospacedDigit()
                if let gain = exposure.gain, let change = exposure.change {
                    Text((exposure.unpriced > 0 ? "有价格的部分 " : "") + signed(gain) + "（" + signed(change) + "%）").monospacedDigit()
                }
                if let change = exposure.change, let index = InvestmentSchema.decimal(portfolio.benchmarkChange) {
                    Text((portfolio.benchmark.isEmpty ? "参照" : portfolio.benchmark) + " " + signed(index) + "%，相差 " + signed(change - index) + " 个百分点").foregroundStyle(Theme.muted).monospacedDigit()
                }
            }.padding(.bottom, 8)
            if exposure.unpriced > 0 { Text("\(exposure.unpriced) 项没有填写最新价格，按成本计入，不计算增减。").font(.callout).foregroundStyle(Theme.gold) }
            if !exposure.excluded.isEmpty {
                Text(exposure.excluded.map(\.holding.name).joined(separator: "、") + "没有折算汇率，没有计入合计。请在「币种与参照」里填写。").font(.callout).foregroundStyle(Theme.gold)
            }
            if !store.worthProblem.isEmpty { InvestmentNotice(text: store.worthProblem, warning: true) }
            ForEach(exposure.rows) { row in line(row, portfolio) }
            let rates = [portfolio.ratesSource, portfolio.ratesDate].filter { !$0.isEmpty }.joined(separator: "，")
            Text("价格和汇率由你填写，不会自动更新。" + (portfolio.rates.isEmpty ? "" : rates.isEmpty ? "汇率没有注明来源和日期。" : "汇率：" + rates + "。") + "每项资产的「更多」里可以记录整体估价和收回的现金，它们不计入合计、占比和增减。").font(.caption).foregroundStyle(Theme.muted).padding(.top, 8)
        }
    }

    private func line(_ row: InvestmentPortfolio.Row, _ portfolio: InvestmentPortfolio) -> some View {
        let item = row.holding, linked = store.entry(item.project)
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text([item.name, item.code].filter { !$0.isEmpty }.joined(separator: "　")).fontWeight(.medium)
                    Text("\(item.quantity) × " + (item.price.isEmpty ? "成本 " + item.cost : item.price) + " " + item.currency + (item.priced.isEmpty ? "" : "　·　" + item.priced))
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                if let linked { Button(linked.project.info.name) { workspace.open(project: linked.id) }.buttonStyle(.link).lineLimit(1).foregroundStyle(Theme.accent) }
                Spacer()
                if let gain = row.gain { Text(signed(gain)).foregroundStyle(Theme.muted) }
                Text(row.amount.map(money) ?? "没有汇率").fontWeight(.medium)
                Text(row.share.map { percent($0) } ?? "—").frame(width: 58, alignment: .trailing)
                Menu("更多", systemImage: "ellipsis") {
                    Button("修改…") { editing = item }
                    if store.worthProblem.isEmpty { Button("估价与收回的现金…") { valuing = item } }
                    Button("删除…", role: .destructive) { (removing, library) = (item, store.library) }
                }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(nil).accessibilityLabel("更多：" + item.name)
            }.monospacedDigit().padding(.vertical, 9)
            if let worth = store.worth[item.id] { InvestmentWorthLines(worth: worth).padding(.bottom, 9) }
            Theme.rule.frame(height: 1)
        }
    }

    private func remove(_ item: InvestmentHolding) {
        error = ""
        Task { [library] in do { try await store.remove(item, in: library) } catch { self.error = error.localizedDescription } }
    }

    @ViewBuilder private func concentration(_ exposure: InvestmentPortfolio.Exposure) -> some View {
        InvestmentHeading("集中度")
        HStack(alignment: .top, spacing: 28) {
            groups("公司", exposure.companies)
            groups("行业", exposure.industries)
            groups("共同风险", exposure.factors)
        }
        if exposure.factors.isEmpty { Text("在资产里填写共同的风险，例如「美元利率」，可以看到几项资产是不是受同一件事影响。").font(.callout).foregroundStyle(Theme.muted).padding(.top, 8) }
        else { Text("一项资产可以有几种共同风险，所以这一列相加会超过 100%。").font(.caption).foregroundStyle(Theme.muted).padding(.top, 8) }
    }

    private func groups(_ title: String, _ items: [InvestmentPortfolio.Group]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if items.isEmpty { Text("尚未记录").foregroundStyle(Theme.muted) }
            ForEach(items.prefix(8)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(item.name).lineLimit(1); Spacer(); Text(percent(item.share)).monospacedDigit() }
                    ProgressView(value: min(max(NSDecimalNumber(decimal: item.share).doubleValue, 0), 100), total: 100).tint(prefs.accent).accessibilityHidden(true)
                }
            }
            if items.count > 8 { Text("另有 \(items.count - 8) 项").foregroundStyle(Theme.muted) }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Projects

    /// A good result doesn't prove the judgement right, so the three stand apart.
    @ViewBuilder private func results(_ portfolio: InvestmentPortfolio) -> some View {
        let linked = store.entries.filter { entry in entry.loaded && portfolio.holdings.contains { $0.project == entry.id } }
        if !linked.isEmpty {
            InvestmentHeading("关联项目的判断、行动和结果")
            ForEach(linked) { entry in
                let decisions = entry.project.current("decision")
                VStack(alignment: .leading, spacing: 8) {
                    Button(entry.project.info.name) { workspace.open(project: entry.id) }.buttonStyle(.link).fontWeight(.semibold).foregroundStyle(Theme.accent)
                    HStack(alignment: .top, spacing: 22) {
                        column("判断", entry.project.current("thesis").filter { $0.text("status") != "retired" }.suffix(3).map {
                            "「" + InvestmentLabel.value("status", $0.text("status")) + "」" + $0.text("statement")
                        })
                        column("行动", decisions.filter { ["diary", "resolution"].contains($0.text("kind")) }.suffix(3).map { item in
                            InvestmentClock.day(item.at, in: entry.project.info.zone) + "　"
                                + (item.data?["action"]?.string.map { InvestmentLabel.value("action", $0) } ?? InvestmentLabel.value("conclusion", item.text("conclusion")))
                        })
                        column("结果", decisions.filter { $0.text("kind") == "outcome" }.suffix(3).map { ([$0.text("reason")] + $0.lookedBack(next: false)).joined(separator: "\n") })
                    }
                }.padding(.vertical, 10)
                Theme.rule.frame(height: 1)
            }
        }
    }

    private func column(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(Theme.muted)
            if lines.isEmpty { Text("尚未记录").foregroundStyle(Theme.muted) }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in Text(line).lineLimit(4).fixedSize(horizontal: false, vertical: true) }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func events(_ portfolio: InvestmentPortfolio) -> some View {
        let held = Set(portfolio.holdings.map(\.project))
        let items = store.active.filter(\.loaded).flatMap { entry -> [(id: String, entry: InvestmentStore.Entry, due: InvestmentProject.Due, late: Bool)] in
            let day = InvestmentClock.day(InvestmentStore.today, in: entry.project.info.zone)
            return entry.project.due(on: day, viewer: entry.me).map { (entry.id + $0.id, entry, $0, true) }
                + entry.project.upcoming(after: day).map { (entry.id + $0.id, entry, $0, false) }
        }.sorted { ($0.due.date, $0.id) < ($1.due.date, $1.id) }
        InvestmentHeading("所有项目的日程")
        if store.entries.isEmpty {
            Text("还没有研究项目。新建后，各个项目的日程和复盘会汇总在这里。").foregroundStyle(Theme.muted)
            if store.hasLibrary { Button("新建研究项目…") { store.creating = true }.padding(.top, 8) }
        } else if items.isEmpty { Text("没有到期或即将发生的事项。").foregroundStyle(Theme.muted) }
        ForEach(items.prefix(20), id: \.id) { item in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(item.due.date).monospacedDigit().foregroundStyle(item.late ? Theme.gold : Theme.ink)
                Button(item.entry.project.info.name) { workspace.open(project: item.entry.id) }.buttonStyle(.link).lineLimit(1).foregroundStyle(Theme.accent)
                if held.contains(item.entry.id) { InvestmentChip(text: "有资产记录") }
                Text(InvestmentLabel.type(item.due.record.type)).foregroundStyle(Theme.muted)
                Text(item.entry.project.label(item.due.record)).lineLimit(1)
                if item.late, item.entry.project.isReady(item.due) { InvestmentChip(text: "条件已满足") }
                Spacer(minLength: 0)
            }.padding(.vertical, 6)
        }
        if items.count > 20 { Text("另有 \(items.count - 20) 项，可以在各个项目的日历里查看。").foregroundStyle(Theme.muted) }
    }

    @ViewBuilder private var review: some View {
        InvestmentHeading("跨项目复盘")
        if let lessons {
            if !missing.isEmpty { Text("没有读到 " + missing.joined(separator: "、") + " 上的项目，下面可能不完整。").font(.callout).foregroundStyle(Theme.gold).padding(.bottom, 6) }
            if !passed.isEmpty { InvestmentPassedList(items: passed) { workspace.open(project: $0) } }
            if lessons.isEmpty { Text("在项目里记录决策的结果，或说明预算和实际的偏差，这里会按原因归在一起。").foregroundStyle(Theme.muted) }
            ForEach(InvestmentSchema.choices("decision", "cause") + [""], id: \.self) { cause in
                let items = lessons.filter { $0.cause == cause }
                if !items.isEmpty {
                    Text((cause.isEmpty ? "没有写明原因" : InvestmentLabel.value("cause", cause)) + "　\(items.count)").font(.system(size: 13, weight: .semibold)).padding(.top, 10)
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Button(item.name) { workspace.open(project: item.project) }.buttonStyle(.link).foregroundStyle(Theme.accent)
                                Text(InvestmentClock.day(item.record.at, in: item.zone)).font(.caption).foregroundStyle(Theme.muted)
                            }
                            if !item.about.isEmpty { Text("当时：" + item.about).foregroundStyle(Theme.muted).lineLimit(3) }
                            Text(item.record.text("reason")).textSelection(.enabled)
                            if let lesson = item.record.data?["lesson"]?.string { Text("经验：" + lesson).fontWeight(.medium).textSelection(.enabled) }
                            ForEach(Array(item.corrections.enumerated()), id: \.offset) { _, text in Text("后来更正：" + text).textSelection(.enabled) }
                        }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                        Theme.rule.frame(height: 1)
                    }
                }
            }
        } else { ProgressView().controlSize(.small) }
    }

    // MARK: Numbers

    /// Written the same way on every Mac, as the other figures of a project are.
    private static let plain = Decimal.FormatStyle(locale: Locale(identifier: "en_US")).grouping(.automatic)
    private func money(_ value: Decimal) -> String { value.formatted(Self.plain.precision(.fractionLength(0...2))) }
    private func signed(_ value: Decimal) -> String { value.formatted(Self.plain.precision(.fractionLength(0...2)).sign(strategy: .always(includingZero: false))) }
    private func percent(_ value: Decimal) -> String { value.formatted(Self.plain.precision(.fractionLength(1))) + "%" }
}

struct InvestmentHoldingForm: View {
    let store: InvestmentStore
    @State var holding: InvestmentHolding
    @State private var library: InvestmentStore.Library?
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        InvestmentFrame(holding.name.isEmpty ? "新增资产" : holding.name, error: error) {
            field("名称", $holding.name, "例如：云川半导体")
            HStack(alignment: .top) { field("代码", $holding.code, "可不填"); field("市场", $holding.market, "可不填"); field("币种", $holding.currency, "CNY") }
            HStack(alignment: .top) { field("数量", $holding.quantity, "只填数字"); field("每单位成本", $holding.cost, "只填数字") }
            HStack(alignment: .top) {
                field("最新价格", $holding.price, "可不填")
                InvestmentLabelled("价格日期") { InvestmentDateField(label: "价格日期", value: $holding.priced) }
            }
            field("公司", $holding.issuer, "几项资产属于同一家公司时，都填同一个名称，会合并计算")
            field("行业", $holding.industry, "例如：半导体")
            field("共同风险", Binding(get: { holding.factors.joined(separator: "、") }, set: { holding.factors = $0.components(separatedBy: CharacterSet(charactersIn: "、，,")) }), "用顿号隔开，例如：美元利率、消费电子需求")
            InvestmentLabelled("研究项目") {
                Picker("研究项目", selection: $holding.project) {
                    Text("不关联").tag("")
                    ForEach(store.entries.filter { !$0.project.info.competition || $0.id == holding.project }) { Text($0.project.info.name).tag($0.id) }
                    if !holding.project.isEmpty, store.entry(holding.project) == nil { Text("现在读不到的项目").tag(holding.project) }
                }.secondaryPicker().labelsHidden()
            }
        } actions: {
            Button("保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control).disabled(saving)
        }.interactiveDismissDisabled().onAppear { if library == nil { library = store.library } }
    }

    private func field(_ label: String, _ text: Binding<String>, _ prompt: String) -> some View {
        InvestmentLabelled(label) { TextField(label, text: text, prompt: Text(prompt)).textFieldStyle(.roundedBorder).labelsHidden() }
    }

    private func save() {
        var item = holding
        for key in [\InvestmentHolding.name, \.code, \.market, \.currency, \.quantity, \.cost, \.price, \.issuer, \.industry] {
            item[keyPath: key] = SparkText.trimECMAScriptWhitespace(item[keyPath: key])
        }
        for key in [\InvestmentHolding.quantity, \.cost, \.price] { item[keyPath: key] = item[keyPath: key].replacing(",", with: "") }
        item.currency = item.currency.uppercased()
        item.factors = item.factors.map(SparkText.trimECMAScriptWhitespace).filter { !$0.isEmpty }
        if let problem = InvestmentPortfolio.problem(item) { error = "「\(problem)」没有填写或格式不正确，请检查后再保存。"; return }
        var next = store.portfolio
        if let index = next.holdings.firstIndex(where: { $0.id == item.id }) { next.holdings[index] = item } else { next.holdings.append(item) }
        saving = true
        Task {
            defer { saving = false }
            do { try await store.save(next, in: library); dismiss() } catch { self.error = error.localizedDescription }
        }
    }
}

struct InvestmentPortfolioForm: View {
    let store: InvestmentStore
    @State private var base: String
    @State private var library: InvestmentStore.Library?
    @State private var rates: [String: String]
    @State private var source: String
    @State private var date: String
    @State private var benchmark: String
    @State private var change: String
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    init(store: InvestmentStore) {
        self.store = store
        _library = State(initialValue: store.library)
        let now = store.portfolio
        _base = State(initialValue: now.base)
        _rates = State(initialValue: now.rates)
        _source = State(initialValue: now.ratesSource)
        _date = State(initialValue: now.ratesDate)
        _benchmark = State(initialValue: now.benchmark)
        _change = State(initialValue: now.benchmarkChange)
    }

    var body: some View {
        let target = base.uppercased(), foreign = Set(store.portfolio.holdings.map(\.currency)).subtracting([target]).sorted()
        InvestmentFrame("币种与参照", error: error) {
            InvestmentLabelled("合计用的币种") { TextField("合计用的币种", text: $base, prompt: Text("CNY")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 100) }
            ForEach(foreign, id: \.self) { currency in
                InvestmentLabelled("1 \(currency) 等于多少 \(target)") {
                    TextField(currency, text: Binding(get: { rates[currency] ?? "" }, set: { rates[currency] = $0.isEmpty ? nil : $0 }), prompt: Text("没有填写时不计入合计"))
                        .textFieldStyle(.roundedBorder).labelsHidden()
                }
            }
            if !foreign.isEmpty {
                HStack(alignment: .top) {
                    InvestmentLabelled("汇率来源") { TextField("汇率来源", text: $source, prompt: Text("例如：中国外汇交易中心中间价")).textFieldStyle(.roundedBorder).labelsHidden() }
                    InvestmentLabelled("汇率日期") { InvestmentDateField(label: "汇率日期", value: $date) }
                }
            }
            InvestmentLabelled("对比的参照") { TextField("对比的参照", text: $benchmark, prompt: Text("例如：行业平均")).textFieldStyle(.roundedBorder).labelsHidden() }
            InvestmentLabelled("参照同期变化（%）") { TextField("参照同期变化", text: $change, prompt: Text("请选和资产相同的时间段")).textFieldStyle(.roundedBorder).labelsHidden() }
        } actions: {
            Button("保存") {
                var next = store.portfolio
                // A rate says what a currency is worth in the old base, so another base makes all of them wrong.
                next.rates = rates.filter { $0.key != target }
                (next.ratesSource, next.ratesDate) = next.rates.isEmpty ? ("", "") : (SparkText.trimECMAScriptWhitespace(source), date)
                (next.base, next.benchmark, next.benchmarkChange) = (target, benchmark, change)
                guard target.count == 3, next.rates.values.allSatisfy({ (InvestmentSchema.decimal($0) ?? 0) > 0 }), change.isEmpty || InvestmentSchema.decimal(change) != nil else {
                    error = "币种是三个字母，汇率和变化只填数字。"
                    return
                }
                saving = true
                Task {
                    defer { saving = false }
                    do { try await store.save(next, in: library); dismiss() } catch { self.error = error.localizedDescription }
                }
            }.keyboardShortcut(.defaultAction).disabled(saving)
        }.onChange(of: base) { rates = [:] }
    }
}
