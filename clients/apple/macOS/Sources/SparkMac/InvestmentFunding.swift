import SparkCore
import SwiftUI

// Money in stages. It is recorded here and never moved.

extension InvestmentProject {
    /// One stage as a line of plain text. A memo passes in the records it was submitted with.
    func trancheLine(_ item: InvestmentRecord, then: Frozen? = nil) -> String {
        let conditions = (item.data?.strings("conditions") ?? []).map { id in
            (then.map { $0.records["condition:" + id] } ?? record("condition", id))?.text("text") ?? "已删除的条件"
        }
        return [item.text("name"), InvestmentLabel.cash(item), InvestmentLabel.value("status", item.text("status"), of: "tranche"), InvestmentLabel.moment(item),
                conditions.isEmpty ? nil : "条件：" + conditions.joined(separator: "、"), item.data?["override"]?.string.map { "条件没有满足仍投出的理由：" + $0 }]
            .compactMap { $0 }.joined(separator: "　")
    }

    /// Conditions that nobody has confirmed yet, that lost their evidence, or that were deleted by a Mac that didn't know they were in use.
    func waiting(_ data: InvestmentValue?) -> [String] {
        (data?.strings("conditions") ?? []).filter { record("condition", $0).map { !isFulfilled($0) } ?? true }
    }

    /// Reminds of a tranche because its conditions are met, not because of its day.
    func isReady(_ due: Due) -> Bool {
        let data = due.record.data
        return due.record.type == "tranche" && data?["due"]?.string != due.date && data?.strings("conditions").isEmpty == false && waiting(data).isEmpty
    }
}

extension InvestmentLabel {
    /// All four decimals, with the digits in groups as on the web page. A long row of zeros is easily misread.
    static func money(_ amount: Decimal) -> String { amount.formatted(.number.precision(.fractionLength(0...4)).locale(Locale(identifier: "en_US"))) }
    static func money(_ text: String) -> String { InvestmentSchema.decimal(text).map { money($0) } ?? text }

    static func cash(_ item: InvestmentRecord) -> String { money(item.text("amount")) + " " + item.text("currency") }

    /// When a stage was paid, or is expected to be.
    static func moment(_ item: InvestmentRecord) -> String? {
        item.data?["paidOn"]?.string.map { "投出于 " + $0 } ?? item.data?["due"]?.string.map { "预计 " + $0 }
    }
}

/// Totals per currency. They are never converted or added to each other.
struct InvestmentFundingTable: View {
    let rows: [InvestmentProject.Funding]

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 26, verticalSpacing: 8) {
            GridRow {
                Text("币种").frame(width: 60, alignment: .leading).gridColumnAlignment(.leading)
                ForEach(["planned", "reserved", "committed", "paid"], id: \.self) { Text(InvestmentLabel.value("tranche", $0)).frame(minWidth: 118, alignment: .trailing) }
            }.font(.caption).foregroundStyle(Theme.muted)
            ForEach(rows) { row in
                GridRow {
                    Text(row.currency).fontWeight(.medium)
                    ForEach(Array([row.planned, row.reserved, row.committed, row.paid].enumerated()), id: \.offset) { _, amount in
                        Text(InvestmentLabel.money(amount)).textSelection(.enabled)
                    }
                }.accessibilityElement(children: .combine)
            }
        }.monospacedDigit().padding(.vertical, 8)
    }
}

/// The stages of one proposal, below its options.
struct InvestmentTranches: View {
    let context: InvestmentContext

    var body: some View {
        let project = context.project, totals = context.current ? project.funding : []
        let items = project.current("tranche").sorted { (Self.day($0), $0.seq) < (Self.day($1), $1.seq) }
        InvestmentHeading("投入计划") { if context.editable { Button("新增一期…") { context.form("tranche") } } }
        if items.isEmpty {
            Text("还没有分期。把投入分成几期，写明金额和每期要先满足的条件。").foregroundStyle(Theme.muted).padding(.vertical, 6)
        } else {
            if !totals.isEmpty {
                InvestmentFundingTable(rows: totals)
                Theme.rule.frame(height: 1)
            }
            ForEach(items) { item in
                row(item)
                Theme.rule.frame(height: 1)
            }
            Text("项目的全部参与人都能看到金额。这里只做记录，条件满足时会提醒，不会付款。不同币种不相加。").font(.caption).foregroundStyle(Theme.muted).padding(.top, 8)
        }
    }

    private static func day(_ item: InvestmentRecord) -> String { item.data?["paidOn"]?.string ?? item.data?["due"]?.string ?? "9999" }

