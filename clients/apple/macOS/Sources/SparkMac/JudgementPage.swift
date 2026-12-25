import SparkCore
import SwiftUI

/// What the person is writing in the review form of a judgement. It stays while other pages are open.
struct ThesisReview: Equatable {
    /// The version the form was filled from.
    let base: InvestmentRecord
    var status: String
    var reason = ""
    var next: String

    init(_ thesis: InvestmentRecord) {
        base = thesis
        status = thesis.text("status")
        next = thesis.text("nextReview")
    }

    static func == (one: Self, other: Self) -> Bool {
        one.base.rev == other.base.rev && one.status == other.status && one.reason == other.reason && one.next == other.next
    }

    var isTouched: Bool { self != ThesisReview(base) }

    /// The same words on a version that was saved elsewhere meanwhile.
    func moved(to current: InvestmentRecord) -> Self {
        var result = ThesisReview(current)
        (result.status, result.reason, result.next) = (status, reason, next)
        return result
    }

    var change: InvestmentChange {
        .init("thesis", base.id, base: base.rev, base.data?.setting("status", .text(status))
            .setting("reason", .text(reason.trimmingCharacters(in: .whitespacesAndNewlines)))
            .setting("nextReview", next.isEmpty ? nil : .text(next)))
    }
}

extension InvestmentStore {
    func review(of thesis: InvestmentRecord, in project: String) -> ThesisReview {
        // An untouched form follows the record. A touched one keeps its base, so that saving notices the other version.
        reviews[project + "|" + thesis.id].flatMap { $0.isTouched ? $0 : nil } ?? ThesisReview(thesis)
    }

    func keep(_ review: ThesisReview, in project: String) { reviews[project + "|" + review.base.id] = review }

    func save(_ review: ThesisReview, in project: String) async throws {
        let key = project + "|" + review.base.id
        do {
            try await write(project, [review.change])
            if reviews[key] == review { reviews[key] = nil }
        } catch {
            guard (error as? InvestmentProblem)?.reason == "revision_conflict" else { throw error }
            await load(open: project)
            guard let current = entry(project)?.project.record("thesis", review.base.id) else { throw error }
            reviews[key] = review.moved(to: current)
            throw SupersededThesis(current: current)
        }
    }
}

struct SupersededThesis: LocalizedError {
    let current: InvestmentRecord
    var errorDescription: String? {
        let reason = current.text("reason")
        return "这条判断刚在别处改过，现在是「" + InvestmentLabel.value("status", current.text("status")) + "」" + (reason.isEmpty ? "" : "，理由：" + reason)
            + "。再次保存会在它之后写入你的版本，两版都留在历史里。"
    }
}

/// A judgement in the list of its project.
struct ThesisLine: View {
    @Environment(ReaderPreferences.self) private var prefs
    let context: InvestmentContext
    let thesis: InvestmentRecord
    @State private var hovered = false

    static func facts(_ thesis: InvestmentRecord, in context: InvestmentContext) -> String {
        let evidence = context.project.evidence(for: "thesis", thesis.id).map(\.evidence)
        let sources = context.project.sources(evidence).count
        return ([InvestmentLabel.value("status", thesis.text("status")), InvestmentLabel.date(thesis.at, in: context.zone),
                 evidence.isEmpty ? "暂无证据" : "\(evidence.count) 条证据，\(sources) 个独立来源"]
            + [thesis.data?["nextReview"]?.string.map { "下次复核 " + $0 }].compactMap { $0 }).joined(separator: "，")
    }

