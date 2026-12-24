import SparkCore
import SwiftUI

/// A company, product or project under study that records can name.
struct InvestmentSubject: Identifiable, Equatable {
    static let limit = 20
    let id: String
    let data: InvestmentValue
    var name: String { data.text("name") }

    static func plain(_ name: String) -> String {
        SparkText.trimECMAScriptWhitespace(name.precomposedStringWithCompatibilityMapping).lowercased()
    }

    /// The number of a company at the SEC stays as long as the company does. Without a code the name says which one that is.
    static func isSame(_ before: InvestmentValue, _ after: InvestmentValue) -> Bool {
        before.text("code").isEmpty && after.text("code").isEmpty ? before.text("name") == after.text("name")
            : before.text("code").uppercased() == after.text("code").uppercased()
    }
}

/// Metrics of the same name in one row, one figure for each. Tells what differs between them and never ranks them.
struct InvestmentComparison: Equatable {
    enum Trait: String, CaseIterable {
        case period = "期间", end = "截止日", scope = "口径", span = "期间口径", unit = "单位", currency = "币种"
    }

    struct Cell: Equatable, Identifiable {
        let metric: InvestmentRecord
        var observation: InvestmentRecord?
        /// The latest period, where an earlier one is shown.
        var newer = ""
        var traits: [Trait: String]
        var id: String { metric.id }
    }

    struct Row: Equatable, Identifiable {
        let id: String
        let name: String
        var cells: [Cell]
        var differ: [Trait] = []
        /// One subject has two metrics on the same basis that say different things.
        var twins = false
        var warning: String {
            differ.isEmpty ? "" : differ.map(\.rawValue).joined(separator: "、") + "不同，不能直接比较"
        }
    }
}

extension InvestmentProject {
    /// The ones a record can name. Older projects get the numbers when their subjects are next saved.
    var subjects: [InvestmentSubject] {
        (info.data["subjects"]?.array ?? []).compactMap { item in item["id"]?.string.map { .init(id: $0, data: item) } }
    }

    func subjectName(_ id: String) -> String { subjects.first { $0.id == id }?.name ?? "已移除的对象" }

    func metricName(_ id: String) -> String { record("metric", id).map(label) ?? "指标" }

    /// What a decision or memo was saved with.
    struct Frozen {
        let records: [String: InvestmentRecord]
        /// Missing in older ones, which then show today's names.
        let subjects: [String: String]
    }

