import SparkCore
import SparkMobile
import SwiftUI

/// Only one navigation hierarchy owns Place at a time. The legacy media and
/// cloud lists already carry a navigation stack, including the article reader.
struct ShelfView: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(CatalogState.self) private var catalog
    @Environment(MobileSession.self) private var session
    @Environment(\.locale) private var locale
    @Environment(\.sparkMargin) private var margin
    @State private var organizing = false

    // A second split view inside the iPad main column leaves a floating sidebar
    // over the detail. Its invisible rows can intercept touches on the summary.
    @ViewBuilder private var management: some View {
        @Bindable var place = place
        if let base = place.base, base.list == .cloud {
            CloudListing(connection: connection, marks: false, selection: $place.shelf)
        } else if let base = place.base, base.list == .all, base.source.isEmpty,
                  ShelfFilter.gathered.contains(base.category), !place.topics, !place.vault {
            let list = connection.list(base)
            ShelfListing(connection: connection, list: list, title: base.title, marks: false, selection: $place.shelf)
                .id(base)
                .reads(list, of: connection)
        } else {
            ShelfOrganization(connection: connection)
        }
    }

    var body: some View {
        Group {
            if (organizing || place.base?.list == .cloud || place.keptSteps != nil) && place.mediaLink == nil {
                VStack(spacing: 0) {
                    Button(catalogWords(locale, "返回书架", "Back to library"), systemImage: "chevron.left") {
                        place.steps = GatheredSteps()
                        place.keptSteps = nil
                        place.open(place.base?.list == .cloud ? ShelfFilter() : place.base ?? ShelfFilter())
                        organizing = false
                    }
                    .buttonStyle(RoomyButton())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, margin)
                    management
                }
                .onAppear {
                    organizing = true
                    catalog.source = nil
                    catalog.original = nil
                }
            } else {
                CatalogShelf(connection: connection, organizing: $organizing)
            }
        }
    }
}

