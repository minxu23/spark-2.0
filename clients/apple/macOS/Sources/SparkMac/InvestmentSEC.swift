import Foundation
import SparkCore
import SwiftUI

/// The one connected data source. It sends nothing but public addresses, and the contact address its rules ask for.
actor InvestmentSEC {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)
    static let shared = InvestmentSEC()
    private static let largest = 40_000_000

    private let send: Send
    private var free = ContinuousClock.now
    private var known: [InvestmentFilings.Company] = []

    init(send: @escaping Send = InvestmentSEC.transmit) { self.send = send }

    static func isContact(_ text: String) -> Bool {
        text.count <= 200 && text.wholeMatch(of: /[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+/) != nil
    }

    private static func transmit(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 120
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Nil when the SEC has nothing at this address. At most seven requests a second, below its limit of ten.
    func get(_ address: String, contact: String) async throws -> Data? {
        guard Self.isContact(contact) else { throw LibraryWriter.Failure("请先填写联系邮箱。") }
        guard let url = URL(string: address), url.scheme == "https", ["data.sec.gov", "www.sec.gov"].contains(url.host() ?? "") else { throw URLError(.badURL) }
        let start = max(free, .now)
        free = start + .milliseconds(150)
        try await Task.sleep(until: start, clock: .continuous)
        var request = URLRequest(url: url)
        request.setValue("Spark/2.0 " + contact, forHTTPHeaderField: "User-Agent")
        let (data, status) = try await send(request)
        switch status {
        case 200:
            guard data.count <= Self.largest else { throw LibraryWriter.Failure("文件超过 40 MB，没有读取。") }
            return data
        case 404: return nil
        case 403: throw LibraryWriter.Failure("SEC 拒绝了请求。请检查联系邮箱，或过十分钟再试。")
        case 429: throw LibraryWriter.Failure("SEC 提示请求太频繁，请过十分钟再试。")
        default: throw LibraryWriter.Failure("SEC 暂时无法访问（HTTP \(status)）。")
        }
    }

    func companies(_ query: String, contact: String) async throws -> [InvestmentFilings.Company] {
        if known.isEmpty, let data = try await get(InvestmentFilings.tickersURL, contact: contact) { known = try InvestmentFilings.companies(data) }
        return InvestmentFilings.search(known, query)
    }

    /// Companies change their tags over the years, so the one with the latest figures wins, unless `only` names one.
    func series(_ cik: String, _ concept: InvestmentFilings.Concept, only: String? = nil, kind: String, contact: String, today: String) async throws -> InvestmentFilings.Series? {
        var best: InvestmentFilings.Series?
        for tag in only.map({ [$0] }) ?? concept.tags {
            guard let data = try await get(InvestmentFilings.conceptURL(cik, tag), contact: contact),
                  let found = try InvestmentFilings.series(data, kind: kind), let latest = found.figures.first?.period.text("end") else { continue }
            if latest > best?.figures.first?.period.text("end") ?? "" { best = found }
            // Up to date within a year and a quarter: no need to ask for the older tags.
            if let year = Int(today.prefix(4)), latest >= String(year - 1) + today.dropFirst(4) { break }
        }
        return best
    }

    func filings(_ cik: String, contact: String) async throws -> [InvestmentFilings.Filing] {
        guard let data = try await get(InvestmentFilings.filingsURL(cik), contact: contact) else { return [] }
        return try InvestmentFilings.filings(data, cik: cik)
    }
}

extension InvestmentProject {
    /// The company whose filings belong to this project.
    var cik: String? { (info.data["subjects"]?.array ?? []).lazy.compactMap { InvestmentFilings.cik($0.text("cik")) }.first }

    /// Filing date of the latest figure that came from the SEC.
    var lastFeed: String { current("observation").compactMap { $0.data?["feed"]?.text("filed") }.max() ?? "" }
}

/// What the daily look at the filings of one company found.
struct InvestmentWatch: Codable, Equatable {
    /// The person allowed it when importing.
    var on = true
    var checked = ""
    var filed = ""
    var form = ""
}

extension InvestmentStore {
    private static let contactKey = "spark2.research.sec.contact"
    private static let newsKey = "spark2.research.sec.watch"
    private static let expected = "预计发布定期报告（"
    private static let estimate = "按去年同期的申报日推算，公司没有公布日期。"

    var contact: String {
        get { access(keyPath: \.contact); return defaults.string(forKey: Self.contactKey) ?? "" }
        set { withMutation(keyPath: \.contact) { defaults.set(newValue, forKey: Self.contactKey) } }
    }

    /// Notes which company the project is about. The name and code the person wrote stay.
    func choose(_ id: String, _ company: InvestmentFilings.Company) async throws {
        guard let info = entry(id)?.project.info else { return }
        var subjects = info.data["subjects"]?.array ?? []
        var first = subjects.first ?? ["name": .text(String(company.name.prefix(120)))]
        first = first.setting("cik", .text(company.cik))
        if first["code"] == nil { first = first.setting("code", .text(company.ticker)) }
        if first["market"] == nil { first = first.setting("market", "美国") }
        if subjects.isEmpty { subjects = [first] } else { subjects[0] = first }
        try await save(id, base: info.seq, data: info.data.setting("subjects", .list(subjects)))
    }

    /// Writes in batches, because one write takes a limited number of changes.
    func writeAll(_ id: String, _ changes: [InvestmentChange]) async throws {
        var rest = changes[...]
        while !rest.isEmpty {
            try await write(id, Array(rest.prefix(InvestmentLimits.changes)))
            rest = rest.dropFirst(InvestmentLimits.changes)
        }
    }

    /// The expected date of the next report, and what became of the one expected before.
    static func reportEvents(_ filings: [InvestmentFilings.Filing], in project: InvestmentProject, today: String) -> [InvestmentChange] {
        guard let last = filings.first(where: \.periodic) else { return [] }
        let key = "sec-next-" + last.accession
        var changes: [InvestmentChange] = project.current("event").filter {
            // Once a person has changed the event, it is theirs.
            $0.id.hasPrefix("sec-next-") && $0.id != key && $0.text("status") == "expected" && $0.text("title").hasPrefix(expected) && $0.text("note") == estimate
        }.map {
            .init("event", $0.id, base: $0.rev, $0.data?.setting("status", "occurred").setting("date", .text(last.filed))
                .setting("title", .text("发布定期报告（" + last.form + "）")).setting("note", nil))
        }
        if project.versions("event", key).isEmpty, let next = InvestmentFilings.nextReport(filings, after: today) {
            changes.append(.init("event", key, ["title": .text(expected + next.form + "）"), "date": .text(next.date), "status": "expected",
                                                "note": .text(estimate)]))
        }
        return changes
    }

    /// By project, and kept on this Mac only.
    private var watches: [String: InvestmentWatch] {
        get {
            access(keyPath: \.contact)
            return defaults.data(forKey: Self.newsKey).flatMap { try? JSONDecoder().decode([String: InvestmentWatch].self, from: $0) } ?? [:]
        }
        set { withMutation(keyPath: \.contact) { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.newsKey) } }
    }

    func watch(_ id: String) -> InvestmentWatch? { watches[id] }

    func setWatch(_ id: String, _ on: Bool) { watches[id, default: .init()].on = on }

    /// Looks once a day whether the company has filed a new report, when the person allowed it. It only tells; importing stays with the person.
    func checkFilings(_ id: String, sec: InvestmentSEC = .shared) async {
        guard let entry = entry(id), entry.loaded, entry.editable, let cik = entry.project.cik, !contact.isEmpty, var watch = watch(id), watch.on else { return }
        let today = InvestmentClock.day(Self.now, in: entry.project.info.zone)
        guard watch.checked != today else { return }
        // A day the SEC does not answer counts as well, so opening the page never asks again and again.
        watch.checked = today
        watches[id] = watch
        guard let last = try? await sec.filings(cik, contact: contact).first(where: \.periodic), let now = self.watch(id) else { return }
        watch.on = now.on
        (watch.filed, watch.form) = (last.filed, last.form)
        watches[id] = watch
    }

    func newFiling(_ entry: Entry) -> String? {
        guard let watch = watch(entry.id), watch.on, !entry.project.lastFeed.isEmpty, watch.filed > entry.project.lastFeed else { return nil }
        return "公司在 \(watch.filed) 向 SEC 申报了新的 \(watch.form)。"
    }
}