    func frozen(_ decision: InvestmentRecord) -> Frozen {
        .init(records: Dictionary(snapshotRecords(of: decision).filter { $0.data != nil }.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }),
              subjects: Dictionary((decision.data?["snapshot"]?["subjects"]?.array ?? []).compactMap { pair in
                  pair.array.count == 2 ? pair.array[0].string.flatMap { id in pair.array[1].string.map { (id, $0) } } : nil
              }, uniquingKeysWith: { first, _ in first }))
    }

    /// The name of a metric or outlook, and whose it is.
    func owned(_ name: String, _ record: InvestmentRecord, then: Frozen? = nil) -> String {
        name + (record.data?["subject"]?.string.map { "（" + (then?.subjects[$0] ?? subjectName($0)) + "）" } ?? "")
    }

    /// One outlook as plain text, the title first.
    func outlookLines(_ item: InvestmentRecord, then: Frozen? = nil) -> [String] {
        func find(_ type: String, _ id: String) -> InvestmentRecord? { then.map { $0.records[type + ":" + id] } ?? record(type, id) }
        func named(_ title: String, _ type: String, _ key: String) -> String? {
            item.data?[key]?.string.map { title + "：" + (find(type, $0)?.text("name") ?? "已删除的记录") }
        }
        func written(_ title: String, _ key: String) -> String? { item.data?[key]?.string.map { title + "：" + $0 } }
        let premises = (item.data?.strings("premises") ?? []).map { id in
            find("thesis", id).map { "「" + $0.text("statement") + "」（" + InvestmentLabel.value("status", $0.text("status")) + "）" } ?? "已删除的记录"
        }
        return [owned(item.text("title"), item, then: then),
                written("最突出的强项", "strength"), written("做成了会怎样", "upside"),
                premises.isEmpty ? nil : "要同时成立：" + premises.joined(separator: "、"), written("最坏会怎样", "downside"),
                named("依据的测算", "calculation", "calculation"), named("对应方案", "option", "option"), written("备注", "note")].compactMap { $0 }
    }

    /// How many talks there were with each kind of person. Several passages about one person from one material count once.
    var interviews: String? {
        let talks = current("evidence").filter { isReadable($0.text("material")) }
        func isInterview(_ item: InvestmentRecord) -> Bool { materials[item.text("material")]?.category == "interview" }
        guard talks.contains(where: { $0.data?["informant"] != nil || isInterview($0) }) else { return nil }
        func count(_ found: [InvestmentRecord]) -> Int { Set(found.map { [$0.text("material"), $0.text("subject")] }).count }
        let unknown = count(talks.filter { $0.data?["informant"] == nil && isInterview($0) })
        return "访谈来源　" + (InvestmentSchema.choices("evidence", "informant").map { kind in
            InvestmentLabel.value("informant", kind) + " \(count(talks.filter { $0.text("informant") == kind }))"
        } + (unknown > 0 ? ["未注明 \(unknown)"] : [])).joined(separator: " · ")
    }

    /// Existing metrics of a subject that an import puts figures into.
    func owned(_ merge: InvestmentTable.Merge) -> [String] {
        Set(merge.changes.filter { $0.type == "observation" }.compactMap { $0.data?["metric"]?.string })
            .compactMap { record("metric", $0) }.filter { $0.data?["subject"] != nil }.map(label).sorted()
    }

    /// Confirmed results of a metric on the basis it says it has, latest first.
    private func confirmed(_ metric: InvestmentRecord, among figures: [InvestmentRecord]) -> [InvestmentRecord] {
        figures.filter { item in
            item.text("kind") == "actual" && item.data?["confirmed"]?.flag == true
                && ["scope", "span"].allSatisfy { item.data?[$0] == nil || item.data?[$0] == metric.data?[$0] }
        }.sorted { ($0.data?["period"]?.text("end") ?? "", $0.seq) > ($1.data?["period"]?.text("end") ?? "", $1.seq) }
    }

    /// The latest period for which every subject has a figure, or else each in its own latest.
    func comparison() -> [InvestmentComparison.Row] {
        let known = Set(subjects.map(\.id)), figures = Dictionary(grouping: current("observation")) { $0.text("metric") }
        func period(_ item: InvestmentRecord) -> String { InvestmentLabel.period(item.data?["period"]) }
        var rows: [InvestmentComparison.Row] = []
        for metric in current("metric") where known.contains(metric.text("subject")) {
            let id = InvestmentSubject.plain(metric.text("name"))
            let cell = InvestmentComparison.Cell(metric: metric, traits: [
                .scope: InvestmentLabel.value("scope", metric.text("scope")), .span: InvestmentLabel.value("span", metric.text("span")),
                .unit: metric.text("unit"), .currency: metric.text("currency")])
            if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].cells.append(cell) }
            else { rows.append(.init(id: id, name: metric.text("name"), cells: [cell])) }
        }
        return rows.map { row in
            var row = row
            let found = row.cells.map { confirmed($0.metric, among: figures[$0.metric.id] ?? []) }, filled = found.filter { !$0.isEmpty }
            func told(_ item: InvestmentRecord) -> Bool { item.data?["value"] != nil && !isLocked(item) }
            let owners = Dictionary(grouping: zip(row.cells, found).flatMap { cell, items in items.filter(told).map { (cell.metric.text("subject"), $0) } }, by: \.0)
                .values.map { Set($0.map { period($0.1) }) }
            let shared = filled.joined().filter(told).sorted { ($0.data?["period"]?.text("end") ?? "") > ($1.data?["period"]?.text("end") ?? "") }
                .map(period).first { name in owners.allSatisfy { $0.contains(name) } }
            for index in row.cells.indices {
                guard let latest = found[index].first else { continue }
                let shown = found[index].first { told($0) && period($0) == shared } ?? found[index].first(where: told) ?? latest
                row.cells[index].observation = shown
                row.cells[index].traits[.period] = period(shown)
                row.cells[index].traits[.end] = shown.data?["period"]?.text("end")
                if shown.id != latest.id { row.cells[index].newer = period(latest) + (isLocked(latest) ? "" : latest.data?["missing"]?.string.map { InvestmentLabel.value("missing", $0) } ?? "") }
            }
            let shown = row.cells.filter { $0.observation != nil }
            row.differ = InvestmentComparison.Trait.allCases.filter { key in Set(shown.map { $0.traits[key] ?? "" }).count > 1 }
            row.twins = shown.indices.contains { index in
                shown[(index + 1)...].contains {
                    $0.metric.text("subject") == shown[index].metric.text("subject") && $0.traits == shown[index].traits
                        && $0.observation?.data?["value"] != shown[index].observation?.data?["value"]
                }
            }
            if row.differ.contains(.period) { row.differ.removeAll { $0 == .end } }
            return row
        }
    }
}

