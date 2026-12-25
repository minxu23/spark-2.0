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
    @AppStorage("shelf.order") private var order = ShelfOrder.newest

    private struct Kept: Equatable {
        let list: ObjectIdentifier?
        let stamp: Int
    }

    private struct Wish: Equatable {
        let list: ObjectIdentifier?
        let search: String
        let order: ShelfOrder
    }

    func body(content: Content) -> some View {
        content.task(id: Wish(list: list.map(ObjectIdentifier.init), search: place.search, order: order)) {
            guard let list else { return }
            let words = place.search.trimmingCharacters(in: .whitespacesAndNewlines)
            // Also what is still on its way, which may be something else than the list on screen.
            let isSorted = !connection.isLocal || order == list.order && order == list.wanted.order
            guard !list.loaded || words != list.query || words != list.wanted.query || list.problem != nil || !isSorted else { return }
            if !words.isEmpty, (try? await Task.sleep(for: .milliseconds(300))) == nil { return }
            await list.reload(query: words, order: order)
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

    var body: some View {
        article.besideFold()
    }

    @ViewBuilder private var article: some View {
        if let selection, let page = connection.page(selection) {
            // An article opens others on top of itself. Without a stack of its own the column would ignore that.
            NavigationStack { ReaderView(page: page) }
                .id(selection)
        } else {
            ContentUnavailableView("选一篇开始读", systemImage: Place.Tab.shelf.symbol).foregroundStyle(Color.tone(.muted))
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
    /// The last page brought only rows that a folded source or a closed day hides.
    @State private var hides = false
    /// Goes up at midnight, when the titles of the days change.
    @State private var midnights = 0
    @State private var work = RowWork()
    /// What the person looks into from the head of 「今天」. The page stays open when its line leaves the list.
    @State private var status: StatusPage?
    @AppStorage("shelf.order") private var order = ShelfOrder.newest
    @Environment(\.isPhone) private var isPhone

    @ViewBuilder var body: some View {
        if list.onlyToday {
            // Holding a row down leads to choosing several, so a phone needs no third button.
            rows
                .mainPage("今天") {
                    Button("搜索", image: .search, action: place.searchAll)
                    Button("收录", systemImage: "plus") { adding = true }
                } tools: {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("搜索", image: .search, action: place.searchAll)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("收录", systemImage: "plus") { adding = true }
                    }
                    ToolbarItem(placement: .topBarTrailing) { more }
                }
        } else {
            @Bindable var place = place
            rows
                .navigationTitle(title)
                // Beside the overview a large title would run under the button that shows it.
                .navigationBarTitleDisplayMode(marks || isPhone ? .inline : .automatic)
                .searchable(text: $place.search, isPresented: $place.searching,
                            placement: .navigationBarDrawer(displayMode: .always), prompt: list.base == ShelfFilter() ? "搜索标题、正文和笔记" : "在「\(title)」里搜索")
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .toolbar {
                    if isPhone, let pages = connection.siblings(of: list.base) {
                        ToolbarItem(placement: .principal) { Siblings(pages: pages.map { ($0.title, $0) }, current: list.base) { place.base = $0 } }
                    } else if marks || isPhone {
                        SmallTitle(title: title)
                    }
                    ToolbarItem(placement: .topBarTrailing) { more.tint(isPhone ? Color.tone(.ink) : nil) }
                }
                .subPage()
        }
    }

    private var more: some View {
        Menu("更多", systemImage: isPhone ? "ellipsis" : "ellipsis.circle") {
            // A service sends the newest first and knows no other way.
            if !list.onlyToday, connection.isLocal, !isPhone { sorting.pickerStyle(.inline) }
            Button("选择多篇") { work.picked = [] }.disabled(list.items.isEmpty && list.noted.isEmpty && connection.local[list.base.list]?.isEmpty != false)
            if !list.filter.source.isEmpty {
                Toggle("在「今天」和「全部资料」里折成一行", isOn: Binding(get: { connection.folded.names.contains(list.filter.source) }, set: { connection.folded.set(list.filter.source, $0) }))
                if connection.isLocal {
                    Button("整理没读过的…") { Task { work.wanted = await session.subscriptions?.unread(of: [list.filter.source]) } }
                }
            }
        }
    }

    private var sorting: some View {
        Picker("排序", selection: $order) { ForEach(ShelfOrder.allCases, id: \.self) { Text($0.title).tag($0) } }
            // The best results of a search come first, whatever the list is sorted by.
            .disabled(!list.query.isEmpty)
    }

    /// What the head of 「今天」 tells about.
    private var subscriptions: Subscriptions? { list.onlyToday && connection.isLocal ? session.subscriptions : nil }
    private var episodes: Episodes? { list.onlyToday && connection.isLocal ? session.episodes : nil }

    private var isNotes: Bool { !list.onlyToday && list.query.isEmpty && list.filter.category == "随手记" }

    /// Where everything stands together, a folded source is one row.
    private var folds: Bool { list.query.isEmpty && work.picked == nil && (list.onlyToday || list.base == ShelfFilter()) && list.filter.source.isEmpty }

    private var rows: some View {
        // Read once, because a long list is long to go through.
        let shown = shown, days = days(of: shown), open = open(shown, days), lines = folds ? connection.folded.fold(open) : open, local = local
        // A folded source stands under one day, and still counts under the others.
        let kept = Set(lines.map(\.key)), noted = noted
        // While several are being chosen no row may open its article.
        return List(selection: work.picked == nil ? $selection : .constant(selection)) {
            if list.onlyToday { ExpiryNote(); SyncQuestion(connection: connection); LibrarySyncQuestion() }
            // A row with nothing in it would still be as high as any other.
            if let subscriptions, subscriptions.hasStatus { FeedStatus(subscriptions: subscriptions) { status = .feeds }.plainRow() }
            if let episodes, let words = episodes.status { EpisodeStatus(episodes: episodes, words: words) { status = .jobs }.plainRow() }
            if list.onlyToday, connection.hasFilters {
                header.plainRow()
                TodaySections(connection: connection, marks: marks, selection: selection)
            }
            TitledSection {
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
                if list.loaded, shown.isEmpty, local.isEmpty, list.noted.isEmpty, !list.loading, !list.searching, !list.hasMore { empty.plainRow() }
                if list.searching { ProgressView("正在查这台设备上的笔记…").frame(maxWidth: .infinity).plainRow() }
                if list.isCut { Text("只列前 \(list.items.count) 条，多写几个字可以缩小范围。").font(.meta).foregroundStyle(Color.tone(.muted)).plainRow() }
                if days.isEmpty {
                    ForEach(lines, id: \.key) { line($0, isUnderDay: false) }
                    following(isClosed: false)
                }
            } header: {
                if list.onlyToday, connection.hasFilters { SectionTitle("最新更新") } else { header }
            }
            ForEach(days) { day in
                let isClosed = list.closed.contains(day.id), isLast = day.id == days.last?.id
                let rows = day.items.filter { kept.contains($0.key) }
                if isClosed || !rows.isEmpty || isLast { TitledSection {
                    if !isClosed { ForEach(rows, id: \.key) { line($0, isUnderDay: true, isLast: $0.key == rows.last?.key) } }
                    if isLast { following(isClosed: isClosed) }
                } header: {
                    FoldingTitle(day.title, detail: isLast && list.hasMore ? "" : "\(day.items.count) 篇", isOpen: !isClosed) { list.closed.formSymmetricDifference([day.id]) }
                } }
            }
            if !noted.isEmpty {
                TitledSection {
                    ForEach(noted, id: \.key) { line($0, isUnderDay: false, isLast: $0.key == noted.last?.key) }
                    if list.unlisted > 0 { Text("还有 \(list.unlisted) 篇的笔记里有这个词，没有列出。多写几个字可以缩小范围。").font(.meta).foregroundStyle(Color.tone(.muted)).plainRow() }
                } header: { SectionTitle("这台设备上的笔记里") }
            }
            if list.problem != nil, !connection.offline.entries.isEmpty {
                TitledSection {
                    ForEach(connection.offline.entries, id: \.key) { entry in
                        let chosen = marks && selection == entry.key
                        PlainRow(entry.title, isBold: chosen)
                            .accessibilityAddTraits(.isButton).itemRow(entry.key, selected: chosen)
                    }
                } header: {
                    SectionTitle("离线可读")
                }
            }
            if !local.isEmpty {
                TitledSection {
                    ForEach(local, id: \.key) { item in
                        line(item, isUnderDay: false)
                    }
                } header: {
                    SectionTitle(connection.sync.isOn ? "刚在这台设备上加入" : "只在这台设备上")
                }
            }
        }
        .modifier(RowQuestions(connection: connection, work: work, items: open + noted + local))
        .task(id: Counted(stamp: connection.store.stamp, rows: list.items.count, folded: connection.folded.names)) {
            guard connection.isLocal, !connection.folded.names.isEmpty, let subscriptions = session.subscriptions else { return }
            // Every letter of a note counts as a change.
            if !subscriptions.tallies.isEmpty, (try? await Task.sleep(for: .milliseconds(500))) == nil { return }
            await subscriptions.count()
        }
        .sheet(item: $status) { StatusSheet(page: $0) }
        .sheet(isPresented: $adding) { AddView(connection: connection, writes: isNotes) }
        .pageList()
        .overlay { if list.loading, !list.loaded { ProgressView("正在读取…") } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in midnights += 1 }
        .onChange(of: list.query) { hides = false }
        .onChange(of: list.filter) { hides = false }
        .onChange(of: selection) {
            // Also a page that was open before goes where the words stand.
            if let key = $1 { seek(key) }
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

    private func days(of items: [ShelfItem]) -> [ShelfDays] { _ = midnights; return list.hasDays && connection.hasFilters ? ShelfDays.of(items, moment: list.moment) : [] }

    /// Without those under a closed day. Nobody chooses them, and none of them may stand for a folded source.
    private func open(_ items: [ShelfItem], _ days: [ShelfDays]) -> [ShelfItem] {
        days.isEmpty || list.closed.isEmpty ? items : days.filter { !list.closed.contains($0.id) }.flatMap(\.items)
    }

    /// Reads the next page, and notes when nobody can see anything of it.
    private func loadMore() async {
        func count() -> Int {
            let shown = shown, open = open(shown, days(of: shown))
            return folds ? connection.folded.fold(open).count : open.count
        }
        let before = count(), rows = list.items.count
        await list.loadMore()
        hides = list.items.count > rows && count() == before
    }

    /// Found only in the notes of this phone.
    private var noted: [ShelfItem] {
        guard !list.noted.isEmpty else { return [] }
        let listed = Set(list.items.map(\.key))
        return list.noted.filter { !listed.contains($0.key) }.map(connection.merged)
    }

    private struct Counted: Equatable {
        let stamp, rows: Int
        let folded: Set<String>
    }

    @ViewBuilder private func line(_ item: ShelfItem, isUnderDay: Bool, isLast: Bool = false) -> some View {
        if folds, connection.folded.holds(item) { FoldedRow(connection: connection, item: item, isLast: isLast) } else {
            let row = ItemRow(item: item, style: !connection.hasFilters ? .plain : list.onlyToday ? .today : list.base.category.isEmpty ? .mixed : .shelf, selected: chosen(item),
                              order: list.order, isUnderDay: isUnderDay, words: list.query.isEmpty ? nil : SearchWords(list.query), hit: list.hits[item.key])
            if let picked = work.picked {
                let isPicked = picked.contains(item.key)
                Button { work.toggle(item.key) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").imageScale(.large)
                            .foregroundStyle(Color.tone(isPicked ? .accent : .muted)).accessibilityHidden(true)
                        row
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(isPicked ? .isSelected : [])
                .linedRow(isLast: isLast)
            } else if chosen(item), !list.query.isEmpty {
                // It is open already, so choosing it again changes nothing but the place in it.
                Button { seek(item.key) } label: { row.contentShape(.rect) }.buttonStyle(.plain)
                    .itemRow(item.key, selected: true, isLast: isLast).modifier(ItemActions(connection: connection, item: item, work: work))
            } else {
                row.itemRow(item.key, selected: chosen(item), isLast: isLast).modifier(ItemActions(connection: connection, item: item, work: work))
            }
        }
    }

    private func seek(_ key: ShelfItem.Key) {
        if !list.query.isEmpty { connection.page(key)?.seek(list.query, list.hits[key]) }
    }

    /// Asks for the next page once it comes on the screen. Under a closed day or a folded source that would go on to the end by itself.
    @ViewBuilder private func following(isClosed: Bool) -> some View {
        if list.hasMore, list.problem == nil {
            if isClosed || hides { Button("再往前看") { Task { await loadMore() } }.buttonStyle(RoomyButton()).disabled(list.loading).plainRow() } else {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .plainRow()
                    .id(list.items.count)
                    .onAppear { Task { await loadMore() } }
            }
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

    /// The day, what a search found, or how much stands here.
    private var headline: String {
        if list.onlyToday { return Date().formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh-Hans"))) }
        if !list.query.isEmpty { return "「\(list.query)」找到 \(list.items.count + noted.count + list.unlisted) \(list.searching || list.hasMore || list.isCut ? "篇以上" : "篇")" }
        return connection.count(of: list.filter).map { "\($0.formatted()) 篇" } ?? (list.loaded && !list.hasMore ? "\(list.items.count) 篇" : list.items.isEmpty ? "" : "\(list.items.count) 篇以上")
    }

    private var sortMenu: some View {
        Menu { sorting } label: {
            HStack(spacing: 4) { Text(order.title); Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true) }
                .fontWeight(.semibold).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel("排序：\(order.title)")
    }

    @ViewBuilder private var header: some View {
        Group {
            if isPhone {
                let words = headline, hasPlaces = PlaceMenu.isChoice(connection, session), sorts = !list.onlyToday && connection.isLocal && list.query.isEmpty
                // Large words need a line of their own each.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { Text(words); Spacer(minLength: 0); if hasPlaces { PlaceMenu(connection: connection) }; if sorts { sortMenu } }
                    VStack(alignment: .leading, spacing: 0) { Text(words); if hasPlaces { PlaceMenu(connection: connection) }; if sorts { sortMenu } }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .lettered(.status)
            } else {
                HStack {
                    PlaceMenu(connection: connection)
                    Spacer()
                    if list.onlyToday || !list.query.isEmpty { Text(headline) }
                }
                .font(.meta)
            }
        }
        .foregroundStyle(Color.tone(.muted))
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: isPhone ? 3 : 6, leading: 21, bottom: isPhone ? 0 : 6, trailing: 21))
    }

    @ViewBuilder private var empty: some View {
        if list.onlyToday, !list.filter.category.isEmpty {
            Note(text: "最近一周还没有「\(list.filter.category)」。")
        } else if list.onlyToday {
            Note(text: "最近一周还没有更新的资料。", action: ("看全部资料", { (place.tab, place.base) = (.shelf, ShelfFilter()) }))
        } else if list.query.isEmpty, list.filter != ShelfFilter() {
            Note(text: "这里还没有资料。", action: list.filter == list.base ? nil : ("取消筛选", { Task { await list.choose(list.base) } }))
        } else if list.query.isEmpty {
            Note(text: connection.isLocal ? "还没有资料。在「今天」点＋，或在其他 App 里点「分享」，选「收录到 Spark」。" : "这个空间里还没有资料。收录或整理后，会显示在这里。")
        } else {
            Note(text: "没有找到「\(list.query)」。" + (list.filter == ShelfFilter()
                ? "搜索范围是" + (connection.isLocal ? "这台设备上的标题、正文、笔记、划线和文字记录。" : "你在 \(connection.title) 上有权限阅读的标题和正文，以及这台设备上的笔记。") : "现在只搜索筛选出的资料。"))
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
            await loadMore()
        } else {
            await list.reload(query: list.onlyToday ? nil : place.search.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

/// Names the place that is shown and leads to the other one.
struct PlaceMenu: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session

    static func isChoice(_ connection: Connection, _ session: MobileSession) -> Bool { session.hasLibrary && (!connection.isLocal || session.connection != nil) }

    var body: some View {
        if Self.isChoice(connection, session) {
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

    /// Like `itemRow`, for a row that is a button of its own.
    func linedRow(top: CGFloat = 13, bottom: CGFloat = 14, isLast: Bool = false) -> some View {
        selectionDisabled().listRowBackground(RowBackground(selected: false, isLast: isLast)).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: top, leading: 21, bottom: bottom, trailing: 21))
    }

    func itemRow(_ key: some Hashable, selected: Bool, top: CGFloat = 13, bottom: CGFloat = 14, isLast: Bool = false) -> some View {
        tag(key)
            .listRowBackground(RowBackground(selected: selected, isLast: isLast)).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: top, leading: 21, bottom: bottom, trailing: 21))
    }
}

/// With the line below the row. That of the system is thinner than the design wants.
struct RowBackground: View {
    let selected: Bool
    /// The title of the next section needs no line above it.
    var isLast = false

    var body: some View {
        Color.tone(.paper)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 4).fill(Color.chosen)
                        .overlay(alignment: .leading) { Color.tone(.signal).frame(width: 3).padding(.vertical, 12) }
                        .padding(.horizontal, 9)
                }
            }
            .overlay(alignment: .bottom) { if !isLast { Color.tone(.rule).frame(height: 1).padding(.horizontal, 21) } }
    }
}

/// An article in a list: its title, what it says, and at the end where it comes from and when.
struct ItemRow: View {
    /// `today` leaves out what the article says. `mixed` and `today` name the category, because all of them stand together.
    enum Style { case plain, today, shelf, mixed }

    let item: ShelfItem
    let style: Style
    let selected: Bool
    var order = ShelfOrder.newest
    /// Its day stands above it already.
    var isUnderDay = false
    /// The words of the search, and where they stand.
    var words: SearchWords?
    var hit: ShelfHit?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(marked(item.title)).lettered(item.read == true ? .readTitle : .title).fontWeight(selected ? .bold : nil)
                .foregroundStyle(Color.tone(item.read == true ? .muted : .ink))
            if let hit {
                Text(AttributedString(hit.place.label) + marked(hit.excerpt)).lettered(.summary).foregroundStyle(Color.tone(.ink)).lineLimit(3).padding(.top, 3)
            } else if style == .shelf || style == .mixed, let summary = item.summary, !summary.isEmpty {
                Text(verbatim: summary).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(2).padding(.top, 3)
            }
            RowFacts(origin, date).padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        // The weight of the title alone says nothing to a listener.
        .accessibilityValue(item.read.map { $0 ? "已读" : "未读" } ?? "")
        .accessibilityAddTraits(.isButton)
    }

    private func marked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for range in words?.ranges(in: text) ?? [] {
            if let range = Range(range, in: result) { result[range].backgroundColor = Color.tone(.hit) }
        }
        return result
    }

    private var origin: String {
        if style == .plain { return item.kind == .job ? "节目" : "文章" }
        let people = [item.source, item.author == item.source ? nil : item.author].compactMap { $0 }
        return ((style == .shelf && hit == nil ? [] : [item.categoryTitle]) + people).filter { !$0.isEmpty }.joined(separator: "，")
    }

    private var date: String {
        if order == .published, let published = item.published { return "发布于 " + day(Date(timeIntervalSince1970: Double(published))) }
        return day(Date(timeIntervalSince1970: Double(item.updated)))
    }

    private func day(_ date: Date) -> String {
        let calendar = Calendar.current
        // A time that a source wrote may be of another zone, or none at all.
        if order != .published, isUnderDay, date >= calendar.startOfDay(for: calendar.date(byAdding: .day, value: -6, to: .now) ?? .now) { return date.formatted(.dateTime.hour().minute()) }
        if calendar.isDateInToday(date) { return order == .published ? "今天" : date.formatted(.dateTime.hour().minute()) }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let sameYear = calendar.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.month().day() : .dateTime.year().month().day())
    }
}

/// The last line of a row: where it comes from, and when.
struct RowFacts: View {
    let origin, date: String
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ origin: String, _ date: String = "") { (self.origin, self.date) = (origin, date) }

    var body: some View {
        // Large words need the whole width.
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 7))
        layout {
            if !origin.isEmpty { Text(verbatim: origin).lineLimit(textSize.isAccessibilitySize ? 2 : 1) }
            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
            if !date.isEmpty { Text(date).monospacedDigit().lineLimit(1).layoutPriority(1) }
        }
        .lettered(.meta).foregroundStyle(Color.tone(.muted))
    }
}

