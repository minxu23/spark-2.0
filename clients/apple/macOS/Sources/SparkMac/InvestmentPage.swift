import SparkCore
import SwiftUI

enum InvestmentSheet: Identifiable {
    case form(InvestmentForm.Request), quote(InvestmentRecord), excerpt(InvestmentRecord), material(InvestmentMaterial), review(InvestmentRecord)
    case history(String, String), snapshot(InvestmentRecord), info, manual, permission(InvestmentMaterial), withdraw(InvestmentMaterial)
    case members, track(InvestmentTrack?), export, suggest, questions
    case sources, importing, intake, starters, subjects, assign, preview, calculation(InvestmentRecord?), plan(InvestmentRecord?)
    case round, cancelRound(InvestmentRecord), opinion(InvestmentRecord), critique(InvestmentRecord), reply(InvestmentRecord, Int)
    case writeMemo, memo(InvestmentRecord), renew(InvestmentRecord), renewed(InvestmentRecord)

    var id: String {
        switch self {
        case .form(let request): request.id.uuidString
        case .quote(let item): "quote" + item.id
        case .excerpt(let item): "excerpt" + item.id
        case .material(let item): "material" + item.id
        case .review(let item): "review" + item.id
        case .history(let type, let id): "history" + type + id
        case .snapshot(let item): "snapshot" + item.id
        case .info: "info"
        case .manual: "manual"
        case .permission(let item): "permission" + item.id
        case .withdraw(let item): "withdraw" + item.id
        case .members: "members"
        case .track(let item): "track" + (item?.source ?? "")
        case .export: "export"
        case .suggest: "suggest"
        case .questions: "questions"
        case .sources: "sources"
        case .importing: "importing"
        case .intake: "intake"
        case .starters: "starters"
        case .subjects: "subjects"
        case .assign: "assign"
        case .preview: "preview"
        case .calculation(let item): "calculation" + (item?.id ?? "")
        case .plan(let item): "plan" + (item?.id ?? "")
        case .round: "round"
        case .cancelRound(let item): "cancelRound" + item.id
        case .opinion(let item): "opinion" + item.id
        case .critique(let item): "critique" + item.id
        case .reply(let item, let point): "reply" + item.id + String(point)
        case .writeMemo: "writeMemo"
        case .memo(let item): "memo" + item.id
        case .renew(let item): "renew" + item.id
        case .renewed(let item): "renewed" + item.id
        }
    }
}

struct InvestmentPage: View {
    let workspace: Workspace
    let id: String
    @State private var sheet: InvestmentSheet?
    @State private var message = ""
    @State private var past: Date?
    @State private var choosingPast = false
    @Environment(ReaderPreferences.self) private var prefs
    private var store: InvestmentStore { workspace.research }

    var body: some View {
        Group {
            if let entry = store.entry(id), entry.loaded { content(entry) }
            else if let remote = store.entry(id)?.remote, remote.offline {
                ContentUnavailableView {
                    Label("暂时连不上服务", systemImage: "wifi.slash")
                } description: { Text("这个项目保存在 \(remote.place)，还没有读取过。") } actions: {
                    Button("重试") { Task { await store.load(open: id) } }
                }
            } else if !store.loaded || store.entry(id) != nil { ProgressView("正在读取项目…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                ContentUnavailableView("项目不可用", systemImage: "folder.badge.questionmark",
                                       description: Text(store.unreadable[id] ?? (id.contains("/")
                                           ? "项目已被移除，或者你已不在这个项目里。这台 Mac 上的缓存和草稿已清除。" : "项目文件已被移动或删除。原文件没有改动。")))
            }
        }
        .task(id: id) {
            await store.load(open: id)
            await store.checkFilings(id)
        }
        .task(id: "\(id) \(store.entry(id)?.project.seq ?? 0)") { await store.fetchQuoted(id) }
        .sheet(item: $sheet) { sheet in InvestmentSheetView(workspace: workspace, project: id, sheet: sheet) { self.sheet = $0 } }
    }