/// Finds the company, reads its reported figures and shows them before anything is stored.
struct InvestmentImportSheet: View {
    let store: InvestmentStore
    let project: String
    private struct Found: Identifiable {
        let concept: InvestmentFilings.Concept
        var series: InvestmentFilings.Series?
        var id: String { concept.id }
    }
    @State private var contact = ""
    @State private var query = ""
    @State private var companies: [InvestmentFilings.Company]?
    @State private var changing = false
    @State private var kind = "quarter"
    @State private var periods = 8
    @State private var chosen: Set<String> = ["revenue", "gross", "net", "eps", "cash-flow", "capex"]
    @State private var found: [Found] = []
    @State private var filings: [InvestmentFilings.Filing] = []
    /// The metric the person chose for a concept. Empty means one of its own.
    @State private var targets: [String: String] = [:]
    @State private var confirmed = false
    @State private var calendar = true
    @State private var watching = true
    @State private var work: Task<Void, Never>?
    @State private var progress = ""
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        if let entry = store.entry(project) {
            let cik = entry.project.cik
            InvestmentFrame("从 SEC 导入财报数值", width: 680, error: error) {
                Text("读取美国证监会公开的结构化数据，只适用于在美国申报财报的公司。会向 SEC 发送公司编号和下面的联系邮箱，不发送项目里的其他内容。")
                    .foregroundStyle(Theme.muted)
                if store.contact.isEmpty {
                    InvestmentLabelled("联系邮箱") {
                        HStack {
                            TextField("联系邮箱", text: $contact, prompt: Text("name@example.com")).textFieldStyle(.roundedBorder).labelsHidden()
                            Button("保存") { store.contact = contact }.disabled(!InvestmentSEC.isContact(contact))
                        }
                    }
                    Text("SEC 要求每次请求写明联系方式。邮箱只保存在这台 Mac 上，只发给 SEC。").font(.caption).foregroundStyle(Theme.muted)
                } else if cik == nil || changing { search }
                else if let cik {
                    HStack {
                        Text("公司编号 " + cik + "　" + (entry.project.info.data["subjects"]?.array.first?.text("name") ?? "")).fontWeight(.medium)
                        Button("换一家…") { changing = true }.buttonStyle(.link).foregroundStyle(Theme.accent)
                        Spacer()
                        Text("联系邮箱 " + store.contact).font(.caption).foregroundStyle(Theme.muted)
                        Button("修改") { contact = store.contact; store.contact = "" }.buttonStyle(.link).foregroundStyle(Theme.accent)
                    }
                    if found.isEmpty { choices(cik, entry) } else { results(entry) }
                }
                if !progress.isEmpty { ProgressView(progress).controlSize(.small) }
            } actions: {
                if !found.isEmpty {
                    Button("重新选择") { found = [] }.disabled(work != nil)
                    Button("导入") { importAll(entry) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                        .disabled(work != nil || merges(entry).allSatisfy(\.changes.isEmpty) && events(entry).isEmpty)
                }
            }
            .onAppear { watching = store.watch(project)?.on ?? true }
            .onDisappear { work?.cancel() }
        }
    }