    var body: some View {
        Button { context.workspace.open(project: context.entry.id, thesis: thesis.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(thesis.text("statement")).font(.system(size: 17, weight: .semibold)).lineSpacing(5)
                    .foregroundStyle(hovered ? prefs.accent : Theme.ink).fixedSize(horizontal: false, vertical: true)
                Text(Self.facts(thesis, in: context)).font(.system(size: 13))
                    .foregroundStyle(["challenged", "refuted"].contains(thesis.text("status")) ? Theme.gold : Theme.muted)
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14).padding(.trailing, 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .overlay(alignment: .topTrailing) { InvestmentRecordMenu(context: context, record: thesis).padding(.top, 16) }
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        .accessibilityIdentifier("investment.thesis." + thesis.id)
    }
}

/// One judgement with what speaks for and against it. The review stands beside it.
struct JudgementPage<Notices: View>: View {
    @Environment(ReaderPreferences.self) private var prefs
    let context: InvestmentContext
    let thesis: InvestmentRecord
    @ViewBuilder let notices: () -> Notices
    @State private var position: String?

    var body: some View {
        let project = context.project
        let pairs = project.evidence(for: "thesis", thesis.id)
        PageFrame(column: context.editable, position: $position) { shape in
            PageLink(project.info.name) { context.workspace.open(project: context.entry.id) }
            Text(thesis.text("statement")).font(.system(size: 27, weight: .bold)).lineSpacing(7)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
            PageStatus(text: ([InvestmentLabel.value("status", thesis.text("status")), "上次确认 " + InvestmentLabel.date(thesis.at, in: context.zone)]
                + [thesis.data?["nextReview"]?.string.map { "下次复核 " + $0 }].compactMap { $0 }).joined(separator: "，")) {
                InvestmentRecordMenu(context: context, record: thesis)
            }.padding(.bottom, 10)
            notices()
            if let reason = thesis.data?["reason"]?.string {
                Text("理由：" + reason).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            }
            ForEach(thesis.data?.strings("conditions") ?? [], id: \.self) { id in
                if let condition = project.record("condition", id) {
                    Text("条件：" + condition.text("text")).font(.callout).foregroundStyle(Theme.muted).padding(.vertical, 3)
                }
            }
            let sides = shape.width >= 620 ? AnyLayout(HStackLayout(alignment: .top, spacing: 36)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            sides {
                evidence("supports", pairs, empty: "暂无支持的证据")
                evidence("opposes", pairs, empty: "暂无反驳的证据")
            }
            if pairs.contains(where: { $0.link.text("relation") == "context" }) { evidence("context", pairs, empty: "") }
            let twins = InvestmentEvidenceList.lookalikes(pairs.map(\.evidence), project.sources(pairs.map(\.evidence)), project)
            if !twins.isEmpty { InvestmentEvidenceList.hint(twins).padding(.top, 14) }
            if context.editable, !shape.hasColumn {
                VStack(alignment: .leading, spacing: 0) { ThesisReviewForm(context: context, thesis: thesis) }
                    .frame(maxWidth: 420, alignment: .leading).padding(.top, 44)
            }
        } side: {
            ThesisReviewForm(context: context, thesis: thesis)
        }
        .accessibilityIdentifier("investment.judgement")
    }

    private func evidence(_ relation: String, _ pairs: [(link: InvestmentRecord, evidence: InvestmentRecord)], empty: String) -> some View {
        let rows = pairs.filter { $0.link.text("relation") == relation }
        return VStack(alignment: .leading, spacing: 0) {
            PageHeading(text: InvestmentLabel.value("relation", relation)) {
                Text("\(rows.count) 条").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            if rows.isEmpty { Text(empty).foregroundStyle(Theme.muted).padding(.vertical, 8) }
            ForEach(rows, id: \.link.id) { InvestmentEvidenceRow(context: context, evidence: $0.evidence, relation: nil) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ThesisReviewForm: View {
    @Environment(ReaderPreferences.self) private var prefs
    let context: InvestmentContext
    let thesis: InvestmentRecord
    @State private var error = ""
    @State private var saving = false
    @State private var saved = false

    private var store: InvestmentStore { context.store }

    var body: some View {
        let id = context.entry.id
        let review = Binding { store.review(of: thesis, in: id) } set: { store.keep($0, in: id); saved = false }
        ColumnHeading("复核")
        ForEach(InvestmentSchema.choices("thesis", "status"), id: \.self) { status in
            let isOn = review.wrappedValue.status == status
            Button { review.wrappedValue.status = status } label: {
                HStack {
                    Text(InvestmentLabel.value("status", status)).foregroundStyle(isOn ? prefs.accent : Theme.ink)
                    Spacer()
                    if isOn { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(prefs.accent).accessibilityHidden(true) }
                }
                .font(.system(size: 14, weight: isOn ? .semibold : .regular))
                .padding(.horizontal, 10).frame(height: 34)
                .background(isOn ? Theme.soft : .clear, in: .rect(cornerRadius: 9)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, -10)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .accessibilityIdentifier("thesis.status." + status)
        }
        TextField("理由", text: review.reason, axis: .vertical).textFieldStyle(.plain).font(.system(size: 14)).lineLimit(3...8)
            .padding(10).background(Theme.soft, in: .rect(cornerRadius: 9)).padding(.top, 10)
            .accessibilityIdentifier("thesis.reason")
        HStack {
            Text("下次复核").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
            Spacer()
            Menu("选择日期") {
                ForEach([(7, "1 周后"), (30, "1 个月后"), (91, "3 个月后")], id: \.0) { days, name in
                    Button(name) { review.wrappedValue.next = InvestmentClock.day(InvestmentStore.today + days * 86_400, in: context.zone) }
                }
            }.menuStyle(.button).buttonStyle(.plain).fixedSize().foregroundStyle(prefs.accent).font(.system(size: 13.5, weight: .semibold))
        }.padding(.top, 16)
        InvestmentDateField(label: "下次复核", value: review.next).padding(.top, 6)
        if !error.isEmpty { Text(error).font(.callout).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true).padding(.top, 12) }
        HStack(spacing: 12) {
            PageButton("保存") { save(review.wrappedValue) }
                .disabled(saving || review.wrappedValue.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("thesis.save")
            if saving { ProgressView().controlSize(.small) }
            if saved { Text("已保存").font(.system(size: 13)).foregroundStyle(Theme.muted) }
        }.padding(.top, 16)
        Text("保留原判断也要写明理由。").font(.system(size: 12.5)).foregroundStyle(Theme.muted).padding(.top, 8)
    }

    private func save(_ review: ThesisReview) {
        (saving, error) = (true, "")
        Task {
            defer { saving = false }
            do {
                try await store.save(review, in: context.entry.id)
                // Without a connection it waits as a draft, which the page says at its top.
                saved = !store.drafts.contains { $0.project == context.entry.id && $0.changes.contains { $0.id == thesis.id } }
            } catch { self.error = error is SupersededThesis ? error.localizedDescription : InvestmentMessage.text(error, context.project) }
        }
    }
}
