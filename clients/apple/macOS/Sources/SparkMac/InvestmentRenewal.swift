import SparkCore
import SwiftUI

// Who answers for a decision, looking back on it, and deciding again as if for the first time.

extension InvestmentRecord {
    /// Written by someone who was asked to object.
    var challenges: Bool { type == "opinion" && text("role") == InvestmentSchema.challenger }

    /// What an outcome says about the reasons and the work of that time.
    func lookedBack(next: Bool = true) -> [String] {
        [data?["stands"]?.string.map { "当时的理由：" + InvestmentLabel.value("stands", $0) },
         data?["process"]?.string.map { "当时的过程：" + InvestmentLabel.value("process", $0) },
         text("kind") == "outcome" && next ? data?["nextReview"]?.string.map { "下次回看：" + $0 } : nil].compactMap { $0 }
    }

    /// The decision a look back or a correction belongs to, or else itself.
    var decisionID: String { data?["about"]?.string ?? id }

    /// The day a decision was made, or else entered.
    func dated(in zone: TimeZone) -> String { data?["date"]?.string ?? InvestmentClock.day(at, in: zone) }

    /// What was decided, in a word.
    var verdict: String {
        data?["conclusion"]?.string.map { InvestmentLabel.value("conclusion", $0) } ?? data?["action"]?.string.map { InvestmentLabel.value("action", $0) }
            ?? InvestmentLabel.value("kind", text("kind"))
    }
}

extension InvestmentStore.Entry {
    /// What a decision rests on. Changes of who does what by when say nothing about whether it still holds.
    private static let assumed = ["thesis", "condition", "observation", "calculation", "outlook", "option"]
    private static let routine: Set = ["owner", "due", "nextReview", "reason", "signal", "note", "correction", "feed"]

    /// What became different between a decision and a later one, or today. The same as `changedAfter` on the web page.
    func changes(since decision: InvestmentRecord, until later: InvestmentRecord? = nil) -> [String] {
        /// In the order of the snapshot. A version that can't be read is kept without one, so it doesn't look new.
        func kept(_ item: InvestmentRecord) -> [(key: String, record: InvestmentRecord?)] {
            (item.data?["snapshot"]?["records"]?.array ?? []).compactMap { pointer in
                guard pointer.array.count == 3, let type = pointer.array[0].string, Self.assumed.contains(type), let id = pointer.array[1].string else { return nil }
                return (type + ":" + id, project.versions(type, id).first { $0.rev == pointer.array[2].integer })
            }
        }
        let before = kept(decision), after = later.map(kept) ?? Self.assumed.flatMap(project.current).map { ($0.key, $0) }
        let now = Dictionary(after.map { ($0.key, $0.record) }, uniquingKeysWith: { first, _ in first }), known = Set(before.map(\.key))
        var lines = before.compactMap { key, old -> String? in
            guard let old, old.data != nil else { return nil }
            // Named as it read then.
            let title = InvestmentLabel.type(old.type) + "「" + project.label(old) + "」"
            guard let new = now[key] ?? nil, new.data != nil else { return title + "：后来删除" }
            let found = new.rev == old.rev ? [] : InvestmentHistory.compared(new, old, in: self).filter { !Self.routine.contains($0.key) }.map(\.line)
            if !found.isEmpty { return ([title] + found).joined(separator: "\n　") }
            return old.type == "calculation" && old.data?["result"] != new.data?["result"] ? title + "：用到的数值变了" : nil
        }
        let added = Self.assumed.compactMap { type -> String? in
            let count = after.count { $0.record?.type == type && !known.contains($0.key) }
            return count == 0 ? nil : InvestmentLabel.type(type) + " \(count)"
        }
        if !added.isEmpty { lines.append("后来新增：" + added.joined(separator: "、")) }
        return lines
    }
}

/// The reason of an earlier decision, with what was corrected since.
struct InvestmentReasoned: View {
    let entry: InvestmentStore.Entry
    let decision: InvestmentRecord

    var body: some View {
        let project = entry.project
        VStack(alignment: .leading, spacing: 6) {
            Text(decision.dated(in: project.info.zone) + "　" + decision.verdict).fontWeight(.medium)
            Text("当时的理由：" + decision.text("reason"))
            ForEach(project.corrections(of: decision)) { Text("后来更正：" + $0.text("reason")) }
            if let memo = project.record("memo", decision.text("memo")) { Text("依据的决策材料：" + memo.text("title")).font(.callout).foregroundStyle(Theme.muted) }
        }
        .lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8))
    }
}