// MARK: Side by side

struct InvestmentSubjects: View {
    let context: InvestmentContext
    private static let width: CGFloat = 210

    var body: some View {
        let project = context.project, subjects = project.subjects, lead = context.editable && context.entry.lead
        let loose = project.current("metric").contains { $0.data?["subject"] == nil }
        InvestmentHeading("对象对照") {
            if lead { Button("管理对象…") { context.present(.subjects) } }
            if context.editable, !subjects.isEmpty, loose { Button("指定指标的对象…") { context.present(.assign) } }
        }
        if subjects.count < 2 {
            note((project.info.data["subjects"]?.array.count ?? 0) < 2 ? "有两个以上的研究对象时，可以在这里并排比较。" + (lead ? "" : "对象由负责人添加。")
                 : (lead ? "请" : "请负责人") + "打开「管理对象」保存一次，就可以开始对照。")
        } else { table(project, subjects) }
    }

    private func table(_ project: InvestmentProject, _ subjects: [InvestmentSubject]) -> some View {
        let rows = project.comparison()
        let outlooks = Dictionary(grouping: project.current("outlook").sorted { $0.seq > $1.seq }) { $0.text("subject") }
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 12) {
                    GridRow {
                        Text("对比项").foregroundStyle(Theme.muted)
                        ForEach(subjects) { Text($0.name).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true).frame(width: Self.width, alignment: .leading) }
                    }
                    if subjects.contains(where: { $0.data["standing"] != nil }) {
                        GridRow {
                            Text("进展").foregroundStyle(Theme.muted)
                            ForEach(subjects) { cell($0.data["standing"]?.string.map { InvestmentLabel.value("standing", $0) }, missing: "—") }
                        }
                    }
                    ForEach([("strength", "最突出的强项"), ("upside", "做成了会怎样"), ("downside", "最坏会怎样")], id: \.0) { key, title in
                        if subjects.contains(where: { (outlooks[$0.id] ?? []).contains { $0.data?[key] != nil } }) {
                            GridRow {
                                Text(title).foregroundStyle(Theme.muted)
                                ForEach(subjects) { subject in
                                    let own = outlooks[subject.id] ?? [], chosen = own.first { $0.data?[key] != nil }
                                    VStack(alignment: .leading, spacing: 2) {
                                        cell(chosen?.text(key), missing: "没有写")
                                        if let chosen, own.count > 1 {
                                            Text("取自最近写了这一项的一份「\(chosen.text("title"))」，共 \(own.count) 份").font(.caption).foregroundStyle(Theme.muted)
                                                .fixedSize(horizontal: false, vertical: true).frame(width: Self.width, alignment: .leading)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    ForEach(rows) { row in
                        GridRow {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name).fixedSize(horizontal: false, vertical: true)
                                if !row.warning.isEmpty { Text(row.warning).font(.caption).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true) }
                                if row.twins { Text("同一对象有两个同名同口径的指标，数值不同，请核对").font(.caption).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true) }
                            }.frame(width: 150, alignment: .leading)
                            ForEach(subjects) { subject in
                                let own = row.cells.filter { $0.metric.text("subject") == subject.id }
                                VStack(alignment: .leading, spacing: 6) {
                                    if own.isEmpty { Text("—").foregroundStyle(Theme.muted) }
                                    ForEach(own) { figure($0, row.differ, project) }
                                }.frame(width: Self.width, alignment: .leading)
                            }
                        }
                    }
                }.padding(.bottom, 10)
            }
            note(rows.isEmpty ? "还没有属于这些对象的指标。新增指标时选择对象，或把已有的指标指定给对象。"
                 : "只列已确认的实际数值，优先取各方都有的最近一期，不排名。名称相同的指标排在一行。")
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(Theme.muted) }

    private func cell(_ text: String?, missing: String) -> some View {
        Text(text ?? missing).foregroundStyle(text == nil ? Theme.muted : Theme.ink).fixedSize(horizontal: false, vertical: true)
            .frame(width: Self.width, alignment: .leading).textSelection(.enabled)
    }

    @ViewBuilder private func figure(_ cell: InvestmentComparison.Cell, _ differ: [InvestmentComparison.Trait], _ project: InvestmentProject) -> some View {
        if let item = cell.observation {
            let locked = project.isLocked(item)
            let notes = [cell.traits[.period] ?? ""] + [.end, .scope, .span, .currency].filter(differ.contains).map { key in
                let text = cell.traits[key] ?? ""
                return key == .end ? "截至 " + text : text.isEmpty ? "未写币种" : text
            } + (cell.newer.isEmpty ? [] : ["更新的一期：" + cell.newer])
            VStack(alignment: .leading, spacing: 2) {
                Text(locked ? project.withheld(item) : InvestmentLabel.figure(item, metric: cell.metric)).monospacedDigit()
                    .foregroundStyle(locked ? Theme.muted : Theme.ink).textSelection(.enabled)
                Text(notes.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        } else { Text("没有已确认的数值").foregroundStyle(Theme.muted) }
    }
}

// MARK: Outlooks

struct InvestmentOutlooks: View {
    let context: InvestmentContext
    var body: some View {
        let items = context.project.current("outlook")
        InvestmentHeading("成败设想") { if context.editable { Button("新增设想…") { context.form("outlook") } } }
        if items.isEmpty {
            Text("还没有写。把做成了能有多大和最坏会怎样写在一起，免得只看到其中一面。").foregroundStyle(Theme.muted).padding(.vertical, 6)
        }
        ForEach(items) { item in
            let lines = context.project.outlookLines(item)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(lines[0]).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    InvestmentRecordMenu(context: context, record: item)
                }
                ForEach(Array(lines.dropFirst().enumerated()), id: \.offset) { _, line in
                    Text(line).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }.padding(.vertical, 12)
            Theme.rule.frame(height: 1)
        }
    }
}

