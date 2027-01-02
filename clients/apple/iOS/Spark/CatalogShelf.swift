import SparkCore
import SparkMobile
import SwiftUI

/// One shelf stack stays mounted through category changes and window resizing.
struct CatalogShelf: View {
    let connection: Connection
    @Binding var organizing: Bool
    @Environment(SparkChrome.self) private var chrome
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(CatalogState.self) private var catalog
    @Environment(StudyCatalog.self) private var study
    @Environment(\.locale) private var locale
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form

    @State private var trashing = false
    @State private var following = false
    @State private var intake: CatalogIntake?
    @State private var importedPaper: ShelfItem.Key?
    @State private var timeline = CatalogTimeline()
    @State private var advanced = false
    @State private var filters = false
    @State private var choosingSource = false
    @State private var showingTools = false
    @State private var work = RowWork()
    @State private var nextTool: Tool?
    @FocusState private var searching: Bool

    private enum Tool { case locate, focus, select, subscriptions, trash, legacy, episode, topics, vault, cloud }

    private enum CatalogIntake: String, Identifiable {
        case paper, episode, jot
        var id: Self { self }
    }

    private var base: ShelfFilter { place.base ?? ShelfFilter() }

    var body: some View {
        @Bindable var place = place
        @Bindable var timeline = timeline
        @Bindable var window = chrome
        @Bindable var catalog = catalog
        let list = connection.list(base)
        let kind = CatalogKind(rawValue: base.category)
        let directory = kind != nil && base == ShelfFilter(category: base.category)
        let showsGroups = directory && catalog.options(base.category).groups
        let reader = Binding<ShelfItem.Key?>(
            get: { catalog.source == nil ? place.shelf : nil },
            set: { if catalog.source == nil { place.shelf = $0 } }
        )
        return NavigationStack {
            VStack(spacing: 0) {
                SparkPageHeader(header(kind: directory ? kind : nil)) {
                    if form != .phone || work.picked != nil { shelfActions(inDirectory: showsGroups) }
                }
                searchBar(kind: directory ? kind : nil)
                categories
                relatedStudy(list)
                if base.list != .recent, !showsGroups {
                    filterIndicators(list, directory: directory)
                }
                categoryActions
                if directory, let kind {
                    CatalogMediaShelf(kind: kind, connection: connection, list: list, work: work) { intake = .episode }
                        .id(kind)
                } else if base.list == .recent {
                    OpenedListing(connection: connection, selection: $place.shelf)
                } else {
                    CatalogListing(connection: connection, list: list, work: work)
                        .id(base)
                        .reads(list, of: connection)
                }
            }
            .sparkHomeColumn(.shelf)
            .background(Color.tone(.paper))
            .navigationDestination(isPresented: $window.shelfFocusing) {
                FocusQueue(connection: connection, origin: .shelf, shelfList: list)
            }
            .navigationDestination(isPresented: $place.vault) {
                VaultPage().pageBar()
            }
            .navigationDestination(isPresented: $place.topics) {
                if connection.isLocal, let episodes = session.episodes {
                    TopicsPage(connection: connection, episodes: episodes).pageBar()
                }
            }
            .navigationDestination(item: $place.visit) { key in
                if let page = connection.page(key) { ReaderView(page: page).id(key) }
            }
            .navigationDestination(item: reader) { key in
                if let page = connection.page(key) {
                    ReaderView(page: page, openPDF: catalog.original == key)
                } else {
                    ContentUnavailableView(words("资料已不可用", "Material unavailable"), systemImage: "doc")
                        .pageBar()
                }
            }
            .navigationDestination(item: $catalog.source) { source in
                CatalogSourceDetail(connection: connection, source: source)
                    .id(source)
            }
        }
        .environment(timeline)
        .sheet(isPresented: $timeline.picker) {
            CatalogMonthPicker(counts: timeline.counts, current: timeline.month,
                               select: timeline.jump, cancel: { timeline.picker = false })
                .presentationDetents([.height(560), .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $filters, onDismiss: openTool) {
            if advanced || base.list == .recent {
                filterSheet(list, directory: directory)
            } else {
                quickSheet(list, groups: showsGroups)
            }
        }
        .onChange(of: filters) { _, open in
            if !open { choosingSource = false; showingTools = false; advanced = false }
        }
        .sheet(isPresented: $trashing) { TrashView(connection: connection, other: connection.guests?.service) }
        .sheet(isPresented: $following) {
            if let subscriptions = session.subscriptions {
                NavigationStack {
                    SubscriptionsView(subscriptions: subscriptions) { following = false }
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(words("关闭", "Close")) { following = false } } }
                }
            }
        }
        .sheet(item: $intake, onDismiss: showImportedPaper) { mode in
            switch mode {
            case .paper: SubscriptionPaneIntake(connection: connection, route: .paper, revealPaper: { importedPaper = $0 })
            case .episode: SubscriptionPaneIntake(connection: connection, route: .episode)
            case .jot: AddView(connection: connection)
            }
        }
        .task { if connection.facets.value == nil { await connection.facets.load() } }
        .task(id: base) { if base.list == .recent { await connection.loadOpened() } }
        .task(id: place.tab) {
            guard place.tab == .shelf, connection.isLocal, session.current === connection,
                  study.featured == nil, !study.loading, let episodes = session.episodes else { return }
            await study.load(episodes)
        }
        .onChange(of: place.mediaLink, initial: true) { _, link in
            guard link != nil else { return }
            organizing = false
            catalog.source = nil
            catalog.original = nil
        }
        .onChange(of: showsGroups) { _, groups in if groups { timeline.reset() } }
        .onChange(of: base) { _, base in
            // Article lists reset on entering their own scope. A parent reset here
            // would erase the index of an already cached category after it appears.
            if showsGroups || base.list == .recent { timeline.reset() }
            catalog.source = nil
            catalog.original = nil
            work.picked = nil
            place.search = connection.list(base).query
        }
        .onChange(of: connection.guests?.service.id) {
            timeline.reset()
            work.picked = nil
            work.discarding.removeAll { $0.key.isAway }
            if work.tagging?.id.isAway == true { work.tagging = nil }
            work.shared = nil
        }
        .onChange(of: place.review) {
            if place.tab == .shelf, place.review == .notes { place.tab = .review }
        }
        .onChange(of: place.shelf) { _, key in
            if key != nil { searching = false; place.searching = false }
            else { catalog.original = nil }
        }
        .onChange(of: catalog.source) { _, source in
            if source != nil { searching = false; place.searching = false }
        }
        .onChange(of: place.searching, initial: true) { _, active in
            if place.tab == .shelf { searching = active }
        }
        .onChange(of: searching) { _, focused in
            if place.tab == .shelf { place.searching = focused }
        }
        .onChange(of: place.tab) { _, tab in
            if tab == .shelf { searching = place.searching }
            else { searching = false }
        }
    }