    @ViewBuilder private var search: some View {
        InvestmentLabelled("查找公司") {
            HStack {
                TextField("查找公司", text: $query, prompt: Text("公司代码或英文名称，例如 AAPL")).textFieldStyle(.roundedBorder).labelsHidden().onSubmit(lookup)
                Button("查找", action: lookup).disabled(work != nil || query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        if let companies {
            if companies.isEmpty { Text("没有找到。SEC 只有在美国申报的公司。").foregroundStyle(Theme.gold) }
            ForEach(companies) { company in
                HStack {
                    Text(company.ticker).fontWeight(.medium).frame(width: 80, alignment: .leading)
                    Text(company.name)
                    Spacer()
                    Button("选择") { run("正在保存…") { try await store.choose(project, company); changing = false; found = [] } }
                        .accessibilityLabel("选择" + company.name)
                }
            }
        }
    }

    @ViewBuilder private func choices(_ cik: String, _ entry: InvestmentStore.Entry) -> some View {
        HStack {
            Picker("期间", selection: $kind) { Text("季度").tag("quarter"); Text("年度").tag("year") }.secondaryPicker().pickerStyle(.segmented).fixedSize()
            Stepper("最近 \(periods) 期", value: $periods, in: 1...20).fixedSize()
        }
        InvestmentLabelled("要读取的数值") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(InvestmentFilings.concepts) { concept in
                    Toggle(concept.name, isOn: Binding(get: { chosen.contains(concept.id) },
                                                       set: { if $0 { chosen.insert(concept.id) } else { chosen.remove(concept.id) } })).toggleStyle(.checkbox)
                }
            }
        }
        Text("期间按公司自己的财年计算。年初至今的累计数不会当作单季。第四季度通常没有单独披露，会留空，不倒推。").font(.caption).foregroundStyle(Theme.muted)
        Button("读取") { read(cik, entry) }.disabled(work != nil || chosen.isEmpty)
    }

    @ViewBuilder private func results(_ entry: InvestmentStore.Entry) -> some View {
        let merges = merges(entry)
        ForEach(Array(zip(found, merges)), id: \.0.id) { item, merge in
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.concept.name).fontWeight(.semibold).fixedSize()
                    if let series = item.series {
                        Text(series.unit).foregroundStyle(Theme.muted)
                        // Companies use several tags for one thing, and which one fits is for the person to see.
                        Menu("科目 " + Self.short(series.tag)) {
                            ForEach(item.concept.tags, id: \.self) { tag in
                                Button(Self.short(tag) + (tag == series.tag ? "（正在使用）" : "")) { change(item, tag, entry) }.disabled(tag == series.tag)
                            }
                        }.fixedSize().disabled(work != nil).help(series.tag)
                        Spacer(minLength: 0)
                    }
                }
                if let series = item.series {
                    let own = entry.project.current("metric").filter {
                        $0.id != InvestmentFilings.metricID(series) && InvestmentFilings.fits(series, item.concept, $0)
                    }
                    // Imported before, and perhaps given to a subject since.
                    let made = entry.project.record("metric", InvestmentFilings.metricID(series)).map(entry.project.label)
                    if own.isEmpty, let made { Text("放入「\(made)」").font(.callout).foregroundStyle(Theme.muted) }
                    if !own.isEmpty {
                        Picker("放入", selection: Binding(get: { target(item, entry) }, set: { targets[item.id] = $0 })) {
                            Text(made ?? "单独的指标").tag("")
                            ForEach(own) { Text(entry.project.label($0)).tag($0.id) }
                        }.secondaryPicker().fixedSize()
                    }
                    ForEach(series.figures.prefix(periods), id: \.accessionAndEnd) { figure in
                        HStack(spacing: 12) {
                            Text(InvestmentLabel.period(figure.period)).frame(width: 130, alignment: .leading)
                            Text("截至 " + figure.period.text("end")).foregroundStyle(Theme.muted)
                            Text(figure.value).monospacedDigit().fontWeight(.medium)
                            Text(figure.form + "，" + figure.filed + " 申报" + (figure.first.map { "，首次申报为 " + $0 } ?? "")).foregroundStyle(Theme.muted)
                        }.font(.callout)
                    }
                    switch merge.refusal {
                    case .company(let name)?: Text("这个指标里是另一家公司（\(name)）的数值，不能混在一起。请在「放入」里选单独的指标。").font(.callout).foregroundStyle(Theme.gold)
                    case .basis?: Text("这个指标的单位、币种或口径和 SEC 数据不同。请在「放入」里选单独的指标。").font(.callout).foregroundStyle(Theme.gold)
                    case nil: Text(summary(merge)).font(.caption).foregroundStyle(Theme.muted)
                    }
                    if series.unclear > 0 { Text("另有 \(series.unclear) 期无法确定属于哪个财年，没有列出。").font(.caption).foregroundStyle(Theme.muted) }
                    if !series.cumulative.isEmpty {
                        Text("这几期只有年初至今的累计数，没有单季数，没有列出：" + series.cumulative.prefix(periods).map { InvestmentLabel.period($0) }.joined(separator: "、") + "。")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    ForEach(Array(merge.restated.enumerated()), id: \.offset) { _, item in
                        Text(InvestmentLabel.period(item.period) + "：上次导入的是 \(item.before)，公司现在报 \(item.reported)。导入后改用新数值，旧数值留在历史里。").font(.caption).foregroundStyle(Theme.gold)
                    }
                    ForEach(Array(merge.differing.enumerated()), id: \.offset) { _, item in
                        Text(InvestmentLabel.period(item.period) + "：你录入的是 \(item.own)，SEC 数据是 \(item.reported)。不会改动你录入的数值。").font(.caption).foregroundStyle(Theme.gold)
                    }
                } else { Text("公司没有用常见科目申报这一项。").font(.callout).foregroundStyle(Theme.muted) }
            }
            Theme.rule.frame(height: 1)
        }
        Toggle("我已对照原文核对这些数值", isOn: $confirmed)
        Text("不勾选时标为「未确认」，可以查看，但不参与条件和测算。").font(.caption).foregroundStyle(Theme.muted)
        let events = events(entry)
        ForEach(events.filter { $0.data?.text("status") == "occurred" }, id: \.id) { event in
            Text("日历里的「" + (entry.project.record("event", event.id)?.text("title") ?? "") + "」会改为已在 " + (event.data?.text("date") ?? "") + " 发布。").font(.callout)
        }
        if let next = events.last(where: { $0.data?.text("status") == "expected" }) {
            Toggle("把下次财报的预计日期 " + (next.data?.text("date") ?? "") + " 加入日历", isOn: $calendar)
            Text("按去年同期的申报日推算，公司没有公布日期。").font(.caption).foregroundStyle(Theme.muted)
        }
        Toggle("打开这个项目时，每天向 SEC 查一次有没有新的定期报告", isOn: $watching)
        Text("只发送公司编号和联系邮箱。有新报告时在「指标」里提示，不会自动导入。").font(.caption).foregroundStyle(Theme.muted)
    }

    private static func short(_ tag: String) -> String { tag.split(separator: "/").last.map(String.init) ?? tag }

    /// Goes on where earlier imports of the same company went, unless the person chose something else.
    private func target(_ item: Found, _ entry: InvestmentStore.Entry) -> String {
        guard let series = item.series else { return "" }
        let home = targets[item.id] ?? InvestmentFilings.home(series, item.concept, in: entry.project) ?? ""
        return home == InvestmentFilings.metricID(series) ? "" : home
    }

    private func change(_ item: Found, _ tag: String, _ entry: InvestmentStore.Entry) {
        guard let cik = entry.project.cik else { return }
        let today = InvestmentClock.day(InvestmentStore.now, in: entry.project.info.zone)
        run("正在读取" + item.concept.name + "…") {
            guard let series = try await InvestmentSEC.shared.series(cik, item.concept, only: tag, kind: kind, contact: store.contact, today: today) else {
                throw LibraryWriter.Failure("公司没有用 " + Self.short(tag) + " 申报「\(item.concept.name)」。")
            }
            guard let index = found.firstIndex(where: { $0.id == item.id }) else { return }
            found[index].series = series
            targets[item.id] = nil
        }
    }

    private func summary(_ merge: InvestmentFilings.Merge) -> String {
        [merge.added > 0 ? "新增 \(merge.added) 期" : nil, merge.restated.isEmpty ? nil : "公司更新了 \(merge.restated.count) 期",
         merge.confirmed > 0 ? "\(merge.confirmed) 期改为已确认" : nil, merge.same > 0 ? "\(merge.same) 期已有相同数值" : nil].compactMap { $0 }.joined(separator: "，") + "。"
    }

    private func merges(_ entry: InvestmentStore.Entry) -> [InvestmentFilings.Merge] {
        found.map { item in
            guard let series = item.series else { return .init() }
            let target = target(item, entry)
            return InvestmentFilings.merge(series, item.concept, into: entry.project, metric: target.isEmpty ? nil : target, periods: periods, confirmed: confirmed, now: InvestmentStore.now)
        }
    }

    private func events(_ entry: InvestmentStore.Entry) -> [InvestmentChange] {
        InvestmentStore.reportEvents(filings, in: entry.project, today: InvestmentClock.day(InvestmentStore.now, in: entry.project.info.zone))
    }

    private func run(_ text: String, _ body: @escaping @MainActor () async throws -> Void) {
        error = ""
        progress = text
        work = Task {
            defer { work = nil; progress = "" }
            do { try await body() } catch is CancellationError {} catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) }
        }
    }

    private func lookup() {
        run("正在查找…") { companies = try await InvestmentSEC.shared.companies(query, contact: store.contact) }
    }

    private func read(_ cik: String, _ entry: InvestmentStore.Entry) {
        let today = InvestmentClock.day(InvestmentStore.now, in: entry.project.info.zone)
        run("正在读取…") {
            var result: [Found] = []
            for concept in InvestmentFilings.concepts where chosen.contains(concept.id) {
                progress = "正在读取" + concept.name + "…"
                result.append(.init(concept: concept, series: try await InvestmentSEC.shared.series(cik, concept, kind: kind, contact: store.contact, today: today)))
            }
            filings = try await InvestmentSEC.shared.filings(cik, contact: store.contact)
            found = result
        }
    }

    private func importAll(_ entry: InvestmentStore.Entry) {
        // Without the box no new date is added. What was expected before has still happened.
        let changes = merges(entry).flatMap(\.changes) + events(entry).filter { calendar || $0.data?.text("status") != "expected" }
        run("正在保存…") {
            try await store.writeAll(project, changes)
            store.setWatch(project, watching)
            dismiss()
        }
    }
}

