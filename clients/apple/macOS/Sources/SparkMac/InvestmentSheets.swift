import SparkCore
import SwiftUI

struct InvestmentSheetView: View {
    let workspace: Workspace
    let project: String
    let sheet: InvestmentSheet
    let present: (InvestmentSheet?) -> Void

    var body: some View {
        let store = workspace.research
        if let entry = store.entry(project) {
            switch sheet {
            case .form(let request): InvestmentForm(store: store, project: project, request: request)
            case .quote(let evidence): InvestmentReader(workspace: workspace, entry: entry, material: entry.project.materials[evidence.text("material")], evidence: evidence)
            case .excerpt(let evidence): InvestmentExcerptSheet(entry: entry, evidence: evidence)
            case .material(let material): InvestmentReader(workspace: workspace, entry: entry, material: material, evidence: nil)
            case .review(let signal): InvestmentReviewSheet(workspace: workspace, project: project, signal: signal)
            case .history(let type, let id): InvestmentHistorySheet(entry: entry, type: type, id: id)
            case .snapshot(let decision): InvestmentSnapshotSheet(entry: entry, decision: decision)
            case .info: InvestmentInfoForm(store: store, entry: entry) { _ in }
            case .manual: InvestmentManualForm(store: store, project: project)
            case .permission(let material): InvestmentPermissionForm(store: store, project: project, material: material)
            case .withdraw(let material): InvestmentWithdrawForm(store: store, entry: entry, material: material)
            case .members: InvestmentMembersForm(store: store, entry: entry)
            case .track(let track): InvestmentTrackForm(store: store, entry: entry, track: track)
            case .export: InvestmentExportSheet(store: store, entry: entry)
            case .suggest: InvestmentSuggestSheet(workspace: workspace, project: project)
            case .questions: InvestmentQuestionSheet(store: store, entry: entry)
            case .sources: InvestmentSourcesSheet()
            case .importing: InvestmentImportSheet(store: store, project: project)
            case .intake: InvestmentIntakeSheet(store: store, project: project)
            case .subjects: InvestmentSubjectsForm(store: store, entry: entry)
            case .assign: InvestmentAssignForm(store: store, entry: entry)
            case .starters: InvestmentStarterSheet(store: store, project: project)
            case .preview: InvestmentPreviewForm(store: store, project: project)
            case .calculation(let record): InvestmentCalculationForm(store: store, project: project, record: record)
            case .plan(let record): InvestmentPlanSheet(workspace: workspace, project: project, record: record)
            case .round: InvestmentRoundForm(store: store, entry: entry)
            case .cancelRound(let round): InvestmentCancelForm(store: store, project: project, round: round)
            case .opinion(let round): InvestmentOpinionForm(workspace: workspace, project: project, round: round)
            case .critique(let round): InvestmentCritiqueSheet(workspace: workspace, project: project, round: round)
            case .reply(let opinion, let point): InvestmentReplyForm(store: store, project: project, opinion: opinion, point: point)
            case .writeMemo: InvestmentMemoForm(store: store, entry: entry)
            case .memo(let memo): InvestmentMemoSheet(entry: entry, memo: memo)
            case .renew(let decision): InvestmentRenewForm(store: store, project: project, decision: decision)
            case .renewed(let decision): InvestmentRenewedSheet(entry: entry, decision: decision)
            case .longReport: InvestmentLongReportSheet(workspace: workspace, project: project)
            }
        } else { InvestmentFrame("项目不可用") { Text(project.contains("/") ? "你已不在这个项目里，或者项目已被移除。" : "项目文件已被移动或删除。") } }
    }
}

/// Common layout: a title, scrolling content, one line for errors and the buttons.
struct InvestmentFrame<Content: View, Actions: View>: View {
    let title: String
    let width: CGFloat
    let error: String
    /// False once there is nothing left to cancel and `actions` holds the button that closes.
    let cancels: Bool
    let content: Content
    let actions: Actions
    @Environment(\.dismiss) private var dismiss

    init(_ title: String, width: CGFloat = 520, error: String = "", cancels: Bool = true, @ViewBuilder content: () -> Content,
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.width = width
        self.error = error
        self.cancels = cancels
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 2).padding(.trailing, 12)
            }
            if !error.isEmpty { Text(error).foregroundStyle(Theme.gold).textSelection(.enabled).padding(.top, 10) }
            HStack {
                Spacer()
                if cancels { Button(Actions.self == EmptyView.self ? "关闭" : "取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction) }
                actions
            }.padding(.top, 16)
        }
        .padding(24).frame(width: width).frame(minHeight: 300, maxHeight: 660)
        .background(Theme.paper).foregroundStyle(Theme.ink)
    }
}

/// The label stands above the control, as in the record forms.
struct InvestmentLabelled<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
            content
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Frozen text

struct InvestmentReader: View {
    let workspace: Workspace
    let entry: InvestmentStore.Entry
    let material: InvestmentMaterial?
    let evidence: InvestmentRecord?
    @State private var original: InvestmentStore.Original?
    @State private var failure = ""
    @State private var quoting: InvestmentForm.Request?
    @Environment(\.dismiss) private var dismiss

