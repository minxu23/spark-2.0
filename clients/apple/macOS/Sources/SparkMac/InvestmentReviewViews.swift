import AppKit
import SparkCore
import SwiftUI
import UniformTypeIdentifiers

/// Independent reviews and, for an investment proposal, the papers for the committee.
struct InvestmentReviews: View {
    let context: InvestmentContext

    var body: some View {
        let project = context.project, lead = context.editable && context.entry.lead
        let rounds = project.current("round").reversed(), memos = project.current("memo").reversed()
        VStack(alignment: .leading, spacing: 0) {
            InvestmentHeading("独立评审") { if lead { Button("发起评审…") { context.present(.round) } } }
            if rounds.isEmpty {
                Text("每个人先各自写下意见，所有人提交或截止之后才互相公开，避免后写的人受影响。").foregroundStyle(Theme.muted)
            }
            ForEach(Array(rounds)) { round in
                InvestmentRoundView(context: context, round: round)
                Theme.rule.frame(height: 1)
            }
            if project.info.enterprise {
                InvestmentHeading("决策材料") { if context.editable { Button("提交材料…") { context.present(.writeMemo) } } }
                if memos.isEmpty { Text("提交时会带上当时的方案、假设、测算、阻断项和全部反对意见。提交后不能修改，下一版会列出和上一版的差异。").foregroundStyle(Theme.muted) }
                ForEach(Array(memos)) { memo in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(memo.text("title"))
                            Text(InvestmentLabel.date(memo.at, in: context.zone) + "　·　" + context.entry.name(memo.author)).font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button("查看…") { context.present(.memo(memo)) }.accessibilityLabel("查看" + memo.text("title"))
                    }.padding(.vertical, 9)
                    Theme.rule.frame(height: 1)
                }
            }
        }
    }
}

struct InvestmentRoundView: View {
    let context: InvestmentContext
    let round: InvestmentRecord

    /// What somebody was asked to look for comes after what people think themselves.
    static func ordered(_ opinions: [InvestmentRecord]) -> [InvestmentRecord] { opinions.filter { !$0.challenges } + opinions.filter(\.challenges) }

    var body: some View {
        let project = context.project, state = project.state(of: round, at: InvestmentStore.today), live = context.current
        let role = context.current ? context.entry.role(in: round) : nil, mine = context.entry.opinion(in: round)
        let submitted = mine?.text("state") == "submitted"
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(round.text("question")).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer()
                // Looking back, the state of today would mislead.
                if live { InvestmentChip(text: state.state == "cancelled" ? "已取消" : state.open ? "已开启" : "已提交 \(state.submitted) / \(state.total)") }
            }
            Text("截止 " + round.text("due") + "　·　" + (round.data?["reviewers"]?.array ?? []).map {
                context.entry.name($0.text("member")) + "（" + InvestmentLabel.value("role", $0.text("role")) + "）"
            }.joined(separator: "、")).font(.callout).foregroundStyle(Theme.muted)
            let materials = round.data?.strings("materials") ?? []
            if !materials.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("材料").foregroundStyle(Theme.muted)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(materials, id: \.self) { id in
                            if let material = project.materials[id], material.available {
                                Button(material.title) { context.present(.material(material)) }.buttonStyle(.link).foregroundStyle(Theme.accent).lineLimit(1)
                            } else { Text(project.materials[id].map { $0.title + "（已撤回）" } ?? InvestmentLabel.unseen).foregroundStyle(Theme.muted) }
                        }
                    }
                }.font(.callout)
            }
            if let reason = round.data?["cancelled"]?.string { Text("取消原因：" + reason).textSelection(.enabled) }
            if live, state.sealed {
                Text("意见会在所有人提交后，或过了截止日期后公开。在那之前，负责人也只能看到人数。").font(.callout).foregroundStyle(Theme.muted)
                if let mine, submitted { InvestmentOpinionView(context: context, opinion: mine, replies: [], answering: false) }
            }
            HStack {
                if state.sealed, role != nil, !submitted {
                    Button(mine == nil ? "写意见…" : "继续写意见…") { context.present(.opinion(round)) }
                }
                if context.editable, state.state != "cancelled", context.workspace.jobs != nil, !materials.isEmpty {
                    Button("请模型评审…") { context.present(.critique(round)) }
                }
                if context.editable, context.entry.lead, state.sealed { Button("取消评审…") { context.present(.cancelRound(round)) } }
            }
            if state.open || !live {
                if live, let tally = state.tally { InvestmentTallyView(tally: tally, total: state.total) }
                if live, !submitted, let mine { Text("你的草稿没有在截止前提交，只有你能看到。").font(.callout).foregroundStyle(Theme.gold); InvestmentOpinionView(context: context, opinion: mine, replies: [], answering: false) }
                let opinions = project.current("opinion").filter { $0.text("round") == round.id && $0.text("state") == "submitted" }
                let first = opinions.filter { $0.data?["to"] == nil }
                ForEach(Self.ordered(first)) { opinion in
                    InvestmentOpinionView(context: context, opinion: opinion, replies: opinions.filter { $0.text("to") == opinion.id },
                                          answering: context.editable || role != nil)
                }
            }
        }.padding(.vertical, 14)
    }
}