// MARK: Forms

extension InvestmentStore {
    /// Reads the project again after a conflict, so that a sheet opened next starts from what is saved now.
    func explain(_ error: Error, in id: String) async -> String {
        if (error as? InvestmentProblem)?.reason == "revision_conflict" { await load(open: id) }
        return InvestmentMessage.reopening(error, entry(id)?.project)
    }
}

/// Edits all subjects. Each keeps its number, so a new name takes its metrics along.
struct InvestmentSubjectsForm: View {
    struct Row: Identifiable, Equatable {
        let id: String
        let before: InvestmentValue
        var data: InvestmentValue
    }
    static let edited = ["name", "standing", "market", "code", "currency"]

    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    @State private var rows: [Row] = []
    @State private var opened: [Row] = []
    @State private var base = 0
    @State private var project: InvestmentValue = .null
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    static func row(_ data: InvestmentValue = .object([:])) -> Row {
        .init(id: data["id"]?.string ?? InvestmentStore.newID("s"), before: data, data: data)
    }

    /// What the project says after saving, or why it can't be saved.
    static func result(_ rows: [Row], in project: InvestmentValue) throws -> InvestmentValue {
        var found: [InvestmentValue] = []
        for row in rows {
            var data = row.data.tidied
            guard data["name"] != nil else {
                // Clearing the name of a subject removes it. A new one with other details was meant to be there.
                guard row.before["name"] != nil || edited.allSatisfy({ data[$0] == nil }) else { throw LibraryWriter.Failure("有一个对象没有名称。") }
                continue
            }
            if !InvestmentSubject.isSame(row.before, data) { data = data.setting("cik", nil) }
            found.append(data.setting("id", .text(row.id)))
        }
        guard found.count <= InvestmentSubject.limit else { throw LibraryWriter.Failure("一个项目最多 \(InvestmentSubject.limit) 个对象。") }
        guard Set(found.map { InvestmentSubject.plain($0.text("name")) }).count == found.count else { throw LibraryWriter.Failure("有两个对象的名称相同。") }
        return project.setting("subjects", found.isEmpty ? nil : .list(found))
    }