    private struct Block: Identifiable {
        let id: Int
        let label: String
        let text: String
        let position: InvestmentValue
    }

    private func blocks(_ text: InvestmentText, pdf: Bool) -> [Block] {
        if pdf { return text.pages.enumerated().map { .init(id: $0.offset, label: "第 \($0.offset + 1) 页", text: $0.element, position: ["page": .int($0.offset + 1)]) } }
        let body = text.paragraphs("body").enumerated().map {
            Block(id: $0.offset, label: "\($0.offset + 1)", text: $0.element, position: ["section": "body", "paragraph": .int($0.offset)])
        }
        return body + text.paragraphs("summary").enumerated().map {
            Block(id: body.count + $0.offset, label: "小结 \($0.offset + 1)", text: $0.element, position: ["section": "summary", "paragraph": .int($0.offset)])
        }
    }

    private func isQuoted(_ block: Block) -> Bool {
        guard let position = evidence?.data?["position"] else { return false }
        if let page = position["page"] { return block.position["page"] == page }
        guard block.position["section"] == position["section"], let index = block.position["paragraph"]?.integer,
              let first = position["paragraph"]?.integer else { return false }
        return (first...(position["through"]?.integer ?? first)).contains(index)
    }

    /// Marks the quoted words when their place inside the paragraph is known.
    private func marked(_ block: Block) -> AttributedString {
        var result = AttributedString(block.text)
        guard let position = evidence?.data?["position"], let start = position["start"]?.integer, let end = position["end"]?.integer,
              end <= result.unicodeScalars.count else { return result }
        let from = result.unicodeScalars.index(result.startIndex, offsetBy: start)
        let to = result.unicodeScalars.index(from, offsetBy: end - start)
        result[from..<to].backgroundColor = Theme.mark
        return result
    }

    /// The frozen text without its Markdown marks. Positions always refer to the text as it was stored.
    private func shown(_ block: Block, quoted: Bool, pdf: Bool) -> AttributedString {
        var result = quoted ? marked(block) : AttributedString(block.text)
        guard !pdf else { return result }
        let source = String(result.characters)
        func place(_ range: Range<String.Index>) -> Range<AttributedString.Index> {
            let start = result.characters.index(result.startIndex, offsetBy: source.distance(from: source.startIndex, to: range.lowerBound))
            return start..<result.characters.index(start, offsetBy: source.distance(from: range.lowerBound, to: range.upperBound))
        }
        var edits: [(range: Range<String.Index>, text: String)] = []
        for match in source.matches(of: /\*\*([^*\n]+)\*\*/) {
            result[place(match.1.startIndex..<match.1.endIndex)].inlinePresentationIntent = .stronglyEmphasized
            edits.append((match.range.lowerBound..<match.1.startIndex, ""))
            edits.append((match.1.endIndex..<match.range.upperBound, ""))
        }
        for match in source.matches(of: /^#{1,6}[ \t]+/.anchorsMatchLineEndings()) { edits.append((match.range, "")) }
        for match in source.matches(of: /^[-+*][ \t]+/.anchorsMatchLineEndings()) { edits.append((match.range, "• ")) }
        // From the end, so the places still to come do not move.
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            result.replaceSubrange(place(edit.range), with: AttributedString(edit.text))
        }
        return result
    }

    var body: some View {
        InvestmentFrame(material?.title ?? "材料", width: 680) {
            if let material, let text = workspace.research.text(entry.id, material) {
                VStack(alignment: .leading, spacing: 4) {
                    Text([material.published.isEmpty ? "发布日期未记录" : "发布 " + material.published,
                          "放入 " + InvestmentLabel.date(material.added, in: entry.project.info.zone)].joined(separator: "　·　")).foregroundStyle(Theme.muted)
                    if let original { Text(original.note).foregroundStyle(original.isSame ? Theme.muted : Theme.gold) }
                    if let url = Workspace.webURL(material.origin) { Link("打开来源网页", destination: url).foregroundStyle(Theme.accent) }
                    if case .same(let article, let part) = original {
                        Button("在资料库中打开原文") { open(article, part, text) }.buttonStyle(.link).foregroundStyle(Theme.accent)
                    }
                }.font(.callout)
                let blocks = blocks(text, pdf: material.kind == "pdf")
                ScrollViewReader { reader in
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(blocks) { block in
                            let quoted = isQuoted(block)
                            HStack(alignment: .top, spacing: 12) {
                                Text(block.label).font(.caption).foregroundStyle(Theme.muted).frame(width: 46, alignment: .trailing)
                                Text(shown(block, quoted: quoted, pdf: material.kind == "pdf")).lineSpacing(5).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if evidence == nil && entry.editable && !block.text.isEmpty {
                                    Button("引用") {
                                        quoting = .init(type: "evidence", preset: ["material": .text(material.id), "position": block.position], title: "引用" + InvestmentLabel.position(block.position))
                                    }.accessibilityLabel("引用" + InvestmentLabel.position(block.position))
                                }
                            }
                            .padding(8).background(quoted ? Theme.soft : .clear, in: .rect(cornerRadius: 6)).id(block.id)
                        }
                    }
                    .onAppear { if let target = blocks.first(where: isQuoted) { reader.scrollTo(target.id, anchor: .center) } }
                }
            } else if material == nil { Text(InvestmentLabel.unseen + "。").foregroundStyle(Theme.muted) }
            else if material?.available != true { Text("材料已撤回，引文和正文都已删除。").foregroundStyle(Theme.muted) }
            else if entry.remote == nil { Text("冻结的原文缺失或已损坏。记录仍在，可从备份恢复原文文件。").foregroundStyle(Theme.muted) }
            else if failure.isEmpty { ProgressView("正在读取…").controlSize(.small) }
            else { Text(failure).foregroundStyle(Theme.gold) }
        }
        .task {
            guard let material else { return }
            do { try await workspace.research.fetch(entry.id, material) } catch { failure = InvestmentMessage.text(error, entry.project) }
            original = await workspace.research.original(of: material, project: entry.id, in: workspace)
        }
        .sheet(item: $quoting) { InvestmentForm(store: workspace.research, project: entry.id, request: $0) }
    }

    private func open(_ id: String, _ part: Int, _ text: InvestmentText) {
        guard let article = workspace.articles.first(where: { $0.id == id }) else { return }
        dismiss()
        workspace.open(article)
        // The reader finds whole paragraphs. A passage inside one isn't a highlight of the person's own.
        if material?.kind != "pdf", let position = evidence?.data?["position"], position["paragraph"] != nil,
           let paragraph = text.quote(position.setting("start", nil).setting("end", nil).setting("through", nil)) {
            workspace.pendingCitation = ReviewExtract(part: part, text: paragraph, target: "evidence")
        }
    }
}