/// Counts, never a verdict. People, models and those asked to object are kept apart.
struct InvestmentTallyView: View {
    struct Line: Equatable {
        enum Tone { case plain, muted, warning }
        let text: String
        var tone = Tone.plain
    }
    let tally: InvestmentTally
    let total: Int

    var lines: [Line] {
        let counts = tally.challenged ?? [], objected = counts.first ?? 0, asked = counts.count > 1 ? counts[1] : 0, voters = total - asked
        var result = [Line(text: "评审人 \(tally.people) / \(voters)　" + line(0))]
        if asked > 0 { result.append(.init(text: "反方 \(objected) / \(asked)，由评审发起时指定，不计入上面的人数")) }
        if tally.models > 0 { result.append(.init(text: "模型 \(tally.models)　" + line(1))) }
        result.append(.init(text: "引用证据 \(tally.evidence) 条，来自 \(tally.sources) 个独立来源", tone: .muted))
        if !tally.late.isEmpty { result.append(.init(text: "另有 \(tally.late.count) 份模型意见在开启后补充，没有计入。", tone: .muted)) }
        if tally.people < voters { result.append(.init(text: "有 \(voters - tally.people) 人没有在截止前提交。", tone: .warning)) }
        if objected < asked { result.append(.init(text: "指定的反方没有在截止前提交，这一轮缺少专门的反对意见。", tone: .warning)) }
        return result
    }

    private func line(_ index: Int) -> String {
        InvestmentSchema.choices("opinion", "stance").compactMap { stance in
            let count = tally.stances[stance].map { $0.indices.contains(index) ? $0[index] : 0 } ?? 0
            return count == 0 ? nil : InvestmentLabel.value("stance", stance) + " \(count)"
        }.joined(separator: "　")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(lines, id: \.text) { Text($0.text).foregroundStyle($0.tone == .muted ? Theme.muted : $0.tone == .warning ? Theme.gold : Theme.ink) }
        }.font(.callout).monospacedDigit().padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8))
    }
}

private struct InvestmentOpinionView: View {
    let context: InvestmentContext
    let opinion: InvestmentRecord
    let replies: [InvestmentRecord]
    let answering: Bool

    private var lateLocally: Bool {
        context.project.record("round", opinion.text("round")).map { context.project.state(of: $0, at: InvestmentStore.today) }?.tally?.late.contains(opinion.id) == true
    }

    var body: some View {
        let project = context.project, model = opinion.data?["model"]?.string, muted = project.isMuted(opinion)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(InvestmentLabel.value("role", opinion.text("role"))).fontWeight(.semibold)
                if !opinion.challenges { InvestmentChip(text: InvestmentLabel.value("stance", opinion.text("stance")), strong: opinion.text("stance") == "oppose") }
                if opinion.text("state") == "draft" { InvestmentChip(text: "草稿") }
                if project.told?.rounds[opinion.text("round")]?.tally?.late.contains(opinion.id) ?? lateLocally { InvestmentChip(text: "开启后补充") }
                Text([model.map { "模型 " + $0 } ?? context.entry.name(opinion.author), opinion.data?["cost"]?.string.map { "这次调用 " + $0 },
                      InvestmentLabel.date(opinion.at, in: context.zone)].compactMap { $0 }.joined(separator: "　·　")).font(.caption).foregroundStyle(Theme.muted)
            }
            if muted { Text(project.gone + "，模型根据它写的意见不再显示。").foregroundStyle(Theme.muted) } else {
                ForEach(Array((opinion.data?["points"]?.array ?? []).enumerated()), id: \.offset) { index, point in
                    InvestmentPointView(context: context, opinion: opinion, index: index, point: point)
                    ForEach(replies.filter { $0.data?["point"]?.integer == index }) { reply in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("回应：" + InvestmentLabel.value("reply", reply.text("reply")) + "　" + context.entry.name(reply.author)).font(.callout).foregroundStyle(Theme.muted)
                            ForEach(Array((reply.data?["points"]?.array ?? []).enumerated()), id: \.offset) { place, answer in
                                InvestmentPointView(context: context, opinion: reply, index: place, point: answer, plain: true)
                            }
                        }.padding(.leading, 22)
                    }
                    if answering { Button("回应这一条…") { context.present(.reply(opinion, index)) }.buttonStyle(.link).font(.callout).foregroundStyle(Theme.accent) }
                }
            }
        }.padding(.top, 8).padding(.leading, 12).overlay(alignment: .leading) { Theme.rule.frame(width: 2) }
    }
}