/// A title with one line below it, in the lists of anything else than articles.
struct PlainRow: View {
    let title, detail: String
    /// Something that needs attention is brown.
    let tone: Tone
    let isBold: Bool

    init(_ title: String, _ detail: String = "", tone: Tone = .muted, isBold: Bool = false) { (self.title, self.detail, self.tone, self.isBold) = (title, detail, tone, isBold) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title).lettered(.title).fontWeight(isBold ? .bold : nil).foregroundStyle(Color.tone(.ink))
            // A reason may be long, so it is never cut.
            if !detail.isEmpty { Text(simplified: detail).lettered(.meta).foregroundStyle(Color.tone(tone)).padding(.top, 6) }
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

extension ShelfHit.Place {
    /// What the words belong to, when that is not the text.
    var label: String {
        switch self {
        case .body: ""
        case .note: "笔记："
        case .quote: "划线："
        case .reflection: "读后感："
        case .transcript: "文字记录："
        case .tag: "标签："
        }
    }
}

extension ShelfOrder {
    var title: String {
        switch self {
        case .newest: "新的在前"
        case .oldest: "旧的在前"
        case .published: "按发表时间"
        case .name: "按名称"
        }
    }
}

extension ShelfItem {
    var categoryTitle: String { category.flatMap { $0.isEmpty ? nil : $0 } ?? "未分类" }
}