extension InvestmentStore.Original {
    var isSame: Bool { if case .same = self { true } else { self == .service("same") } }
}

// MARK: Reviewing a signal

private struct InvestmentReviewSheet: View {
    let workspace: Workspace
    let project: String
    let signal: InvestmentRecord
    @State private var target = ""
    @State private var status = ""
    @State private var reason = ""
    @State private var next = ""
    @State private var error = ""
    @State private var saving = false
    @State private var started = false
    @State private var bases: [String: InvestmentRecord] = [:]
    @State private var source: InvestmentRecord?
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs
    private static let diary = "diary", met = "met"

    var body: some View {
        if let entry = workspace.research.entry(project) {
            let records = entry.project
            let condition = records.record("condition", signal.text("condition"))
            let theses = records.current("thesis")
            InvestmentFrame("处理提醒", width: 600, error: error) {
                Text(records.label(signal)).font(.headline).fixedSize(horizontal: false, vertical: true)
                if let condition { Text(InvestmentLabel.rule(condition, in: records)).foregroundStyle(Theme.muted) }
                InvestmentWindow(context: .init(workspace: workspace, entry: entry, editable: false, present: {
                    if case .quote(let evidence) = $0 { source = evidence }
                }, run: { _ in }), signal: signal)
                if signal.text("result") == "unverified" {
                    Text("有一期数据还没有确认。可以先到「指标」里补录，数据齐全后会自动重新计算。").foregroundStyle(Theme.gold)
                }
                Theme.rule.frame(height: 1)
                InvestmentLabelled("处理方式") {
                    Picker("处理方式", selection: $target) {
                        if signal.text("result") == "ready" { Text("确认条件已满足").tag(Self.met) }
                        ForEach(theses) { Text("复核判断：" + $0.text("statement")).tag($0.id) }
                        if !entry.project.info.enterprise { Text("只写一条研究日记").tag(Self.diary) }
                    }.secondaryPicker().labelsHidden()
                }
                if let thesis = bases[target] {
                    InvestmentLabelled("判断的状态") {
                        Picker("判断的状态", selection: $status) {
                            ForEach(InvestmentSchema.choices("thesis", "status"), id: \.self) {
                                Text(InvestmentLabel.value("status", $0) + ($0 == thesis.text("status") ? "（保留原判断）" : "")).tag($0)
                            }
                        }.secondaryPicker().labelsHidden()
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(target == Self.met ? "确认的依据" : "理由").font(.system(size: 12, weight: .medium))
                    TextEditor(text: $reason).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 70, maxHeight: 120).padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("理由")
                    if bases[target] != nil { Text("保留原判断也要写明理由。").font(.caption).foregroundStyle(Theme.muted) }
                }
                if target != Self.met {
                    InvestmentLabelled("下次复核日") { InvestmentDateField(label: "下次复核日", value: $next) }
                }
            } actions: {
                Button("保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                    .disabled(saving || target.isEmpty || !SparkText.hasVisibleText(reason))
            }
            .onAppear {
                guard !started else { return }
                started = true
                bases = Dictionary(theses.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                target = signal.text("result") == "ready" ? Self.met
                    : theses.first { $0.data?.strings("conditions").contains(signal.text("condition")) == true }?.id
                        ?? theses.first?.id ?? (entry.project.info.enterprise ? "" : Self.diary)
            }
            .interactiveDismissDisabled(SparkText.hasVisibleText(reason))
            .keepsUnsaved("没有保存的复核理由", when: SparkText.hasVisibleText(reason))
            .onChange(of: target) { status = bases[target]?.text("status") ?? ""; next = bases[target]?.text("nextReview") ?? "" }
            .sheet(item: $source) { evidence in
                InvestmentReader(workspace: workspace, entry: entry, material: records.materials[evidence.text("material")], evidence: evidence)
            }
        }
    }

    private func save() {
        guard let entry = workspace.research.entry(project) else { return }
        let change: InvestmentChange
        let note = InvestmentValue.text(reason)
        let day: InvestmentValue? = next.isEmpty ? nil : .text(next)
        if target == Self.met {
            guard let condition = entry.project.record("condition", signal.text("condition")) else { error = "这个条件已被删除。"; return }
            change = .init("condition", condition.id, base: condition.rev, condition.data?.setting("met", true).setting("metReason", note))
        } else if target == Self.diary {
            change = .init("decision", InvestmentStore.newID("d"), InvestmentValue.object([
                "kind": "diary", "action": .text(entry.project.info.actions[0]), "reason": note, "signal": .text(signal.id),
                "date": .text(InvestmentClock.day(InvestmentStore.today, in: entry.project.info.zone))
            ]).setting("nextReview", day))
        } else {
            guard let thesis = bases[target] else { return }
            change = .init("thesis", thesis.id, base: thesis.rev, thesis.data?.setting("status", .text(status)).setting("reason", note)
                .setting("nextReview", day).setting("signal", .text(signal.id)))
        }
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do { try await workspace.research.write(project, [change]); dismiss() } catch {
                self.error = InvestmentMessage.text(error, entry.project)
                if (error as? InvestmentProblem)?.reason == "revision_conflict" {
                    await workspace.research.load(open: project)
                    if let current = workspace.research.entry(project)?.project.record("thesis", target) {
                        self.error = SupersededThesis(current: current).localizedDescription
                        bases[target] = current
                    }
                }
            }
        }
    }
}

// MARK: History

private struct InvestmentHistorySheet: View {
    let entry: InvestmentStore.Entry
    let type: String
    let id: String
    var body: some View {
        let project = entry.project
        let records = id.isEmpty ? Array(project.changes(since: 0).filter { $0.type != "link" }.suffix(300).reversed()) : project.versions(type, id).reversed()
        InvestmentFrame(id.isEmpty ? "项目修改历史" : "修改历史", width: 620) {
            if id.isEmpty { Text("最近 \(records.count) 次修改。每一版都保留，不会被覆盖。").foregroundStyle(Theme.muted) }
            else { Text(project.label(type + ":" + id)).font(.headline) }
            ForEach(Array(records.enumerated()), id: \.offset) { _, record in
                let before = project.versions(record.type, record.id).last { $0.rev < record.rev }
                VStack(alignment: .leading, spacing: 4) {
                    Text("第 \(record.rev) 版　" + entry.name(record.author) + "　" + InvestmentLabel.date(record.at, in: project.info.zone)).foregroundStyle(Theme.muted)
                    if id.isEmpty { Text(project.label(record.key)).fontWeight(.medium) }
                    if record.type == "signal" { Text(InvestmentLabel.value("standing", record.text("standing"))) }
                    else {
                        ForEach(InvestmentHistory.differences(record, before, in: entry), id: \.self) { Text($0).textSelection(.enabled) }
                    }
                }
                Theme.rule.frame(height: 1)
            }
        }
    }
}

private struct InvestmentSnapshotSheet: View {
    let entry: InvestmentStore.Entry
    let decision: InvestmentRecord
    var body: some View {
        let project = entry.project
        let records = project.snapshotRecords(of: decision), then = project.frozen(decision)
        let later = project.current("decision").filter { $0.text("about") == decision.id }
        let materials = decision.data?["snapshot"]?["materials"]?.array ?? []
        InvestmentFrame("决策复盘", width: 760) {
            HStack(alignment: .top, spacing: 22) {
                column("当时的判断") {
                    ForEach(records.filter { $0.type == "thesis" }) { item in
                        Text("「" + InvestmentLabel.value("status", item.text("status")) + "」" + item.text("statement"))
                        change(item, project)
                    }
                    ForEach(records.filter { $0.type == "observation" }) { item in
                        let metric = then.records["metric:" + item.text("metric")] ?? project.record("metric", item.text("metric"))
                        Text((metric.map { project.owned($0.text("name"), $0, then: then) } ?? "指标") + "　" + InvestmentLabel.period(item.data?["period"]) + "　"
                             + (project.isLocked(item) ? project.withheld(item) : InvestmentLabel.figure(item, metric: metric)))
                        change(item, project)
                    }
                    ForEach(records.filter { $0.type == "outlook" }) { item in
                        Text(project.outlookLines(item, then: then).joined(separator: "；")).textSelection(.enabled)
                        change(item, project)
                    }
                    ForEach(records.filter { $0.type == "tranche" }) { item in
                        Text(InvestmentLabel.type(item.type) + "：" + project.trancheLine(item, then: then)).textSelection(.enabled)
                        change(item, project)
                    }
                    if records.isEmpty { Text("当时没有其他记录").foregroundStyle(Theme.muted) }
                }
                column("实际做了什么") {
                    Text(decision.data?["action"]?.string.map { InvestmentLabel.value("action", $0) } ?? InvestmentLabel.value("conclusion", decision.text("conclusion"))).fontWeight(.medium)
                    Text(decision.text("reason")).textSelection(.enabled)
                    ForEach(later.filter { $0.text("kind") == "correction" }) { Text("更正：" + $0.text("reason")) }
                }
                column("后来的结果") {
                    let results = later.filter { $0.text("kind") == "outcome" }
                    if results.isEmpty { Text("尚未记录").foregroundStyle(Theme.muted) }
                    ForEach(results) { Text(([InvestmentClock.day($0.at, in: project.info.zone) + "　" + $0.text("reason")] + $0.lookedBack()).joined(separator: "\n")) }
                }
            }
            Theme.rule.frame(height: 1)
            Text("当时项目里的材料 \(materials.count) 份").fontWeight(.medium)
            ForEach(Array(materials.enumerated()), id: \.offset) { _, item in
                let material = project.materials[item.array.first?.string ?? ""]
                Text((material?.title ?? InvestmentLabel.unseen) + (material?.available == false ? "（已撤回）" : "")).foregroundStyle(material?.available == true ? Theme.ink : Theme.muted)
            }
        }
    }