    private func content(_ live: InvestmentStore.Entry) -> some View {
        let view = past.map { live.project.past(at: Self.endOfDay($0, live.project.info.zone)) }
        var entry = live
        if let view { entry.project = view.project }
        let context = InvestmentContext(workspace: workspace, entry: entry, editable: live.editable && past == nil, current: past == nil,
                                        present: { sheet = $0 }, run: run)
        let tab = Binding(get: { store.tabs[id] ?? .overview }, set: { store.tabs[id] = $0; store.positions[id] = nil })
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(live)
                notices(live, late: view?.late ?? [])
                SectionTabs(categories: InvestmentTab.allCases.filter { $0 != .review || live.reviews }.map(\.rawValue),
                            choice: Binding(get: { tab.wrappedValue.rawValue }, set: { tab.wrappedValue = InvestmentTab(rawValue: $0) ?? .overview }))
                    .padding(.leading, -10)
                Theme.rule.frame(height: 1).padding(.bottom, 24)
                switch tab.wrappedValue {
                case .overview: InvestmentOverview(context: context)
                case .judgement: InvestmentJudgement(context: context)
                case .metrics: InvestmentMetrics(context: context)
                case .review: InvestmentReviews(context: context)
                case .calendar: InvestmentCalendar(context: context)
                case .reports: InvestmentReports(context: context)
                }
            }
            .padding(.horizontal, 44).padding(.vertical, 32)
            .frame(maxWidth: 980, alignment: .leading).frame(maxWidth: .infinity)
        }
        .scrollPosition(id: Binding(get: { store.positions[id] }, set: { store.positions[id] = $0 }), anchor: .top)
        .accessibilityIdentifier("investment.page")
    }

    private static func endOfDay(_ date: Date, _ zone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = calendar.startOfDay(for: date)
        return Int((calendar.date(byAdding: .day, value: 1, to: start) ?? date).timeIntervalSince1970) - 1
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        message = ""
        Task {
            do { try await work() } catch { message = InvestmentMessage.text(error, store.entry(id)?.project) }
        }
    }

    private func header(_ entry: InvestmentStore.Entry) -> some View {
        let info = entry.project.info
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(info.name).font(.system(size: 30, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu("项目操作") {
                    if entry.editable && entry.lead { Button("编辑项目信息…") { sheet = .info } }
                    if entry.shared && entry.editable && entry.lead { Button("参与人…") { sheet = .members } }
                    Button("修改历史…") { sheet = .history("", "") }
                    Button("查看过去某天…") { past = past ?? .now; choosingPast = true }
                    Button("带入复盘") { bringToReview(entry) }.disabled(entry.project.availableMaterials.isEmpty)
                    if entry.remote != nil { Button("导出项目…") { sheet = .export } }
                    if entry.lead {
                        Divider()
                        Button(info.archived ? "恢复项目" : "归档项目") {
                            run { try await store.save(id, base: info.seq, state: info.archived ? "active" : "archived") }
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize().tint(nil)
            }
            Text(([InvestmentLabel.topic(info)] + (info.data["subjects"]?.array ?? []).map {
                [$0.text("name"), $0.text("code")].filter { !$0.isEmpty }.joined(separator: " ")
            } + [entry.remote?.place].compactMap { $0 }).joined(separator: " · ")).foregroundStyle(Theme.muted)
            if let question = info.data["question"]?.string { Text(question).lineSpacing(4).textSelection(.enabled) }
        }.padding(.bottom, 18)
    }

    @ViewBuilder private func notices(_ entry: InvestmentStore.Entry, late: [InvestmentMaterial]) -> some View {
        if !message.isEmpty { InvestmentNotice(text: message, warning: true) }
        if entry.project.info.archived { InvestmentNotice(text: "项目已归档，内容只读。恢复后可以继续修改。") }
        if let remote = entry.remote {
            if remote.offline {
                HStack {
                    Text("暂时连不上服务，显示的是上次读到的内容。现在保存的修改会留作草稿。").foregroundStyle(Theme.gold)
                    Spacer()
                    Button("重试") { Task { await store.load(open: id) } }
                }.padding(12).background(Theme.soft, in: .rect(cornerRadius: 8)).padding(.bottom, 14)
            }
            if remote.readonly { InvestmentNotice(text: "项目的负责人已离开团队，指定新的负责人之前只能查看。", warning: true) }
            else if remote.access == "read" { InvestmentNotice(text: "你在这个项目里只能查看。请你评审时，可以提交意见。") }
            if entry.project.told?.fulfilled != nil { InvestmentNotice(text: InvestmentLabel.unseen + "。用到它们的数值和文字不会显示。") }
        }
        InvestmentDrafts(store: store, entry: entry)
        if entry.damaged > 0 {
            InvestmentNotice(text: "项目文件里有 \(entry.damaged) 行无法读取，已跳过，原文件没有改动。其余记录照常显示。", warning: true)
        }
        if past != nil {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("正在查看过去的项目").fontWeight(.semibold)
                    DatePicker("日期", selection: Binding(get: { past ?? .now }, set: { past = $0 }), in: ...Date.now, displayedComponents: .date)
                        .labelsHidden()
                    Spacer()
                    Button("回到现在") { past = nil }
                }
                Text("只含那天结束前保存的记录和放入的材料。").foregroundStyle(Theme.muted)
                if !late.isEmpty {
                    Text("后来补录 \(late.count) 份：发布在那天之前，但当时还没有放入项目").foregroundStyle(Theme.gold)
                    ForEach(late) { Text("\($0.published)　\($0.title)").font(.callout) }
                }
            }.padding(14).background(Theme.soft, in: .rect(cornerRadius: 8)).padding(.bottom, 14)
        }
        ForEach(entry.project.conflicts) { conflict in
            VStack(alignment: .leading, spacing: 10) {
                Text("这条\(InvestmentLabel.type(conflict.versions[0].type))在两台设备上各改了一次，请选择保留哪一版").fontWeight(.semibold)
                Text("没有选中的一版仍留在项目文件里。").font(.caption).foregroundStyle(Theme.muted)
                HStack(alignment: .top, spacing: 18) {
                    ForEach(Array(conflict.versions.enumerated()), id: \.offset) { _, version in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(InvestmentLabel.date(version.at, in: entry.project.info.zone)).foregroundStyle(Theme.muted)
                            ForEach(InvestmentHistory.differences(version, nil, in: entry), id: \.self) { Text($0).textSelection(.enabled) }
                            Button("保留这一版") { run { try await store.settle(id, version) } }.disabled(!entry.editable)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.padding(14).background(Theme.soft, in: .rect(cornerRadius: 8)).padding(.bottom, 14)
        }
    }

    private func bringToReview(_ entry: InvestmentStore.Entry) {
        Task {
            var chosen = Set<String>()
            for material in entry.project.availableMaterials {
                switch await store.original(of: material, project: entry.id, in: workspace) {
                case .same(let article, _), .changed(let article, _): chosen.insert(article)
                default: break
                }
            }
            guard !chosen.isEmpty else { message = "这些材料的原文都不在资料库里，不能带入复盘。"; return }
            store.reviewing = id
            workspace.selection = chosen
            workspace.askAboutSelection()
        }
    }
}

struct InvestmentContext {
    let workspace: Workspace
    let entry: InvestmentStore.Entry
    let editable: Bool
    /// False while an earlier day is shown.
    var current = true
    let present: (InvestmentSheet) -> Void
    let run: (@escaping @MainActor () async throws -> Void) -> Void
    var project: InvestmentProject { entry.project }
    @MainActor var store: InvestmentStore { workspace.research }
    var zone: TimeZone { project.info.zone }
    var today: String { InvestmentClock.day(InvestmentStore.today, in: zone) }

    func form(_ type: String, _ record: InvestmentRecord? = nil, preset: [String: InvestmentValue] = [:], title: String? = nil) {
        switch type {
        case "calculation": present(.calculation(record))
        case "investigation": present(.plan(record))
        default: present(.form(.init(type: type, record: record, preset: preset, title: title)))
        }
    }
}

struct InvestmentNotice: View {
    let text: String
    var warning = false
    var body: some View {
        Label(text, systemImage: warning ? "exclamationmark.triangle" : "info.circle")
            .foregroundStyle(warning ? Theme.gold : Theme.muted).textSelection(.enabled)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.soft, in: .rect(cornerRadius: 8)).padding(.bottom, 14)
    }
}

struct InvestmentHeading<Actions: View>: View {
    let title: String
    let actions: Actions
    init(_ title: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) { self.title = title; self.actions = actions() }
    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            actions
        }.padding(.top, 26).padding(.bottom, 10)
    }
}

/// Buttons every editable record carries.
struct InvestmentRecordMenu: View {
    let context: InvestmentContext
    let record: InvestmentRecord
    /// Kept as first written.
    private var final: Bool { InvestmentSchema.finalTypes.contains(record.type) || ["round", "opinion"].contains(record.type) }
    /// An approved plan runs as it was approved, and what came out of it stays.
    private var settled: Bool { record.type == "investigation" && record.text("state") != "draft" }