    private func words(_ zh: String, _ en: String) -> String { catalogWords(locale, zh, en) }

    @ViewBuilder private func shelfActions(inDirectory: Bool) -> some View {
        if base.list != .recent {
            Button {
                chrome.shelfFocusing = true
            } label: {
                HStack(spacing: 5) {
                    if form == .duo { Image(systemName: "viewfinder").accessibilityHidden(true) }
                    Text(words("专注", "Focus")).lineLimit(1)
                }
                .foregroundStyle(Color.tone(.accent))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(words("专注阅读", "Focused reading"))
            Button {
                if inDirectory { catalog.update(base.category) { $0.groups = false } }
                work.picked = work.picked == nil ? [] : nil
            } label: {
                Text(work.picked == nil ? words("选材", "Select") : words("取消", "Cancel"))
                    .lineLimit(1).foregroundStyle(Color.tone(.accent))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("catalog.select")
        }
    }

    @ViewBuilder private func relatedStudy(_ list: ShelfList) -> some View {
        let options = catalog.options(base.category)
        if connection.isLocal, session.current === connection, base == ShelfFilter(), list.filter == list.base,
           place.search.isEmpty, list.query.isEmpty, options.year == nil, options.month == nil, !options.opened,
           work.picked == nil, let report = study.featured, let count = report.excerpts?.count, count > 0 {
            HStack(spacing: 8) {
                Button {
                    openStudy(report, section: .materials)
                } label: {
                    Text(verbatim: report.studyTitle + " · " + words("相关资料 \(count.formatted())", "\(count.formatted()) related materials"))
                        .foregroundStyle(Color.tone(.muted))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("catalog.relatedMaterials")
                Button {
                    openStudy(report, section: .overview)
                } label: {
                    HStack(spacing: 6) {
                        Text(words("研究主题", "Research topic")).fontWeight(.semibold)
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                    .foregroundStyle(Color.tone(.accent))
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("catalog.relatedStudy")
            }
            .font(.footnote)
            .padding(.horizontal, margin)
            .overlay(alignment: .bottom) { Rule().padding(.horizontal, margin) }
        }
    }

    private func openStudy(_ report: ResearchArchive, section: StudyDesk.Section) {
        place.review = .study(StudyDesk(archive: report.id, section: section))
        place.tab = .review
    }

    private func header(kind: CatalogKind?) -> String? {
        // The active category is already selected in the strip. Provisional
        // totals change on every batch and crowd the phone's Ask control.
        if form == .phone { return base.list == .all ? nil : base.catalogTitle(locale) }
        if base == ShelfFilter() { return base.catalogTitle(locale) }
        if let kind, let tally = catalog.tallies[kind] { return tally }
        if let tally = catalog.documentTallies[base] {
            return base.list == .all ? tally : base.catalogTitle(locale) + " · " + tally
        }
        return base.catalogTitle(locale)
    }

    @ViewBuilder private func searchBar(kind: CatalogKind?) -> some View {
        if base.list == .recent {
            HStack {
                PlaceMenu(connection: connection).font(.subheadline)
                Spacer()
                filterButton
            }
            .padding(.horizontal, margin)
            .padding(.top, 6)
        } else {
            inlineSearch(kind)
                .padding(.horizontal, margin)
                .padding(.top, 6)
        }
    }


    private func inlineSearch(_ kind: CatalogKind?) -> some View {
        @Bindable var place = place
        let category = base.category
        let groups = kind != nil && catalog.options(category).groups
        let query: Binding<String> = groups ? Binding(
            get: { catalog.options(category).query },
            set: { catalog.update(category, query: $0) }
        ) : $place.search
        let badge = timeline.visible && !groups && !searching && query.wrappedValue.isEmpty && timeline.month != nil
        let prompt = badge ? words("搜索资料", "Search") : kind?.prompt(locale, groups: groups) ?? words("搜索标题、正文或来源", "Search title, text, or source")
        return CatalogSearch(text: query, prompt: prompt, focus: $searching, accessory: AnyView(HStack(spacing: 0) {
            if badge {
                Button { timeline.picker = true } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: monthTitle).font(.system(size: 13, weight: .semibold).width(.condensed)).monospacedDigit()
                            // Chinese typesetting adds its own gap between digits and 年, 月; the glyphs stay the same without it.
                            .typesettingLanguage(.init(identifier: "en"))
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .fixedSize().foregroundStyle(Color.tone(.accent))
                    .padding(.horizontal, 8).frame(height: 30)
                    .background(Color.sparkPair(0xFFFDF9, 0x383C44), in: Capsule())
                    .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                    .frame(minHeight: 44).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityIdentifier("catalog.month")
            }
            filterButton
        }))
            .onSubmit { searching = false }
    }

    private var filterButton: some View {
        let list = connection.list(base)
        let active = !filterTerms(list, directory: false, options: catalog.options(base.category)).isEmpty
        return Button {
            searching = false
            chrome.drawer = false
            advanced = false
            filters = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.tone(active ? .accent : .ink))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(words("筛选与定位", "Filter and locate"))
        .accessibilityValue(active ? words("已启用筛选", "Filters active") : words("未筛选", "No filters"))
        .accessibilityIdentifier("catalog.filters")
    }

    @ViewBuilder private var categoryActions: some View {
        if base.category == "论文" {
            HStack(spacing: 2) {
                ForEach(CatalogPDFScope.allCases, id: \.self) { mode in
                    let active = catalog.options(base.category).pdf == mode
                    Button {
                        catalog.update(base.category) { $0.pdf = mode }
                    } label: {
                        Text(paperTitle(mode)).font(.footnote.weight(active ? .semibold : .medium))
                            .foregroundStyle(Color.tone(active ? .accent : .muted))
                            .padding(.trailing, 7).frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("catalog.paper." + mode.rawValue)
                }
                Spacer(minLength: 0)
                if connection.isLocal {
                    Button(words("导入", "Import"), systemImage: "plus") { intake = .paper }
                        .buttonStyle(RoomyButton())
                        .font(.subheadline).foregroundStyle(Color.tone(.accent))
                        .accessibilityIdentifier("catalog.import")
                }
            }
            .padding(.horizontal, margin)
            .padding(.vertical, 5)
        } else if base.category == "随手记", connection.isLocal {
            Button(words("写一条", "Write")) { intake = .jot }
                .buttonStyle(RoomyButton()).frame(maxWidth: .infinity, alignment: .leading)
                .font(.subheadline).foregroundStyle(Color.tone(.accent)).padding(.horizontal, margin)
        }
    }

    private func paperTitle(_ mode: CatalogPDFScope) -> String {
        let title = mode == .all ? words("全部", "All") : mode.title(locale)
        let tally = catalog.attachmentTallies[mode]
        return tally.map { "\(title) \($0)" } ?? title
    }

    private func showImportedPaper() {
        defer { importedPaper = nil }
        guard let key = importedPaper, session.current === connection, connection.isLocal,
              place.tab == .shelf, base.category == "论文", connection.page(key) != nil else { return }
        catalog.original = key
        place.shelf = key
    }

    static let categories = ["剪藏", "随手记", "播客", "会议", "论文", "信息", "简报", "报告"]

    private var categories: some View {
        let extras = connection.facets.value?.categories.map(\.name)
            .map { $0.isEmpty ? ShelfFilter.uncategorized : $0 }
            .filter { !Self.categories.contains($0) } ?? []
        // Reports live in the side panel. Keep a selected report visible
        // without duplicating the shortcut on the default shelf.
        let tabs = Self.categories.filter { $0 != "报告" || base.category == $0 || !connection.hasFilters }
        let categories = [ShelfFilter()] + (tabs + Set(extras).sorted()).map { ShelfFilter(category: $0) }
        return ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                HStack(spacing: form == .pad ? 12 : 0) {
                    ForEach(categories, id: \.category) { filter in
                        CatalogPill(filter.category.isEmpty ? words("全部", "All") : filter.catalogTitle(locale),
                                    selected: base == filter, padding: 6, tab: true) {
                            choose(filter)
                        }
                        .id(filter.category)
                        .accessibilityIdentifier("catalog.category." + (filter.category.isEmpty ? "all" : filter.category))
                    }
                }
                .padding(.horizontal, margin - (form == .pad ? 6 : 11))
                .padding(.top, 6)
            }
            .scrollIndicators(.hidden)
            .background(alignment: .bottom) { Rule().padding(.horizontal, margin) }
            .accessibilityLabel(words("资料分类", "Material categories"))
            .task(id: base.category) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroller.scrollTo(base.category, anchor: .center)
            }
        }
    }

    @ViewBuilder private func filterIndicators(_ list: ShelfList, directory: Bool) -> some View {
        let options = catalog.options(base.category)
        let terms = filterTerms(list, directory: directory, options: options)
        if !terms.isEmpty {
            HStack(spacing: 8) {
                Text(terms.joined(separator: " · ")).lineLimit(1)
                Spacer(minLength: 0)
                Button(words("清除筛选", "Clear filters")) {
                    catalog.clear(base.category)
                    Task { await list.choose(list.base) }
                }
                .buttonStyle(RoomyButton())
                .foregroundStyle(Color.tone(.accent))
                .accessibilityIdentifier("catalog.filters.clear")
            }
            .font(.footnote)
            .foregroundStyle(Color.tone(.muted))
            .padding(.horizontal, margin)
            .overlay(alignment: .bottom) { Rule().padding(.horizontal, margin) }
        }
    }

    private func filterTerms(_ list: ShelfList, directory: Bool, options: CatalogState.Options) -> [String] {
        var terms = [String]()
        if !directory {
            if let topic = options.topic { terms.append(topic) }
            if options.scope != .all { terms.append(options.scope.title(locale)) }
        }
        if let year = options.year, !directory || base.category != "会议" { terms.append(words("\(year) 年", String(year))) }
        if let month = options.month { terms.append(words("\(month)月", "Month \(month)")) }
        if options.opened { terms.append(words("已打开", "Read")) }
        if list.filter.list == .unread && list.base.list != .unread { terms.append(words("未读", "Unread")) }
        if list.filter.owned == .mine { terms.append(words("我的", "Mine")) }
        if list.filter.owned == .others { terms.append(words("共享给我", "Shared with me")) }
        if list.filter.source != list.base.source { terms.append(list.filter.source) }
        if options.pdf != .all, list.base.category != "论文" { terms.append(options.pdf.title(locale)) }
        return terms
    }

    private func choose(_ filter: ShelfFilter) {
        guard base != filter else { return }
        searching = false
        (place.shelf, place.searching, place.search, place.base) = (nil, false, connection.list(filter).query, filter)
    }

    private func openTool() {
        let tool = nextTool
        nextTool = nil
        switch tool {
        case .locate: if timeline.canLocate { timeline.picker = true }
        case .focus: chrome.shelfFocusing = true
        case .select:
            if CatalogKind(rawValue: base.category) != nil { catalog.update(base.category) { $0.groups = false } }
            work.picked = work.picked == nil ? [] : nil
        case .cloud: choose(ShelfFilter(list: .cloud))
        case .topics: place.topics = true
        case .vault: place.vault = true
        case .subscriptions: following = true
        case .trash: trashing = true
        case .legacy: work.picked = nil; organizing = true
        case .episode: intake = .episode
        case nil: break
        }
    }

    private var monthTitle: String {
        guard let key = timeline.month else { return "" }
        return words(timeline.label, "\(key / 100) / \(key % 100)")
    }

    private func quickSheet(_ list: ShelfList, groups: Bool) -> some View {
        CatalogQuickFilters(base: base, count: groups || list.hasMore || !list.loaded ? nil : timeline.total,
                            month: !groups && timeline.canLocate ? monthTitle : nil,
                            select: { choose($0); filters = false },
                            locate: { nextTool = .locate; filters = false },
                            reset: {
                                catalog.clear(base.category)
                                choose(ShelfFilter())
                                place.search = ""
                                let all = connection.list(ShelfFilter())
                                catalog.clear("")
                                Task { await all.choose(all.base) }
                                filters = false
                            }, advanced: { advanced = true },
                            focus: { nextTool = .focus; filters = false },
                            selectRows: { nextTool = .select; filters = false },
                            done: { filters = false })
    }

    private func filterSheet(_ list: ShelfList, directory: Bool) -> some View {
        let detents: Set<PresentationDetent> = switch form {
        case .phone: choosingSource ? [.fraction(0.88), .large] : [.height(434), .large]
        case .duo: choosingSource ? [.fraction(0.91), .large] : [.height(426), .large]
        case .pad: [.fraction(0.65), .large]
        }
        return CatalogFilters(connection: connection, list: list, directory: directory,
                              choosingSource: $choosingSource, showingTools: $showingTools, close: { filters = false })
            .catalogPresentation(in: form, height: choosingSource ? 690 : 462, detents: detents)
            .confirmationDialog(words("书架工具", "Library tools"), isPresented: $showingTools, titleVisibility: .visible) {
                if connection.hasLists {
                    Button(words("星标", "Starred")) { choose(ShelfFilter(list: .starred)); filters = false }
                    Button(words("稍后再读", "Read later")) { choose(ShelfFilter(list: .later)); filters = false }
                    Button(words("读书笔记", "Reading notes")) { choose(ShelfFilter(list: .notes)); filters = false }
                }
                Button(words("最近阅读", "Recently read")) { choose(ShelfFilter(list: .recent)); filters = false }
                if connection.cloudWords != nil {
                    Button(words("云端与下载", "Cloud and downloads")) { nextTool = .cloud; filters = false }
                }
                if connection.hasLists && (connection.guests != nil || !connection.isLocal) {
                    Button(words("与我分享", "Shared with me")) { choose(ShelfFilter(list: .shared)); filters = false }
                }
                if connection.isLocal, session.episodes != nil {
                    Button(words("主题与标签", "Topics and tags")) { nextTool = .topics; filters = false }
                }
                Button(words("保险箱", "Vault")) { nextTool = .vault; filters = false }
                if connection.isLocal, session.subscriptions != nil {
                    Button(words("订阅管理", "Subscriptions")) { nextTool = .subscriptions; filters = false }
                }
                if base.category == "播客", connection.isLocal || connection.canWrite {
                    Button(words("收录播客单集", "Collect an episode"), systemImage: "plus") {
                        filters = false
                        nextTool = .episode
                    }
                    .accessibilityIdentifier("catalog.collect.episode")
                }
                if connection.canWrite {
                    Button(words("废纸篓", "Trash")) { nextTool = .trash; filters = false }
                }
                Button(words("列表整理工具", "List organization tools")) { nextTool = .legacy; filters = false }
            }
    }
}

/// What was opened last on any device of this person, the latest first.
private struct OpenedListing: View {
    let connection: Connection
    @Binding var selection: ShelfItem.Key?
    @Environment(\.sparkMargin) private var margin
    @Environment(\.locale) private var locale

    var body: some View {
        List {
            if let problem = connection.openings.problem {
                Note(text: problem, action: (catalogWords(locale, "重试", "Retry"), { Task { await connection.loadOpened() } }))
                    .catalogRow(margin, separated: false)
            }
            if connection.opened.isEmpty, !connection.openings.loading {
                Note(text: catalogWords(locale, "还没有打开过资料。", "No materials have been opened yet."))
                    .catalogRow(margin, separated: false)
            }
            ForEach(connection.opened, id: \.key) { item in
                Button { selection = item.key } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: item.title).font(.headline.weight(.semibold)).foregroundStyle(Color.tone(.ink))
                        Text(verbatim: [item.device, item.at.formatted(.relative(presentation: .named))].compactMap { $0 }
                            .joined(separator: " · "))
                            .font(.footnote).foregroundStyle(Color.tone(.muted))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.vertical, 12).contentShape(.rect)
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
                .catalogRow(margin, separated: item.key != connection.opened.last?.key)
                .accessibilityIdentifier("catalog.recent.article")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.tone(.paper))
        .overlay { if connection.openings.loading, connection.opened.isEmpty { ProgressView() } }
        .refreshable { await connection.loadOpened() }
    }
}
