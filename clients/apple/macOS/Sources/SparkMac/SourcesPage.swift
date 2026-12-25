import SwiftUI

extension LibraryJobs {
    /// Changes when a source is checked. With 0 minutes it is only checked by hand.
    func schedule(_ feed: Subscription, minutes: Int, captions: Bool) {
        guard canEditSources, service.permits(service.location), let i = subscriptions.firstIndex(where: { $0.id == feed.id }) else { return }
        var next = subscriptions[i]
        next.automatic = minutes > 0
        next.interval = minutes
        next.captionsSince = captions && minutes > 0 && feed.supportsCaptions ? (feed.captionsSince ?? Date()) : nil
        subscriptions[i] = next
    }

    /// A source that was paused goes on as often as before, or once a day. Captions count from now on.
    func setAutomatic(_ feed: Subscription, _ isOn: Bool) {
        guard canEditSources, service.permits(service.location), let i = subscriptions.firstIndex(where: { $0.id == feed.id }) else { return }
        var next = subscriptions[i]
        next.automatic = isOn
        if isOn {
            if (next.interval ?? 0) <= 0 { next.interval = 1440 }
            if next.captionsSince != nil { next.captionsSince = Date() }
        }
        subscriptions[i] = next
    }
}

extension Workspace {
    /// The subscription that a source of the library comes from, when that is certain.
    func subscription(of source: String) -> Subscription? {
        let found = jobs?.subscriptions.filter { $0.title == source || $0.archiveName == source } ?? []
        return found.count == 1 ? found[0] : nil
    }
}

/// Everything in the library by where it came from.
struct SourcesPage: View {
    /// Can't be the id of a project, which starts with a name or a workspace.
    static let route = "#sources"
    let workspace: Workspace
    @State private var position: String?
    @State private var kind = "全部"

    private struct Source: Identifiable {
        let id: String
        var count = 0
        var unread = 0
        var kinds = [String: Int]()
        var latest: Article
    }

    private var sources: [Source] {
        var found = [String: Source]()
        for article in workspace.articles where !article.source.isEmpty {
            var source = found[article.source] ?? Source(id: article.source, latest: article)
            source.count += 1
            source.kinds[article.kind, default: 0] += 1
            if workspace.countsAsUnread(article) { source.unread += 1 }
            if (article.modified ?? .distantPast) > (source.latest.modified ?? .distantPast) { source.latest = article }
            found[article.source] = source
        }
        return found.values.sorted {
            let (one, other) = ($0.latest.modified ?? .distantPast, $1.latest.modified ?? .distantPast)
            return one != other ? one > other : $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
    }

    var body: some View {
        let all = sources
        let names = ["全部"] + Article.categories.filter { name in name != "全部" && all.contains { $0.kinds[name] != nil } }
        let query = workspace.sourceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = all.filter { (kind == "全部" || $0.kinds[kind] != nil) && (query.isEmpty || $0.id.localizedCaseInsensitiveContains(query)) }
        PageFrame(position: $position) { shape in
            PageTitle("来源")
            Section {
                PageStatus(text: query.isEmpty ? "\(shown.count) 个来源" : "「\(query)」，\(shown.count) 个来源") {
                    if workspace.isLocal {
                        PageLink("订阅管理") { workspace.tools("订阅") }
                    }
                }
                ForEach(shown) { source in LibrarySourceLine(name: source.id, latest: source.latest.title, facts: facts(source)) { workspace.open(source: source.id) }.id(source.id) }
                if shown.isEmpty { Text(query.isEmpty ? "暂无来源" : "没有找到").foregroundStyle(Theme.muted).padding(.vertical, 18) }
                if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side }.padding(.top, 44) }
            } header: { PageTabs(names: names, choice: $kind) }
        } side: { side }
        .onChange(of: kind) { position = nil }
        .onChange(of: workspace.sourceQuery) { position = nil }
        .onDisappear { workspace.sourceQuery = "" }
        .accessibilityIdentifier("sources.page")
    }

    private func facts(_ source: Source) -> String {
        let main = source.kinds.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
        return [main, "\(source.count) 篇", source.unread > 0 ? "\(source.unread) 篇未读" : "",
                workspace.subscription(of: source.id).map { $0.automatic ? "" : "手动更新" } ?? ""].filter { !$0.isEmpty }.joined(separator: "，")
    }

    @ViewBuilder private var side: some View {
        let recent = workspace.recentArticles(3)
        ColumnHeading("最近打开")
        if recent.isEmpty { nothing }
        ForEach(recent) { ColumnArticle(workspace: workspace, article: $0) }
        if let jobs = workspace.jobs {
            let paused = jobs.subscriptions.filter { !$0.automatic }
            ColumnRule()
            ColumnHeading(text: paused.isEmpty ? "手动更新" : "手动更新 \(paused.count)") {
                if paused.count > 8 { PageLink("全部") { workspace.tools("订阅") } }
            }
            if paused.isEmpty { nothing }
            ForEach(paused.prefix(8)) { feed in
                HStack {
                    Text(feed.title).font(.system(size: 14)).lineLimit(1).truncationMode(.middle).help(feed.title)
                    Spacer(minLength: 8)
                    PageLink("每日更新") { jobs.setAutomatic(feed, true) }.disabled(!jobs.canEditSources)
                        .accessibilityLabel("每日更新" + feed.title)
                }.frame(minHeight: 34)
            }
        }
    }

    private var nothing: some View { Text("暂无").font(.system(size: 13)).foregroundStyle(Theme.muted) }
}

private struct LibrarySourceLine: View {
    @Environment(ReaderPreferences.self) private var prefs
    let name: String
    let latest: String
    let facts: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 17, weight: .semibold)).foregroundStyle(hovered ? prefs.accent : Theme.ink)
                Text("最新：" + latest).font(.system(size: 14.5)).foregroundStyle(Theme.muted).lineLimit(1)
                Text(facts).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        .accessibilityLabel(name).accessibilityValue(facts)
        .accessibilityIdentifier("source." + name)
    }
}
