import SwiftUI
import SparkMobile

/// Chooses the articles of a report, shows how it is written, and holds the draft until it is saved.
struct ReportPage: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    @Bindable var jobs: LibraryJobs
    @Bindable var draft: ReportDraft
    let facts: ReviewFacts
    let spot: ScrollSpot
    @State private var settings = false
    @State private var confirmsDrop = false

    var body: some View {
        PageFrame(spot: spot) { shape in
            switch draft.stage {
            case .choosing: choosing
            case .running: running
            case .draft: text
            }
            if draft.stage == .choosing, draft.isWorthKeeping { PageLink("放弃草稿") { confirmsDrop = true }.frame(height: 34).padding(.top, 10) }
            if !draft.error.isEmpty { Text(draft.error).foregroundStyle(.red).textSelection(.enabled).padding(.top, 14).accessibilityIdentifier("review.report.error") }
            if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side }.padding(.top, 44) }
        } side: { side }
        .confirmationDialog("放弃这份草稿？", isPresented: $confirmsDrop) {
            Button("放弃草稿", role: .destructive) {
                workspace.drop(draft)
                workspace.show(.page(.reports), fresh: true)
            }
        }
    }

    // MARK: Before

    @ViewBuilder private var choosing: some View {
        let materials = workspace.reportMaterials(draft), problem = workspace.reportProblem(draft, materials)
        let used = materials.items.filter { !draft.excluded.contains($0.id) }.count
        PageTitle(draft.heading)
        controls.padding(.top, 10)
        PageHeading(text: "将使用的资料") {
            Text("\(used) 篇" + (materials.all > materials.items.count ? "，共有 \(materials.all) 篇" : "")).font(.system(size: 13)).foregroundStyle(Theme.muted)
        }
        ForEach(Array(materials.items.enumerated()), id: \.element.id) { index, article in
            if draft.kind == .claims, index == 0 || index == materials.old {
                Text(index < materials.old ? "较早的资料" : "之后的资料").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).padding(.top, 16)
            }
            MaterialToggle(article: article, note: relevance(article.id), isOn: Binding { !draft.excluded.contains(article.id) } set: { on in
                if on { draft.excluded.remove(article.id) } else { draft.excluded.insert(article.id) }
            }).padding(.bottom, 12).overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        }
        if draft.kind == .long, !draft.remark.isEmpty { Text(draft.remark).font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 12) }
        if let problem { Text(problem).font(.system(size: 14.5)).foregroundStyle(Theme.muted).padding(.top, 18) }
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button { settings = true } label: { Text(draft.kind == .long ? workspace.longReportCost(draft, materials.items.filter { !draft.excluded.contains($0.id) }) : cost).font(.system(size: 14)).foregroundStyle(Theme.muted).multilineTextAlignment(.leading).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("设置模型")
                .popover(isPresented: $settings) { Form { ModelPanel(jobs: jobs) }.formStyle(.grouped).frame(width: 520, height: 570) }
            Spacer(minLength: 0)
            if draft.turn != nil { PageLink("直接保存回答") { workspace.writeReport(draft, answerOnly: true) }.disabled(jobs.review.pending) }
            PageButton(jobs.review.pending ? "正在处理另一项" : "生成") { workspace.writeReport(draft) }
                .disabled(problem != nil || jobs.review.pending).accessibilityIdentifier("review.report.make")
        }.padding(.top, 20)
    }

    private var cost: String {
        let target = jobs.target(.report)
        if target.model.isEmpty { return "还没有设置报告模型，会列出资料的摘录" }
        return "发送给\(target.description)，最多调用 \(draft.calls) 次" + (target.provider == .local ? "" : "，可能产生费用")
    }

    @ViewBuilder private var controls: some View {
        switch draft.kind {
        case .reading, .clips:
            PageChoice(names: ["近 7 天", "近 30 天"], choice: Binding { "近 \(draft.days) 天" } set: { draft.days = $0 == "近 7 天" ? 7 : 30 }).padding(.leading, -10)
        case .claims:
            let names = [3: "3 个月前", 6: "6 个月前", 12: "1 年前"]
            PageChoice(names: names.keys.sorted().compactMap { names[$0] }, choice: Binding { names[draft.months] ?? "" } set: { name in
                draft.months = names.first { $0.value == name }?.key ?? 6
            }).padding(.leading, -10)
        case .topic:
            let known = facts.topics.filter { $0.count > 1 }.prefix(60).map(\.name)
            Picker("主题", selection: $draft.topic) {
                if draft.topic.isEmpty { Text("选择主题").tag("") }
                ForEach(orderedUnique((draft.topic.isEmpty ? [] : [draft.topic]) + known), id: \.self) { Text($0).tag($0) }
            }.secondaryPicker().fixedSize()
        case .picked: EmptyView()
        case .long: longControls
        }
    }

    @ViewBuilder private var longControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if draft.picked.isEmpty {
                HStack(spacing: 10) {
                    TextField("主题，例如：AI推理成本", text: $draft.topic).textFieldStyle(.roundedBorder)
                        .onSubmit { workspace.searchLongReport(draft) }.accessibilityIdentifier("review.report.topic")
                    if draft.searching {
                        ProgressView().controlSize(.small).accessibilityLabel("正在检索")
                        PageLink("停止") { jobs.review.stop() }
                    } else {
                        PageButton("检索相关资料") { workspace.searchLongReport(draft) }
                            .disabled(jobs.review.pending || draft.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("review.report.search")
                    }
                }
                Text("检索会调用模型，最多\(TopicFinder.calls + 1)次。相关度3分以上的自动选中，最多\(TopicFinder.mostChosen)篇，可以增减；并按主题写一段关注点，可以改。").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            TextField("关注点（可不填）", text: $draft.focus, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
            PageChoice(names: LongReport.Depth.allCases.map(\.rawValue), choice: Binding { draft.depth.rawValue } set: {
                draft.depth = LongReport.Depth(rawValue: $0) ?? .standard
            }).padding(.leading, -10)
            Text("\(draft.depth.chapters)章，\(draft.depth.length)").font(.system(size: 13)).foregroundStyle(Theme.muted)
        }
    }

    private func relevance(_ id: String) -> String? {
        draft.kind == .long && draft.picked.isEmpty ? draft.found.first { $0.id == id }.map { "相关度\($0.relevance)" } : nil
    }

    // MARK: Meanwhile

    @ViewBuilder private var running: some View {
        PageTitle(draft.heading)
        PageStatus(text: "正在生成，离开这一页不会中断") {}
        ForEach(draft.steps.indices, id: \.self) { index in
            HStack {
                Text(draft.steps[index] + (index == draft.step && !draft.detail.isEmpty ? " " + draft.detail : "")).font(.system(size: 15.5, weight: index == draft.step ? .semibold : .regular))
                    .foregroundStyle(index > draft.step ? Theme.muted : Theme.ink)
                Spacer(minLength: 0)
                if index < draft.step { Image(systemName: "checkmark").foregroundStyle(prefs.accent).accessibilityLabel("已完成") }
                else if index == draft.step { ProgressView().controlSize(.small).accessibilityLabel("进行中") }
            }.frame(minHeight: 48).overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        }
        PageButton("停止") { jobs.review.stop() }.padding(.top, 24)
    }

    // MARK: After

    @ViewBuilder private var text: some View {
        Text(["草稿", draft.writer, "\(draft.used.count) 篇资料"].filter { !$0.isEmpty }.joined(separator: "，")).font(.system(size: 13)).foregroundStyle(Theme.muted)
        Text(draft.title).font(.system(size: 28, weight: .bold)).lineSpacing(6).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .padding(.top, 8).accessibilityAddTraits(.isHeader)
        FlowRow(spacing: 10) {
            PageButton(draft.target == nil ? "保存" : "核对后追加") { workspace.saveReport(draft) }.accessibilityIdentifier("review.report.save")
            if draft.target == nil { PageButton("编辑") { workspace.editReport(draft) } }
            if !draft.writer.isEmpty { PageButton("重新生成") { workspace.writeReport(draft) }.disabled(jobs.review.pending) }
            PageLink("放弃草稿") { confirmsDrop = true }.frame(height: 34).padding(.horizontal, 6)
        }.disabled(draft.saving).padding(.top, 18).padding(.bottom, 20)
        CitedText(draft.text, numbers: draft.writer.isEmpty ? [] : Set(draft.used.indices.map { String($0 + 1) })) { number in
            if let index = Int(number), draft.used.indices.contains(index - 1) { open(draft.used[index - 1].id) }
        }
    }

    private func open(_ id: String) {
        if let article = workspace.articles.first(where: { $0.id == id }) { workspace.open(article) }
    }

    @ViewBuilder private var side: some View {
        if draft.stage == .choosing {
            ColumnHeading("历史报告")
            let reports = workspace.articles.filter { $0.kind == "报告" }.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
            ForEach(reports.prefix(4)) { ColumnArticle(workspace: workspace, article: $0) }
            if reports.isEmpty { Text("暂无").font(.system(size: 13)).foregroundStyle(Theme.muted) }
        } else {
            ColumnHeading(draft.stage == .draft ? "出处" : "资料")
            let known = Dictionary(workspace.articles.map { ($0.id, $0) }) { first, _ in first }
            ForEach(draft.used.indices, id: \.self) { index in
                let row = draft.used[index]
                SourceLine(number: String(index + 1), title: row.title, detail: known[row.id].map { ArticleLine.facts($0, date: false) } ?? "已不在资料库") { open(row.id) }
                    .disabled(known[row.id] == nil)
            }
        }
    }
}