    var body: some View {
        Menu("更多", systemImage: "ellipsis") {
            if context.editable && !final && !settled { Button("修改…") { context.form(record.type, record) } }
            Button("修改历史…") { context.present(.history(record.type, record.id)) }
            if context.editable && !final && !settled {
                Button("删除", role: .destructive) {
                    context.run {
                        // A link has no meaning without its evidence, so both go together.
                        let links = record.type == "evidence" ? context.project.links(evidence: record.id) : []
                        try await context.store.write(context.entry.id, (links + [record]).map { .init($0.type, $0.id, base: $0.rev, nil) })
                    }
                }
            }
        }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(nil)
            .accessibilityLabel("更多：" + context.project.label(record))
    }
}

struct InvestmentChip: View {
    let text: String
    var strong = false
    @Environment(ReaderPreferences.self) private var prefs
    var body: some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(strong ? Theme.gold : prefs.accent)
            .padding(.horizontal, 8).padding(.vertical, 3).background(Theme.soft, in: .capsule)
            .overlay { Capsule().strokeBorder(Theme.rule) }.fixedSize()
    }
}

// MARK: Overview

private struct InvestmentOverview: View {
    let context: InvestmentContext
    private var project: InvestmentProject { context.project }

    var body: some View {
        let today = context.today
        let review = project.review(on: today, viewer: context.entry.me)
        let theses = project.current("thesis")
        let latest = theses.max { ($0.at, $0.seq) < ($1.at, $1.seq) }
        let open = project.current("task").filter { $0.text("state") == "open" }
        let next = project.upcoming(after: today).first
        let tracking = context.current ? context.store.tracking(context.entry) : []
        let brief = InvestmentBrief(project, on: today, gaps: tracking.filter { !$0.gap.isEmpty }.map { $0.name + "：" + $0.gapText })
        VStack(alignment: .leading, spacing: 0) {
            row("最近确认的判断") {
                if let latest {
                    HStack(alignment: .firstTextBaseline) {
                        Text(latest.text("statement")).fixedSize(horizontal: false, vertical: true)
                        InvestmentChip(text: InvestmentLabel.value("status", latest.text("status")), strong: ["challenged", "refuted"].contains(latest.text("status")))
                    }
                    Text(InvestmentLabel.date(latest.at, in: context.zone)).font(.callout).foregroundStyle(Theme.muted)
                }
            }
            row("此后的变化") { if !brief.isEmpty { Text(brief.summary) } }
            row("待核实问题") {
                let unverified = review.signals.filter { $0.text("result") == "unverified" }
                if !open.isEmpty || !unverified.isEmpty {
                    ForEach(open.prefix(3)) { Text($0.text("question")) }
                    ForEach(unverified) { Text(project.label($0) + "（数据待核实）") }
                    if open.count > 3 { Text("另有 \(open.count - 3) 条").foregroundStyle(Theme.muted) }
                }
            }
            row("下一事件") { if let next { Text(next.date + "　" + project.label(next.record)) } }
            row("负责人") { Text(context.entry.name(project.info.lead)) }

            if !review.signals.isEmpty {
                InvestmentHeading("触发的条件")
                ForEach(review.signals) { signal in
                    InvestmentSignalRow(context: context, signal: signal)
                    Theme.rule.frame(height: 1)
                }
            }
            if !review.due.isEmpty {
                InvestmentHeading("到期")
                ForEach(review.due) { InvestmentDueRow(context: context, due: $0, today: today) }
            }
            InvestmentHeading("变化简报") {
                // Reading marks are personal, so a read-only participant has them too.
                if context.current && !project.info.archived {
                    if project.mark.seen < project.seq {
                        Button("标为已阅") { context.run { try await context.store.mark(context.entry.id, seen: project.seq) } }
                    }
                    Button("确认本期") { context.run { try await context.store.mark(context.entry.id, confirmed: project.seq) } }
                        .disabled(project.mark.confirmed >= project.seq)
                        .help("从现在起重新计算变化。标为已阅不会改变起点。")
                }
            }
            if brief.isEmpty {
                Text(tracking.contains { !$0.gap.isEmpty } ? "记录没有改动，但有来源检查不完整，不能确定没有新消息。" : "上次确认之后没有变化。").foregroundStyle(Theme.muted)
            }
            ForEach(brief.sections, id: \.title) { section in
                Text(section.title).font(.system(size: 13, weight: .semibold)).padding(.top, 8).padding(.bottom, 4)
                ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.vertical, 2).textSelection(.enabled)
                }
                ForEach(section.links) { item in
                    if let url = Workspace.webURL(item.url) { Link(item.title, destination: url).padding(.vertical, 2) }
                    else { Text(item.title).padding(.vertical, 2).textSelection(.enabled) }
                }
            }
            if context.current { InvestmentTracks(context: context, tracking: tracking) }
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 20) {
                Text(title).foregroundStyle(Theme.muted).frame(width: 104, alignment: .leading)
                InvestmentOptional { content() }
                Spacer(minLength: 0)
            }.padding(.vertical, 12)
            Theme.rule.frame(height: 1)
        }
    }
}

/// Shows「尚未记录」when nothing was given, so a gap is stated instead of hidden.
private struct InvestmentOptional<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Group(subviews: content) { items in
            VStack(alignment: .leading, spacing: 5) {
                if items.isEmpty { Text("尚未记录").foregroundStyle(Theme.muted) } else { items }
            }
        }
    }
}

struct InvestmentSignalRow: View {
    let context: InvestmentContext
    let signal: InvestmentRecord

    var body: some View {
        let result = signal.text("result")
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                InvestmentChip(text: (result == "triggered" ? "风险预警 · " : "") + InvestmentLabel.value("result", result), strong: result == "triggered")
                if signal.data?["corrected"]?.flag == true { InvestmentChip(text: "更正后") }
                Text(context.project.label(signal)).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if context.editable {
                    Button("处理…") { context.present(.review(signal)) }.accessibilityLabel("处理提醒：" + context.project.label(signal))
                }
            }
            InvestmentWindow(context: context, signal: signal)
        }.padding(.vertical, 10)
    }
}

/// The periods a signal was based on, each with its own source.
struct InvestmentWindow: View {
    let context: InvestmentContext
    let signal: InvestmentRecord

