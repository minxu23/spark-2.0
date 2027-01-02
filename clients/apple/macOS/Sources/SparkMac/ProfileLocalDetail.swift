import SwiftUI

struct ProfileLocalDetail: View {
    let page: ProfileDestination
    let workspace: Workspace
    let session: LibrarySession?
    let present: @MainActor (ProfilePanel) -> Void
    let open: @MainActor (ProfileDestination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch page {
            case .localLibrary:
                localLibrary
            case .backup:
                if let library = workspace.local {
                    BackupPanel(library: library)
                }
            case .contentUpdates:
                if let jobs = workspace.jobs {
                    Toggle("生成每日简报", isOn: Binding(get: { jobs.daily }, set: { jobs.daily = $0 }))
                    Toggle("生成每周复盘", isOn: Binding(get: { jobs.weekly }, set: { jobs.weekly = $0 }))
                    Text("当天 20 点后生成简报，周末最后一天 20 点后生成周报。每期保留首份。")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            case .chapterBackfill:
                ChapterBackfillView(workspace: workspace)
            case .recent:
                ProfileRecentOperations(workspace: workspace)
            case .gettingStarted:
                gettingStarted
            case .research:
                InvestmentProfile(workspace: workspace)
            case .team, .cloudDesk, .account:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var localLibrary: some View {
        if let session {
            LibraryActions(session: session)
        } else if let library = workspace.local {
            Text(verbatim: library.location.folder.path).textSelection(.enabled)
            Text(ProfileSources(workspace).localSummary).foregroundStyle(Theme.muted)
        }
        if workspace.isLocal {
            ReadingImport(workspace: workspace)
            ProfileRow(title: "备份、恢复与导出", symbol: "square.and.arrow.up", id: "profile.local.backup") {
                open(.backup)
            }
        } else {
            ProfileRow(title: "浏览示例资料", symbol: "books.vertical", id: "profile.local.examples") {
                browseLibrary()
            }
        }
    }

    private var gettingStarted: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("添加资料来源后，可以在同一个书架里查找资料。本机使用无需账号。")
                .font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 14)
            if let session {
                ProfileRow(title: "打开本机笔记库", subtitle: "选择已有 Markdown 文件夹或新建文件夹",
                           symbol: "folder", id: "profile.start.library") { session.choose() }
                    .disabled(session.busy)
            } else {
                ProfileRow(title: "管理资料来源", symbol: "folder", id: "profile.start.library") { present(.sources) }
            }
            ProfileRow(title: "连接 Spark Team", subtitle: "使用服务地址和设备配对码",
                       symbol: "server.rack", id: "profile.start.team") { present(.teamConnection) }
            ProfileRow(title: "连接 Spark Cloud", subtitle: "使用服务地址和访问令牌",
                       symbol: "icloud", id: "profile.start.cloud") { present(.connection) }
            ProfileRow(title: workspace.isLocal ? "浏览当前资料库" : "浏览示例资料", symbol: "books.vertical",
                       id: "profile.start.browse") { browseLibrary() }
        }
    }

    private func browseLibrary() {
        workspace.resetFilters()
        workspace.libraryScope = "全部"
        workspace.go(.library)
    }
}

private struct ProfileRecentOperations: View {
    let workspace: Workspace
    @State private var showingPublicHistory = false

    var body: some View {
        if let jobs = workspace.jobs, !jobs.organization.history.isEmpty || !jobs.log.isEmpty {
            if !jobs.organization.history.isEmpty {
                ManagementHeading("资料整理")
                let titles = Dictionary((workspace.local?.articles ?? []).map { ($0.id, $0.title) },
                                        uniquingKeysWith: { first, _ in first })
                ForEach(jobs.organization.history) { change in
                    organizationRecord(change, titles: titles)
                }
            }
            if !jobs.log.isEmpty {
                ManagementHeading("本机任务")
                let records = jobs.log
                ForEach(records.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 5) {
                        ProfileLogLabel(text: records[index], index: index)
                        separator
                    }
                }
            }
        } else {
            Text("暂无本机操作记录。").foregroundStyle(Theme.muted)
                .accessibilityIdentifier("profile.recent.empty")
        }
        ProfileRow(title: "公开记录", subtitle: "查看自己在公共服务发布的内容",
                   symbol: "doc.text", id: "profile.public.history") {
            showingPublicHistory = true
        }
        .sheet(isPresented: $showingPublicHistory) {
            PublicationHistoryView(workspace: workspace, title: "公开记录")
        }
    }

    private func organizationRecord(_ change: Organization.Change, titles: [String: String]) -> some View {
        let items = ProfileOrganizationChange.items(for: change)
        return VStack(alignment: .leading, spacing: 5) {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: titles[item.id] ?? "当前资料库中找不到此资料").font(.callout.bold())
                            Text(verbatim: "修改前 · " + item.before)
                            Text(verbatim: "修改后 · " + (item.after ?? "无法从现有记录还原"))
                        }
                    }
                }
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: "\(change.date.formatted()) · \(change.action)").font(.callout)
                    Text("\(items.count) 篇资料").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .accessibilityIdentifier("profile.recent.organization." + change.id.uuidString)
            separator
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var separator: some View {
        Theme.rule.frame(height: 1).padding(.top, 6).accessibilityHidden(true)
    }
}

struct ProfileOrganizationChange: Identifiable, Equatable {
    let id: String
    let before: String
    let after: String?

    static func items(for change: Organization.Change) -> [Self] {
        Set(change.before.keys).union(change.previousStars.keys).union(change.previousLater.map { Set($0.keys) } ?? []).sorted().map { id in
            var before: [String] = []
            var after: [String] = []
            if let entry = change.before[id] {
                let detail = entryChange(entry, action: change.action)
                before.append(detail.before)
                if let updated = detail.after { after.append(updated) }
            }
            if let starred = change.previousStars[id] {
                before.append(starred ? "已加星标" : "未加星标")
                if change.action == "星标", !starred { after.append("已加星标") }
            }
            if change.previousLater?[id] == false {
                before.append("未加稍后再读")
                after.append("已加稍后再读")
            }
            return Self(id: id, before: before.joined(separator: "；"),
                        after: after.count == before.count ? after.joined(separator: "；") : nil)
        }
    }

    // The stored record contains the prior state and operation, with no after snapshot.
    private static func entryChange(_ entry: Organization.Entry, action: String) -> (before: String, after: String?) {
        let visibility = entry.folded ? "已折叠" : "未折叠"
        switch action {
        case "折叠" where !entry.folded:
            return (visibility, "已折叠")
        case "展开" where entry.folded:
            return (visibility, "未折叠")
        default:
            let prefix = "加标签 · "
            if action.hasPrefix(prefix) {
                let tag = String(action.dropFirst(prefix.count))
                if !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !entry.tags.contains(tag) {
                    return (tagList(entry.tags), tagList(entry.tags + [tag]))
                }
            }
            return (visibility + "；" + tagList(entry.tags), nil)
        }
    }

    private static func tagList(_ tags: [String]) -> String {
        tags.isEmpty ? "没有整理标签" : "整理标签 · " + tags.joined(separator: "、")
    }
}

private struct ProfileLogLabel: NSViewRepresentable {
    let text: String
    let index: Int

    func makeNSView(context: Context) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.isSelectable = true
        label.font = .preferredFont(forTextStyle: .callout)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateNSView(_ view: NSTextField, context: Context) {
        view.stringValue = text
        view.setAccessibilityLabel(text)
        view.setAccessibilityIdentifier("profile.record.\(index)")
    }
}