private struct InvestmentPointView: View {
    let context: InvestmentContext
    let opinion: InvestmentRecord
    let index: Int
    let point: InvestmentValue
    var plain = false

    private func remarks(_ evidence: InvestmentRecord) -> [String] {
        let project = context.project, now = project.record("evidence", evidence.id), material = evidence.text("material")
        let changed = now == nil ? "引用后已删除" : now?.data?["material"] == evidence.data?["material"] && now?.data?["position"] == evidence.data?["position"] ? "" : "引用后改过"
        let materials = project.record("round", opinion.text("round"))?.data?.strings("materials") ?? []
        let outside = !plain && !materials.isEmpty && project.materials[material] != nil && !materials.contains(material)
        return [changed, outside ? "不在本轮材料内" : ""].filter { !$0.isEmpty }
    }

    var body: some View {
        let project = context.project
        VStack(alignment: .leading, spacing: 4) {
            (Text(plain ? "" : InvestmentLabel.value("point", point.text("kind")) + "　").foregroundStyle(Theme.muted) + Text(point.text("text")))
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            ForEach(point.strings("evidence"), id: \.self) { id in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("证据").foregroundStyle(Theme.muted)
                    if let evidence = project.cited(id, by: opinion) {
                        // The passage of that moment, not the one the evidence points at now.
                        InvestmentSourceLink(context: context, evidence: evidence)
                        let notes = remarks(evidence)
                        if !notes.isEmpty { Text("（" + notes.joined(separator: "，") + "）").foregroundStyle(Theme.muted) }
                    } else { Text("已删除").foregroundStyle(Theme.muted) }
                }.font(.callout)
            }
            if point["material"] != nil {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("原文").foregroundStyle(Theme.muted)
                    InvestmentSourceLink(context: context, evidence: .init(type: "evidence", id: opinion.id + ".\(index)", rev: 0, at: opinion.at, author: opinion.author, seq: 0,
                                                                           data: ["material": point["material"] ?? .null, "position": point["position"] ?? .null]))
                }.font(.callout)
            }
        }
    }
}

// MARK: Forms