    var body: some View {
        InvestmentFrame("管理对象", width: 640, error: error) {
            Text("改名不影响已有的指标和设想。要移除一个对象，请清空它的名称。").foregroundStyle(Theme.muted)
            ForEach($rows) { $row in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .bottom) {
                        field("名称", $row, "name")
                        InvestmentLabelled("进展") {
                            Picker("进展", selection: text($row, "standing")) {
                                Text("不填").tag("")
                                ForEach(InvestmentSchema.choices("subject", "standing"), id: \.self) { Text(InvestmentLabel.value("standing", $0)).tag($0) }
                            }.secondaryPicker().labelsHidden().fixedSize()
                        }.frame(width: 130)
                    }
                    HStack { field("市场", $row, "market"); field("代码", $row, "code"); field("币种", $row, "currency") }
                }.padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
            }
            Button("再加一个") { rows.append(Self.row()) }.disabled(rows.count { !$0.data.text("name").isEmpty } >= InvestmentSubject.limit)
        } actions: {
            Button("保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control).disabled(saving)
        }
        .interactiveDismissDisabled(rows != opened)
        .keepsUnsaved("没有保存的对象", when: rows != opened)
        .onAppear {
            guard rows.isEmpty else { return }
            // What is saved belongs to the version that was shown.
            (project, base) = (entry.project.info.data, entry.project.info.seq)
            rows = (project["subjects"]?.array ?? []).map(Self.row)
            if rows.count < InvestmentSubject.limit { rows.append(Self.row()) }
            opened = rows
        }
        .onChange(of: rows) { error = "" }
    }

    private func text(_ row: Binding<Row>, _ key: String) -> Binding<String> {
        Binding(get: { row.wrappedValue.data.text(key) }, set: { row.wrappedValue.data = row.wrappedValue.data.setting(key, $0.isEmpty ? nil : .text($0)) })
    }

    private func field(_ label: String, _ row: Binding<Row>, _ key: String) -> some View {
        InvestmentLabelled(label) { TextField(label, text: text(row, key), prompt: Text("")).textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(label) }
    }

    private func save() {
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do {
                try await store.save(entry.id, base: base, data: Self.result(rows, in: project))
                dismiss()
            } catch { self.error = await store.explain(error, in: entry.id) }
        }
    }
}

/// Says whose metrics the existing ones are. The program doesn't guess.
struct InvestmentAssignForm: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    @State private var metrics: [InvestmentRecord] = []
    @State private var more = 0
    @State private var chosen: [String: String] = [:]
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        InvestmentFrame("指定指标的对象", error: error) {
            if more > 0 { Text("先列出 \(metrics.count) 个，保存后可以继续指定其余 \(more) 个。").foregroundStyle(Theme.muted) }
            ForEach(metrics) { metric in
                let title = metric.text("name") + "（" + metric.text("unit") + "）"
                HStack {
                    Text(title).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                    Picker(title, selection: Binding(get: { chosen[metric.id] ?? "" }, set: { chosen[metric.id] = $0.isEmpty ? nil : $0 })) {
                        Text("不指定").tag("")
                        ForEach(entry.project.subjects) { Text($0.name).tag($0.id) }
                    }.secondaryPicker().labelsHidden().frame(width: 220)
                }
            }
        } actions: {
            Button("保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control).disabled(saving || chosen.isEmpty)
        }
        .interactiveDismissDisabled(!chosen.isEmpty)
        .keepsUnsaved("没有保存的指标对象", when: !chosen.isEmpty)
        .onAppear {
            guard metrics.isEmpty else { return }
            let all = entry.project.current("metric").filter { $0.data?["subject"] == nil }
            metrics = Array(all.prefix(InvestmentLimits.changes))
            more = all.count - metrics.count
        }
    }

    private func save() {
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do {
                try await store.write(entry.id, metrics.compactMap { metric in
                    chosen[metric.id].map { .init("metric", metric.id, base: metric.rev, metric.data?.setting("subject", .text($0))) }
                })
                dismiss()
            } catch { self.error = await store.explain(error, in: entry.id) }
        }
    }
}