    private func row(_ item: InvestmentRecord) -> some View {
        let project = context.project, status = item.text("status"), conditions = item.data?.strings("conditions") ?? []
        // Whether a condition is met is only known for today.
        let waiting = context.current ? project.waiting(item.data) : []
        let notes = [InvestmentLabel.moment(item), item.data?["correction"]?.string.map { "更正：" + $0 }].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(item.text("name")).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                Text(InvestmentLabel.cash(item)).monospacedDigit().textSelection(.enabled)
                Spacer()
                if context.current, !conditions.isEmpty, !["paid", "cancelled"].contains(status) {
                    InvestmentChip(text: waiting.isEmpty ? "条件已满足" : "还有 \(waiting.count) 项条件没有满足", strong: !waiting.isEmpty)
                }
                InvestmentChip(text: InvestmentLabel.value("status", status, of: "tranche"))
                InvestmentRecordMenu(context: context, record: item)
            }
            if !notes.isEmpty { Text(notes.joined(separator: "　·　")).font(.callout).foregroundStyle(Theme.muted) }
            ForEach(conditions, id: \.self) { id in
                Text("条件：" + (project.versions("condition", id).last { $0.data != nil }?.text("text") ?? "已删除的条件") + (!context.current ? "" : waiting.contains(id) ? "（未确认满足）" : "（已满足）")).font(.callout)
            }
            if let reason = item.data?["override"]?.string { Text("条件没有满足仍投出的理由：" + reason).textSelection(.enabled) }
            if let note = item.data?["note"]?.string { Text(note).textSelection(.enabled) }
        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 12).id(item.key)
    }
}

// MARK: Across projects

/// What the proposals this person takes part in add up to.
struct InvestmentFundingSummary: Equatable {
    struct Item: Equatable, Identifiable, Sendable {
        /// Id of the entry it came from.
        let id: String
        let name: String
        let archived: Bool
        let rows: [InvestmentProject.Funding]
    }
    var items: [Item] = []
    /// Services that could not say.
    var missing: [String] = []

    var totals: [InvestmentProject.Funding] {
        var sums: [String: InvestmentProject.Funding] = [:]
        for row in items.flatMap(\.rows) {
            var sum = sums[row.currency] ?? .init(currency: row.currency)
            sum.planned += row.planned
            sum.reserved += row.reserved
            sum.committed += row.committed
            sum.paid += row.paid
            sums[row.currency] = sum
        }
        return sums.values.sorted { $0.currency < $1.currency }
    }
}

extension InvestmentFundingSummary.Item {
    /// Nil when nothing counts. What was only planned in an archived project is no longer planned.
    init?(_ entry: InvestmentStore.Entry) {
        let archived = entry.project.info.archived
        let rows = entry.project.funding.map { archived ? .init(currency: $0.currency, committed: $0.committed, paid: $0.paid) : $0 }
        guard rows.contains(where: { $0 != .init(currency: $0.currency) }) else { return nil }
        self.init(id: entry.id, name: entry.project.info.name, archived: archived, rows: rows)
    }
}

/// One project of `investment_funding`. Amounts are decimal texts.
struct InvestmentFundingAnswer: Decodable, Sendable {
    struct Row: Decodable, Sendable { let currency, planned, reserved, committed, paid: String }
    let id, name, state: String
    let funding: [Row]

    /// An amount that can't be read makes the whole answer useless, since the total would be too small without a word.
    func item(in service: String) throws -> InvestmentFundingSummary.Item {
        func number(_ text: String) throws -> Decimal {
            guard let value = InvestmentSchema.decimal(text) else { throw LibraryWriter.Failure("服务返回的金额无法读取。") }
            return value
        }
        return .init(id: service + "/" + id, name: name, archived: state == "archived", rows: try funding.map {
            try .init(currency: $0.currency, planned: number($0.planned), reserved: number($0.reserved), committed: number($0.committed), paid: number($0.paid))
        })
    }
}

struct InvestmentFundingSection: View {
    let workspace: Workspace
    @State private var remote: InvestmentFundingSummary?
    private var store: InvestmentStore { workspace.research }

    var body: some View {
        if store.entries.contains(where: { $0.funding && $0.project.info.enterprise }) {
            InvestmentHeading("投入汇总")
            InvestmentFundingList(summary: .init(items: store.localFunding + (remote?.items ?? []), missing: remote?.missing ?? []), waiting: remote == nil) { workspace.open(project: $0) }
                .task(id: store.fundingTurn) {
                    let found = await store.remoteFunding()
                    if !Task.isCancelled { remote = found }
                }
        }
    }
}

struct InvestmentFundingList: View {
    let summary: InvestmentFundingSummary
    /// Services have not answered yet.
    var waiting = false
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("只包含你参与的方案建议项目，别人看到的合计可能不同。不同币种不相加，也不折算。已归档的项目只计已承诺和已投出。").font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 6)
            if !summary.missing.isEmpty { Text("没有读到 " + summary.missing.joined(separator: "、") + " 上的项目，下面的合计不完整。").font(.callout).foregroundStyle(Theme.gold).padding(.bottom, 6) }
            if waiting { ProgressView().controlSize(.small) }
            else if summary.items.isEmpty {
                if summary.missing.isEmpty { Text("还没有项目写了投入计划。在方案建议项目的「判断与证据」里新增。").foregroundStyle(Theme.muted) }
            } else {
                Text("合计").font(.system(size: 13, weight: .semibold))
                InvestmentFundingTable(rows: summary.totals)
                Theme.rule.frame(height: 1)
                ForEach(summary.items) { item in
                    HStack(spacing: 10) {
                        Button(item.name) { open(item.id) }.buttonStyle(.link).foregroundStyle(Theme.accent).lineLimit(1)
                        if item.archived { InvestmentChip(text: "已归档") }
                    }.padding(.top, 10)
                    InvestmentFundingTable(rows: item.rows)
                    Theme.rule.frame(height: 1)
                }
            }
        }
    }
}