struct InvestmentRoundForm: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    @State private var question: String
    @State private var roles: [String: String] = [:]
    @State private var materials: Set<String> = []
    @State private var due: String
    @State private var error = ""
    @State private var saving = false
    @State private var key = InvestmentStore.newID("r")
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    init(store: InvestmentStore, entry: InvestmentStore.Entry) {
        self.store = store
        self.entry = entry
        _question = State(initialValue: entry.project.info.data.text("question"))
        _due = State(initialValue: InvestmentClock.day(InvestmentStore.today + 7 * 86_400, in: entry.project.info.zone))
    }

    /// Reviewers who can't read one of the chosen materials.
    private var blind: [String] {
        roles.keys.filter { member in
            materials.contains { id in
                guard let item = entry.project.materials[id], let viewers = item.viewers else { return false }
                return !viewers.contains(member) && item.owner != member && entry.project.info.lead != member
            }
        }.map(entry.name).sorted()
    }

    /// Somebody has to give a conclusion of their own.
    static func reviewed(_ roles: [String: String]) -> Bool { roles.values.contains { $0 != InvestmentSchema.challenger } }

    /// One person alone can't be asked to object to their own proposal.
    static func choices(_ entry: InvestmentStore.Entry) -> [String] {
        InvestmentSchema.choices("reviewer", "role").filter { $0 != InvestmentSchema.challenger || entry.renewal && entry.members.count > 1 }
    }

    var body: some View {
        let choices = Self.choices(entry)
        InvestmentFrame("发起独立评审", width: 600, error: error) {
            Text("问题、材料、评审人和截止日期在发起后不能修改，只能取消重来。").foregroundStyle(Theme.muted)
            InvestmentLabelled("请大家回答的问题") {
                TextEditor(text: $question).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 60).padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("请大家回答的问题")
            }
            InvestmentLabelled("评审人和角色") {
                ForEach(entry.members.sorted { $0.value < $1.value }, id: \.key) { member in
                    HStack {
                        Text(member.value).frame(width: 160, alignment: .leading)
                        Picker(member.value, selection: Binding(get: { roles[member.key] ?? "" }, set: { roles[member.key] = $0.isEmpty ? nil : $0 })) {
                            Text("不参加").tag("")
                            ForEach(choices, id: \.self) { Text(InvestmentLabel.value("role", $0)).tag($0) }
                        }.secondaryPicker().labelsHidden().fixedSize()
                    }
                }
                if entry.shared {
                    Text("只能查看项目的参与人也可以当评审人。" + (choices.contains(InvestmentSchema.challenger) ? "「反方」专门找反对的理由，意见单独列出，不计入支持和反对的人数。" : ""))
                        .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            InvestmentLabelled("截止日期") {
                InvestmentDateField(label: "截止日期", value: $due, required: true)
                Text("这一天结束后自动公开，按项目时区 \(entry.project.info.zone.identifier) 计算。").font(.caption).foregroundStyle(Theme.muted)
            }
            InvestmentLabelled("供评审的材料") {
                let items = entry.project.availableMaterials
                if items.isEmpty { Text("项目里还没有材料。").foregroundStyle(Theme.muted) }
                ForEach(items) { item in
                    Toggle(item.title, isOn: Binding(get: { materials.contains(item.id) }, set: { if $0 { materials.insert(item.id) } else { materials.remove(item.id) } }))
                }
                if !blind.isEmpty { Text(blind.joined(separator: "、") + "看不到其中的部分材料。").font(.callout).foregroundStyle(Theme.gold) }
            }
        } actions: {
            Button("发起") {
                guard Self.reviewed(roles) else { error = "除了反方，还要有一位评审人写自己的结论。"; return }
                let order = entry.project.availableMaterials.map(\.id).filter(materials.contains)
                let data: InvestmentValue = [
                    "question": .text(question), "materials": .list(order.map { .text($0) }), "due": .text(due), "timezone": .text(entry.project.info.zone.identifier),
                    "reviewers": .list(roles.sorted { $0.key < $1.key }.map { ["member": .text($0.key), "role": .text($0.value)] })
                ]
                saving = true
                Task {
                    defer { saving = false }
                    do { try await store.write(entry.id, [.init("round", key, data)]); dismiss() }
                    catch { self.error = InvestmentMessage.text(error, store.entry(entry.id)?.project) }
                }
            }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                .disabled(saving || roles.isEmpty || !SparkText.hasVisibleText(question))
        }.interactiveDismissDisabled()
    }
}

struct InvestmentCancelForm: View {
    let store: InvestmentStore
    let project: String
    let round: InvestmentRecord
    @State private var reason = ""
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        InvestmentFrame("取消评审？", error: error) {
            Text(round.text("question")).font(.headline)
            Text("已经提交的意见不会公开，也不能再提交。取消后不能恢复，需要时可以重新发起。").foregroundStyle(Theme.muted)
            InvestmentLabelled("取消原因") { TextField("取消原因", text: $reason, prompt: Text("所有参与人都会看到")).textFieldStyle(.roundedBorder).labelsHidden() }
        } actions: {
            Button("确认取消评审", role: .destructive) {
                saving = true
                Task {
                    defer { saving = false }
                    do { try await store.write(project, [.init("round", round.id, base: round.rev, round.data?.setting("cancelled", .text(reason)))]); dismiss() }
                    catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) }
                }
            }.disabled(saving || !SparkText.hasVisibleText(reason))
        }
    }
}

/// Which passages of the project a statement rests on.
private struct InvestmentEvidencePicker: View {
    let project: InvestmentProject
    @Binding var chosen: [String]