/// The overview of the shelf, one of its parts, and the article. A phone shows them one after the other.
private struct ShelfOrganization: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var columns = NavigationSplitViewVisibility.doubleColumn
    @State private var trashing = false
    @State private var adding: Adding?
    @State private var topics: Int?
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(MobileSession.self) private var session
    @Environment(Vault.self) private var vault
    @Environment(\.isPhone) private var isPhone
    @Environment(\.hasRail) private var hasRail
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // The bar at the side of a closed Duo takes its buttons from the one stack that is shown, so there the topics
        // pages take the place of the shelf instead of lying over it.
        if place.topics, hasRail, let episodes {
            NavigationStack { TopicsPage(connection: connection, episodes: episodes) { place.topics = false } }
        } else {
            shelfColumns
        }
    }

    @ViewBuilder private var shelfColumns: some View {
        @Bindable var place = place
        let base = place.base ?? ShelfFilter(), list = connection.list(base)
        let mediaPage = isPad && !isPhone && base.list == .all && base.source.isEmpty
            && ShelfFilter.gathered.contains(base.category) && place.steps.deepest != .track
            && place.search.isEmpty && !place.searching && !place.topics && !place.vault
        NavigationSplitView(columnVisibility: $columns) {
            overview
                .navigationDestination(item: $place.visit) { key in
                    if let page = connection.page(key) { ReaderView(page: page).id(key) }
                }
                .navigationDestination(isPresented: $place.vault) { VaultPage() }
                // The bar at the side of a Duo is beside the column, yet the split view still keeps room for it here.
                .ignoresSafeArea(.container, edges: place.showsColumn && !place.isFull ? .trailing : [])
                // Where the column stands, it has the buttons.
                .columnButton(!place.showsColumn)
                .paperBehindTabs()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 340)
        } content: {
            Group {
                if base.list == .recent {
                    OpenedListing(connection: connection, marks: width != .compact, selection: $place.shelf)
                } else if base.list == .cloud, place.search.isEmpty, !place.searching {
                    CloudListing(connection: connection, marks: width != .compact, selection: $place.shelf)
                } else {
                    ShelfListing(connection: connection, list: list, title: base.title, marks: width != .compact,
                                 selection: $place.shelf)
                }
            }
                .id(base)
                .columnButton()
                .paperBehindTabs()
                .listWidth(upTo: place.fold)
        } detail: {
            if place.topics, width != .compact, let episodes {
                NavigationStack { TopicsPage(connection: connection, episodes: episodes).columnButton(isPad) }.besideFold()
            } else {
                ReadingColumn(connection: connection, selection: place.shelf)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .accessibilityHidden(place.topics && width == .compact)
        // Over the overview on a phone, in a stack of their own: on the single column of the split view a second page
        // pushed from them never stops laying out. Elsewhere they take the column of the article.
        .overlay {
            if place.topics, width == .compact, let episodes {
                NavigationStack { TopicsPage(connection: connection, episodes: episodes) { place.topics = false } }.transition(.move(edge: .trailing))
            }
        }
        .animation(.default, value: place.topics && width == .compact)
        // Beside the bar as well, whose search field would run across it. An article has a column of its own.
        .besideColumn(!place.isFull && (!mediaPage || place.mediaReview), washed: place.base == nil && !place.topics && !place.vault) { ShelfColumn(connection: connection).edgeButtons { AddMenu(adding: $adding) } }
        // A phone keeps the list ready behind the overview. It reads only what was opened.
        .reads(place.base == nil && width == .compact || base.list == .recent ? nil : list, of: connection)
        .task(id: base) { if base.list == .recent { await connection.loadOpened() } }
        .task { if connection.facets.value == nil { await connection.facets.load() } }
        // The system's own choice hides the overview where all three fit, and the list as well where they do not.
        .columns($columns, fitting: fitting, article: place.shelf)
        // 「会议」 and 「播客」 show an article beside the list where there is room, and push it over their page where there is none.
        .onChange(of: width) { old, new in
            if old == .compact, new != .compact, let article = place.steps.article {
                (place.shelf, place.steps.article) = (article, nil)
            } else if old != .compact, new == .compact, connection.isLocal, base.list == .all, base.source.isEmpty, ["会议", "播客"].contains(base.category), place.search.isEmpty, let article = place.shelf {
                (place.steps.article, place.steps.from, place.shelf) = (article, place.steps.deepest, nil)
            }
        }
        .onChange(of: place.shelf) { if place.shelf != nil { (place.topics, place.vault) = (false, false) } }
        // An article from beside the overview takes the place of the vault, which is reached from there too.
        .onChange(of: place.visit) { if place.visit != nil { place.vault = false } }
        // 「全部文章」 among the highlights of the week leads to the notes.
        .onChange(of: place.review) { if place.tab == .shelf, place.review == .notes { place.tab = .review } }
        .onChange(of: place.base) {
            if place.keptSteps == nil || place.keptSteps != place.base { place.steps = GatheredSteps() }
            place.keptSteps = nil
            if place.base != nil { (place.topics, place.vault) = (false, false) }
            // Every part of the shelf keeps its own search words.
            (place.shelf, place.search) = (nil, connection.list(place.base ?? ShelfFilter()).query)
            // There the overview lies over the list, so it leaves once something is chosen.
            if !place.wide, width != .compact { withAnimation(still ? nil : .default) { columns = .doubleColumn } }
        }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var episodes: Episodes? { connection.isLocal ? session.episodes : nil }

    private var fitting: NavigationSplitViewVisibility {
        place.wide && place.notesOwners[.shelf] == nil ? .all : place.leavesList(on: .shelf) ? .detailOnly : .doubleColumn
    }

    private var overview: some View {
        @Bindable var place = place
        return List(selection: $place.base) {
            top
            if let problem = connection.facets.problem {
                Note(text: problem, action: ("重试", { Task { await connection.facets.load() } })).plainRow()
            }
            if let facets = connection.facets.value {
                // One card holds the categories, and the ways to everything.
                TitledSection {
                    // What was put aside stands first among them.
                    if connection.hasLists {
                        row(ShelfFilter(list: .later), "\((connection.count(of: ShelfFilter(list: .later)) ?? 0).words)篇", isFirst: true)
                    }
                    ForEach(connection.shelves, id: \.self) { filter in
                        row(filter, words(of: filter), isFirst: !connection.hasLists && filter == connection.shelves.first)
                    }
                    if !isPhone { row(ShelfFilter(list: .recent)) }
                    // Where only a service is shown, 「复盘」 has no notes, so they stay here.
                    if !connection.isLocal, connection.hasLists { row(ShelfFilter(list: .notes), facets.lists.map { "\($0.notes.words)篇" } ?? "") }
                    row(ShelfFilter(), "\(facets.total.words)篇", isLast: true)
                } header: {
                    SectionTitle("分类", isFirst: true)
                }
            }
            // What a service adds lies under the categories.
            if connection.guests != nil || !connection.isLocal, connection.hasLists {
                joined(connection.facets.value).plainRow().listRowInsets(EdgeInsets(top: 16, leading: 21, bottom: 0, trailing: 21))
            }
            // At the bottom, what is not a part of the shelf.
            if episodes != nil || connection.canWrite {
                others.plainRow().listRowInsets(EdgeInsets(top: 16, leading: 21, bottom: 0, trailing: 21))
            }
        }
        .pageList()
        .overlay { if connection.facets.loading, connection.facets.value == nil { ProgressView("正在读取…") } }
        .refreshable {
            if connection.isLocal { await connection.refreshGuests() }
            await connection.facets.load()
        }
        .task(id: TopicsKey(connection, session)) { if let episodes { topics = await episodes.topics()?.all.count } }
        .sheet(isPresented: $trashing) { TrashView(connection: connection, other: connection.guests?.service) }
        .adds($adding, to: connection)
        .bluePage("书架") { AddMenu(adding: $adding) } tools: {
            if !place.showsColumn { ToolbarItem(placement: .topBarTrailing) { AddMenu(adding: $adding).tint(Color.tone(.ink)) } }
        }
    }

    /// The blue part: the fixed buttons, and at the lower edge the box to search in.
    private var top: some View {
        BlueTop("书架") { AddMenu(adding: $adding) } lines: { TopDrapes() } content: {
            // Before anything is counted as well, so that nothing moves.
            tiles(connection.facets.value)
                // The design puts them 31 below the title of a phone, and 35 below the edge of a card.
                .padding(.top, isPhone && !hasRail ? 31 : 15)
                .padding(.horizontal, isPhone && !hasRail ? 0 : -4)
                // There is room for two rows of them above the box.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        } bar: {
            Button { place.search(ShelfFilter(), isPhone: isPhone) } label: {
                HStack(spacing: 10) { Image(.search).accessibilityHidden(true); Text("搜索"); Spacer(minLength: 0) }
                    .lettered(.field).foregroundStyle(Color.tone(.muted)).padding(.horizontal, 16).frame(minHeight: BlueTopMeasure.barHeight)
                    .background(Color.blueField, in: Capsule()).contentShape(.rect)
            }
            .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }

    private struct Tile: Identifiable {
        let title: String
        let icon: Image
        /// Empty until it is counted.
        let count: String
        let isOpen: Bool
        let open: () -> Void
        /// What a listener hears after the title, where that is no count. The icon says the same.
        var state: String?
        var id: String { title }
    }

    private func part(_ list: ShelfFilter.Collected, _ icon: Image, _ count: String?) -> Tile {
        tile(ShelfFilter(list: list), icon, count)
    }

    private func tile(_ filter: ShelfFilter, _ icon: Image, _ count: String?) -> Tile {
        Tile(title: filter.title, icon: icon, count: count ?? "", isOpen: place.base == filter && width != .compact) { place.base = filter }
    }

    /// What is said of a category: what is unread in it, and else how much it holds.
    private func words(of filter: ShelfFilter) -> String {
        let unread = connection.unread(of: filter) ?? 0
        return unread > 0 ? "\(unread.words)篇未读" : "\((connection.count(of: filter) ?? 0).words)篇"
    }

    private var tileColumns: Int { textSize.isAccessibilitySize ? 1 : 2 }

    /// The fixed ones, on the blue and always in the same places.
    private func tiles(_ facets: ShelfFacets?) -> some View {
        let lists = facets?.lists
        var all = [Tile]()
        if connection.hasLists { all.append(part(.starred, Image(.star), lists.map { connection.count(.starred, service: $0.starred).words })) }
        all.append(Tile(title: "保险箱", icon: Image(systemName: vault.isOpen ? "lock.open" : "lock"), count: vault.isOpen ? "已解锁" : "已锁定", isOpen: false, open: {
            (place.base, place.shelf, place.visit, place.topics, place.vault) = (nil, nil, nil, false, true)
        }, state: vault.isOpen ? "已解锁" : "已锁上"))
        // Meetings and programmes are parts of their own.
        for (name, symbol) in zip(ShelfFilter.gathered, ["calendar", "mic"]) {
            let filter = ShelfFilter(category: name)
            all.append(tile(filter, Image(systemName: symbol), facets == nil ? nil : words(of: filter)))
        }
        // Two in a row on the blue with very large letters too, or they would reach the box.
        return rows(all, columns: 2, spacing: 10) { tile in
            Button(action: tile.open) { BlueTileLabel(tile.title, image: tile.icon, words: tile.count.isEmpty ? nil : tile.count, keepsIcon: tile.state != nil) }
                .buttonStyle(FixedTileStyle())
                .overlay { if tile.isOpen { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.onBlue, lineWidth: 2) } }
        }
    }

    /// 「云端」 and 「与我分享」. Without a network the first says so.
    private func joined(_ facets: ShelfFacets?) -> some View {
        var all = [Tile]()
        if let words = connection.cloudWords { all.append(part(.cloud, Image(.cloud), connection.guests?.problem != nil ? "离线" : words)) }
        if connection.hasLists { all.append(part(.shared, Image(systemName: "person.2"), (facets?.lists?.shared ?? 0).words)) }
        let isOffline = connection.guests?.problem != nil
        return rows(all) { tile in
            Button(action: tile.open) { BlueTileLabel(tile.title, image: tile.icon, words: tile.count) }
                .buttonStyle(JoinedTileStyle(isOffline: isOffline, isOpen: tile.isOpen))
        }
    }

    /// Two in a row, one with very large letters.
    private func rows(_ all: [Tile], columns: Int? = nil, spacing: CGFloat = 10, @ViewBuilder button: @escaping (Tile) -> some View) -> some View {
        let columns = columns ?? tileColumns
        return VStack(spacing: spacing) {
            ForEach(Array(stride(from: 0, to: all.count, by: columns)), id: \.self) { start in
                let row = Array(all[start..<min(start + columns, all.count)])
                HStack(spacing: 10) {
                    ForEach(row) { tile in
                        button(tile).accessibilityLabel([tile.title, tile.state ?? tile.count].filter { !$0.isEmpty }.joined(separator: "，")).accessibilityAddTraits(tile.isOpen ? .isSelected : [])
                    }
                    // A button alone keeps to its column.
                    ForEach(row.count..<columns, id: \.self) { _ in Color.clear.frame(height: 0) }
                }
            }
        }
    }

    /// 「主题」 and 「废纸篓」. Neither is a list of the shelf.
    private var others: some View {
        var all = [Tile]()
        if episodes != nil {
            all.append(Tile(title: "主题", icon: Image(systemName: "line.3.horizontal.decrease"), count: topics?.words ?? "", isOpen: place.topics && width != .compact) {
                (place.base, place.shelf, place.vault, place.topics) = (nil, nil, false, true)
            })
        }
        if connection.canWrite { all.append(Tile(title: "废纸篓", icon: Image(systemName: "trash"), count: "", isOpen: false) { trashing = true }) }
        return rows(all) { tile in
            Button(action: tile.open) { BlueTileLabel(tile.title, image: tile.icon, words: tile.count.isEmpty ? nil : tile.count) }
                .buttonStyle(JoinedTileStyle(isOpen: tile.isOpen))
        }
    }

    private func row(_ filter: ShelfFilter, _ detail: String = "", isFirst: Bool = false, isLast: Bool = false) -> some View {
        let selected = (place.base ?? ShelfFilter()) == filter && width != .compact
        return HStack(spacing: 11) {
            Text(filter.title).lettered(.shelf).fontWeight(selected ? .bold : .medium).foregroundStyle(Color.tone(.ink))
            Spacer(minLength: 0)
            Text(detail).lettered(.status).foregroundStyle(Color.tone(.muted)).monospacedDigit()
            if width == .compact { Chevron() }
        }
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .tag(filter)
        .cardRow(isFirst: isFirst, isLast: isLast, selected: selected)
    }
}

extension ShelfFilter {
    /// The categories that stand as buttons: what they hold is gathered by event or programme.
    static let gathered = ["会议", "播客"]
    static let categories = ["随手记", "剪藏", "论文", "信息", "报告", "简报"]
    static func tabletShortcuts(personal: Bool) -> [ShelfFilter] {
        var shortcuts = [ShelfFilter(), ShelfFilter(list: .recent)]
        if personal { shortcuts += [ShelfFilter(list: .starred), ShelfFilter(list: .later)] }
        return shortcuts + gathered.map { ShelfFilter(category: $0) }
    }

    var sidebarTitle: String { list == .recent ? "最近阅读" : title }

    /// The name of a part of the shelf.
    var title: String {
        switch list {
        case .starred: "星标"
        case .later: "稍后再读"
        case .notes: "读书笔记"
        case .unread: "未读"
        case .recent: "最近打开"
        case .shared: "与我分享"
        case .cloud: "云端"
        case .all: !fold.isEmpty ? FoldRule(filter: fold)?.name ?? "一组文章" : !source.isEmpty ? source : category.isEmpty ? "全部资料" : category == Self.uncategorized ? "未分类" : category
        }
    }
}

/// What was opened last on any device of this person, the latest first.
private struct OpenedListing: View {
    let connection: Connection
    let marks: Bool
    @Binding var selection: ShelfItem.Key?
    @Environment(\.isPhone) private var isPhone

    var body: some View {
        List(selection: $selection) {
            if let problem = connection.openings.problem {
                Note(text: problem, action: ("重试", { Task { await connection.loadOpened() } })).plainRow()
            }
            if connection.opened.isEmpty, !connection.openings.loading {
                Note(text: "还没有打开过资料。").plainRow()
            }
            ForEach(connection.opened, id: \.key) { item in
                let chosen = marks && selection == item.key
                PlainRow(item.title, [connection.isLocal ? connection.facts(of: item) : "", item.at.formatted(.relative(presentation: .named))].filter { !$0.isEmpty }.joined(separator: "，"), isBold: chosen)
                .accessibilityAddTraits(.isButton).itemRow(item.key, selected: chosen, isLast: item.key == connection.opened.last?.key)
            }
        }
        .pageList()
        .overlay { if connection.openings.loading, connection.opened.isEmpty { ProgressView("正在读取…") } }
        .refreshable { await connection.loadOpened() }
        .navigationTitle("最近打开")
        .navigationBarTitleDisplayMode(marks || isPhone ? .inline : .automatic)
        .toolbar { if marks || isPhone { SmallTitle(title: "最近打开") } }
        .subPage()
    }
}

/// Narrows one part of the shelf: unread, mine or shared with me, and one source.
@MainActor private struct Narrowing {
    let connection: Connection
    let list: ShelfList

    enum Choice: Hashable { case all, unread, mine, others }

    /// Nothing in the library of this phone belongs to anyone else, and nobody sees where another person's material came from.
    var hasOwners: Bool { !connection.isLocal && list.base.source.isEmpty }
    var hasUnread: Bool { connection.hasLists && list.base.list == .all }

    var sources: [String] {
        guard let sources = connection.facets.value?.sources, list.base.source.isEmpty, list.filter.owned != .others else { return [] }
        return sources.map(\.name)
    }

    /// Unread can be combined with whose the material is.
    var chosen: Set<Choice> {
        let unread = list.filter.list == .unread && list.base.list != .unread
        switch list.filter.owned {
        case .all: return unread ? [.unread] : [.all]
        case .mine: return unread ? [.unread, .mine] : [.mine]
        case .others: return unread ? [.unread, .others] : [.others]
        }
    }

    func choose(_ choice: Choice) {
        var filter = list.filter
        switch choice {
        case .all: (filter.list, filter.owned) = (list.base.list, .all)
        case .unread: filter.list = filter.list == .unread ? list.base.list : .unread
        case .mine: filter.owned = filter.owned == .mine ? .all : .mine
        case .others: filter.owned = filter.owned == .others ? .all : .others
        }
        // Nobody sees where another person's material came from.
        if filter.owned == .others { filter.source = "" }
        Task { await list.choose(filter) }
    }

    var source: Binding<String> {
        Binding(get: { list.filter.source }, set: { source in
            var filter = list.filter
            filter.source = source
            Task { await list.choose(filter) }
        })
    }
}

/// In the menu of a phone.
struct ShelfFilters: View {
    let connection: Connection
    let list: ShelfList

    var body: some View {
        let narrowing = Narrowing(connection: connection, list: list)
        func toggle(_ title: String, _ choice: Narrowing.Choice) -> some View { Toggle(title, isOn: Binding(get: { narrowing.chosen.contains(choice) }, set: { _ in narrowing.choose(choice) })) }
        return Group {
            if narrowing.hasUnread { toggle("只看未读", .unread) }
            if narrowing.hasOwners { toggle("我的", .mine); toggle("共享给我", .others) }
            if !narrowing.sources.isEmpty {
                Picker("来源", selection: narrowing.source) {
                    Text("全部来源").tag("")
                    ForEach(narrowing.sources, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                .pickerStyle(.menu)
            }
        }
    }
}

/// Above the list where there is more room.
struct ShelfChoices: View {
    let connection: Connection
    let list: ShelfList

    var body: some View {
        let narrowing = Narrowing(connection: connection, list: list)
        VStack(alignment: .leading, spacing: 2) {
            Chips(choices: [("全部", .all)] + (narrowing.hasUnread ? [("未读", .unread)] : []) + (narrowing.hasOwners ? [("我的", .mine), ("共享给我", .others)] : []),
                  chosen: narrowing.chosen, choose: narrowing.choose)
            if !narrowing.sources.isEmpty {
                // The whole line opens the menu, not only the name at its end.
                Menu {
                    Picker("来源", selection: narrowing.source) {
                        Text("全部来源").tag("")
                        ForEach(narrowing.sources, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("来源").foregroundStyle(Color.tone(.muted))
                        Text(verbatim: list.filter.source.isEmpty ? "全部来源" : list.filter.source).multilineTextAlignment(.leading)
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
                        Spacer(minLength: 0)
                    }
                    .font(.meta).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44).contentShape(.rect)
                }
            }
        }
    }
}

extension ShelfDays {
    /// Under 「今天」. The words after the comma say the date, which stands at the top of the page.
    var short: String { title.hasPrefix("今天") ? "最新" : title.hasPrefix("昨天") ? "昨天" : title }
}

extension Connection {
    /// The categories as they are listed, after them those that have no place of their own, and at the end what has none. All of the first stand there, also empty.
    var shelves: [ShelfFilter] {
        let order = ShelfFilter.categories, names = facets.value?.categories.map(\.name) ?? []
        return (order + names.filter { !order.contains($0) && !ShelfFilter.gathered.contains($0) && !$0.isEmpty }).map { ShelfFilter(category: $0) }
            + (names.contains("") ? [ShelfFilter(category: ShelfFilter.uncategorized)] : [])
    }

    /// The parts of the shelf that stand beside this one. Nil when it stands alone.
    func siblings(of filter: ShelfFilter) -> [ShelfFilter]? {
        // The buttons of the shelf are one group, and what its card of categories lists is the other.
        let joined = (cloudWords == nil ? [] : [ShelfFilter.Collected.cloud]) + (guests != nil || facets.value?.lists?.shared ?? 0 > 0 || filter.list == .shared ? [.shared] : [])
        let buttons = [ShelfFilter(list: .starred)] + ShelfFilter.gathered.map { ShelfFilter(category: $0) } + joined.map { ShelfFilter(list: $0) }
        let all = buttons.contains(filter) ? buttons : (hasLists ? [ShelfFilter(list: .later)] : []) + shelves
        return all.count > 1 && all.contains(filter) ? all : nil
    }

    private func category(_ filter: ShelfFilter) -> ShelfFacets.Count? {
        facets.value?.categories.first { $0.name == (filter.category == ShelfFilter.uncategorized ? "" : filter.category) }
    }

    /// How many articles a part of the shelf holds, as the shelf says it. Nil when only the list itself could tell.
    func count(of filter: ShelfFilter) -> Int? {
        guard let facets = facets.value else { return nil }
        return switch filter {
        case ShelfFilter(): facets.total
        case ShelfFilter(list: .starred): facets.lists.map { count(.starred, service: $0.starred) }
        case ShelfFilter(list: .later): facets.lists.map { count(.later, service: $0.later) }
        case ShelfFilter(list: .notes): facets.lists.map { count(.notes, service: $0.notes) }
        case ShelfFilter(list: .shared): facets.lists?.shared
        case ShelfFilter(category: filter.category): category(filter)?.count ?? 0
        default: nil
        }
    }

    /// Nil where nobody counts them.
    func unread(of filter: ShelfFilter) -> Int? {
        filter == ShelfFilter() ? facets.value?.lists?.unread : filter == ShelfFilter(category: filter.category) ? category(filter)?.unread : nil
    }
}