    @ViewBuilder private func change(_ item: InvestmentRecord, _ project: InvestmentProject) -> some View {
        if let last = project.versions(item.type, item.id).last, last.rev > item.rev {
            Text("后来改过 \(last.rev - item.rev) 次，这里是当时的版本").font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func column<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(.headline); content() }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Project and material forms

struct InvestmentInfoForm: View {
    let store: InvestmentStore
    /// Nil when a project is being created.
    let entry: InvestmentStore.Entry?
    let done: (String) -> Void
    @State private var kind = "security"
    @State private var place = ""
    /// Kept while the form is open, so pressing the button again after a lost answer creates one project.
    @State private var request = UUID().uuidString
    @State private var data: InvestmentValue = .null
    @State private var subject: InvestmentValue = .object([:])
    /// The person names a topic that is not in the list.
    @State private var ownTopic = false
    /// Words that never leave in a query, one on each line.
    @State private var secrets = ""
    /// Template questions to add to a new project.
    @State private var asked = Set<String>()
    @State private var more = false
    @State private var base = 0
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { data.text(key) }, set: { data = data.setting(key, .text($0)) })
    }
    private func detail(_ key: String) -> Binding<String> {
        Binding(get: { subject.text(key) }, set: { subject = subject.setting(key, .text($0)) })
    }