    var body: some View {
        let items = project.current("evidence")
        DisclosureGroup("引用证据" + (chosen.isEmpty ? "" : "（\(chosen.count)）")) {
            VStack(alignment: .leading, spacing: 6) {
                if items.isEmpty { Text("项目里还没有证据。可以先从材料里摘录。").foregroundStyle(Theme.muted) }
                ForEach(items) { item in
                    Toggle(project.label(item), isOn: Binding(get: { chosen.contains(item.id) }, set: { on in
                        chosen = chosen.filter { $0 != item.id } + (on ? [item.id] : [])
                    })).toggleStyle(.checkbox)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        }.font(.callout)
    }
}

struct InvestmentOpinionForm: View {
    let workspace: Workspace
    let project: String
    let round: InvestmentRecord
    private struct Row: Identifiable {
        let id = UUID()
        var kind = "reason"
        var text = ""
        var evidence: [String] = []
    }
    @State private var stance = ""
    @State private var rows = [Row()]
    @State private var base = 0
    @State private var key = InvestmentStore.newID("o")
    @State private var error = ""
    @State private var saving = false
    /// Said once, before a risk review goes out without one of its usual parts.
    @State private var asked = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs
    private var store: InvestmentStore { workspace.research }
    private static let risks = ["failure", "indicator", "mitigation", "residual"]

    var body: some View {
        if let entry = store.entry(project) {
            if let role = entry.role(in: round), entry.project.state(of: round, at: InvestmentStore.today).sealed, entry.opinion(in: round)?.text("state") != "submitted" {
                InvestmentFrame("写评审意见", width: 640, error: error) {
                    Text(round.text("question")).font(.headline).textSelection(.enabled)
                    Text("你的角色是「" + InvestmentLabel.value("role", role) + "」。提交后不能修改。所有人提交或截止之后，其他人才能看到。").foregroundStyle(Theme.muted)
                    let materials = (round.data?.strings("materials") ?? []).map { entry.project.materials[$0]?.title ?? InvestmentLabel.unseen }
                    if !materials.isEmpty { Text("供评审的材料：" + materials.joined(separator: "、")).font(.callout) }
                    if role == InvestmentSchema.challenger {
                        Text("请找出最有力的反对理由，并尽量引用证据。这是指定的任务，不代表你本人的结论，也不计入支持和反对的人数。").fixedSize(horizontal: false, vertical: true)
                    } else {
                        InvestmentLabelled("结论") {
                            Picker("结论", selection: $stance) {
                                Text("请选择").tag("")
                                ForEach(InvestmentSchema.choices("opinion", "stance"), id: \.self) { Text(InvestmentLabel.value("stance", $0)).tag($0) }
                            }.secondaryPicker().labelsHidden().fixedSize()
                        }
                    }
                    ForEach($rows) { $row in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Picker("这一条是", selection: $row.kind) {
                                    ForEach(InvestmentSchema.choices("point", "kind"), id: \.self) { Text(InvestmentLabel.value("point", $0)).tag($0) }
                                }.secondaryPicker().labelsHidden().fixedSize()
                                Spacer()
                                if rows.count > 1 { Button("去掉") { rows.removeAll { $0.id == row.id } }.buttonStyle(.link).foregroundStyle(Theme.accent) }
                            }
                            TextEditor(text: $row.text).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 54).padding(4)
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel(InvestmentLabel.value("point", row.kind))
                            InvestmentEvidencePicker(project: entry.project, chosen: $row.evidence)
                        }.padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
                    }
                    Button("再加一条") { rows.append(Row(kind: "failure")) }.disabled(rows.count >= 20)
                } actions: {
                    Button("存为草稿") { save("draft", role) }.disabled(saving || !filled)
                    Button("提交") { save("submitted", role) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                        .disabled(saving || !filled || stance.isEmpty && role != InvestmentSchema.challenger)
                }
                .interactiveDismissDisabled()
                .keepsUnsaved("没有保存的评审意见", when: filled)
                .onAppear { restore(entry) }
            } else {
                InvestmentFrame("写评审意见") {
                    Text("这一轮已经开启、取消，或者你已经提交过意见。")
                    // The round may have ended while the person was writing.
                    if filled {
                        Text("没有提交的内容还在下面，可以复制到别处。").foregroundStyle(Theme.muted)
                        Text(rows.map(\.text).filter(SparkText.hasVisibleText).joined(separator: "\n\n")).textSelection(.enabled)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8))
                    }
                }
                .interactiveDismissDisabled(filled)
            }
        }
    }

    private var filled: Bool { rows.contains { SparkText.hasVisibleText($0.text) } }

    private func restore(_ entry: InvestmentStore.Entry) {
        // The form can come back after the project was closed for a while. What was typed stays.
        guard base == 0, !filled else { return }
        guard let draft = entry.opinion(in: round) else {
            rows = Self.kinds(entry.role(in: round) ?? "").map { Row(kind: $0) }
            return
        }
        (key, base, stance) = (draft.id, draft.rev, draft.text("stance"))
        rows = (draft.data?["points"]?.array ?? []).map { Row(kind: $0.text("kind"), text: $0.text("text"), evidence: $0.strings("evidence")) }
        if rows.isEmpty { rows = [Row()] }
    }

    /// What a role is asked for. Leaving one empty is possible.
    static func kinds(_ role: String) -> [String] { role == "risk" ? risks : role == InvestmentSchema.challenger ? ["failure"] : ["reason"] }

    /// Objections somebody was asked to look for aren't their own conclusion, so they carry none.
    static func opinion(_ round: String, _ role: String, _ state: String, stance: String, _ points: [InvestmentValue]) -> InvestmentValue {
        let data: InvestmentValue = ["round": .text(round), "state": .text(state), "role": .text(role), "points": .list(points)]
        return data.setting("stance", stance.isEmpty || role == InvestmentSchema.challenger ? nil : .text(stance))
    }

    private func save(_ state: String, _ role: String) {
        let points = rows.filter { SparkText.hasVisibleText($0.text) }.map { row -> InvestmentValue in
            let point: InvestmentValue = ["kind": .text(row.kind), "text": .text(row.text)]
            return point.setting("evidence", row.evidence.isEmpty ? nil : .list(row.evidence.map { .text($0) }))
        }
        let missing = role == "risk" ? Self.risks.filter { kind in !points.contains { $0.text("kind") == kind } } : []
        if state == "submitted", !missing.isEmpty, !asked {
            asked = true
            error = "风险评审通常还要写：" + missing.map { InvestmentLabel.value("point", $0) }.joined(separator: "、") + "。确实没有的话，再点一次「提交」。"
            return
        }
        let data = Self.opinion(round.id, role, state, stance: stance, points)
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do {
                try await store.write(project, [.init("opinion", key, base: base, data)])
                dismiss()
            } catch {
                self.error = InvestmentMessage.text(error, store.entry(project)?.project)
                guard (error as? InvestmentProblem)?.reason == "revision_conflict" else { return }
                await store.load(open: project)
                if let other = store.entry(project)?.opinion(in: round) {
                    (key, base) = (other.id, other.rev)
                    self.error = "草稿刚在别处改过。再次保存会用这里的内容。"
                }
            }
        }
    }
}

