import SparkCore
import SparkMobile
import SwiftUI

struct CatalogSourceDetail: View {
    let connection: Connection
    let source: CatalogSource
    @Environment(CatalogState.self) private var catalog
    @Environment(SparkChrome.self) private var chrome
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.sparkForm) private var form
    @Environment(\.sparkMargin) private var margin
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var work = RowWork()
    @State private var following = false
    @State private var subscriptionAddress: String?
    @State private var page = 1
    @State private var download = DownloadChoice()

    private struct Search: Equatable {
        let source: CatalogSource
        let query: String
        let filter: ShelfFilter
    }

    private var directory: CatalogDirectory { catalog.directory(connection, source.kind) }
    private var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let directory = directory
        let snapshot = directory.snapshot
        let group = snapshot.groups.first { $0.source == source }
        let exact = group?.items ?? []
        let extras = group?.supplemental ?? []
        let names = Set((exact + extras).map { $0.source ?? "" })
        let filter = ShelfFilter(category: source.kind.rawValue, source: names.count == 1 ? names.first ?? "" : "")
        let search = connection.search(filter, on: "catalog.source.search")
        let ready = !text.isEmpty && search.answers(text)
        let found = ready ? Set(search.items.map(\.key)) : []
        let hits = ready ? search.hits : [:]
        let rows = matching(exact, found: found)
        let supplements = matching(extras, found: found)
        let overviewKeys = group?.overviewKeys ?? []
        let summaries = supplements.filter { overviewKeys.contains($0.key) }
        let choosing = work.picked != nil || download.picked != nil
        let other = choosing ? supplements : supplements.filter { !overviewKeys.contains($0.key) }
        let all = rows + supplements
        let pages = CatalogPages(page, total: rows.count)
        let pageRows = pages.rows(rows)
        let busy = directory.loading || (!text.isEmpty && (search.loading || search.searching))
        let metadata = CatalogFeedMetadata(feeds: connection.isLocal ? session.subscriptions?.feeds ?? [] : [], kind: source.kind)
        let selected = Binding<ShelfItem.Key?>(
            get: { catalog.source == source ? place.shelf : nil },
            set: { if catalog.source == source { place.shelf = $0 } }
        )
        return VStack(alignment: .leading, spacing: 0) {
            detailNavigation
            if group != nil {
                header(snapshot, metadata: metadata, items: exact)
                    .padding(.horizontal, margin)
            }
            if download.picked != nil {
                ChoiceHead(choice: download, count: all.count { download.has([$0]) }, items: all)
                    .padding(.horizontal, margin)
            } else {
                HStack(spacing: 6) {
                    CatalogSearch(text: $query, prompt: searchPrompt)
                    if connection.isLocal, session.librarySync?.isPossible == true,
                       work.picked == nil, all.contains(where: LibrarySync.canTake) {
                        Button { download.picked = [] } label: {
                            Image(systemName: "arrow.down.circle").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(words("选择下载", "Select downloads"))
                    }
                    Button { work.picked = work.picked == nil ? [] : nil } label: {
                        Text(work.picked == nil ? words("选材", "Select") : words("取消选材", "Cancel"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.tone(.accent))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(words("选材", "Select materials"))
                    .accessibilityIdentifier("catalog.source.select")
                }
                .padding(.horizontal, margin)
                .padding(.vertical, 6)
            }
            HStack(spacing: 8) {
                Text(sourceLabel(exact.count)).foregroundStyle(Color.tone(.muted))
                Spacer(minLength: 0)
                if !choosing { summaryAction(summaries, hits: hits) }
            }
            .font(.footnote)
            .frame(minHeight: 44)
            .padding(.horizontal, margin)
            List {
                if let problem = directory.problem ?? (text.isEmpty ? nil : search.problem) {
                    Note(text: problem, action: (words("重试", "Retry"), {
                        Task { await refresh(search) }
                    })).catalogRow(margin, separated: false)
                }
                ForEach(pageRows, id: \.key) { item in
                    article(item, hit: hits[item.key], separated: item.key != pageRows.last?.key)
                }
                if rows.isEmpty, !summaries.isEmpty, text.isEmpty, !busy, !directory.hasMore {
                    Text(source.kind == .meeting ? words("暂无议题", "No talks yet") : words("暂无单集", "No episodes yet"))
                        .foregroundStyle(Color.tone(.muted)).catalogRow(margin, separated: false)
                }
                if !other.isEmpty, pages.current == 1 {
                    TitledSection {
                        ForEach(other, id: \.key) { item in
                            article(item, hit: hits[item.key], separated: item.key != other.last?.key)
                        }
                    } header: {
                        Text(source.kind == .meeting ? words("会议资料", "Conference materials")
                             : words("节目资料", "Show materials"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.tone(.muted))
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, 10)
                            .padding(.bottom, 4)
                            .catalogRow(margin, separated: false)
                    }
                }
                if pages.last > 1 {
                    CatalogPager(pages: pages, page: $page).catalogRow(margin, separated: false)
                }
                if busy {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                        .catalogRow(margin, separated: false)
                }
                if ready && search.hasMore {
                    Button(words("加载更多", "Load more")) { Task { await search.loadMore() } }
                        .buttonStyle(RoomyButton()).catalogRow(margin, separated: false)
                } else if directory.hasMore && !busy {
                    Button(words("加载更多", "Load more")) { Task { await directory.finishPages() } }
                        .buttonStyle(RoomyButton()).catalogRow(margin, separated: false)
                } else if all.isEmpty, !busy, directory.loaded, directory.problem == nil, text.isEmpty || ready {
                    Note(text: words("没有符合条件的资料。", "No matching materials.")).catalogRow(margin, separated: false)
                }
            }
            .id(pages.current)
            .onChange(of: text) { page = 1 }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .modifier(RowQuestions(connection: connection, work: work, items: all))
            .modifier(Downloading(connection: connection, choice: download, items: all,
                                  hint: words("可选择单篇或全部资料", "Select individual items or all")))
            .refreshable { await refresh(search) }
        }
        .background(Color.tone(.paper))
        .sparkInlineHeader()
        .navigationDestination(item: selected) { key in
            if let page = connection.page(key) { ReaderView(page: page).toolbar(.visible, for: .navigationBar) }
        }
        .sheet(isPresented: $following) {
            if let subscriptions = session.subscriptions {
                NavigationStack {
                    SubscriptionsView(subscriptions: subscriptions) { following = false }
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(words("关闭", "Close")) { following = false } } }
                }
            }
        }
        .sheet(isPresented: Binding(get: { subscriptionAddress != nil }, set: { if !$0 { subscriptionAddress = nil } })) {
            if let subscriptions = session.subscriptions, let subscriptionAddress {
                SubscriptionAddFeedView(subscriptions: subscriptions, preferredKind: source.kind.rawValue,
                                        initialAddress: subscriptionAddress, initialCount: 0)
            }
        }
        .task(id: Search(source: source, query: text, filter: filter)) {
            guard !text.isEmpty, group != nil else { return }
            do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
            await search.reload(query: text)
        }
        .task(id: directory.revision) {
            if connection.isLocal || !directory.loaded || directory.hasMore { await directory.load() }
        }
        .onChange(of: group == nil && directory.loaded && !directory.loading && !directory.hasMore, initial: true) { _, removed in
            if removed, catalog.source == source {
                place.shelf = nil
                catalog.source = nil
            }
        }
        .onChange(of: search.accessLost) {
            if !text.isEmpty, search.accessLost {
                work.picked = nil
                download.picked = nil
                if catalog.source == source { catalog.source = nil }
                Task { await directory.load(refresh: true) }
            }
        }
        .accessibilityIdentifier("catalog.source.detail")
    }

    private var detailNavigation: some View {
        HStack(spacing: 0) {
            Button {
                place.shelf = nil
                catalog.source = nil
            } label: {
                Label(ShelfFilter(category: source.kind.rawValue).catalogTitle(locale), systemImage: "chevron.left")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.tone(.accent))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            if form == .phone { SparkTools().padding(.trailing, -10) }
        }
        .padding(.horizontal, margin)
        .frame(minHeight: form == .phone ? 56 : 44)
    }

    private var searchPrompt: String {
        switch source.kind {
        case .podcast: words("搜索本节目单集", "Search episodes")
        case .meeting: words("搜索本场资料", "Search conference materials")
        case .information: words("搜索这个来源的文章", "Search articles from this source")
        }
    }

    private func sourceLabel(_ count: Int) -> String {
        let total = source.kind.count(count, locale: locale, groups: false, more: directory.hasMore)
        switch source.kind {
        case .podcast: return words("全部单集", "All episodes") + " · " + total
        case .meeting: return words("本届资料", "This edition") + " · " + total
        case .information: return words("全部文章", "All articles") + " · " + total
        }
    }

    private func matching(_ items: [ShelfItem], found: Set<ShelfItem.Key>) -> [ShelfItem] {
        items.filter { text.isEmpty || found.contains($0.key) || $0.title.localizedStandardContains(text) }
            .map(connection.merged)
    }

    @ViewBuilder private func article(_ item: ShelfItem, hit: ShelfHit?, separated: Bool) -> some View {
        if download.picked != nil {
            Button { download.toggle([item]) } label: {
                HStack {
                    PickMark(isOn: download.has([item]))
                    Text(verbatim: item.title).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
            .disabled(!LibrarySync.canTake(item))
            .accessibilityAddTraits(download.has([item]) ? .isSelected : [])
            .catalogRow(margin, separated: separated)
        } else {
            CatalogArticleRow(connection: connection, item: item, hit: hit, compact: true, work: work) { _ in
                read(item, hit: hit)
            }
            .catalogRow(margin, separated: separated)
        }
    }

    private func read(_ item: ShelfItem, hit: ShelfHit?) {
        let page = connection.page(item)
        if !text.isEmpty { page.seek(text, hit) }
        catalog.original = nil
        place.shelf = item.key
    }

    private func summaryLabel(_ summaries: [ShelfItem]) -> String {
        guard source.kind == .meeting else { return words("阅读节目总结", "Read show summary") }
        let tracks = summaries.filter { !($0.track ?? "").isEmpty }.count
        if tracks == 0 { return words("阅读大会总结", "Read conference summary") }
        if tracks == summaries.count { return words("阅读分会总结", "Read track summary") }
        return words("阅读总结", "Read summary")
    }

    @ViewBuilder private func summaryAction(_ summaries: [ShelfItem], hits: [ShelfItem.Key: ShelfHit]) -> some View {
        let title = summaryLabel(summaries)
        if let first = summaries.first {
            Group {
                if summaries.count == 1 {
                    Button { read(first, hit: hits[first.key]) } label: {
                        Text(title).frame(minHeight: 44).contentShape(.rect)
                    }
                } else {
                    Menu {
                        ForEach(summaries, id: \.key) { item in
                            Button { read(item, hit: hits[item.key]) } label: {
                                Text(verbatim: summaryLabel([item]) + " · " + item.title)
                                if item.updated > 0 { Text(Date(timeIntervalSince1970: Double(item.updated)), style: .date) }
                            }
                        }
                    } label: { Text(title).frame(minHeight: 44) }
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.tone(.accent))
            .accessibilityIdentifier("catalog.source.summary")
        }
    }

    private func refresh(_ search: ShelfList) async {
        await directory.load(refresh: true)
        if !text.isEmpty { await search.reload(query: text) }
    }

    private func header(_ snapshot: CatalogSnapshot, metadata: CatalogFeedMetadata, items: [ShelfItem]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: source.name).font(.title2.weight(.semibold))
                    .foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let topic = metadata.group(source), !topic.isEmpty, source.kind != .meeting {
                    Button(words("同类", "Related")) {
                        catalog.update(source.kind.rawValue) {
                            $0.groups = true
                            $0.query = ""
                            $0.scope = .all
                            $0.topic = topic
                        }
                        catalog.source = nil
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("catalog.source.related")
                }
                if source.kind == .meeting {
                    let editions = snapshot.groups.map(\.source).filter { $0.name == source.name }.sorted { $0.year > $1.year }
                    if editions.count > 1 {
                        Button {
                            chrome.shelfPanel = false
                            chrome.openPanel()
                        } label: {
                            Label(source.year.isEmpty ? words("历届", "Editions") : words("\(source.year) 年", source.year),
                                  systemImage: "sidebar.right").frame(minHeight: 44)
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(words("切换历届会议", "Switch conference edition"))
                        .accessibilityIdentifier("catalog.source.editions")
                    } else if !source.year.isEmpty {
                        Text(words("\(source.year) 年", source.year)).font(.subheadline)
                    }
                } else {
                    Button {
                        catalog.togglePin(source)
                    } label: {
                        Label(catalog.pins.contains(source) ? words("已固定", "Pinned") : words("固定", "Pin"),
                              systemImage: catalog.pins.contains(source) ? "pin.fill" : "pin")
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHint(catalog.pins.contains(source) ? words("取消固定", "Unpin") : words("固定来源", "Pin source"))
                    .accessibilityIdentifier("catalog.source.pin")
                }
            }
            .foregroundStyle(Color.tone(.accent))
            HStack(spacing: 8) {
                if connection.isLocal && source.kind != .meeting, session.subscriptions != nil {
                    Text(metadata.feed(source) == nil ? words("未订阅", "Unsubscribed") : words("已订阅", "Subscribed"))
                    Spacer()
                    if source.kind == .podcast, metadata.feed(source) == nil,
                       let link = showAddress(items) {
                        Button(words("订阅节目", "Subscribe to show")) { subscriptionAddress = link }
                            .buttonStyle(RoomyButton()).foregroundStyle(Color.tone(.accent))
                    } else {
                        Button(words("管理订阅", "Subscriptions")) { following = true }
                            .buttonStyle(RoomyButton()).foregroundStyle(Color.tone(.accent))
                    }
                }
            }
            .font(.footnote).foregroundStyle(Color.tone(.muted))
        }
        .padding(.top, 6)
    }

    private func showAddress(_ items: [ShelfItem]) -> String? {
        for item in items {
            if let link = item.link, let url = URL(string: link),
               let address = SubscriptionPaneIntake.podcastShow(for: url) { return address }
        }
        return nil
    }

    private func words(_ zh: String, _ en: String) -> String { catalogWords(locale, zh, en) }
}