    var body: some View {
        InvestmentFrame(entry == nil ? "新建研究项目" : "项目信息", width: entry == nil ? 600 : 520, error: error) {
            line("名称", text("name"))
            VStack(alignment: .leading, spacing: 5) {
                Text("要回答的问题").font(.system(size: 12, weight: .medium))
                TextEditor(text: text("question")).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 54, maxHeight: 100).padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("要回答的问题")
                if let template { Text("例如：" + template.aim).font(.caption).foregroundStyle(Theme.muted) }
            }
            HStack(alignment: .top, spacing: 14) {
                InvestmentLabelled("研究类型") {
                    Picker("研究类型", selection: topic) {
                        Text("不设定").tag("")
                        ForEach(InvestmentLabel.topics, id: \.self) { Text($0).tag($0) }
                        Text("其他…").tag(Self.other)
                    }.secondaryPicker().labelsHidden().fixedSize()
                    if ownTopic {
                        TextField("研究类型的名称", text: text("topic"), prompt: Text("例如：政策研究")).textFieldStyle(.roundedBorder).labelsHidden()
                    }
                }
                if entry == nil {
                    InvestmentLabelled("用途") {
                        Picker("用途", selection: $kind) {
                            ForEach(kinds, id: \.self) { Text(InvestmentLabel.value("kind", $0)).tag($0) }
                        }.secondaryPicker().labelsHidden().fixedSize()
                    }
                }
            }
            if entry == nil {
                Text(["enterprise": "比较几个方案，最后录入决议。会自动加入一条「维持现状或暂缓」的方案，用来和其他方案对照。",
                      "competition": "日记写结论、依据和下一步。"][kind] ?? "只供自己研究，写研究日记。")
                    .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if let template {
                    InvestmentLabelled("先查清的问题") { InvestmentQuestionList(topic: template, existing: [], chosen: $asked) }
                }
                MoreSettings(isOpen: $more) {
                    VStack(alignment: .leading, spacing: 14) { details; location }.padding(.top, 10)
                }
                if !more, let chosen = store.places.first(where: { $0.id == place }), !chosen.id.isEmpty {
                    Text("保存在 " + chosen.name).font(.caption).foregroundStyle(Theme.muted)
                }
            } else { details }
        } actions: {
            Button(entry == nil ? "建立" : "保存", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                .disabled(saving || !SparkText.hasVisibleText(data.text("name")))
        }
        .onChange(of: place) { if !kinds.contains(kind) { kind = "security" } }
        .onAppear {
            guard data == .null else { return }
            let zone = TimeZone.current.identifier
            data = entry?.project.info.data ?? ["name": "", "timezone": .text(zone.contains("/") ? zone : "UTC")]
            if let topic = data["topic"]?.string { data = data.setting("topic", .text(InvestmentQuestions.current(topic))) }
            kind = entry?.project.info.kind ?? kind
            base = entry?.project.info.seq ?? 0
            if entry == nil, !store.places.contains(where: { $0.id == place }) { place = store.places.first?.id ?? "" }
            subject = data["subjects"]?.array.first ?? .object([:])
            secrets = data.strings("secrets").joined(separator: "\n")
            ownTopic = data["topic"]?.string.map { !InvestmentLabel.topics.contains($0) } ?? false
        }
    }