struct InvestmentReplyForm: View {
    let store: InvestmentStore
    let project: String
    let opinion: InvestmentRecord
    let point: Int
    @State private var reply = "accept"
    @State private var text = ""
    @State private var evidence: [String] = []
    @State private var error = ""
    @State private var saving = false
    @State private var key = InvestmentStore.newID("o")
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let entry = store.entry(project), let points = opinion.data?["points"]?.array, points.indices.contains(point) {
            InvestmentFrame("回应这一条意见", width: 600, error: error) {
                Text(InvestmentLabel.value("point", points[point].text("kind")) + "：" + points[point].text("text"))
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8)).textSelection(.enabled)
                InvestmentLabelled("回应") {
                    Picker("回应", selection: $reply) {
                        ForEach(InvestmentSchema.choices("opinion", "reply"), id: \.self) { Text(InvestmentLabel.value("reply", $0)).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                InvestmentLabelled("说明") {
                    TextEditor(text: $text).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 70).padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("说明")
                }
                InvestmentEvidencePicker(project: entry.project, chosen: $evidence)
                Text("回应必须引用至少一条证据。保存后不能修改，原来的意见也会保留。").font(.caption).foregroundStyle(Theme.muted)
            } actions: {
                Button("保存") {
                    let answer: InvestmentValue = ["kind": "reason", "text": .text(text), "evidence": .list(evidence.map { .text($0) })]
                    let data: InvestmentValue = ["round": .text(opinion.text("round")), "state": "submitted", "to": .text(opinion.id), "point": .int(point),
                                                 "reply": .text(reply), "points": [answer]]
                    saving = true
                    Task {
                        defer { saving = false }
                        do { try await store.write(project, [.init("opinion", key, data)]); dismiss() }
                        catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) }
                    }
                }.keyboardShortcut(.defaultAction).disabled(saving || evidence.isEmpty || !SparkText.hasVisibleText(text))
            }.interactiveDismissDisabled().keepsUnsaved("没有保存的回应", when: SparkText.hasVisibleText(text))
        }
    }
}

struct InvestmentCritiqueSheet: View {
    let workspace: Workspace
    let project: String
    let round: InvestmentRecord
    @State private var role = "risk"
    @State private var chosen = Set<String>()
    @State private var error = ""
    @State private var work: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs
    private var store: InvestmentStore { workspace.research }

