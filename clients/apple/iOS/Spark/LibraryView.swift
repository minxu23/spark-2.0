import SparkCore
import SparkMobile
import SwiftUI

/// A list with its reading page. One column on a phone, two where there is room.
struct LibraryView: View {
    let connection: Connection
    let list: ShelfList
    @Binding var selection: ShelfItem.Key?
    @State private var columns = NavigationSplitViewVisibility.all
    @Environment(Place.self) private var place
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            ShelfListing(connection: connection, list: list, marks: width != .compact, selection: $selection)
                .paperBehindTabs()
                .listWidth(upTo: place.fold)
        } detail: {
            ReadingColumn(connection: connection, selection: selection)
        }
        .navigationSplitViewStyle(.balanced)
        .columns($columns, fitting: place.leavesList(on: list.onlyToday ? .today : .shelf) ? .detailOnly : .all, article: selection)
        .task { if list.onlyToday, !list.loaded { await connection.refreshToday() } }
        .reads(list.onlyToday ? nil : list, of: connection)
        // Back from an article on a phone, or on to another one.
        .onChange(of: selection) { if list.onlyToday { Task { await connection.refreshResumed() } } }
        .onChange(of: phase) {
            guard phase == .active else { return }
            Task {
                // Yesterday's brief must not stay under the title of today either.
                if list.onlyToday, list.isYesterday() { await connection.refreshToday() }
            }
        }
    }
}

/// Only the search gives up the keyboard. A note that is being written keeps it.
private func leaveSearch() {
    func leave(_ view: UIView) {
        if view is UISearchTextField { view.endEditing(true) } else { view.subviews.forEach(leave) }
    }
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes { scene.windows.forEach(leave) }
}

/// Shows the columns that fit. What the person hides or shows by hand stays until something else fits.
private struct FittingColumns: ViewModifier {
    @Binding var columns: NavigationSplitViewVisibility
    let fitting: NavigationSplitViewVisibility
    let article: AnyHashable?
    @State private var shown: Fit?
    @Environment(Place.self) private var place
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Fit: Equatable {
        let columns: NavigationSplitViewVisibility
        let wide, folded, compact: Bool
        /// A list that lies over the article leaves for the next one too.
        let article: AnyHashable?
    }

    func body(content: Content) -> some View {
        // Folding or opening the phone makes the system choose the columns anew.
        let fit = Fit(columns: fitting, wide: place.wide, folded: place.fold != nil, compact: width == .compact,
                      article: place.narrow ? article : nil)
        // A task also starts again when its tab comes back, where nothing has changed.
        content.task(id: fit) {
            // The list would stand beside the notes again, though.
            guard shown != fit || fitting == .detailOnly else { return }
            // Until this one has settled, going back to the one before needs its columns set again.
            shown = nil
            withAnimation(still ? nil : .default) { columns = fitting }
            // The system drops what is set while the window turns or a tab appears, and hides or shows columns by itself.
            // The same value again would change nothing, so another one comes first.
            guard (try? await Task.sleep(for: .milliseconds(900))) != nil else { return }
            columns = fitting == .doubleColumn ? .automatic : .doubleColumn
            guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
            columns = fitting
            shown = fit
        }
    }
}

/// Reads the open list and searches it. This belongs around the columns:
/// a column loses its tasks while a phone slides it over another one.
private struct ListReading: ViewModifier {
    let connection: Connection
    let list: ShelfList?
    @Environment(Place.self) private var place

    private struct Kept: Equatable {
        let list: ObjectIdentifier?
        let stamp: Int
    }

    private struct Wish: Equatable {
        let list: ObjectIdentifier?
        let search: String
    }

    func body(content: Content) -> some View {
        content.task(id: Wish(list: list.map(ObjectIdentifier.init), search: place.search)) {
            guard let list else { return }
            let words = place.search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !list.loaded || words != list.query || list.problem != nil else { return }
            if !words.isEmpty, (try? await Task.sleep(for: .milliseconds(300))) == nil { return }
            await list.reload(query: words)
        }
        // What only this phone put on a list, such as a star.
        .task(id: Kept(list: list.map(ObjectIdentifier.init), stamp: connection.store.stamp)) {
            if connection.isLocal, connection.facets.value != nil { await connection.facets.load() }
            guard let list, [.starred, .later, .notes].contains(list.base.list),
                  (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            await connection.loadLocal(list.base.list)
        }
    }
}

/// The article beside a list, or a hint while none is open.
struct ReadingColumn: View {
    let connection: Connection
    let selection: ShelfItem.Key?
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        article.besideFold()
    }