    /// Where a new project is kept. It can't move later.
    @ViewBuilder private var location: some View {
        let places = store.places
        if places.count > 1 {
            InvestmentLabelled("保存在") {
                Picker("保存在", selection: $place) { ForEach(places) { Text($0.name).tag($0.id) } }.secondaryPicker().labelsHidden().fixedSize()
            }
        } else if let only = places.first, !only.id.isEmpty { Text("保存在 " + only.name).foregroundStyle(Theme.muted) }
        Text(note(places.first { $0.id == place })).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var details: some View {
        line(kind == "enterprise" ? "评估对象" : "研究对象", detail("name"))
        if listed {
            HStack { line("市场", detail("market")); line("代码", detail("code")); line("币种", detail("currency")) }
        }
        if subject["id"] != nil {
            Text("改名后，属于这个对象的指标和设想跟着新名称。要换成另一家公司，请在「指标」页的「管理对象」里新增。").font(.caption).foregroundStyle(Theme.muted)
        }
        InvestmentLabelled("复核周期") {
            Picker("复核周期", selection: Binding(get: { data.text("cycle") }, set: { data = data.setting("cycle", .text($0)) })) {
                Text("不设定").tag("")
                ForEach(["weekly", "monthly", "quarterly", "semiannual", "yearly"], id: \.self) { Text(InvestmentLabel.value("cycle", $0)).tag($0) }
            }.secondaryPicker().labelsHidden().fixedSize()
        }
        line("时区", text("timezone"))
        Text("到期日按这个时区计算，例如 Asia/Shanghai。").font(.caption).foregroundStyle(Theme.muted)
        if entry?.analysis == true {
            Theme.rule.frame(height: 1)
            Toggle("允许调查查询外部公开数据", isOn: Binding(get: { data["external"]?.flag == true }, set: { data = data.setting("external", $0 ? true : nil) }))
            Text("目前只有 SEC。查询只含公司编号和科目名称，每次都会在计划里列出，由你批准。").font(.caption).foregroundStyle(Theme.muted)
            VStack(alignment: .leading, spacing: 5) {
                Text("保密词").font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
                TextEditor(text: $secrets).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 44, maxHeight: 90).padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("保密词")
                Text("每行一个，例如项目代号、未公开的交易对方。外部查询里出现这些词就不会发出。").font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    private static let other = "other"

    private var topic: Binding<String> {
        Binding(get: { ownTopic ? Self.other : data.text("topic") }, set: { value in
            ownTopic = value == Self.other
            data = data.setting("topic", value.isEmpty || ownTopic ? nil : .text(value))
            asked = InvestmentQuestionList.core(template)
            if entry == nil, !value.isEmpty { kind = usual(value) }
        })
    }

    /// Kinds the chosen place knows.
    private var kinds: [String] {
        store.places.first { $0.id == place }?.competition == false ? ["security", "enterprise"] : ["security", "competition", "enterprise"]
    }

    private func usual(_ topic: String) -> String {
        let kind = ["尽职调查": "enterprise", "竞争分析": "competition", "产业研究": "competition"][topic] ?? "security"
        return kinds.contains(kind) ? kind : "security"
    }

    private var template: InvestmentQuestions.Topic? { ownTopic ? nil : InvestmentQuestions.topic(data.text("topic")) }

    /// An industry or a technology has no market and code.
    private var listed: Bool {
        kind != "enterprise" && (["", "公司研究"].contains(data.text("topic")) && !ownTopic || !["market", "code", "currency"].allSatisfy { subject.text($0).isEmpty })
    }

    private func note(_ place: InvestmentStore.Place?) -> String {
        guard let place, !place.id.isEmpty else { return "项目建好后不能换地方。只有这台 Mac 上的资料库里有这份项目。" }
        guard place.team else { return "项目建好后不能换地方。只有你能看到。" }
        return (kind != "security" ? "项目建好后不能换地方。建好后可以加入参与人，其他成员看不到。" : "项目建好后不能换地方。只有你能看到，也不能加入别人。")
            + "Team 所有者在界面里看不到，但能接触服务器的磁盘。"
    }

    private func line(_ label: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
            TextField(label, text: value, prompt: Text("")).textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(label)
        }
    }

    private func save() {
        var value = data
        let rest = value["subjects"]?.array.dropFirst().map { $0 } ?? []
        var first = subject.tidied
        if !InvestmentSubject.isSame(data["subjects"]?.array.first ?? .null, first) { first = first.setting("cik", nil) }
        let subjects = (first["name"] == nil ? [] : [first]) + rest
        value = value.setting("subjects", subjects.isEmpty ? nil : .list(subjects))
        if entry?.analysis == true {
            var words: [String] = []
            for word in secrets.split(whereSeparator: \.isNewline).map({ SparkText.trimECMAScriptWhitespace(String($0)) }) where !word.isEmpty && !words.contains(word) { words.append(word) }
            value = value.setting("secrets", words.isEmpty ? nil : .list(words.map { .text($0) }))
        }
        value = value.tidied
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do {
                if let entry { try await store.save(entry.id, base: base, data: value); done(entry.id) }
                else {
                    let id = try await store.create(kind: kind, data: value, in: place, request: request)
                    // The project exists by now, so a failure here must not look as if it did not.
                    do { try await store.ask(id, template, asked) } catch {
                        store.notice = .init(project: id, text: "项目已建好，但问题没有加入。可以在「判断」的待办里从模板加入。")
                    }
                    done(id)
                }
                dismiss()
            } catch {
                if let entry { self.error = await store.explain(error, in: entry.id) } else { self.error = InvestmentMessage.text(error, nil) }
            }
        }
    }
}

struct InvestmentPermissions: View {
    @Binding var model: InvestmentMaterial.Processing
    @Binding var export: Bool
    var body: some View {
        InvestmentLabelled("交给模型处理") {
            Picker("交给模型处理", selection: $model) {
                ForEach(InvestmentMaterial.Processing.allCases, id: \.self) { Text(InvestmentLabel.value("model", $0.rawValue)).tag($0) }
            }.secondaryPicker().labelsHidden().fixedSize()
        }
        Text("每次发送前仍会显示内容和费用，等你确认。").font(.caption).foregroundStyle(Theme.muted)
        Toggle("允许随项目导出", isOn: $export)
    }
}

/// Who else sees a material. The lead and the person who put it in always do.
struct InvestmentAudience: View {
    let entry: InvestmentStore.Entry
    @Binding var viewers: [String]?