    var body: some View {
        if let entry = store.entry(project), let target = workspace.jobs?.target(.report) {
            let ids = round.data?.strings("materials") ?? []
            let materials = ids.compactMap { entry.project.materials[$0] }.filter { entry.project.isReadable($0.id) }
            let order = materials.map(\.id).filter(chosen.contains), refused = store.refused(entry.project, order, by: target)
            let request = store.critique(project, round, role: role, order, target)
            InvestmentFrame("请模型评审", width: 640, error: error) {
                Text("模型只看到问题和选中的材料，看不到其他人的意见。每条意见都要逐字对上原文，对不上的会丢弃。模型的意见单独计数，不算评审人；同一个模型担任几个角色仍只算一个。")
                    .foregroundStyle(Theme.muted)
                Text(round.text("question")).font(.headline)
                InvestmentLabelled("角色") {
                    Picker("角色", selection: $role) {
                        ForEach(InvestmentCritique.roles, id: \.self) { Text(InvestmentLabel.value("role", $0)).tag($0) }
                    }.secondaryPicker().labelsHidden().fixedSize()
                }
                InvestmentLabelled("交给模型的材料") {
                    if materials.isEmpty { Text("这一轮没有可以读取的材料。").foregroundStyle(Theme.muted) }
                    ForEach(materials) { item in
                        Toggle(isOn: Binding(get: { chosen.contains(item.id) }, set: { choose(item, $0) })) {
                            Text(item.title + "　") + Text(InvestmentLabel.value("model", entry.project.processing([item.id]).rawValue)).font(.caption).foregroundStyle(Theme.muted)
                        }.toggleStyle(.checkbox)
                    }
                }
                Theme.rule.frame(height: 1)
                Text("发送到　" + target.description).fontWeight(.medium).textSelection(.enabled)
                if target.model.isEmpty { Text("还没有设置模型。请到「我的」的「助手与模型」里，为「深度研究与报告」选择模型。").foregroundStyle(Theme.gold) }
                if !refused.isEmpty {
                    Text("不会发送。以下材料不允许交给这个模型，请去掉后再试：" + refused.map(\.title).joined(separator: "、")).foregroundStyle(Theme.gold)
                }
                if let request {
                    Text(request.estimate).foregroundStyle(Theme.muted)
                    ForEach(request.excerpts, id: \.material) { item in
                        Text(item.title + "：" + (item.text.count < item.total ? "发送前 \(item.text.count) 字，全文 \(item.total) 字" : "全文 \(item.total) 字")).font(.callout)
                    }
                    DisclosureGroup("查看将要发送的全部内容") {
                        ScrollView {
                            Text(request.instruction + "\n\n" + request.context).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: 180).padding(8).background(Theme.soft, in: .rect(cornerRadius: 6))
                    }
                } else if !order.isEmpty && refused.isEmpty && error.isEmpty { ProgressView("正在读取正文…").controlSize(.small) }
                if work != nil { ProgressView("正在等待模型回答…").controlSize(.small) }
            } actions: {
                Button(target.provider == .local ? "开始评审" : "确认并发送") { if let request { send(request) } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                    .disabled(work != nil || request == nil || target.model.isEmpty)
            }
            .onDisappear { work?.cancel() }
        } else { InvestmentFrame("请模型评审") { Text("请先打开资料库，并在「我的」里配置模型。") } }
    }

    private func choose(_ item: InvestmentMaterial, _ on: Bool) {
        error = ""
        guard on else { chosen.remove(item.id); return }
        chosen.insert(item.id)
        Task { do { try await store.fetch(project, item) } catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) } }
    }

    private func send(_ request: InvestmentCritique.Request) {
        error = ""
        work = Task {
            defer { work = nil }
            do {
                let dropped = try await store.critique(request, current: { workspace.jobs?.target(.report) ?? request.target })
                let open = store.entry(project).flatMap { entry in
                    entry.project.record("round", request.round).map { entry.project.state(of: $0, at: InvestmentStore.today).open }
                } == true
                store.notice = .init(project: project, text: "已收到模型的评审意见。" + (dropped == 0 ? "" : "有 \(dropped) 条对不上原文，已丢弃。") + (open ? "评审已经开启，这份意见不计入统计。" : "评审开启后才会显示。"))
                dismiss()
            } catch is CancellationError {} catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) }
        }
    }
}

// MARK: Committee papers