    var body: some View {
        let project = context.project
        let metric = project.record("condition", signal.text("condition")).flatMap { project.record("metric", $0.data?["rule"]?.text("metric") ?? "") }
        ForEach(Array((signal.data?["window"]?.array ?? []).enumerated()), id: \.offset) { _, cell in
            HStack(spacing: 10) {
                Text(InvestmentPeriod.label(cell.text("period"))).frame(width: 118, alignment: .leading)
                Text(cell["value"]?.string.map { InvestmentLabel.amount($0, metric) } ?? "—").monospacedDigit().fontWeight(.medium)
                Text(InvestmentLabel.value("cell", cell.text("state"))).foregroundStyle(Theme.muted)
                ForEach(project.evidence(for: "observation", cell.text("observation")), id: \.link.id) { pair in
                    InvestmentSourceLink(context: context, evidence: pair.evidence)
                }
            }.font(.callout)
        }
        let subjects = signal.data?.strings("subjects") ?? []
        if !subjects.isEmpty { Text("有效证据的对象：" + subjects.joined(separator: "、")).font(.callout) }
    }
}

struct InvestmentSourceLink: View {
    let context: InvestmentContext
    let evidence: InvestmentRecord
    var body: some View {
        let material = context.project.materials[evidence.text("material")]
        if let material, context.project.isReadable(material.id) {
            Button { context.present(.quote(evidence)) } label: { Text(material.title).lineLimit(1).truncationMode(.middle) }
                .buttonStyle(.plain).foregroundStyle(Theme.accent).help("查看放入时的原文")
        } else if let material {
            // A figure keeps its source, also when the text is gone.
            let name = material.title + "（原文已撤回）"
            if context.project.excerpt(evidence) != nil {
                Button { context.present(.excerpt(evidence)) } label: { Text(name).lineLimit(1).truncationMode(.middle) }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent).help("查看撤回时保留的摘录")
            } else {
                Text(name).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                    .help([material.title, material.published, material.origin].filter { !$0.isEmpty }.joined(separator: "\n"))
            }
        } else { Text(InvestmentLabel.unseen).foregroundStyle(Theme.muted) }
    }
}

struct InvestmentDueRow: View {
    let context: InvestmentContext
    let due: InvestmentProject.Due
    let today: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(due.date).monospacedDigit().foregroundStyle(due.date < today ? Theme.gold : Theme.ink)
            Text(InvestmentLabel.type(due.record.type)).foregroundStyle(Theme.muted)
            Text(context.project.label(due.record)).lineLimit(2)
            if context.project.isReady(due) { InvestmentChip(text: "条件已满足") }
            Spacer()
            if due.record.type == "round" { Button("写意见…") { context.present(.opinion(due.record)) } }
            else if context.editable {
                if due.record.type == "decision" {
                    // The next look back is on the decision itself, not on the last look back.
                    Button("记录结果…") { context.form("decision", preset: ["kind": "outcome", "about": .text(due.record.decisionID), "action": .null], title: "记录后来的结果") }
                } else { Button("处理…") { context.form(due.record.type, due.record) } }
                Button("明天再说") {
                    let tomorrow = InvestmentClock.day(InvestmentStore.today + 86_400, in: context.zone)
                    context.run { try await context.store.mark(context.entry.id, hide: (due.id, tomorrow)) }
                }
            }
        }.padding(.vertical, 7)
    }
}

/// What changed since the person last confirmed a period. Put together without a model.
struct InvestmentBrief {
    struct Section {
        let title: String
        let lines: [String]
        var links: [InvestmentUpdate] = []
        var count: Int { lines.count + links.count }
    }
    private(set) var sections: [Section] = []
    var isEmpty: Bool { sections.isEmpty }
    var summary: String { sections.map { $0.title + " \($0.count)" }.joined(separator: "　·　") }

    init(_ project: InvestmentProject, on today: String, gaps missing: [String] = []) {
        let changes = project.changes(since: project.mark.confirmed)
        let latest = Dictionary(grouping: changes, by: \.key).compactMapValues(\.last).values.sorted { $0.seq < $1.seq }
        func add(_ title: String, _ lines: [String]) { if !lines.isEmpty { sections.append(.init(title: title, lines: lines)) } }

        add("条件提醒", latest.filter { $0.type == "signal" }.map {
            let standing = $0.text("standing")
            return project.label($0) + "：" + InvestmentLabel.value("result", $0.text("result"))
                + (standing == "current" ? "" : "，" + InvestmentLabel.value("standing", standing))
        })
        add("改动的判断", latest.filter { $0.type == "thesis" }.map { item in
            guard item.data != nil else { return "已删除：" + project.label(item.key) }
            let before = project.versions("thesis", item.id).last { $0.seq <= project.mark.confirmed }
            let status = InvestmentLabel.value("status", item.text("status"))
            guard let before, before.data != nil else { return "新增：" + item.text("statement") + "（" + status + "）" }
            let old = InvestmentLabel.value("status", before.text("status"))
            return item.text("statement") + "：" + (old == status ? "仍为「\(status)」" : "「\(old)」改为「\(status)」")
                + (item.text("reason").isEmpty ? "" : "。" + item.text("reason"))
        })
        add("数值", latest.filter { $0.type == "observation" && $0.data != nil }.map { item in
            let metric = project.record("metric", item.text("metric"))
            let before = project.versions("observation", item.id).last { $0.seq <= project.mark.confirmed }
            let now = project.isLocked(item) ? project.withheld(item) : InvestmentLabel.figure(item, metric: metric)
            let head = project.label(item) + "　" + InvestmentLabel.value("kind", item.text("kind")) + "　"
            guard let before, before.data != nil, !project.isLocked(item) else { return "新增：" + head + now }
            let old = InvestmentLabel.figure(before, metric: metric)
            return (old == now ? "" : "更正：") + head + (old == now ? now : old + " 改为 " + now)
        })
        add("证据和材料", project.materials.values.filter { $0.seq > project.mark.confirmed }.sorted { $0.seq < $1.seq }.map {
            ($0.available ? "" : "已撤回：") + $0.title
        })
        let fresh = project.updates.values.filter { $0.seq > project.mark.confirmed }.sorted { $0.seq < $1.seq }
        let other = fresh.filter { !$0.matched }.count
        if !fresh.isEmpty {
            sections.append(.init(title: "来源的新条目", lines: other == 0 ? [] : ["另有 \(other) 条未包含关键词"], links: fresh.filter(\.matched)))
        }
        let shown = latest.filter { $0.data != nil }
        add("预期与承诺", shown.compactMap { item in
            switch item.type {
            case "preview": "写下预期：" + project.label(item)
            case "promise": project.label(item) + "（" + InvestmentLabel.value("promise", item.text("status")) + "）"
            case "variance": "说明了" + project.label(item)
            default: nil
            }
        })
        add("测算与调查", shown.filter { ["calculation", "investigation"].contains($0.type) }.map {
            $0.type == "calculation" ? "测算：" + project.label($0) : "调查：" + project.label($0) + "（" + InvestmentLabel.value("investigation", $0.text("state")) + "）"
        })
        add("评审与决策材料", shown.filter { ["round", "memo"].contains($0.type) || $0.type == "opinion" && $0.text("state") == "submitted" }.map {
            ($0.type == "round" ? $0.data?["cancelled"] == nil ? "评审：" : "已取消的评审：" : $0.type == "memo" ? "提交了决策材料：" : "") + project.label($0)
        })
        add("待办、事件、方案与设想", latest.filter { ["task", "event", "option", "outlook", "tranche"].contains($0.type) }.map { item in
            guard item.data != nil else { return "已删除：" + project.label(item.key) }
            let state = ["event", "tranche"].contains(item.type) ? InvestmentLabel.value("status", item.text("status"), of: item.type) : InvestmentLabel.value("state", item.text("state"))
            return project.label(item) + (state.isEmpty ? "" : "（" + state + "）")
        })
        add("决策与报告", latest.filter { ["decision", "report"].contains($0.type) && $0.data != nil }.map { project.label($0) })
        guard !sections.isEmpty else { return }
        let gaps = project.current("condition").flatMap { condition in
            project.evaluate(condition).window.filter { ![.meets, .fails].contains($0.state) }.map {
                condition.text("text") + "：" + InvestmentPeriod.label($0.period) + InvestmentLabel.value("cell", $0.state.rawValue)
            }
        }
        add("缺口", gaps + missing)
        add("下一事件", project.upcoming(after: today).prefix(1).map { $0.date + "　" + project.label($0.record) })
    }
}

