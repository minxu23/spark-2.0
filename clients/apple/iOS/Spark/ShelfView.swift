import SparkCore
import SparkMobile
import SwiftUI

/// The overview of the shelf, one of its parts, and the article. A phone shows them one after the other.
struct ShelfView: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var columns = NavigationSplitViewVisibility.doubleColumn
    @State private var trashing = false
    @State private var following = false
    @State private var adding = false
    @Environment(MobileSession.self) private var session
    @Environment(\.isPhone) private var isPhone

    var body: some View {
        @Bindable var place = place
        let base = place.base ?? ShelfFilter(), list = connection.list(base)
        NavigationSplitView(columnVisibility: $columns) {
            overview
                .paperBehindTabs()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 340)
        } content: {
            Group {
                if base.list == .recent {
                    OpenedListing(connection: connection, marks: width != .compact, selection: $place.shelf)
                } else {
                    ShelfListing(connection: connection, list: list, title: base.title, marks: width != .compact,
                                 selection: $place.shelf)
                }
            }
                .id(base)
                .paperBehindTabs()
                .listWidth(upTo: place.fold)
        } detail: {
            ReadingColumn(connection: connection, selection: place.shelf)
        }
        .navigationSplitViewStyle(.balanced)
        // A phone keeps the list ready behind the overview. It reads only what was opened.
        .reads(place.base == nil && width == .compact || base.list == .recent ? nil : list, of: connection)
        .task(id: base) { if base.list == .recent { await connection.loadOpened() } }
        .task { if connection.facets.value == nil { await connection.facets.load() } }
        // The system's own choice hides the overview where all three fit, and the list as well where they do not.
        .columns($columns, fitting: fitting, article: place.shelf)
        .onChange(of: place.base) {
            // Every part of the shelf keeps its own search words.
            (place.shelf, place.search) = (nil, connection.list(place.base ?? ShelfFilter()).query)
            // There the overview lies over the list, so it leaves once something is chosen.
            if !place.wide, width != .compact { withAnimation(still ? nil : .default) { columns = .doubleColumn } }
        }
    }

    private var fitting: NavigationSplitViewVisibility {
        place.wide && place.notesOwners[.shelf] == nil ? .all : place.leavesList(on: .shelf) ? .detailOnly : .doubleColumn
    }

    private var overview: some View {
        @Bindable var place = place
        return List(selection: $place.base) {
            if let problem = connection.facets.problem {
                Note(text: problem, action: ("重试", { Task { await connection.facets.load() } })).plainRow()
            }
            Section {
                row(ShelfFilter(list: .recent), count: nil)
                row(ShelfFilter(), count: connection.facets.value?.total, isLast: !connection.isLocal)
                if connection.isLocal, let subscriptions = session.subscriptions { subscriptionsRow(subscriptions) }
            }
            if let facets = connection.facets.value {
                TitledSection {
                    let shelves = facets.shelves.filter { $0.name != "报告" }
                    ForEach(shelves, id: \.name) { category in
                        row(ShelfFilter(category: category.name.isEmpty ? ShelfFilter.uncategorized : category.name), count: category.count, isLast: category == shelves.last)
                    }
                } header: {
                    SectionTitle("分类")
                }
                TitledSection {
                    if let lists = facets.lists, connection.hasLists {
                        row(ShelfFilter(list: .starred), icon: .star, count: connection.count(.starred, service: lists.starred))
                        row(ShelfFilter(list: .later), icon: .later, count: connection.count(.later, service: lists.later))
                        row(ShelfFilter(list: .notes), icon: .notes, count: connection.count(.notes, service: lists.notes))
                    }
                    if !connection.isLocal || facets.categories.contains(where: { $0.name == "报告" }) {
                        row(ShelfFilter(category: "报告"), icon: .report, count: facets.categories.first { $0.name == "报告" }?.count ?? 0)
                    }
                } header: {
                    SectionTitle("收藏")
                }
            }
            if connection.canWrite {
                // Not a part of the shelf, so it opens over it.
                Button { trashing = true } label: {
                    HStack {
                        Text("废纸篓").lettered(.shelf).foregroundStyle(Color.tone(.ink))
                        Spacer()
                    }
                    .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).linedRow(top: 5, bottom: 5)
            }
        }
        .pageList()
        .overlay { if connection.facets.loading, connection.facets.value == nil { ProgressView("正在读取…") } }
        .refreshable { await connection.facets.load() }
        .sheet(isPresented: $trashing) { TrashView(connection: connection) }
        .sheet(isPresented: $adding) { AddView(connection: connection) }
        .mainPage("书架") {
            Button("搜索", image: .search, action: place.searchAll)
            Button("收录", systemImage: "plus") { adding = true }
        } tools: {
            ToolbarItem(placement: .topBarTrailing) { Button("搜索", image: .search, action: place.searchAll) }
            ToolbarItem(placement: .topBarTrailing) { Button("收录", systemImage: "plus") { adding = true } }
        }
    }

    /// It opens over the shelf, and one of them then opens its articles here.
    private func subscriptionsRow(_ subscriptions: Subscriptions) -> some View {
        Button { following = true } label: {
            HStack(spacing: 12) {
                Text("订阅").lettered(.shelf).foregroundStyle(Color.tone(.ink))
                Spacer()
                if subscriptions.unread > 0 { Text("\(subscriptions.unread) 篇未读").lettered(.status).foregroundStyle(Color.tone(.muted)).monospacedDigit() }
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .linedRow(top: 5, bottom: 5, isLast: true)
        .task(id: connection.store.stamp) {
            subscriptions.open()
            // Every letter of a note counts as a change.
            if !subscriptions.tallies.isEmpty, (try? await Task.sleep(for: .milliseconds(500))) == nil { return }
            await subscriptions.count()
        }
        .sheet(isPresented: $following) {
            NavigationStack {
                SubscriptionsView(subscriptions: subscriptions) { following = false }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { following = false } } }
            }
        }
    }

    private func row(_ filter: ShelfFilter, icon: ImageResource? = nil, count: Int?, isLast: Bool = false) -> some View {
        let selected = (place.base ?? ShelfFilter()) == filter && width != .compact
        return HStack(spacing: 12) {
            if let icon { Image(icon).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true) }
            Text(filter.title).lettered(.shelf).fontWeight(selected ? .bold : nil).foregroundStyle(Color.tone(.ink))
            Spacer()
            if let count { Text("\(count.formatted()) 篇").lettered(.status).foregroundStyle(Color.tone(.muted)).monospacedDigit() }
            if width == .compact {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .itemRow(filter, selected: selected, top: 5, bottom: 5, isLast: isLast)
    }
}

