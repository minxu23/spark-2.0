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
    @Environment(MobileSession.self) private var session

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
                row(ShelfFilter(), count: connection.facets.value?.total)
                if connection.isLocal, let subscriptions = session.subscriptions { subscriptionsRow(subscriptions) }
            }
            if let facets = connection.facets.value {
                Section {
                    ForEach(facets.categories.filter { $0.name != "报告" }, id: \.name) { category in
                        row(ShelfFilter(category: category.name.isEmpty ? ShelfFilter.uncategorized : category.name), count: category.count)
                    }
                } header: {
                    SectionTitle("分类")
                }
                Section {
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
                        Text("废纸篓").font(.rowTitle).foregroundStyle(Color.tone(.ink))
                        Spacer()
                    }
                    .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).plainRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.tone(.paper).ignoresSafeArea())
        .overlay { if connection.facets.loading, connection.facets.value == nil { ProgressView("正在读取…") } }
        .refreshable { await connection.facets.load() }
        .sheet(isPresented: $trashing) { TrashView(connection: connection) }
        .navigationTitle("书架")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("搜索", image: .search, action: place.searchAll) }
        }
    }

    /// It opens over the shelf, and one of them then opens its articles here.
    private func subscriptionsRow(_ subscriptions: Subscriptions) -> some View {
        Button { following = true } label: {
            HStack(spacing: 12) {
                Text("订阅").font(.rowTitle).foregroundStyle(Color.tone(.ink))
                Spacer()
                if subscriptions.unread > 0 { Text("\(subscriptions.unread) 篇没读").font(.meta).foregroundStyle(Color.tone(.muted)).monospacedDigit() }
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .linedRow(margin: 4)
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

    private func row(_ filter: ShelfFilter, icon: ImageResource? = nil, count: Int?) -> some View {
        let selected = (place.base ?? ShelfFilter()) == filter && width != .compact
        return HStack(spacing: 12) {
            if let icon { Image(icon).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true) }
            Text(filter.title).font(.rowTitle).fontWeight(selected ? .bold : nil).foregroundStyle(Color.tone(.ink))
            Spacer()
            if let count { Text(count, format: .number).font(.meta).foregroundStyle(Color.tone(.muted)).monospacedDigit() }
            if width == .compact {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
            }
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .itemRow(filter, selected: selected)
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
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: item.title).font(.rowTitle).fontWeight(chosen ? .bold : nil).foregroundStyle(Color.tone(.ink))
                    Text((item.device.map { "在「\($0)」上，" } ?? "") + item.at.formatted(.relative(presentation: .named)))
                        .font(.meta).foregroundStyle(Color.tone(.muted))
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                .itemRow(item.key, selected: chosen)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.tone(.paper).ignoresSafeArea())
        .overlay { if connection.openings.loading, connection.opened.isEmpty { ProgressView("正在读取…") } }
        .refreshable { await connection.loadOpened() }
        .navigationTitle("最近打开")
        .navigationBarTitleDisplayMode(marks ? .inline : .automatic)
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