    var body: some View {
        if entry.shared && entry.reviews {
            Toggle("只让部分参与人看到", isOn: Binding(get: { viewers != nil }, set: { viewers = $0 ? [entry.me] : nil }))
            if let chosen = viewers {
                ForEach(entry.remote?.participants.filter { $0.active && $0.member != entry.me && $0.access != "lead" } ?? []) { person in
                    Toggle(entry.name(person.member), isOn: Binding(get: { chosen.contains(person.member) }, set: {
                        viewers = chosen.filter { $0 != person.member } + ($0 ? [person.member] : [])
                    })).toggleStyle(.checkbox).padding(.leading, 18)
                }
                Text("负责人始终能看到。其他人只会看到「" + InvestmentLabel.unseen + "」，用到它的数值和文字也不显示。已经看过或导出的内容无法收回。")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }
}

private struct InvestmentPermissionForm: View {
    let store: InvestmentStore
    let project: String
    let material: InvestmentMaterial
    @State private var model: InvestmentMaterial.Processing
    @State private var export: Bool
    @State private var viewers: [String]?
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    init(store: InvestmentStore, project: String, material: InvestmentMaterial) {
        self.store = store
        self.project = project
        self.material = material
        _model = State(initialValue: material.model)
        _export = State(initialValue: material.export)
        _viewers = State(initialValue: material.viewers)
    }

    var body: some View {
        InvestmentFrame("材料授权", error: error) {
            Text(material.title).font(.headline)
            InvestmentPermissions(model: $model, export: $export)
            if let entry = store.entry(project) { InvestmentAudience(entry: entry, viewers: $viewers) }
        } actions: {
            Button("保存") {
                Task {
                    let limited = store.entry(project).map { $0.shared && $0.reviews } == true
                    do { try await store.allow(project, material.id, model: model, export: export, viewers: limited ? viewers ?? [] : nil); dismiss() }
                    catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) }
                }
            }.keyboardShortcut(.defaultAction)
        }
    }
}

/// What was kept of a withdrawn material around one quote.
private struct InvestmentExcerptSheet: View {
    let entry: InvestmentStore.Entry
    let evidence: InvestmentRecord