/// The own answer first, then the earlier decision and what became different.
struct InvestmentRenewal: View {
    let entry: InvestmentStore.Entry
    let afresh: String
    let decision: InvestmentRecord
    let changes: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("如果今天第一次看：" + afresh).lineSpacing(3)
            Text("上次的决议").font(.headline).accessibilityAddTraits(.isHeader)
            InvestmentReasoned(entry: entry, decision: decision)
            Text("上次的依据后来有哪些变化").font(.headline).accessibilityAddTraits(.isHeader)
            if changes.isEmpty { Text("没有变化。").foregroundStyle(Theme.muted) }
            ForEach(Array(changes.enumerated()), id: \.offset) { Text($0.element).lineSpacing(3) }
        }.fixedSize(horizontal: false, vertical: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Asks for the own view before the earlier reasons can be seen, then opens the form of the new resolution.
struct InvestmentRenewForm: View {
    let store: InvestmentStore
    let project: String
    let decision: InvestmentRecord
    @State private var afresh = ""
    @State private var error = ""
    @State private var next: InvestmentForm.Request?
    @Environment(ReaderPreferences.self) private var prefs
    private static let question = "如果今天第一次看，还会这样决定吗？为什么？"

    /// The second step can't change the answer, so what the project would refuse is said here.
    static func problem(_ text: String) -> String? {
        if !SparkText.hasVisibleText(text) { return "请先写自己的看法。" }
        let count = SparkText.trimECMAScriptWhitespace(text).unicodeScalars.count
        return count > 4000 ? "最多 4000 字，现在有 \(count) 字。" : nil
    }

    static func request(_ decision: InvestmentRecord, _ afresh: String) -> InvestmentForm.Request {
        .init(type: "decision", preset: ["kind": "resolution", "action": .null, "conclusion": "deferred", "renews": .text(decision.id),
                                         "afresh": .text(SparkText.trimECMAScriptWhitespace(afresh))], title: "重新论证")
    }

    var body: some View {
        if let next { InvestmentForm(store: store, project: project, request: next) } else {
            InvestmentFrame("重新论证", error: error) {
                Text("先写自己的看法，再看上次的理由和后来的变化。上次的决议不会改动，它的复核提醒也照旧。").foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                InvestmentLabelled(Self.question) {
                    TextEditor(text: $afresh).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 110).padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel(Self.question)
                }
            } actions: {
                Button("继续") {
                    error = Self.problem(afresh) ?? ""
                    if error.isEmpty { next = Self.request(decision, afresh) }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
            }
            .interactiveDismissDisabled(SparkText.hasVisibleText(afresh))
            .keepsUnsaved("没有保存的重新论证", when: SparkText.hasVisibleText(afresh))
            .onChange(of: afresh) { error = "" }
        }
    }
}

struct InvestmentRenewedSheet: View {
    let entry: InvestmentStore.Entry
    let decision: InvestmentRecord

    var body: some View {
        InvestmentFrame("重新论证", width: 600) {
            if let earlier = entry.project.record("decision", decision.text("renews")) {
                // Up to that decision, not up to today.
                InvestmentRenewal(entry: entry, afresh: decision.text("afresh"), decision: earlier, changes: entry.changes(since: earlier, until: decision))
            }
        }
    }
}

/// Under the first line of a resolution: who it is of, and what it decided again.
struct InvestmentDuties: View {
    let context: InvestmentContext
    let decision: InvestmentRecord

    var body: some View {
        let people = [("proposer", "提出人 "), ("owner", "担责人 ")].compactMap { key, title in decision.data?[key]?.string.map { title + context.entry.name($0) } }
        if !people.isEmpty { Text(people.joined(separator: " · ")).font(.callout).foregroundStyle(Theme.muted) }
        if let earlier = context.project.record("decision", decision.text("renews")) {
            Button("重新论证了 " + earlier.dated(in: context.zone) + " 的决议") { context.present(.renewed(decision)) }.buttonStyle(.link).foregroundStyle(Theme.accent)
            Text("如果今天第一次看：" + decision.text("afresh")).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Projects whose last resolution was a no or not yet.
struct InvestmentPassedList: View {
    let items: [InvestmentStore.Passed]
    let open: (String) -> Void

    /// When to look back, or that nobody set a day.
    static func schedule(_ item: InvestmentStore.Passed) -> String {
        let text = item.next.isEmpty ? (item.outcome == nil ? "没有定回看日期" : "已回看，没有定下次日期") : (item.due ? "应在 " : "下次在 ") + item.next + " 回看"
        return text + (item.due && item.archived ? "。项目已归档，先恢复才能记录" : "")
    }

    var body: some View {
        Text("没有推进的项目　\(items.count)").font(.system(size: 13, weight: .semibold)).padding(.top, 10).accessibilityAddTraits(.isHeader)
        Text("最近一次决议是否决或暂缓的项目。到期后回答：当时的理由现在还成立吗？").font(.callout).foregroundStyle(Theme.muted).padding(.top, 4)
        ForEach(items) { item in
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Button(item.name) { open(item.id) }.buttonStyle(.link).foregroundStyle(Theme.accent)
                    Text([item.decision.dated(in: item.zone), item.decision.verdict, item.archived ? "已归档" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted)
                    if item.due { InvestmentChip(text: "该回看了", strong: true) }
                }
                Group {
                    Text("当时的理由：" + item.decision.text("reason"))
                    ForEach(Array(item.corrections.enumerated()), id: \.offset) { Text("后来更正：" + $0.element) }
                    if !item.memo.isEmpty { Text("依据的决策材料：" + item.memo).foregroundStyle(Theme.muted) }
                    if let outcome = item.outcome { Text((["最近一次回看：" + outcome.text("reason")] + outcome.lookedBack(next: false)).joined(separator: "\n")) }
                }.fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(Self.schedule(item)).font(.callout).foregroundStyle(Theme.muted)
            }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            Theme.rule.frame(height: 1)
        }
    }
}
