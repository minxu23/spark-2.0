import SparkCore
import SwiftUI

/// The one entrance to research: reports on a theme, what is followed, and the projects that go on, with what is due beside them.
struct ProjectsPage: View {
    /// Can't be the id of a project, which starts with a name or a workspace.
    static let route = "#projects"
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    private var store: InvestmentStore { workspace.research }
    private var recent: [String] {
        workspace.articles.filter { !["报告", "随手记", "简报"].contains($0.kind) && !$0.isAbout }
            .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }.prefix(40).map(\.id)
    }

    var body: some View {
        PageFrame { shape in
            PageTitle("研究")
            if let jobs = workspace.jobs, let library = workspace.local, workspace.isLocal {
                BrainResearchEntry(workspace: workspace, jobs: jobs).id(ObjectIdentifier(jobs))
                    // After the page that was left has said that it is gone.
                    .task { jobs.review.visible = true }.onDisappear { if workspace.route.space != .review { jobs.review.visible = false } }
                BrainWatchList(workspace: workspace, jobs: jobs, location: library.location, ids: recent, scope: BrainSubjectSettings.personal(library.location))
                    .id(library.generation).padding(.top, 16)
                if let reminder = workspace.reminder { TrackingReminderForm(reminder: reminder).padding(.top, 8) }
            }
            CloudResearchSection(links: workspace.services).padding(.top, 8)
            PageHeading("长期项目")
            PageStatus(text: store.loaded ? "\(store.active.count) 个项目" : "") {
                PageLink("组合与复盘") { workspace.open(project: InvestmentPortfolioPage.route) }
                Menu("更多") {
                    Button("批量新建…") { store.listing = true }
                    Button("从文件夹导入材料…") { store.intaking = true }.disabled(!store.active.contains(where: \.editable))
                }.menuStyle(.button).buttonStyle(.plain).fixedSize().foregroundStyle(prefs.accent).font(.system(size: 13.5, weight: .semibold))
                PageLink("新建项目") { store.creating = true }.accessibilityIdentifier("projects.new")
            }.disabled(!store.available).padding(.bottom, 8)
            if !store.available { Text("打开本机资料库，或连接支持研究的服务后，可以新建长期项目。").foregroundStyle(Theme.muted).padding(.vertical, 18) }
            else if !store.loaded { ProgressView().controlSize(.small).padding(.vertical, 18) }
            else if store.entries.isEmpty { Text("暂无长期项目").foregroundStyle(Theme.muted).padding(.vertical, 18) }
            ForEach(store.active) { ProjectLine(workspace: workspace, entry: $0) }
            if !store.archived.isEmpty {
                PageHeading("已归档")
                ForEach(store.archived) { ProjectLine(workspace: workspace, entry: $0) }
            }
            if !store.unreadable.isEmpty {
                PageHeading("无法读取")
                ForEach(store.unreadable.sorted { $0.key < $1.key }, id: \.key) { name, reason in
                    Text(name + "：" + reason).foregroundStyle(Theme.gold).textSelection(.enabled).padding(.vertical, 6)
                }
            }
            if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side }.padding(.top, 44) }
        } side: { side }
        .accessibilityIdentifier("investment.projects")
        .task { await store.reloadIfOld() }
    }

    private struct Row: Identifiable {
        let id: String
        let project: String
        var thesis: String?
        let title: String
        let detail: String
    }

    @ViewBuilder private var side: some View {
        let due = store.active.flatMap { entry -> [Row] in
            let project = entry.project, name = project.info.name
            let review = project.review(on: InvestmentClock.day(InvestmentStore.today, in: project.info.zone), viewer: entry.me)
            return review.signals.map { Row(id: entry.id + $0.id, project: entry.id, title: project.label($0), detail: name) }
                + review.due.map { Row(id: entry.id + $0.id, project: entry.id, thesis: $0.record.type == "thesis" ? $0.record.id : nil,
                                       title: project.label($0.record), detail: $0.date + "，" + name) }
        }
        let next = store.upcoming(on: .now).prefix(4).map { Row(id: $0.id, project: $0.project, title: $0.title, detail: $0.date + "，" + $0.name) }
        ColumnHeading("待复核")
        rows(Array(due.prefix(6)))
        if due.count > 6 { Text("另有 \(due.count - 6) 项").font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 6) }
        ColumnRule()
        ColumnHeading("下一事件")
        rows(next)
    }

    @ViewBuilder private func rows(_ rows: [Row]) -> some View {
        if rows.isEmpty { Text("暂无").font(.system(size: 13)).foregroundStyle(Theme.muted) }
        ForEach(rows) { row in
            ColumnItem(title: row.title, detail: row.detail) { workspace.open(project: row.project, thesis: row.thesis) }
        }
    }
}

private struct ProjectLine: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    let entry: InvestmentStore.Entry
    @State private var hovered = false

    var body: some View {
        let project = entry.project
        let latest = project.current("thesis").max { ($0.at, $0.seq) < ($1.at, $1.seq) }
        Button { workspace.open(project: entry.id) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(project.info.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(hovered ? prefs.accent : Theme.ink)
                if let text = latest?.text("statement") ?? project.info.data["question"]?.string {
                    Text(text).font(.system(size: 14.5)).lineSpacing(5).lineLimit(2).foregroundStyle(Theme.muted).padding(.top, 4)
                }
                HStack(spacing: 0) {
                    Text(facts)
                    if due > 0 { Text("，\(due) 项待复核").foregroundStyle(Theme.gold) }
                }.font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(1).padding(.top, 6)
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        .accessibilityIdentifier("project." + entry.id)
    }

    private var due: Int {
        guard !entry.project.info.archived else { return 0 }
        let review = entry.project.review(on: InvestmentClock.day(InvestmentStore.today, in: entry.project.info.zone), viewer: entry.me)
        return review.signals.count + review.due.count
    }

    private var facts: String {
        let project = entry.project
        // A project of a service that was not reached yet has only its name.
        guard entry.loaded else { return [InvestmentLabel.topic(project.info), entry.remote?.place].compactMap { $0 }.joined(separator: "，") }
        return ([InvestmentLabel.topic(project.info), "\(project.current("thesis").count) 个判断", "\(project.current("evidence").count) 条证据"]
            + [entry.remote?.place].compactMap { $0 }).joined(separator: "，")
    }
}