// MARK: Judgement and evidence

private struct InvestmentJudgement: View {
    let context: InvestmentContext
    private var project: InvestmentProject { context.project }

    var body: some View {
        let theses = project.current("thesis")
        let conditions = project.current("condition")
        let linked = Set(project.current("link").map { $0.text("evidence") })
        let loose = project.current("evidence").filter { !linked.contains($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            InvestmentHeading("判断") { add("新增判断…") { context.form("thesis") } }
            if theses.isEmpty { empty("还没有判断。先写一句以后可以证实或推翻的话。") }
            ForEach(theses) { thesis in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(thesis.text("statement")).font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer()
                        InvestmentChip(text: InvestmentLabel.value("status", thesis.text("status")), strong: ["challenged", "refuted"].contains(thesis.text("status")))
                        InvestmentRecordMenu(context: context, record: thesis)
                    }
                    Text(([InvestmentLabel.date(thesis.at, in: context.zone)] + [thesis.data?["nextReview"]?.string.map { "下次复核 " + $0 }].compactMap { $0 })
                        .joined(separator: "　·　")).font(.callout).foregroundStyle(Theme.muted)
                    if let reason = thesis.data?["reason"]?.string { Text("理由：" + reason).textSelection(.enabled) }
                    ForEach(thesis.data?.strings("conditions") ?? [], id: \.self) { id in
                        if let condition = project.record("condition", id) { Text("条件：" + condition.text("text")).font(.callout) }
                    }
                    InvestmentEvidenceList(context: context, target: thesis)
                }.padding(.vertical, 14).id(thesis.key)
                Theme.rule.frame(height: 1)
            }

            InvestmentHeading("条件") { add("新增条件…") { context.form("condition") } }
            if conditions.isEmpty { empty("还没有条件。条件写明什么情况下要推翻或重新检查判断。") }
            ForEach(conditions) { condition in
                let result = project.evaluate(condition)
                let metric = condition.data?["rule"]?["metric"]?.string.flatMap { project.record("metric", $0) }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(condition.text("text")).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        InvestmentChip(text: condition.data?["met"]?.flag == true ? project.isFulfilled(condition) ? "已确认满足" : "需重新确认" : InvestmentLabel.value("result", result.outcome.rawValue),
                                       strong: result.outcome == .triggered || condition.data?["met"]?.flag == true && !project.isFulfilled(condition))
                        InvestmentRecordMenu(context: context, record: condition)
                    }
                    Text(InvestmentLabel.value("purpose", condition.text("purpose")) + "　·　" + InvestmentLabel.rule(condition, in: project)
                         + (condition.data?["blocking"]?.flag == true ? "　·　未满足时阻断决议" : "")).font(.callout).foregroundStyle(Theme.muted)
                    ForEach(result.window, id: \.period) { cell in
                        Text(InvestmentPeriod.label(cell.period) + "　" + (cell.value.map { InvestmentLabel.amount($0, metric) } ?? "—") + "　" + InvestmentLabel.value("cell", cell.state.rawValue)).font(.callout)
                    }
                    if condition.text("kind") == "count" {
                        Text("有效对象 \(result.subjects.count) / \(condition.data?["rule"]?["needed"]?.integer ?? 0)"
                             + (result.subjects.isEmpty ? "" : "：" + result.subjects.joined(separator: "、"))).font(.callout)
                    }
                    if let reason = condition.data?["metReason"]?.string { Text("依据：" + reason).font(.callout) }
                    InvestmentEvidenceList(context: context, target: condition)
                }.padding(.vertical, 12)
                Theme.rule.frame(height: 1)
            }

            if project.info.enterprise { InvestmentOptions(context: context) }
            if project.info.enterprise, context.entry.funding { InvestmentTranches(context: context) }
            if context.entry.outlook { InvestmentOutlooks(context: context) }

            InvestmentHeading("待办") {
                add("从模板加入问题…") { context.present(.questions) }
                add("新增待办…") { context.form("task") }
            }
            let tasks = project.current("task").sorted { ($0.text("state") == "open" ? 0 : 1, $0.text("due")) < ($1.text("state") == "open" ? 0 : 1, $1.text("due")) }
            if tasks.isEmpty { empty("没有待办。") }
            ForEach(tasks) { task in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.text("question")).fixedSize(horizontal: false, vertical: true)
                        Text([task.data?["due"]?.string.map { "期限 " + $0 }, task.data?["blocking"]?.flag == true ? "阻断决议" : nil,
                              task.data?["evidence"]?.string.map { "需要：" + $0 }, task.data?["closing"]?.string.map { "关闭说明：" + $0 }]
                            .compactMap { $0 }.joined(separator: "　·　")).font(.callout).foregroundStyle(Theme.muted)
                        InvestmentEvidenceList(context: context, target: task)
                    }
                    Spacer()
                    InvestmentChip(text: InvestmentLabel.value("state", task.text("state")))
                    InvestmentRecordMenu(context: context, record: task)
                }.padding(.vertical, 10)
                Theme.rule.frame(height: 1)
            }

            if !loose.isEmpty {
                InvestmentHeading("尚未关联的证据")
                ForEach(loose) { InvestmentEvidenceRow(context: context, evidence: $0, relation: nil) }
            }
            if context.entry.analysis { InvestmentInvestigations(context: context) }
            InvestmentSuggestions(context: context)
            InvestmentMaterials(context: context)
        }
    }

    @ViewBuilder private func add(_ title: String, _ action: @escaping () -> Void) -> some View {
        if context.editable { Button(title, action: action) }
    }
    private func empty(_ text: String) -> some View { Text(text).foregroundStyle(Theme.muted).padding(.vertical, 6) }
}

