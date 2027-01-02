import SwiftUI

/// The shelf, one of its categories, a source or a collection such as 「星标」.
struct ShelfView: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Bindable var workspace: Workspace
    /// The first row in sight, which the narrow list beside an open article starts at.
    @Binding var position: String?
    /// How far down each list was left.
    let spots: ScrollSpots<String>
    let discover: (ManagementRoute) -> Void
    @State private var filtering = false

    private var scope: String { workspace.libraryScope }
    private var hasTabs: Bool { Article.shelfTabs.contains(scope) }
    private var query: String { workspace.shelfQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var filtered: Bool { workspace.place != "全部" || workspace.ownership != "全部" || workspace.catalog.view.filtered }
    private var showsService: Bool { workspace.isLocal && workspace.shelfServiceLocation != .local }
    private var showsShared: Bool { workspace.isLocal && scope == "与我共享" }

    private var title: String {
        switch scope {
        case "我的笔记": "读书笔记"
        case _ where hasTabs: "书架"
        default: workspace.scopedFolder ?? scope
        }
    }

    var body: some View {
        Group {
            if showsShared || showsService { service }
            else if workspace.showsGroups { groups }
            else { list }
        }
        .sheet(isPresented: $filtering) {
            Group {
                if workspace.category { ShelfFilters(ws: workspace) } else { LibraryFilters(workspace: workspace) }
            }.onExitCommand { filtering = false }
        }
        .onChange(of: scope) { position = nil }
        .onChange(of: workspace.shelfQuery) { position = nil }
        .onChange(of: workspace.place) { position = nil }
        .onChange(of: workspace.ownership) { position = nil }
        .onChange(of: workspace.shelfOrder) { position = nil }
        .onDisappear { workspace.shelfServiceLocation = .local }
        .task(id: workspace.local?.generation) { workspace.pick() }
    }

    // MARK: The list

    private var list: some View {
        let key = [scope, query, workspace.place, workspace.ownership, "\(workspace.shelfOrder)"].joined(separator: "\n")
        return LibrarySearch(workspace: workspace, query: workspace.shelfQuery) { phase in
            PageFrame(spot: spots(key)) { shape in
                let items = items(phase)
                PageTitle(title)
                Section {
                    PageStatus(text: status(items)) { tools }
                    if let items {
                        ForEach(items) { ArticleLine(workspace: workspace, article: $0).placed($0.id) }
                        if items.isEmpty { nothing }
                    } else { SearchWait(phase: phase) }
                    if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side }.padding(.top, 44) }
                } header: {
                    if hasTabs { tabs }
                }
            } side: { side }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in
                if let first = ids.first(where: { !Article.shelfTabs.contains($0) }) { position = first }
            }
        }
    }

    private func items(_ phase: SearchPhase) -> [Article]? {
        guard case .ready(let matches) = phase else { return nil }
        return workspace.filteredShelf(matches)
    }

    private var tabs: some View {
        PageTabs(names: Article.shelfTabs, counts: workspace.unreadByKind,
                 choice: Binding(get: { scope }, set: workspace.selectSearchCategory))
    }

    private func status(_ items: [Article]?) -> String {
        guard let items else { return query.isEmpty ? "" : "「\(query)」" }
        let unread = items.lazy.filter { workspace.countsAsUnread($0) }.count
        let count = "\(items.count) 篇"
        if !query.isEmpty { return "「\(query)」，" + count }
        return (hasTabs || Article.sidebarShelves.contains(scope)) && unread > 0 ? count + "，\(unread) 篇未读" : count
    }

    @ViewBuilder private var tools: some View {
        location
        if let source = workspace.scopedFolder, let feed = workspace.subscription(of: source), let jobs = workspace.jobs {
            PageLink(feed.automatic ? "暂停更新" : "每日更新") { jobs.setAutomatic(feed, !feed.automatic) }
                .disabled(!jobs.canEditSources).accessibilityIdentifier("source.automatic")
        }
        if scope != "最近阅读" {
            PageLink(filtered ? "已筛选" : "筛选") { filtering = true }.accessibilityIdentifier("library.filter")
        }
        if workspace.category { display }
        // Covers and groups have their own order.
        if scope != "最近阅读", !workspace.showsGroups {
            choice(Self.orderName(workspace.shelfOrder), label: "排序") {
                Picker("排序", selection: $workspace.shelfOrder) {
                    ForEach(["最新在前", "最早在前", "按标题", "未读在前"], id: \.self) { Text(Self.orderName($0)).tag($0) }
                }.pickerStyle(.inline).labelsHidden()
            }
        }
    }

    private static func orderName(_ order: String) -> String {
        ["最新在前": "最近更新", "最早在前": "最早更新", "按标题": "名称"][order] ?? order
    }

    @ViewBuilder private var location: some View {
        let current = workspace.shelfServiceLocation
        if workspace.isLocal, !showsShared, !workspace.services.isEmpty || current != .local {
            Picker("位置", selection: $workspace.shelfServiceLocation) {
                ForEach(ShelfServiceLocation.allCases.filter { place in
                    place == .local || place == current || workspace.services.contains(where: place.includes)
                }) { Text($0.rawValue).tag($0) }
            }
            .secondaryPicker().labelsHidden().fixedSize()
            .accessibilityIdentifier("library.source").id(current)
        }
    }

    /// The name of the display that shows more than a list.
    private var groupName: String { ["会议", "播客"].contains(scope) ? "封面" : "分组" }

    private var display: some View {
        choice(workspace.showsGroups ? groupName : "清单", label: "显示方式") {
            Picker("显示方式", selection: Binding(get: { workspace.showsGroups }, set: { workspace.catalog.group(scope, $0) })) {
                Text("清单").tag(false)
                Text(groupName).tag(true)
            }.pickerStyle(.inline).labelsHidden()
        }
    }

    private func choice<Items: View>(_ title: String, label: String, @ViewBuilder _ items: () -> Items) -> some View {
        Menu(content: items) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
            }.foregroundStyle(prefs.accent).frame(minHeight: 28).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(label).accessibilityValue(title)
    }

    @ViewBuilder private var nothing: some View {
        if workspace.articles.isEmpty && workspace.isLocal {
            ContentUnavailableView("资料库里还没有笔记", systemImage: "folder",
                description: Text("在文件夹中添加 Markdown 后，按 ⌘R 刷新。"))
        } else {
            HStack(spacing: 16) {
                Text(query.isEmpty ? (filtered ? "没有匹配的资料" : "暂无文章") : "没有找到").foregroundStyle(Theme.muted)
                if !query.isEmpty { PageLink("清空搜索") { workspace.shelfQuery = "" } }
                else if filtered { PageLink("清除筛选") { workspace.resetFilters() } }
            }.padding(.vertical, 18)
        }
    }

    // MARK: Covers, groups and services

    static func categoryInset(_ width: CGFloat) -> CGFloat {
        min(56, max(28, (width + 212) * 0.037))
    }

    private var groups: some View {
        GeometryReader { size in
            let media = Article.sidebarShelves.contains(scope)
            let inset = Self.categoryInset(size.size.width)
            // The shelf's categories stand where its list stands, so that a change of tab does not move the page.
            // 会议 and 播客 have no tabs and keep their own page.
            let lead = media ? inset : PageShape(width: size.size.width, open: prefs.layout.column != false).lead
            VStack(alignment: .leading, spacing: 0) {
                if media {
                    let podcasts = scope == "播客"
                    let entries = workspace.categoryItems.filter { podcasts ? !$0.isRoundup && !$0.isShowSummary : MeetingIndex.isSession($0) }
                    let count = Set(entries.map { podcasts ? $0.showName : $0.edition }).count
                    HStack(spacing: 14) {
                        Text(title).font(.system(size: 27, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Text(podcasts ? "\(count) 档  ·  \(entries.count) 期" : "\(count) 场  ·  \(entries.count) 篇演讲")
                            .foregroundStyle(Theme.muted).lineLimit(1)
                        Spacer(minLength: 4)
                        tools
                    }.font(.system(size: 14)).frame(minHeight: 40).padding(.bottom, 16)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        PageTitle(title)
                        if hasTabs { tabs }
                        PageStatus(text: "\(workspace.categoryItems.count) 篇") { tools }.padding(.bottom, 16)
                    }
                    .frame(maxWidth: PageShape.text, alignment: .leading)
                }
                ShelfPage(ws: workspace, width: size.size.width).id(scope)
            }
            .padding(.leading, lead).padding(.trailing, inset).padding(.top, 20)
        }
    }

    private var service: some View {
        GeometryReader { size in
            let shape = PageShape(width: size.size.width, open: prefs.layout.column != false)
            serviceText
                .frame(maxWidth: PageShape.text, alignment: .leading)
                .padding(.leading, shape.lead).padding(.trailing, shape.margin).padding(.top, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var serviceText: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(title)
            if !showsShared {
                if hasTabs { tabs.disabled(true) }
                PageStatus(text: "") { location }.padding(.bottom, 12)
            }
            ShelfServiceResults(workspace: workspace, location: showsShared ? nil : workspace.shelfServiceLocation,
                                returnToLocal: { workspace.shelfServiceLocation = .local })
                .id(showsShared ? "与我共享" : workspace.shelfServiceLocation.rawValue)
        }
    }

    // MARK: The right column

    @ViewBuilder private var side: some View {
        if !workspace.selection.isEmpty {
            materials
            ColumnRule()
        }
        let recent = scope == "最近阅读" ? [] : workspace.recentArticles(3)
        if !recent.isEmpty {
            ColumnHeading("最近打开")
            ForEach(recent) { ColumnArticle(workspace: workspace, article: $0) }
            if !workspace.picks.isEmpty { ColumnRule() }
        }
        ColumnPicks(workspace: workspace)
        if !recent.isEmpty || !workspace.picks.isEmpty { ColumnRule() }
        ColumnHeading("发现")
        ForEach([ManagementRoute.subscriptions, .square], id: \.self) { route in
            let name = route == .subscriptions ? "公共订阅" : "广场"
            ColumnLine(title: name, id: "shelf.discover." + name) { discover(route) }
        }
        if let local = workspace.local {
            ColumnRule()
            ColumnHeading("本机资料库")
            Text(local.location.folder.lastPathComponent + "，\(local.articles.count) 篇" + (local.skipped > 0 ? "，已跳过 \(local.skipped) 项" : ""))
                .font(.system(size: 13)).foregroundStyle(Theme.muted).lineSpacing(4)
        }
    }

    @ViewBuilder private var materials: some View {
        ColumnHeading(text: "本次复盘 \(workspace.selection.count)") {
            PageLink("开始复盘") { workspace.askAboutSelection() }
        }
        ForEach(workspace.selectedMaterials) { article in
            HStack(spacing: 8) {
                Text(article.title).font(.system(size: 14)).lineLimit(2)
                Spacer(minLength: 0)
                MaterialButton(workspace: workspace, article: article)
            }.frame(minHeight: 40)
        }
        if workspace.isLocal {
            PageLink("加入研究项目…") { workspace.research.capture = .init(articles: workspace.selectedMaterials) }
        }
    }
}

/// What the search field of the other pages found. It stands in place of the page.
struct SearchPage: View {
    let workspace: Workspace
    /// Opens the search in the connected services.
    let services: () -> Void

    var body: some View {
        let query = workspace.search.trimmingCharacters(in: .whitespacesAndNewlines)
        LibrarySearch(workspace: workspace, query: query) { phase in
            PageFrame(column: false) { _ in
                PageTitle("搜索")
                if case .ready(let matches) = phase {
                    PageStatus(text: "「\(query)」，\(matches.count) 篇") {
                        if workspace.isLocal, !workspace.services.isEmpty { PageLink("搜索所有空间…", action: services) }
                    }
                    ForEach(matches) { ArticleLine(workspace: workspace, article: $0).id($0.id) }
                    if matches.isEmpty { Text("没有找到").foregroundStyle(Theme.muted).padding(.vertical, 18) }
                } else { SearchWait(phase: phase) }
            } side: { EmptyView() }
        }
    }
}
