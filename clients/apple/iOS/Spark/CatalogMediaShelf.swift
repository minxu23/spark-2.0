import SparkCore
import SparkMobile
import SwiftUI

/// Both presentations share the category but keep their own search words.
struct CatalogMediaShelf: View {
    let kind: CatalogKind
    let connection: Connection
    let list: ShelfList
    let work: RowWork
    let collectEpisode: () -> Void
    @Environment(CatalogState.self) private var catalog
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @Environment(\.locale) private var locale

    @ScaledMetric(relativeTo: .headline) private var sourceTitleSize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .subheadline) private var sourceSummarySize: CGFloat = 14
    @State private var podcastScope = false
    private var options: CatalogState.Options { catalog.options(kind.rawValue) }

    var body: some View {
        let directory = catalog.directory(connection, kind)
        let pending = resolvedLink(directory)
        let groups = options.groups
        let snapshot = groups ? directory.snapshot : directory.snapshot.documents(list, connection: connection,
                                                                                 options: options, kind: kind)
        let feeds = connection.isLocal ? session.subscriptions?.feeds ?? [] : []
        let metadata = CatalogFeedMetadata(feeds: feeds, kind: kind)
        let shown = snapshot.filtered(options, metadata: metadata, pins: catalog.pins, kind: kind)
        let allowed: Set<ShelfItem.Key> = groups ? [] : Set(shown.flatMap { $0.items.map(\.key) })
        let count = groups ? shown.count : allowed.count
        let tally = kind.count(count, locale: locale, groups: groups, more: groups ? directory.hasMore : list.hasMore || list.isCut)
        return VStack(spacing: 0) {
            controls
            if groups {
                sourceList(directory, groups: shown, metadata: metadata)
            } else {
                if let problem = directory.problem {
                    Note(text: problem, action: (words("重试", "Retry"), { Task { await directory.load(refresh: true) } }))
                } else if directory.loading { ProgressView() }
                CatalogListing(connection: connection, list: list, work: work, accepts: { item in
                    allowed.contains(item.key)
                })
                .reads(list, of: connection)
            }
        }
        .sheet(isPresented: $podcastScope) { scopeSheet(directory.snapshot, metadata: metadata) }
        .onChange(of: tally, initial: true) { _, value in catalog.tallies[kind] = value }
        .task(id: pending) {
            // A cached directory can resolve in the same update that clears the
            // previous reader. Finish that navigation reset before pushing.
            guard let result = pending else { return }
            await Task.yield()
            guard !Task.isCancelled, session.current === connection,
                  place.mediaLink == result.link, place.tab == .shelf,
                  place.base == ShelfFilter(category: kind.rawValue) else { return }
            place.mediaLink = nil
            if let target = result.source {
                catalog.show(target, in: place)
            } else {
                // A renamed or recategorized subscription can still have older articles.
                place.open(ShelfFilter(source: result.link.name))
            }
        }
        .task(id: directory.revision) {
            if connection.isLocal { session.subscriptions?.open() }
            await directory.load()
            if connection.isLocal, !Task.isCancelled, !directory.hasMore, directory.problem == nil, session.current === connection {
                let current = CatalogFeedMetadata(feeds: session.subscriptions?.feeds ?? [], kind: kind)
                catalog.resolveLegacyPins(directory.snapshot, metadata: current, kind: kind)
            }
        }
    }

    private struct ResolvedLink: Equatable {
        let link: Place.MediaLink
        let source: CatalogSource?
    }

    private func resolvedLink(_ directory: CatalogDirectory) -> ResolvedLink? {
        guard let link = place.mediaLink, link.category == kind.rawValue,
              directory.loaded, !directory.loading, !directory.hasMore, directory.problem == nil else { return nil }
        let groups = directory.snapshot.groups
        if let feed = link.feedID, let target = groups.first(where: { $0.source.feedID == feed }) {
            return ResolvedLink(link: link, source: target.source)
        }
        let matches = groups.filter { group in
            if let feed = link.feedID, let actual = group.source.feedID, feed != actual { return false }
            return group.source.title == link.name || group.all.contains { $0.source == link.name }
        }
        return ResolvedLink(link: link, source: matches.count == 1 ? matches[0].source : nil)
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { modes; Spacer(minLength: 3); collect; scope }
            VStack(alignment: .leading, spacing: 0) { modes; HStack(spacing: 14) { collect; scope } }
        }
        .padding(.horizontal, margin - 9)
        .padding(.vertical, 3)
        .overlay(alignment: .bottom) { Rule().padding(.horizontal, margin) }
    }

    /// On the page itself: inside the range sheet or the shelf tools it was not found.
    @ViewBuilder private var collect: some View {
        if kind == .podcast, connection.isLocal || connection.canWrite {
            Button(action: collectEpisode) {
                Label(words("收录单集", "Add episode"), systemImage: "plus")
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1).fixedSize()
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.tone(.accent))
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("catalog.podcast.collect")
        }
    }

    private var modes: some View {
        HStack(spacing: 4) {
            ForEach([true, false], id: \.self) { groups in
                CatalogPill(kind.mode(locale, groups: groups), selected: groups == options.groups) {
                    guard groups != options.groups else { return }
                    work.picked = nil
                    catalog.update(kind.rawValue) {
                        $0.groups = groups
                        if groups && $0.scope.byEpisode { $0.scope = .all }
                    }
                }
                .accessibilityIdentifier(groups ? "catalog.mode.groups" : "catalog.mode.documents")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var scope: some View {
        Button {
            if kind == .podcast {
                chrome.drawer = false
                podcastScope = true
            } else {
                showCategories()
            }
        } label: {
            HStack(spacing: 5) {
                Text(scopeTitle).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.tone(options.scope != .all || options.topic != nil || options.year != nil ? .accent : .muted))
            .frame(minHeight: 44)
            .padding(.trailing, 9)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(scopeLabel)
        .accessibilityValue(scopeTitle)
        .accessibilityIdentifier("catalog.scope")
    }

    private var scopeLabel: String {
        switch kind {
        case .meeting: words("选择会议年份", "Conference year")
        case .information: words("选择来源分类", "Source category")
        case .podcast: words("收录范围", "Saved range")
        }
    }

    private var scopeTitle: String {
        if kind == .meeting {
            return options.year.map { words("\($0) 年", String($0)) } ?? words("全部年份", "All years")
        }
        if options.scope != .all { return options.scope.title(locale) }
        if let topic = options.topic { return topic }
        if kind == .information { return words("全部分类", "All categories") }
        return options.scope.title(locale)
    }

    private func showCategories() {
        chrome.shelfPanel = false
        chrome.openPanel()
    }

    private func scopeSheet(_ snapshot: CatalogSnapshot, metadata: CatalogFeedMetadata) -> some View {
        let scopes: [CatalogScope] = connection.isLocal ? [.all, .subscribed, .unsubscribed, .singles, .playlist] : [.all]
        return VStack(spacing: 0) {
            CatalogModalTitle(title: words("收录范围", "Saved range"), close: { podcastScope = false })
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(scopes, id: \.self) { scope in
                        scopeRow(scope, snapshot: snapshot, metadata: metadata, separated: scope != scopes.last)
                    }
                    VStack(spacing: 0) {
                        Button {
                            podcastScope = false
                            showCategories()
                        } label: {
                            scopeAction("slider.horizontal.3", words("按分类筛选", "Filter by category"),
                                        trailing: options.topic ?? words("全部分类", "All categories"))
                        }
                        if connection.isLocal || connection.canWrite {
                            Rule()
                            Button {
                                podcastScope = false
                                collectEpisode()
                            } label: {
                                scopeAction("plus", words("收录播客单集", "Collect an episode"))
                            }
                            .accessibilityIdentifier("catalog.scope.collect.episode")
                        }
                    }
                    .buttonStyle(.plain).padding(.horizontal, 12)
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 13))
                    .padding(.top, 13)
                }
                .padding(.horizontal, margin).padding(.bottom, 18)
            }
        }
        .foregroundStyle(Color.tone(.ink))
        .catalogPresentation(in: form, height: 480, detents: [.height(480), .large])
    }

    private func scopeRow(_ scope: CatalogScope, snapshot: CatalogSnapshot, metadata: CatalogFeedMetadata, separated: Bool) -> some View {
        var filter = options
        filter.scope = scope
        filter.groups = true
        let results = snapshot.filtered(filter, metadata: metadata, pins: catalog.pins, kind: kind)
        let count = scope.byEpisode ? results.reduce(0) { $0 + $1.items.count } : results.count
        let active = options.scope == scope
        return Button {
            work.picked = nil
            catalog.update(kind.rawValue) {
                $0.scope = scope
                if scope.byEpisode { $0.groups = false }
            }
            podcastScope = false
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(scope.title(locale)).font(.subheadline.weight(active ? .semibold : .medium))
                    if let detail = scopeDetail(scope) {
                        Text(verbatim: detail).font(.footnote).foregroundStyle(Color.tone(.muted))
                    }
                }
                Spacer()
                Text(kind.count(count, locale: locale, groups: !scope.byEpisode))
                    .font(.footnote).foregroundStyle(Color.tone(.muted))
                if active { Image(systemName: "checkmark").font(.caption) }
            }
            .foregroundStyle(Color.tone(active ? .accent : .ink))
            .frame(minHeight: 53)
            .contentShape(.rect)
            .overlay(alignment: .bottom) { if separated { Rule() } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func scopeDetail(_ scope: CatalogScope) -> String? {
        switch scope {
        case .subscribed: words("含暂停更新的节目", "Includes paused shows")
        case .unsubscribed: words("含已取消订阅的节目", "Includes formerly subscribed shows")
        case .singles: words("通过链接单独收录，订阅后仍保留", "Saved by link and kept after subscribing")
        case .playlist: words("来自播放列表「零星学习」", "From the Occasional Learning playlist")
        default: nil
        }
    }

    private func scopeAction(_ icon: String, _ title: String, trailing: String? = nil) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer(minLength: 3)
            if let trailing { Text(verbatim: trailing).foregroundStyle(Color.tone(.muted)) }
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Color.tone(.muted))
        }
        .font(.subheadline)
        .frame(minHeight: 48)
        .contentShape(.rect)
    }

    private func sourceList(_ directory: CatalogDirectory, groups: [CatalogGroup], metadata: CatalogFeedMetadata) -> some View {
        let top = "catalog.directory.top"
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    Color.clear.frame(height: 0).accessibilityHidden(true).id(top)
                    if let problem = directory.problem {
                        Note(text: problem, action: (words("重试", "Retry"), { Task { await directory.load(refresh: true) } }))
                    }
                    ForEach(groups) { group in
                        sourceRow(group, metadata: metadata, partial: directory.hasMore, separated: group.id != groups.last?.id)
                    }
                    if directory.loading {
                        ProgressView().frame(minHeight: 48)
                    } else if directory.hasMore && directory.problem == nil {
                        Button(words("加载更多", "Load more")) { Task { await directory.finishPages() } }
                            .buttonStyle(RoomyButton())
                    } else if groups.isEmpty, directory.loaded, directory.problem == nil {
                        Note(text: words("没有符合条件的来源。", "No matching sources."))
                    }
                }
                .padding(.horizontal, margin)
            }
            .onChange(of: options) { scroll.scrollTo(top, anchor: .top) }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await directory.load(refresh: true) }
            .accessibilityIdentifier("catalog.directory")
        }
    }

    private func sourceRow(_ group: CatalogGroup, metadata: CatalogFeedMetadata, partial: Bool, separated: Bool) -> some View {
        let source = group.source
        let pinned = catalog.pins.contains(source)
        let topic = metadata.group(source)
        let latest = group.items.first
        return Button { catalog.show(source, in: place) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: source.name)
                        .font(.system(size: sourceTitleSize, weight: .semibold))
                        .foregroundStyle(Color.tone(.ink))
                        .lineLimit(2)
                    if !source.year.isEmpty {
                        Text(verbatim: source.year)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Color.sparkPair(0xB92157, 0xFF93B6))
                            .fixedSize()
                    }
                    if pinned {
                        Image(systemName: "pin.fill").font(.caption)
                            .foregroundStyle(Color.tone(.accent))
                            .accessibilityLabel(words("已固定", "Pinned"))
                    }
                    Spacer(minLength: 4)
                    Text(kind.count(group.items.count, locale: locale, groups: false, more: partial))
                        .font(.footnote).foregroundStyle(Color.tone(.muted)).fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let topic, !topic.isEmpty {
                        Text(verbatim: topic).font(.footnote.weight(.medium))
                            .foregroundStyle(Color.tone(.accent)).lineLimit(1)
                        if latest != nil { Text("·").accessibilityHidden(true) }
                    }
                    if let latest {
                        Text(verbatim: latest.title).lineLimit(1)
                    }
                }
                .font(.system(size: sourceSummarySize))
                .foregroundStyle(Color.tone(.muted))
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 79, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { if separated { Rule().allowsHitTesting(false) } }
        .contextMenu {
            if kind != .information {
                let names = Set(group.all.map { $0.source ?? "" })
                if names.count == 1, let name = names.first, !name.isEmpty {
                    Button(kind == .meeting ? words("会议专题", "Conference agenda") : words("节目主页", "Show home")) {
                        let part = ShelfFilter(category: kind.rawValue)
                        place.open(part)
                        place.selectGathering(kind.rawValue, name)
                        place.keptSteps = part
                    }
                }
            }
            Button(pinned ? words("取消固定", "Unpin") : words("固定", "Pin")) { catalog.togglePin(source) }
        }
        .accessibilityIdentifier("catalog.source")
    }

    private func words(_ zh: String, _ en: String) -> String { catalogWords(locale, zh, en) }
}