struct InvestmentEvidenceList: View {
    let context: InvestmentContext
    let target: InvestmentRecord
    var body: some View {
        let pairs = context.project.evidence(for: target.type, target.id)
        if !pairs.isEmpty {
            let groups = context.project.sources(pairs.map(\.evidence))
            VStack(alignment: .leading, spacing: 6) {
                Text("\(pairs.count) 条证据，\(groups.count) 个独立来源").font(.callout).foregroundStyle(Theme.muted)
                ForEach(pairs, id: \.link.id) { InvestmentEvidenceRow(context: context, evidence: $0.evidence, relation: $0.link) }
                let twins = Self.lookalikes(pairs.map(\.evidence), groups, context.project)
                if !twins.isEmpty {
                    Text("标题相同但未归并：" + twins.joined(separator: "、") + "。如果出自同一公告，可在证据里填写相同的「归为同一来源」。")
                        .font(.caption).foregroundStyle(Theme.gold)
                }
            }.padding(.leading, 12).overlay(alignment: .leading) { Theme.rule.frame(width: 2) }
        }
    }

    /// Titles shared by evidence that counts as separate sources. Only a hint: the person decides.
    static func lookalikes(_ evidence: [InvestmentRecord], _ groups: [[InvestmentRecord]], _ project: InvestmentProject) -> [String] {
        let titles = groups.flatMap { group in Set(group.compactMap { project.materials[$0.text("material")]?.title }) }
        return Dictionary(grouping: titles, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
    }
}

struct InvestmentEvidenceRow: View {
    let context: InvestmentContext
    let evidence: InvestmentRecord
    let relation: InvestmentRecord?
    var body: some View {
        let material = context.project.materials[evidence.text("material")]
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let relation { InvestmentChip(text: InvestmentLabel.value("relation", relation.text("relation")), strong: relation.text("relation") == "opposes") }
                if let quote = context.store.quote(context.entry.id, evidence) {
                    Button { context.present(.quote(evidence)) } label: {
                        Text(InvestmentPassage.shown(quote)).lineLimit(3).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).help("查看放入时的原文")
                } else if let excerpt = context.project.excerpt(evidence) {
                    Button { context.present(.excerpt(evidence)) } label: {
                        Text(InvestmentPassage.shown(excerpt)).lineLimit(3).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).help("查看撤回时保留的摘录")
                } else {
                    Text(material == nil ? InvestmentLabel.unseen : material?.available != true ? "材料已撤回" : !context.project.isReadable(evidence.text("material")) ? "引用的材料已撤回" : context.entry.remote == nil ? "冻结的原文缺失或已损坏，暂时无法显示引文" : "引文尚未读取").foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                InvestmentRecordMenu(context: context, record: evidence)
            }
            Text([material.map { $0.title + ($0.available ? "" : "（原文已撤回）") }, InvestmentLabel.position(evidence.data?["position"]), InvestmentLabel.value("nature", evidence.text("nature")),
                  evidence.data?["informant"]?.string.map { InvestmentLabel.value("informant", $0) },
                  evidence.data?["subject"]?.string.map { "对象 " + $0 }, evidence.data?["verdict"]?.string.map { InvestmentLabel.value("verdict", $0) },
                  material?.kind == "manual" ? "尚未核对原文" : nil].compactMap { $0 }.joined(separator: "　·　"))
                .font(.caption).foregroundStyle(Theme.muted)
        }.padding(.vertical, 5)
    }
}

private struct InvestmentOptions: View {
    let context: InvestmentContext
    var body: some View {
        let options = context.project.current("option")
        let fields = InvestmentField.all("option", editing: false).filter { !["name", "baseline"].contains($0.key) }
        InvestmentHeading("方案对照") { if context.editable { Button("新增方案…") { context.form("option") } } }
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 12) {
                GridRow {
                    Text("")
                    ForEach(options) { option in
                        HStack {
                            Text(option.text("name")).fontWeight(.semibold)
                            if option.data?["baseline"]?.flag == true { InvestmentChip(text: "基准") }
                            InvestmentRecordMenu(context: context, record: option)
                        }.frame(width: 200, alignment: .leading)
                    }
                }
                ForEach(fields, id: \.key) { field in
                    GridRow {
                        Text(field.label).foregroundStyle(Theme.muted)
                        ForEach(options) { option in
                            Text(option.data?[field.key]?.string ?? "尚未记录").foregroundStyle(option.data?[field.key] == nil ? Theme.muted : Theme.ink)
                                .frame(width: 200, alignment: .leading).textSelection(.enabled)
                        }
                    }
                }
            }.padding(.bottom, 10)
        }
    }
}

private struct InvestmentMaterials: View {
    let context: InvestmentContext
    /// Empty for all of them.
    @State private var category = ""
    private static let unsorted = "none"