extension ShelfFilter {
    /// The name of a part of the shelf.
    var title: String {
        switch list {
        case .starred: "星标"
        case .later: "稍后再读"
        case .notes: "我的笔记"
        case .unread: "未读"
        case .recent: "最近打开"
        case .all: !source.isEmpty ? source : category.isEmpty ? "全部资料" : category == Self.uncategorized ? "未分类" : category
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
                PlainRow(item.title, (item.device.map { "在「\($0)」上，" } ?? "") + item.at.formatted(.relative(presentation: .named)), isBold: chosen)
                .accessibilityAddTraits(.isButton).itemRow(item.key, selected: chosen)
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
struct ShelfChoices: View {
    let connection: Connection
    let list: ShelfList

    private enum Choice: Hashable { case all, unread, mine, others }

    /// Unread can be combined with whose the material is.
    private var chosen: Set<Choice> {
        let unread = list.filter.list == .unread && list.base.list != .unread
        switch list.filter.owned {
        case .all: return unread ? [.unread] : [.all]
        case .mine: return unread ? [.unread, .mine] : [.mine]
        case .others: return unread ? [.unread, .others] : [.others]
        }
    }

    private func choose(_ choice: Choice) {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Chips(choices: [("全部", .all)] + (connection.hasLists && list.base.list == .all ? [("未读", .unread)] : [])
                  // Nothing in the library of this phone belongs to anyone else, and nobody sees where another person's material came from.
                  + (connection.isLocal || !list.base.source.isEmpty ? [] : [("我的", .mine), ("共享给我", .others)]), chosen: chosen, choose: choose)
            if let sources = connection.facets.value?.sources, !sources.isEmpty, list.base.source.isEmpty, list.filter.owned != .others {
                let choice = Binding(get: { list.filter.source }, set: { source in
                    var filter = list.filter
                    filter.source = source
                    Task { await list.choose(filter) }
                })
                // The whole line opens the menu, not only the name at its end.
                Menu {
                    Picker("来源", selection: choice) {
                        Text("全部来源").tag("")
                        ForEach(sources, id: \.name) { Text(verbatim: $0.name).tag($0.name) }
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

extension ShelfFacets {
    /// The categories in the order of Spark 1.0, and after them those that it did not have.
    var shelves: [Count] {
        let order = ["随手记", "剪藏", "论文", "会议", "播客", "信息", "报告"]
        return order.compactMap { name in categories.first { $0.name == name } } + categories.filter { !order.contains($0.name) }
    }
}

extension Connection {
    /// The parts of the shelf that stand beside this one. Nil when it stands alone.
    func siblings(of filter: ShelfFilter) -> [ShelfFilter]? {
        let all = [.starred, .later].contains(filter.list) ? [ShelfFilter.Collected.starred, .later].map { ShelfFilter(list: $0) }
            : (facets.value?.shelves ?? []).map { ShelfFilter(category: $0.name.isEmpty ? ShelfFilter.uncategorized : $0.name) }
        return all.count > 1 && all.contains(filter) ? all : nil
    }

    /// How many articles a part of the shelf holds, as the shelf says it. Nil when only the list itself could tell.
    func count(of filter: ShelfFilter) -> Int? {
        guard let facets = facets.value else { return nil }
        return switch filter {
        case ShelfFilter(): facets.total
        case ShelfFilter(list: .starred): facets.lists.map { count(.starred, service: $0.starred) }
        case ShelfFilter(list: .later): facets.lists.map { count(.later, service: $0.later) }
        case ShelfFilter(list: .notes): facets.lists.map { count(.notes, service: $0.notes) }
        case ShelfFilter(category: filter.category): facets.categories.first { $0.name == (filter.category == ShelfFilter.uncategorized ? "" : filter.category) }?.count
        default: nil
        }
    }
}