    var body: some View {
        let material = entry.project.materials[evidence.text("material")]
        InvestmentFrame("摘录") {
            Text(material?.title ?? InvestmentLabel.unseen).font(.headline)
            Text([material.flatMap { $0.published.isEmpty ? nil : "发布 " + $0.published }, InvestmentLabel.position(evidence.data?["position"]),
                  material.map { "原文于 " + InvestmentLabel.date($0.withdrawn, in: entry.project.info.zone) + " 撤回，只保留这一段" }].compactMap { $0 }.joined(separator: "　·　"))
                .font(.caption).foregroundStyle(Theme.muted)
            Text(InvestmentPassage.shown(entry.project.excerpt(evidence) ?? "")).lineSpacing(4).textSelection(.enabled)
            if let note = evidence.data?["note"]?.string { Text("说明：" + note).foregroundStyle(Theme.muted) }
        }
    }
}

private struct InvestmentWithdrawForm: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    let material: InvestmentMaterial
    @State private var keep = true
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let project = entry.project
        let excerpts = store.excerpts(entry.id, material).sorted { $0.key < $1.key }
        let evidence = project.current("evidence").filter { $0.text("material") == material.id }.count
        let reports = project.current("report").filter { $0.text("material") == material.id || $0.data?.strings("materials").contains(material.id) == true }.count
        let derived = project.keptReports(from: material.id).count
        InvestmentFrame("撤回材料？", error: error) {
            Text(material.title).font(.headline)
            if entry.excerpts {
                Text("会删除项目里冻结的正文" + (reports > 0 ? "，\(reports) 份引用它的报告也不能再打开。" : "。"))
                Text("引用的数值会保留，照常参与计算和导出，出处注明「原文已撤回」。其中 \(project.resting(on: material.id)) 个没有其他可打开的出处。")
            } else {
                Text("会删除项目里冻结的正文，并锁定 \(evidence) 条证据和 \(reports) 份引用它的报告。这个服务还是旧版本，只以它为依据的数值不再参与计算。")
            }
            if evidence > 0 || derived > 0, entry.excerpts {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("保留引用过的段落", isOn: $keep)
                    Text("保留后仍可查看数值的上下文，不会发给模型。假设或条件写在别的段落时，请先把那一段也引用到这个数值上，再撤回。授权要求删除全部内容，或材料是误放的，请取消勾选。").font(.caption).foregroundStyle(Theme.muted)
                }
                if derived > 0 { Text("以前撤回的 \(derived) 份报告引用了它，还留有摘录。取消勾选会一并删除。").font(.caption).foregroundStyle(Theme.muted) }
                if keep {
                    ForEach(excerpts, id: \.key) { item in
                        Text(InvestmentPassage.shown(item.value)).font(.callout).lineLimit(4).padding(.leading, 10)
                            .overlay(alignment: .leading) { Theme.rule.frame(width: 2) }
                    }
                    if excerpts.count < evidence { Text("有 \(evidence - excerpts.count) 条证据没有可以显示的段落，例如音视频，或合计超出长度上限。").font(.caption).foregroundStyle(Theme.muted) }
                }
            }
            Text("判断、理由和决策会保留。资料库里的原文件不受影响。").foregroundStyle(Theme.muted)
            Text("已经导出的文件和以前的备份无法收回。撤回后不能恢复，需要时可以重新放入。").foregroundStyle(Theme.gold)
                .task { try? await store.fetch(entry.id, material) }
        } actions: {
            Button("撤回", role: .destructive) {
                Task {
                    do { try await store.withdraw(entry.id, material.id, excerpts: keep); dismiss() }
                    catch { self.error = InvestmentMessage.text(error, project) }
                }
            }
        }
    }
}

private struct InvestmentManualForm: View {
    let store: InvestmentStore
    let project: String
    @State private var title = ""
    @State private var origin = ""
    @State private var published = ""
    @State private var text = ""
    @State private var viewers: [String]?
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    /// Nil when what was typed is no address. One typed without its scheme is completed.
    private var link: String? {
        let typed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return "" }
        return [typed, "https://" + typed].first { ($0 == typed || !typed.contains(":") && typed.contains(".")) && Workspace.webURL($0) != nil }
    }

    var body: some View {
        InvestmentFrame("手工录入材料", error: error) {
            InvestmentLabelled("标题") {
                TextField("标题", text: $title, prompt: Text("例如：第三季度公告")).textFieldStyle(.roundedBorder).labelsHidden()
            }
            InvestmentLabelled("来源网址") {
                TextField("来源网址", text: $origin, prompt: Text("可不填")).textFieldStyle(.roundedBorder).labelsHidden()
                if link == nil { Text("这不是可以打开的网址。请改成 https:// 开头的完整地址，或留空。").font(.caption).foregroundStyle(Theme.gold) }
                else if let link, InvestmentSources.isClosed(link) { Text("这个来源的条款不允许把内容交给模型，放入后只能自己阅读和引用。").font(.caption).foregroundStyle(Theme.muted) }
            }
            InvestmentLabelled("发布日期") { InvestmentDateField(label: "发布日期", value: $published) }
            InvestmentLabelled("摘录的文字") {
                TextEditor(text: $text).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 160).padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("摘录的文字")
            }
            Text("粘贴或输入原文里的文字。材料会标明「尚未核对原文」。").font(.caption).foregroundStyle(Theme.muted)
            if let entry = store.entry(project) { InvestmentAudience(entry: entry, viewers: $viewers) }
        } actions: {
            Button("放入项目") {
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        try await store.write(project, [], material: .init(kind: "manual", resource: "", title: title, text: InvestmentText(body: text),
                                                                          origin: link ?? "", published: published,
                                                                          model: store.entry(project)?.defaultModel ?? store.defaultModel, viewers: viewers))
                        dismiss()
                    } catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) }
                }
            }.keyboardShortcut(.defaultAction).disabled(saving || link == nil || !SparkText.hasVisibleText(title) || !SparkText.hasVisibleText(text))
        }
        .interactiveDismissDisabled(SparkText.hasVisibleText(text))
        .keepsUnsaved("没有放入项目的材料", when: SparkText.hasVisibleText(text))
    }
}