struct InvestmentMemoForm: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    @State private var draft: InvestmentValue
    @State private var opened: InvestmentValue
    @State private var error = ""
    @State private var saving = false
    @State private var key = InvestmentStore.newID("b")
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    init(store: InvestmentStore, entry: InvestmentStore.Entry) {
        self.store = store
        self.entry = entry
        // The next version starts from the last one, so only what changed has to be written.
        var data = entry.project.current("memo").last?.data.map(InvestmentSchema.sent) ?? ["title": "", "request": ""]
        if let option = data["option"]?.string, entry.project.record("option", option) == nil { data = data.setting("option", nil) }
        _draft = State(initialValue: data)
        _opened = State(initialValue: data)
    }

    var body: some View {
        let project = entry.project, blockers = project.blocking
        let sealed = project.current("round").filter { project.state(of: $0, at: InvestmentStore.today).sealed }
        InvestmentFrame("提交决策材料", width: 640, error: error) {
            Text("保存时会记下当时的方案、假设、测算、前提条件和未关闭的问题，并逐字列出已经公开的反对意见。提交后不能修改。").foregroundStyle(Theme.muted)
            if !blockers.isEmpty { Text("还有 \(blockers.count) 项阻断没有关闭，会在材料里列出。").foregroundStyle(Theme.gold) }
            if !sealed.isEmpty { Text("有 \(sealed.count) 轮评审还没有开启，里面的意见不会列入。").foregroundStyle(Theme.gold) }
            InvestmentFields(type: "memo", fields: InvestmentField.all("memo", editing: false), draft: $draft, entry: entry)
        } actions: {
            Button("提交") {
                saving = true
                Task {
                    defer { saving = false }
                    do { try await store.write(entry.id, [.init("memo", key, draft.tidied)]); dismiss() }
                    catch { self.error = InvestmentMessage.text(error, store.entry(entry.id)?.project) }
                }
            }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                .disabled(saving || !SparkText.hasVisibleText(draft.text("title")) || !SparkText.hasVisibleText(draft.text("request")))
        }.interactiveDismissDisabled().keepsUnsaved("没有提交的决策材料", when: draft != opened)
    }
}

struct InvestmentMemoBody: View {
    let entry: InvestmentStore.Entry
    let memo: InvestmentRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(InvestmentMemoText.sections(entry, memo), id: \.title) { section in
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct InvestmentMemoSheet: View {
    let entry: InvestmentStore.Entry
    let memo: InvestmentRecord
    @State private var message = ""
    @State private var copying = false
    @State private var confirming = false
    @State private var working = false

    var body: some View {
        InvestmentFrame(memo.text("title"), width: 760, error: message) {
            HStack {
                Text(InvestmentLabel.date(memo.at, in: entry.project.info.zone) + "　·　" + entry.name(memo.author)).foregroundStyle(Theme.muted)
                Spacer()
                Button("复制…") { (copying, confirming) = (true, true) }.disabled(working)
                Button("存为 Markdown…") { (copying, confirming) = (false, true) }.disabled(working)
            }
            .confirmationDialog(copying ? "复制全文？" : "存为文件？", isPresented: $confirming) {
                Button(copying ? "复制" : "选择位置…") { Task { await export() } }
                Button("取消", role: .cancel) {}
            } message: { Text("内容会离开 Spark，之后撤回材料或收回权限都影响不到它。请只发给可以看到这些内容的人。") }
            Text("内容来自提交那一刻的记录，后来的修改不会改变它。").font(.caption).foregroundStyle(Theme.muted)
            InvestmentMemoBody(entry: entry, memo: memo)
        }
    }

    private func export() async {
        working = true
        defer { working = false }
        do {
            // The service checks access again and notes the export. A project of this Mac has nobody else to ask.
            let hidden = try await entry.remote?.link.api.exportMemo(entry.remote?.key ?? "", memo.id) ?? []
            let text = InvestmentMemoText.markdown(entry, memo, hidden: Set(hidden))
            guard copying else { return await save(text) }
            NSPasteboard.general.clearContents()
            message = NSPasteboard.general.setString(text, forType: .string) ? "已复制。" : "没有复制成功，请重试。"
        } catch { message = InvestmentMessage.text(error, entry.project) }
    }

    private func save(_ text: String) async {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = memo.text("title").replacing("/", with: "_") + ".md"
        guard await panel.begin() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            message = "已保存到 " + url.lastPathComponent + "。"
        } catch { message = error.localizedDescription }
    }
}