    @ViewBuilder private var article: some View {
        if let selection, let page = connection.page(selection) {
            // An article opens others on top of itself. Without a stack of its own the column would ignore that.
            NavigationStack { ReaderView(page: page) }
                .id(selection)
                .toolbar(width == .compact ? .hidden : .automatic, for: .tabBar)
        } else {
            ContentUnavailableView("选一篇开始读", image: "TabShelf")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.tone(.paper))
                .paperBehindTabs()
        }
    }
}

/// The rows of one list with its title, search and choices.
struct ShelfListing: View {
    let connection: Connection
    let list: ShelfList
    var title = "书架"
    /// The open row stays marked where the article stands beside the list. A column itself is always compact.
    let marks: Bool
    @Binding var selection: ShelfItem.Key?
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    /// The layout in which the search has already left.
    @State private var settled: Bool?
    @State private var adding = false

    @ViewBuilder var body: some View {
        if list.onlyToday {
            rows
                .navigationTitle("今天")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("搜索", image: .search, action: place.searchAll)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("收录", systemImage: "plus") { adding = true }
                    }
                }
        } else {
            @Bindable var place = place
            rows
                .navigationTitle(title)
                // Beside the overview a large title would run under the button that shows it.
                .navigationBarTitleDisplayMode(marks ? .inline : .automatic)
                .searchable(text: $place.search, isPresented: $place.searching,
                            placement: .navigationBarDrawer(displayMode: .always), prompt: list.base == ShelfFilter() ? "搜索标题和正文" : "在「\(title)」里搜索")
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }

    private var isNotes: Bool { !list.onlyToday && list.query.isEmpty && list.filter.category == "随手记" }

    private var rows: some View {
        List(selection: $selection) {
            if list.onlyToday { ExpiryNote(); SyncQuestion(connection: connection); LibrarySyncQuestion() }
            if list.onlyToday, connection.isLocal, let subscriptions = session.subscriptions { FeedStatus(subscriptions: subscriptions).plainRow() }
            if list.onlyToday, connection.isLocal, let episodes = session.episodes { EpisodeStatus(episodes: episodes).plainRow() }
            if list.onlyToday, connection.hasFilters {
                header.plainRow()
                TodaySections(connection: connection, marks: marks, selection: selection)
            }
            Section {
                if connection.hasFilters {
                    if list.onlyToday { CategoryChips(connection: connection, list: list).plainRow() }
                    else { ShelfChoices(connection: connection, list: list).plainRow() }
                }
                if isNotes { Button("写一条") { adding = true }.buttonStyle(RoomyButton()).fontWeight(.medium).plainRow() }
                if let problem = list.problem {
                    Note(text: problem, action: ("重试", { Task { await retry() } })).plainRow()
                } else if list.onlyToday, let problem = connection.facets.problem ?? connection.reading.problem {
                    Note(text: "分类或继续阅读没有读到。\(problem)", action: ("重试", { Task { await connection.refreshToday() } })).plainRow()
                }
                if list.loaded, shown.isEmpty, local.isEmpty, !list.loading, !list.hasMore { empty.plainRow() }
                ForEach(shown, id: \.key) { item in
                    ItemRow(item: item, style: !connection.hasFilters ? .plain : list.onlyToday ? .today : .shelf,
                            selected: chosen(item))
                        .itemRow(item.key, selected: chosen(item)).modifier(ItemActions(connection: connection, item: item))
                }
                if list.hasMore, list.problem == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .plainRow()
                        .id(list.items.count)
                        .onAppear { Task { await list.loadMore() } }
                }
            } header: {
                if list.onlyToday, connection.hasFilters { SectionTitle("最新更新") } else { header }
            }
            if list.problem != nil, !connection.offline.entries.isEmpty {
                Section {
                    ForEach(connection.offline.entries, id: \.key) { entry in
                        let chosen = marks && selection == entry.key
                        Text(verbatim: entry.title).font(.rowTitle).fontWeight(chosen ? .bold : nil).foregroundStyle(Color.tone(.ink))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .accessibilityAddTraits(.isButton)
                            .itemRow(entry.key, selected: chosen)
                    }
                } header: {
                    SectionTitle("离线可读")
                }
            }
            if !local.isEmpty {
                Section {
                    ForEach(local, id: \.key) { item in
                        ItemRow(item: item, style: .shelf, selected: chosen(item)).itemRow(item.key, selected: chosen(item))
                            .modifier(ItemActions(connection: connection, item: item))
                    }
                } header: {
                    SectionTitle(connection.sync.isOn ? "刚在这台设备上加入" : "只在这台设备上")
                }
            }
        }
        .sheet(isPresented: $adding) { AddView(connection: connection, writes: isNotes) }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // The keyboard has round corners, so the page colour reaches behind it.
        .background(Color.tone(.paper).ignoresSafeArea())
        .overlay { if list.loading, !list.loaded { ProgressView("正在读取…") } }
        .onChange(of: selection) {
            // Beside the article the search keeps the keyboard, which would cover the text.
            if $1 != nil, marks { leaveSearch() }
        }
        .task(id: marks) {
            // Opening the phone builds the list anew, and a search that was left takes the keyboard back a moment later.
            // A tab that comes back has nothing new, and someone may be typing in its search.
            guard settled != marks else { return }
            settled = marks
            guard marks, selection != nil, (try? await Task.sleep(for: .milliseconds(1300))) != nil else { return }
            leaveSearch()
        }
        .refreshable {
            guard list.onlyToday else { return await refresh() }
            await connection.refreshToday()
            // Goes on by itself when the person leaves the page.
            if connection.isLocal, let subscriptions = session.subscriptions { Task { await subscriptions.check() } }
        }
    }

    /// The rows of the service with the choices made on this phone.
    private var shown: [ShelfItem] {
        list.items.filter {
            // What was just read under 未读 stays while it is open beside the list.
            !connection.isHidden($0, on: list.base.list) && (chosen($0) || !connection.isHidden($0, on: list.filter.list))
        }.map(connection.merged)
    }

    private var local: [ShelfItem] {
        // A search or a filter asks the service, which does not know these.
        guard list.loaded, list.query.isEmpty, list.filter == list.base, let items = connection.local[list.base.list] else { return [] }
        let listed = Set(list.items.map(\.key))
        return items.filter { !listed.contains($0.key) }.map(connection.merged)
    }

    private func chosen(_ item: ShelfItem) -> Bool { marks && selection == item.key }

    private var header: some View {
        HStack {
            PlaceMenu(connection: connection)
            Spacer()
            if list.onlyToday {
                Text(Date(), format: .dateTime.month().day().weekday(.wide))
            } else if !list.query.isEmpty {
                Text("「\(list.query)」的结果")
            }
        }
        .font(.meta)
        .foregroundStyle(Color.tone(.muted))
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: 6, leading: 21, bottom: 6, trailing: 21))
    }

    @ViewBuilder private var empty: some View {
        if list.onlyToday, !list.filter.category.isEmpty {
            Note(text: "今天还没有「\(list.filter.category)」。")
        } else if list.onlyToday {
            Note(text: "今天还没有更新的资料。", action: ("看全部资料", { (place.tab, place.base) = (.shelf, ShelfFilter()) }))
        } else if list.query.isEmpty, list.filter != ShelfFilter() {
            Note(text: "这里还没有资料。", action: list.filter == list.base ? nil : ("取消筛选", { Task { await list.choose(list.base) } }))
        } else if list.query.isEmpty {
            Note(text: connection.isLocal ? "还没有资料。在「今天」点＋，或在其他 App 里点「分享」，选「收录到 Spark」。" : "这个空间里还没有资料。收录或整理后，会显示在这里。")
        } else {
            Note(text: "没有找到「\(list.query)」。" + (list.filter == ShelfFilter()
                ? "搜索范围是" + (connection.isLocal ? "这台设备上的标题和正文。" : "你在 \(connection.title) 上有权限阅读的标题和正文。") : "现在只搜索筛选出的资料。"))
        }
    }

    /// The counts and the sources of the shelf come along.
    private func refresh() async {
        async let rows: Void = list.reload()
        async let facets: Void = connection.hasFilters ? connection.facets.load() : ()
        _ = await (rows, facets)
    }

    private func retry() async {
        if list.loaded, list.hasMore, list.onlyToday || place.search == list.query {
            await list.loadMore()
        } else {
            await list.reload(query: list.onlyToday ? nil : place.search.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

/// Names the place that is shown and leads to the other one.
struct PlaceMenu: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session

    var body: some View {
        if session.hasLibrary, connection.isLocal ? session.connection != nil : true {
            Menu {
                Picker("位置", selection: Binding(get: { connection.isLocal }, set: { $0 ? session.showLibrary() : session.showService() })) {
                    Text("本机资料库").tag(true)
                    if let service = session.connection { Text(service.title).tag(false) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(connection.title)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityLabel("现在是\(connection.title)，更换位置")
        } else {
            Text(connection.title)
        }
    }
}

extension View {
    func columns(_ columns: Binding<NavigationSplitViewVisibility>, fitting: NavigationSplitViewVisibility, article: AnyHashable?) -> some View {
        modifier(FittingColumns(columns: columns, fitting: fitting, article: article))
    }

    func reads(_ list: ShelfList?, of connection: Connection) -> some View { modifier(ListReading(connection: connection, list: list)) }

    /// On iPad the tabs sit above both columns, where the system would show its own white or black.
    @ViewBuilder func paperBehindTabs(_ paper: Color = Color.tone(.paper)) -> some View {
        if #available(iOS 18, *) {
            containerBackground(paper, for: .navigationSplitView)
        } else {
            self
        }
    }

    func plainRow() -> some View {
        listRowBackground(Color.tone(.paper)).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 21, bottom: 8, trailing: 21))
    }

    func itemRow(_ key: some Hashable, selected: Bool) -> some View {
        tag(key)
            .listRowBackground(RowBackground(selected: selected))
            .listRowSeparatorTint(Color.tone(.rule))
            .listRowInsets(EdgeInsets(top: 12, leading: 21, bottom: 12, trailing: 21))
    }
}

struct RowBackground: View {
    let selected: Bool

    var body: some View {
        if selected {
            RoundedRectangle(cornerRadius: 4).fill(Color.tone(.soft))
                .overlay(alignment: .leading) { Color.tone(.signal).frame(width: 3).padding(.vertical, 12) }
                .padding(.horizontal, 9)
                .background(Color.tone(.paper))
        } else {
            Color.tone(.paper)
        }
    }
}

struct ItemRow: View {
    enum Style { case plain, today, shelf, brief }

    let item: ShelfItem
    let style: Style
    let selected: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // Large words need the whole width.
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            if style == .today { CategoryTag(name: item.categoryTitle) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    // Grey titles alone are easily missed.
                    if item.read == false { Circle().fill(Color.tone(.accent)).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 } }
                    Text(verbatim: item.title).font(.rowTitle).fontWeight(selected ? .bold : nil)
                        .foregroundStyle(Color.tone(item.read == true ? .muted : .ink))
                }
                if !detail.isEmpty {
                    Text(verbatim: detail).font(.meta).foregroundStyle(Color.tone(.muted)).lineLimit(style == .plain ? nil : 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if style == .today || style == .shelf {
                Text(date).font(.meta).foregroundStyle(Color.tone(.muted)).monospacedDigit()
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.read == true ? "已读" : "")
        .accessibilityAddTraits(.isButton)
    }

    private var detail: String {
        switch style {
        case .plain: [item.kind == .job ? "节目" : "文章", date].joined(separator: " · ")
        case .today: item.summary ?? ""
        case .shelf: [item.source, item.summary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .brief: [item.categoryTitle, item.source ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    private var date: String {
        let date = Date(timeIntervalSince1970: Double(item.updated)), calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(.dateTime.hour().minute()) }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let sameYear = calendar.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.month().day() : .dateTime.year().month().day())
    }
}

struct CategoryTag: View {
    let name: String

    var body: some View {
        Text(verbatim: name).font(.caption2.weight(.medium))
            .foregroundStyle(Color.tone(["播客", "会议"].contains(name) ? .warm : .muted))
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }
}

extension ShelfItem {
    var categoryTitle: String { category.flatMap { $0.isEmpty ? nil : $0 } ?? "未分类" }
}