    var body: some View {
        let materials = context.project.materials.values.sorted { ($0.added, $0.id) > ($1.added, $1.id) }
        let kinds = Set(materials.map { $0.category ?? Self.unsorted })
        // The last material of the chosen kind may just have been moved to another one.
        let chosen = kinds.contains(category) ? category : ""
        InvestmentHeading("材料　\(materials.filter(\.available).count)") {
            if kinds.count > 1 {
                Picker("分类", selection: Binding(get: { chosen }, set: { category = $0 })) {
                    Text("全部分类").tag("")
                    ForEach(InvestmentSorting.categories.filter { kinds.contains($0.id) }) { Text($0.name).tag($0.id) }
                    if kinds.contains(Self.unsorted) { Text(InvestmentSorting.name(nil)).tag(Self.unsorted) }
                }.secondaryPicker().labelsHidden().fixedSize()
            }
            if context.editable {
                Button("手工录入…") { context.present(.manual) }
                Button("从文件夹导入…") { context.present(.intake) }
            }
        }
        if context.entry.outlook, let interviews = context.project.interviews { Text(interviews).font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 6) }
        if materials.isEmpty { Text("还没有材料。可以从文件夹导入，也可以在文章里选中一段，或在书架的右键菜单里选择「加入研究项目…」。").foregroundStyle(Theme.muted) }
        ForEach(materials.filter { chosen.isEmpty || ($0.category ?? Self.unsorted) == chosen }) { material in
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    if material.available {
                        Button(material.title) { context.present(.material(material)) }.buttonStyle(.plain).multilineTextAlignment(.leading)
                    } else { Text(material.title + "（已撤回）").foregroundStyle(Theme.muted) }
                    Text([context.entry.sorts ? InvestmentSorting.name(material.category) : nil,
                          material.kind == "manual" ? "手工录入，尚未核对原文" : InvestmentLabel.value("kind", material.kind),
                          context.entry.shared ? "由" + context.entry.name(material.owner) + "放入" : nil,
                          "放入 " + InvestmentLabel.date(material.added, in: context.zone), material.published.isEmpty ? nil : "发布 " + material.published,
                          "模型：" + InvestmentLabel.value("model", material.model.rawValue),
                          material.viewers.map { "只有部分参与人能看到：" + $0.map(context.entry.name).joined(separator: "、") }].compactMap { $0 }.joined(separator: "　·　"))
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                let withdrawable = context.current && context.entry.canWithdraw(material)
                if material.available && (context.editable || withdrawable) {
                    Menu("更多", systemImage: "ellipsis") {
                        if context.editable { Button("引用其中一段…") { context.present(.material(material)) } }
                        if context.editable && context.entry.owns(material) {
                            if context.entry.sorts {
                                Menu("分类") {
                                    ForEach(InvestmentSorting.categories) { kind in
                                        Toggle(kind.name, isOn: Binding(get: { material.category == kind.id }, set: { _ in
                                            context.run { try await context.store.sort(context.entry.id, material, as: kind.id) }
                                        }))
                                    }
                                }
                            }
                            Button("授权…") { context.present(.permission(material)) }
                        }
                        if withdrawable { Button("撤回材料…", role: .destructive) { context.present(.withdraw(material)) } }
                    }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(nil)
                        .accessibilityLabel("更多：" + material.title)
                }
            }.padding(.vertical, 8)
            Theme.rule.frame(height: 1)
        }
    }
}

// MARK: Metrics

private struct InvestmentMetrics: View {
    let context: InvestmentContext
    var body: some View {
        let project = context.project
        let metrics = project.current("metric")
        VStack(alignment: .leading, spacing: 0) {
            // With several subjects their metrics make a long list, so the comparison comes first.
            let sided = context.entry.outlook && project.subjects.count > 1
            if sided { InvestmentSubjects(context: context) }
            if context.entry.analysis { InvestmentDataSources(context: context) }
            InvestmentHeading("指标") {
                if context.editable {
                    Button("常用指标…") { context.present(.starters) }
                    Button("新增指标…") { context.form("metric") }
                    Button("录入数值…") { context.form("observation") }.disabled(metrics.isEmpty)
                }
            }
            if metrics.isEmpty { Text("还没有指标。先写明名称、单位和口径，再逐期录入数值。").foregroundStyle(Theme.muted) }
            ForEach(metrics) { metric in
                let rows = project.current("observation").filter { $0.text("metric") == metric.id }.sorted {
                    ($0.data?["period"]?.text("end") ?? "", $0.id) > ($1.data?["period"]?.text("end") ?? "", $1.id)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(project.label(metric)).font(.system(size: 15, weight: .semibold))
                    Text([metric.text("unit"), metric.text("currency"), InvestmentLabel.value("scope", metric.text("scope")),
                          InvestmentLabel.value("span", metric.text("span"))].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(Theme.muted)
                    Spacer()
                    if context.editable { Button("录入…") { context.form("observation", preset: ["metric": .text(metric.id)]) }.accessibilityLabel("录入" + project.label(metric)) }
                    InvestmentRecordMenu(context: context, record: metric)
                }.padding(.top, 18).padding(.bottom, 6)
                if rows.isEmpty { Text("还没有数值。").foregroundStyle(Theme.muted) }
                ForEach(rows) { InvestmentFigureRow(context: context, observation: $0, metric: metric) }
                Theme.rule.frame(height: 1).padding(.top, 8)
            }
            if context.entry.outlook, !sided { InvestmentSubjects(context: context) }
            if context.entry.analysis {
                InvestmentPreviews(context: context)
                InvestmentPromises(context: context)
                InvestmentPlan(context: context)
                InvestmentCalculations(context: context)
            }
        }
    }
}

private struct InvestmentFigureRow: View {
    let context: InvestmentContext
    let observation: InvestmentRecord
    let metric: InvestmentRecord
    var body: some View {
        let project = context.project
        let locked = project.isLocked(observation)
        let actual = observation.text("kind") == "actual"
        let basis = ["scope", "span"].compactMap { key in observation.data?[key]?.string.map { InvestmentLabel.value(key, $0) } }
        let notes = [actual ? nil : InvestmentLabel.value("kind", observation.text("kind")), observation.data?["scenario"]?.string,
                     observation.data?["confirmed"]?.flag == true ? nil : "未确认", basis.isEmpty ? nil : "口径不同：" + basis.joined(),
                     observation.data?["correction"] == nil ? nil : "已更正"].compactMap { $0 }
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(InvestmentLabel.period(observation.data?["period"])).frame(width: 130, alignment: .leading)
            Text(locked ? project.withheld(observation) : InvestmentLabel.figure(observation, metric: metric)).monospacedDigit().fontWeight(.medium)
                .foregroundStyle(locked ? Theme.muted : Theme.ink).frame(minWidth: 90, alignment: .leading)
            Text(notes.joined(separator: " · ")).font(.callout).foregroundStyle(Theme.muted)
            Spacer()
            let sources = project.evidence(for: "observation", observation.id)
            if let feed = observation.data?["feed"] { source(feed) }
            else if sources.isEmpty { Text("没有出处").font(.callout).foregroundStyle(Theme.gold) }
            ForEach(sources, id: \.link.id) { InvestmentSourceLink(context: context, evidence: $0.evidence).frame(maxWidth: 200, alignment: .trailing) }
            InvestmentRecordMenu(context: context, record: observation)
        }.padding(.vertical, 6)
    }

    @ViewBuilder private func source(_ feed: InvestmentValue) -> some View {
        let text = "SEC " + [feed.text("form"), feed.text("filed")].filter { !$0.isEmpty }.joined(separator: "，")
        if let cik = feed["cik"]?.string ?? context.project.cik, let url = Workspace.webURL(InvestmentFilings.pageURL(cik, feed.text("accession"))) {
            Link(text, destination: url).font(.callout).foregroundStyle(Theme.accent).help(feed.text("tag"))
        } else { Text(text).font(.callout).foregroundStyle(Theme.muted) }
    }
}