private extension InvestmentFilings.Figure {
    var accessionAndEnd: String { accession + period.text("end") }
}

/// What each market's data may be used for, and where it has to be typed in.
struct InvestmentSourcesSheet: View {
    var body: some View {
        InvestmentFrame("各市场的数据", width: 640) {
            Text("条款核对于 \(InvestmentSources.checked)。没有授权的数据不会接入，也不会用其他网站代替。").foregroundStyle(Theme.muted)
            ForEach(InvestmentSources.all) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.market).fontWeight(.semibold)
                        InvestmentChip(text: item.state == "enabled" ? "已接入" : "手工录入")
                    }
                    Text(item.name + "　·　" + item.data)
                    Text([item.history, item.delay, item.cost].filter { !$0.isEmpty }.joined(separator: "　·　")).font(.callout).foregroundStyle(Theme.muted)
                    if item.state == "enabled" {
                        let uses = [(item.cache, "保存"), (item.export, "导出"), (item.model, "交给模型")]
                        let allowed = uses.filter { $0.0 }.map { $0.1 }, refused = uses.filter { !$0.0 }.map { $0.1 }
                        Text([allowed.isEmpty ? "" : "可以" + allowed.joined(separator: "、"), refused.isEmpty ? "" : "不可以" + refused.joined(separator: "、")]
                            .filter { !$0.isEmpty }.joined(separator: "，")).font(.callout)
                    }
                    Text(item.terms).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let url = Workspace.webURL(item.link) { Link("查看条款", destination: url).foregroundStyle(Theme.accent) }
                }
                Theme.rule.frame(height: 1)
            }
        }
    }
}