// MARK: Calendar

private struct InvestmentCalendar: View {
    let context: InvestmentContext
    var body: some View {
        let project = context.project
        let today = context.today
        let due = project.due(on: today, viewer: context.entry.me)
        let next = project.upcoming(after: today)
        let past = project.current("event").filter { ["occurred", "cancelled"].contains($0.text("status")) }.sorted { $0.text("date") > $1.text("date") }
        VStack(alignment: .leading, spacing: 0) {
            InvestmentHeading("今天及以前到期") { if context.editable { Button("新增事件…") { context.form("event") } } }
            if due.isEmpty { Text("没有到期的事项。").foregroundStyle(Theme.muted) }
            ForEach(due) { InvestmentDueRow(context: context, due: $0, today: today) }
            InvestmentHeading("接下来")
            if next.isEmpty { Text("尚未记录").foregroundStyle(Theme.muted) }
            ForEach(next) { item in line(item.date, item.record) }
            if !past.isEmpty {
                InvestmentHeading("已发生或取消的事件")
                ForEach(past) { line($0.text("date"), $0) }
            }
            Text("日期按项目时区 \(context.zone.identifier) 计算。").font(.caption).foregroundStyle(Theme.muted).padding(.top, 20)
        }
    }

    private func line(_ date: String, _ record: InvestmentRecord) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(date).monospacedDigit()
            Text(InvestmentLabel.type(record.type)).foregroundStyle(Theme.muted)
            Text(context.project.label(record)).lineLimit(2)
            if record.type == "event" { InvestmentChip(text: InvestmentLabel.value("status", record.text("status"))) }
            Spacer()
            InvestmentRecordMenu(context: context, record: record)
        }.padding(.vertical, 7)
    }
}

// MARK: Reports and decisions

private struct InvestmentReports: View {
    let context: InvestmentContext
    var body: some View {
        let project = context.project
        let decisions = project.current("decision")
        let main = decisions.filter { ["diary", "resolution"].contains($0.text("kind")) }.reversed()
        let blockers = project.blocking
        VStack(alignment: .leading, spacing: 0) {
            InvestmentHeading(project.info.enterprise ? "决议" : "研究日记") {
                if context.editable {
                    if project.info.enterprise { Button("录入决议…") { context.form("decision", preset: ["kind": "resolution", "action": .null, "conclusion": "deferred"], title: "录入决议") } }
                    else { Button("写日记…") { context.form("decision", title: "写研究日记") } }
                }
            }
            if project.info.enterprise && !blockers.isEmpty {
                InvestmentNotice(text: "还有 \(blockers.count) 项阻断没有关闭，暂时不能录入「通过」：" + blockers.prefix(4).map(project.label).joined(separator: "、"), warning: true)
            }
            if main.isEmpty { Text("尚未记录").foregroundStyle(Theme.muted) }
            ForEach(Array(main)) { decision in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(decision.dated(in: context.zone)).monospacedDigit()
                        InvestmentChip(text: decision.data?["action"]?.string.map { InvestmentLabel.value("action", $0) }
                                       ?? InvestmentLabel.value("conclusion", decision.text("conclusion")))
                        Spacer()
                        Button("当时的依据…") { context.present(.snapshot(decision)) }
                        if context.editable {
                            Button("更正…") { context.form("decision", preset: ["kind": "correction", "about": .text(decision.id), "action": .null], title: "更正决策") }
                            Button("记录结果…") { context.form("decision", preset: ["kind": "outcome", "about": .text(decision.id), "action": .null], title: "记录后来的结果") }
                            if project.info.enterprise, context.entry.canResolve, context.entry.renewal, decision.text("kind") == "resolution" {
                                Button("重新论证…") { context.present(.renew(decision)) }
                            }
                        }
                    }
                    InvestmentDuties(context: context, decision: decision)
                    Text(decision.text("reason")).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let dissent = decision.data?["dissent"]?.string { Text("不同意见：" + dissent).textSelection(.enabled) }
                    ForEach(["conditions", "tasks"], id: \.self) { field in
                        ForEach(decision.data?.strings(field) ?? [], id: \.self) { Text("· " + project.label(String(field.dropLast()) + ":" + $0)).font(.callout) }
                    }
                    if let memo = decision.data?["memo"]?.string.flatMap({ project.record("memo", $0) }) {
                        Button("依据的决策材料：" + memo.text("title")) { context.present(.memo(memo)) }.buttonStyle(.link).foregroundStyle(Theme.accent)
                    }
                    if let number = decision.data?["external"]?.string { Text("外部审批编号 " + number).font(.callout) }
                    ForEach(decisions.filter { $0.text("about") == decision.id }) { later in
                        Text(InvestmentLabel.value("kind", later.text("kind")) + "（" + InvestmentClock.day(later.at, in: context.zone) + "）：" + later.text("reason")
                             + (later.data?["cause"]?.string.map { "\n主要原因：" + InvestmentLabel.value("cause", $0) } ?? "")
                             + (later.data?["lesson"]?.string.map { "\n经验：" + $0 } ?? "") + later.lookedBack().map { "\n" + $0 }.joined())
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 6)).textSelection(.enabled)
                    }
                }.padding(.vertical, 14)
                Theme.rule.frame(height: 1)
            }

            InvestmentHeading("报告")
            let reports = project.current("report").reversed()
            if reports.isEmpty { Text("还没有报告。在复盘里生成报告后，从报告的菜单选择「加入研究项目…」。").foregroundStyle(Theme.muted) }
            ForEach(Array(reports)) { report in
                let material = project.materials[report.text("material")]
                let used = report.data?.strings("materials") ?? []
                let locked = material?.available == false || used.contains { project.materials[$0]?.available != true }
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(report.text("title"))
                        Text("截至 " + report.text("asOf") + "　·　引用 \(used.count) 份材料").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if used.contains(where: { project.materials[$0] == nil }) { Text(InvestmentLabel.unseen).foregroundStyle(Theme.muted) }
                    else if locked { Text("引用的材料已撤回，报告已锁定").foregroundStyle(Theme.muted) }
                    else if let material { Button("查看") { context.present(.material(material)) }.accessibilityLabel("查看" + report.text("title")) }
                    InvestmentRecordMenu(context: context, record: report)
                }.padding(.vertical, 9)
                Theme.rule.frame(height: 1)
            }
        }
    }
}
