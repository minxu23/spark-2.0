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
    @AppStorage("shelf.orders") private var orders = ShelfOrders()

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
        let order = list.map { orders[$0.base] } ?? .newest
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
        .task(id: Kept(list: list.map(ObjectIdentifier.init), stamp: connection.stamp)) {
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
    @Environment(\.colorScheme) private var todayScheme
    private var alignsToday: Bool { list.onlyToday && search == nil && todayScheme == .dark }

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
    @State private var adding: Adding?
    /// The last page brought only rows that a folded source or a closed day hides.
    @State private var hides = false
    /// Goes up at midnight, when the titles of the days change.
    @State private var showsSaved = false
    @State private var midnights = 0
    @State private var work = RowWork()
    /// What the person looks into from the head of 「今天」. The page stays open when its line leaves the list.
    @State private var status: StatusPage?
    /// What 「新到」 and the card at the top of 「今天」 are made of.
    /// Nil until it was read.
    @State private var news: [Arrival]?
    @State private var edition: Edition?
    @State private var asking = false
    /// A page of its own that finds things. It leads on to everything, unless it looks through everything already.
    var search: Search?
    /// Whether 「今天」 has its column, which takes the suggestions and the parts of the shelf from the list.
    private var hasColumn: Bool { list.onlyToday && search == nil && place.showsColumn }
    @AppStorage("shelf.orders") private var orders = ShelfOrders()
    /// The dates stand in the rows, so a part of the shelf has titles for them only when asked for.
    @AppStorage("shelf.days") private var hasTitles = false
    @Environment(\.isPhone) private var isPhone

    struct Search { let widen: (() -> Void)? }

    private var order: ShelfOrder { orders[list.base] }

    /// 「会议」 and 「播客」 show meetings and programmes, not their texts one by one. A search and a filter list the texts.
    private var gathered: String? {
        let part = list.base
        guard part.list == .all, part.source.isEmpty, ["会议", "播客"].contains(part.category),
              list.filter == part, list.query.isEmpty, place.search.isEmpty else { return nil }
        return part.category
    }

    /// Whether this part is one of those two, also while a search stands in its place.
    /// 「今天」 of the lists of this phone.
    private var isNews: Bool { list.onlyToday && search == nil && connection.isLocal && connection.hasFilters }

    @State private var serviceArticles = false
    private var gathers: Bool { ShelfFilter.gathered.contains(list.base.category) }

    @ViewBuilder private var part: some View {
        if let gathered, !serviceArticles {
            GatheredListing(connection: connection, list: list, category: gathered, marks: marks, selection: $selection) {
                serviceArticles = true
            }
        } else {
            rows
        }
    }

    @ViewBuilder var body: some View {
        if search != nil { rows } else if list.onlyToday {
            // Holding a row down leads to choosing several, so there is no third button.
            rows
                .environment(\.todayTextInset, alignsToday ? BlueTopMeasure.textInset : 0)
                .besideColumn { todayColumn }
                .columnButton()
                .bluePage("今天", hasColumn: true) {
                    Button("搜索", image: .search) { place.search(ShelfFilter(), isPhone: true) }
                    AddMenu(adding: $adding)
                } tools: {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("搜索", image: .search) { place.search(ShelfFilter(), isPhone: false) }.tint(Color.tone(.ink))
                    }
                    ToolbarItem(placement: .topBarTrailing) { AddMenu(adding: $adding).tint(Color.tone(.ink)) }
                }
        } else if gathers {
            // The pages of a meeting and of a programme open within this column. Without a stack of their own they would
            // make the split view of a phone update itself without end. One stack for both, so a narrowed window keeps it.
            NavigationStack {
                if isPhone {
                    onPhone
                } else if gathered != nil, !serviceArticles, !place.searching, UIDevice.current.userInterfaceIdiom == .pad {
                    // Keep one search field: the directory has its own, and the page searches articles by scope.
                    part
                        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("搜索\(title)", image: .search) { place.finding = Finding(part: list.base) }
                            }
                        }
                        .subPage()
                } else {
                    wide
                }
            }
        } else if isPhone {
            onPhone
        } else {
            wide
        }
    }

    @ViewBuilder private var onPhone: some View {
        part
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let pages = connection.siblings(of: list.base) {
                    ToolbarItem(placement: .principal) { Siblings(pages: pages.map { ($0.title, $0) }, current: list.base) { place.base = $0 } }
                } else {
                    SmallTitle(title: title)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("搜索\(title)", image: .search) { place.search(list.base, isPhone: true) }.tint(Color.tone(.ink)) }
            }
            .subPage()
    }

    @ViewBuilder private var wide: some View {
        @Bindable var place = place
        part
            .navigationTitle(title)
            // Beside the overview a large title would run under the button that shows it.
            .navigationBarTitleDisplayMode(marks ? .inline : .automatic)
            .searchable(text: $place.search, isPresented: $place.searching,
                        placement: .navigationBarDrawer(displayMode: .always), prompt: list.base == ShelfFilter() ? "搜索标题、正文和笔记" : "在「\(title)」里搜索")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .toolbar {
                if marks { SmallTitle(title: title) }
                // Meetings and programmes are sorted below their card.
                if gathered == nil || serviceArticles { ToolbarItem(placement: .topBarTrailing) { Menu("更多", systemImage: "ellipsis.circle") { arranging } } }
            }
            .subPage()
    }

    /// Everything that changes how a part of the shelf is shown.
    @ViewBuilder private var arranging: some View {
        // A service sends the newest first and knows no other way.
        if connection.isLocal {
            sorting.pickerStyle(.inline)
            Toggle("按日期分组", isOn: $hasTitles).disabled(order == .name || order == .unread)
        }
        if isPhone, connection.hasLists || !(connection.facets.value?.sources ?? []).isEmpty {
            Section { ShelfFilters(connection: connection, list: list) }
        }
        Section {
            choosing
            if !list.filter.source.isEmpty {
                let source = list.filter.source
                Toggle("在「今天」和「全部资料」里折成一行", isOn: Binding(get: { connection.foldedNames.contains(source) }, set: { on in Task { await connection.setFolded(source, on) } }))
                if connection.isLocal {
                    Button("整理没读过的…") { Task { work.wanted = await session.subscriptions?.unread(of: [source]) } }
                }
            }
        }
    }

    private var choosing: some View {
        Button("选择多篇") { work.picked = [] }.disabled(list.items.isEmpty && list.noted.isEmpty && connection.local[list.base.list]?.isEmpty != false)
    }

    private var sorting: some View {
        Picker("排序", selection: Binding(get: { order }, set: { orders[list.base] = $0 })) { ForEach(ShelfOrder.allCases, id: \.self) { Text($0.title).tag($0) } }
            // The best results of a search come first, whatever the list is sorted by.
            .disabled(!list.query.isEmpty)
    }

    private var isNotes: Bool { !list.onlyToday && list.query.isEmpty && list.filter.category == "随手记" }

    /// Where everything stands together, a folded source is one row.
    private var folds: Bool { list.query.isEmpty && work.picked == nil && (list.onlyToday || list.base == ShelfFilter()) && list.filter.source.isEmpty && list.filter.fold.isEmpty }

    /// Nothing is asked where this phone has no model.
    private var hasBox: Bool { isNews && session.episodes != nil }

    private var todayTop: some View {
        BlueTop("今天") {
            Button("搜索", image: .search) { place.search(ShelfFilter(), isPhone: true) }
            AddMenu(adding: $adding)
        } lines: {
            TopRings()
        } content: {
            TodayTopContent(status: {
                if connection.isLocal { TodayStatus(connection: connection, open: { status = $0 }, onBlue: true, hasBrief: isNews && edition?.kind == .brief) } else { header }
            }, edition: isNews ? edition : nil, isBlank: isBlank, read: { selection = $0 }, hasBox: hasBox, isPicking: work.picked != nil)
        } bar: {
            if hasBox { TodayAsk(ask: { asking = true }, isPicking: work.picked != nil) }
        }
    }

    private var rows: some View {
        // Read once, because a long list is long to go through.
        let picks = picks, chosenFirst = Set(picks.map(\.item.key)), shown = shown.filter { !chosenFirst.contains($0.key) }, days = days(of: shown), open = open(shown, days), lines = folds ? connection.fold(open) : open, local = local
        // A folded source stands under one day, and still counts under the others.
        let kept = Set(lines.map(\.key)), noted = noted
        // While several are being chosen no row may open its article.
        return List(selection: work.picked == nil ? $selection : .constant(selection)) {
            if serviceArticles && work.picked == nil {
                Button("返回最近更新", systemImage: "chevron.left") { serviceArticles = false }.plainRow()
            }
            if list.onlyToday {
                if search == nil { todayTop } else if connection.isLocal { TodayStatus(connection: connection) { status = $0 }.plainRow() } else { header.plainRow() }
                ExpiryNote()
                SyncQuestion(connection: connection.isLocal ? session.connection ?? connection : connection)
                LibrarySyncQuestion()
                if connection.isLocal { head(picks) } else if connection.hasFilters { TodaySections(connection: connection, marks: marks, selection: selection, showsBrief: !hasColumn) }
            }
            savedThere
            if isNews { arrived(picks) } else {
            TitledSection {
                if connection.hasFilters, !list.onlyToday, !isPhone { ShelfChoices(connection: connection, list: list).plainRow() }
                if isNotes { Button("写一条") { adding = .note }.buttonStyle(RoomyButton()).fontWeight(.medium).plainRow() }
                if let problem = list.problem {
                    Note(text: problem, action: ("重试", { Task { await retry() } })).plainRow()
                } else if list.onlyToday, let problem = connection.facets.problem ?? connection.reading.problem {
                    Note(text: "分类或继续阅读没有读到。\(problem)", action: ("重试", { Task { await connection.refreshToday() } })).plainRow()
                }
                if list.loaded, !isBlank, shown.isEmpty, picks.isEmpty, local.isEmpty, list.noted.isEmpty, !list.loading, !list.searching, !list.hasMore { empty.plainRow() }
                if list.searching { ProgressView(connection.guests.map { "正在搜索 \($0.name) 上的正文…" } ?? "正在查这台设备上的笔记…").frame(maxWidth: .infinity).plainRow() }
                if list.isCut { Text("只列前\(list.items.count)条，多写几个字可以缩小范围。").font(.meta).foregroundStyle(Color.tone(.muted)).plainRow() }
                if days.isEmpty {
                    ForEach(lines, id: \.key) { line($0, isUnderDay: false) }
                    following(isClosed: false)
                }
                if days.isEmpty, let widen = search?.widen, !list.loading { widening(widen) }
            } header: {
                // The first day says how new its articles are.
                if !list.onlyToday { header } else if days.isEmpty, !isBlank { SectionTitle("最新") }
            }
            ForEach(days) { day in
                let isClosed = list.closed.contains(day.id), isLast = day.id == days.last?.id
                let rows = day.items.filter { kept.contains($0.key) }
                if isClosed || !rows.isEmpty || isLast { TitledSection {
                    if !isClosed { ForEach(rows, id: \.key) { line($0, isUnderDay: true, isLast: $0.key == rows.last?.key) } }
                    if isLast { following(isClosed: isClosed) }
                } header: {
                    FoldingTitle(list.onlyToday ? day.short : day.title, detail: list.onlyToday || isLast && list.hasMore ? "" : "\(day.items.count)篇", isOpen: !isClosed) { list.closed.formSymmetricDifference([day.id]) }
                } }
            }
            }
            if !noted.isEmpty {
                TitledSection {
                    ForEach(noted, id: \.key) { line($0, isUnderDay: false, isLast: $0.key == noted.last?.key) }
                    if list.unlisted > 0 { Text("还有\(list.unlisted)篇的笔记里有这个词，没有列出。多写几个字可以缩小范围。").font(.meta).foregroundStyle(Color.tone(.muted)).plainRow() }
                } header: { SectionTitle("这台设备上的笔记里") }
            }
            if list.problem != nil, list.query.isEmpty, !connection.offline.entries.isEmpty {
                TitledSection { savedRows(connection.offline.entries) } header: { SectionTitle("离线可读") }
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
        .modifier(RowQuestions(connection: connection, work: work, items: onScreen(picks, isNews ? [newest(picks).compactMap { if case .article(let item) = $0 { item } else { nil } }, local] : [open, noted, local])))
        .task(id: News(stamp: connection.stamp, rows: list.items.count, total: connection.facets.value?.total, day: midnights, folded: connection.folding)) {
            guard isNews else { return }
            // Every letter of a note counts as a change.
            if news != nil, (try? await Task.sleep(for: .milliseconds(500))) == nil { return }
            if let new = await connection.arrivals(folding: connection.folding), let brief = await Optional(connection.edition()), !Task.isCancelled { (news, edition) = (new, brief) }
        }
        .fullScreenCover(isPresented: $asking) {
            if let episodes = session.episodes { AskCover(episodes: episodes).environment(\.tabRoom, 0) }
        }
        .task(id: Counted(stamp: connection.stamp, rows: list.items.count, folded: connection.folding)) {
            guard connection.isLocal, !connection.folding.isEmpty, let subscriptions = session.subscriptions else { return }
            // Every letter of a note counts as a change.
            if !subscriptions.tallies.isEmpty, (try? await Task.sleep(for: .milliseconds(500))) == nil { return }
            await subscriptions.count()
            await connection.countFolded()
        }
        .sheet(item: $status) { StatusSheet(page: $0) }
        .adds($adding, to: connection)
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
            if connection.isLocal { await connection.refreshGuests() }
            guard list.onlyToday else { return await refresh() }
            await connection.refreshToday()
            // Goes on by itself when the person leaves the page.
            if connection.isLocal, let subscriptions = session.subscriptions { Task { await subscriptions.check() } }
        }
    }

    private struct News: Equatable {
        let stamp, rows: Int
        let total: Int?
        let day: Int
        let folded: Folding
    }

    /// Ten lines of what came lately. A folded source stands once, and what the column beside already offers not again.
    private func newest(_ picks: [Pick]) -> [Arrival] {
        var offered = hasColumn && recommends ? Set(picks.map(\.item.key)) : []
        // Multi-select hides Continue Reading, so its items must remain selectable here.
        if work.picked == nil { offered.formUnion(connection.begun.map(\.item.key)) }
        var groups = Set<String>()
        return Array((news ?? []).compactMap { one -> Arrival? in
            guard case .article(let found) = one else { return one }
            let item = connection.merged(found)
            if offered.contains(item.key) { return nil }
            if work.picked == nil, let group = connection.foldGroup(of: item), !groups.insert(group).inserted { return nil }
            return .article(item)
        }.prefix(10))
    }

    @ViewBuilder private func arrived(_ picks: [Pick]) -> some View {
        let rows = newest(picks)
        TitledSection {
            if let problem = list.problem {
                Note(text: problem, action: ("重试", { Task { await retry() } })).plainRow()
            } else if let problem = connection.facets.problem ?? connection.reading.problem {
                Note(text: "分类或继续阅读没有读到。\(problem)", action: ("重试", { Task { await connection.refreshToday() } })).plainRow()
            }
            if news != nil, list.loaded, !isBlank, rows.isEmpty, !list.loading { empty.plainRow() }
            ForEach(rows) { one in
                switch one {
                case .article(let item): line(item, isUnderDay: false, isLast: one.id == rows.last?.id)
                case .batch(let category, let name, let count, let updated):
                    Button { place.openGathering(category, name) } label: { BatchRow(category: category, name: name, count: count, updated: updated) }
                        .buttonStyle(.plain).linedRow(isLast: one.id == rows.last?.id).disabled(work.picked != nil)
                }
            }
        } header: {
            if !isBlank { SectionTitle("新到", isFirst: connection.begun.isEmpty, action: ("全部", { place.open(ShelfFilter()) })) }
        }
    }

    private func days(of items: [ShelfItem]) -> [ShelfDays] { _ = midnights; return list.hasDays && connection.hasFilters && (list.onlyToday || hasTitles || !connection.isLocal) ? ShelfDays.of(items, moment: list.moment) : [] }

    /// Without those under a closed day. Nobody chooses them, and none of them may stand for a folded source.
    private func open(_ items: [ShelfItem], _ days: [ShelfDays]) -> [ShelfItem] {
        days.isEmpty || list.closed.isEmpty ? items : days.filter { !list.closed.contains($0.id) }.flatMap(\.items)
    }

    /// Reads the next page, and notes when nobody can see anything of it.
    private func loadMore() async {
        func count() -> Int {
            let shown = shown, open = open(shown, days(of: shown))
            return folds ? connection.fold(open).count : open.count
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
        let folded: Folding
    }

    @ViewBuilder private var savedThere: some View {
        // At the end of thousands of others nobody would find them.
        if list.query.isEmpty, list.onlyToday || list.base == ShelfFilter(), let service = connection.guests, case let saved = connection.savedOfGuests, !saved.isEmpty {
            TitledSection {
                if showsSaved { savedRows(saved) }
            } header: {
                FoldingTitle("\(service.name) 上离线可读的", detail: "\(saved.count)篇", isOpen: showsSaved) { showsSaved.toggle() }
            }
        }
    }

    /// What the service lets this phone keep for a time.
    private func savedRows(_ entries: [OfflineShelf.Entry]) -> some View {
        ForEach(entries, id: \.key) { entry in
            let key = connection.isLocal ? entry.key.away : entry.key, chosen = marks && selection == key
            PlainRow(entry.title, isBold: chosen).accessibilityAddTraits(.isButton).itemRow(key, selected: chosen, isLast: entry.key == entries.last?.key)
        }
    }

    @ViewBuilder private func line(_ item: ShelfItem, isUnderDay: Bool, isLast: Bool = false, reason: String? = nil) -> some View {
        if folds, connection.isFolded(item) { FoldedRow(connection: connection, item: item, isLast: isLast) } else {
            let actions = ItemActions(connection: connection, item: item, work: work, reason: reason)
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
                    .itemRow(item.key, selected: true, isLast: isLast).modifier(actions)
            } else {
                row.itemRow(item.key, selected: chosen(item), isLast: isLast).modifier(actions)
            }
        }
    }

    // MARK: The head of 「今天」

    /// 「推荐」 stands before the rest, which leaves these out.
    private var picks: [Pick] {
        guard list.onlyToday, connection.isLocal else { return [] }
        return (connection.picks ?? []).map { var pick = $0; pick.item = connection.merged($0.item); return pick }
    }

    /// One article may stand in several parts of the page.
    private func onScreen(_ picks: [Pick], _ parts: [[ShelfItem]]) -> [ShelfItem] {
        // On 「今天」 of this phone the recommended ones are only in the column, and what was begun is not for choosing several.
        var items = isNews ? [] : picks.map(\.item), seen = Set<ShelfItem.Key>()
        if list.onlyToday, !isNews, let resumed = connection.resumed { items.append(resumed.item) }
        if offersLater { items += laters }
        for part in parts { items += part }
        return items.filter { seen.insert($0.key).inserted }
    }

    private var recommends: Bool { !picks.isEmpty && connection.facets.value?.lists?.unread != 0 }
    private var offersLater: Bool { !recommends && !isBlank && connection.picks != nil }

    private var laters: [ShelfItem] {
        guard list.onlyToday, connection.isLocal else { return [] }
        return Array(connection.list(ShelfFilter(list: .later)).items.map(connection.merged).filter { $0.later == true }.prefix(5))
    }

    /// Nothing has been collected yet.
    private var isBlank: Bool { list.onlyToday && connection.isLocal && list.loaded && list.items.isEmpty && connection.facets.value?.total == 0 }

    private var todayColumn: some View {
        let picks = picks
        return List(selection: $selection) {
            if connection.isLocal {
                if recommends { recommended(picks) }
            } else if connection.hasFilters {
                TodaySections(connection: connection, marks: marks, selection: selection, showsResumed: false)
            }
            ShelfCategories(connection: connection)
        }
        .pageList()
    }

    private func recommended(_ picks: [Pick]) -> some View {
        let unread = connection.facets.value?.lists?.unread
        return TitledSection {
            ForEach(picks, id: \.item.key) { line($0.item, isUnderDay: false, isLast: $0.item.key == picks.last?.item.key, reason: $0.reason) }
        } header: {
            SectionTitle("推荐", action: unread ?? 0 > picks.count { $0.item.read != true } ? ("换一批", { Task { await connection.pick(others: true) } }) : nil)
        }
    }

    @ViewBuilder private func head(_ picks: [Pick]) -> some View {
        if isNews, !connection.begun.isEmpty, work.picked == nil {
            let begun = connection.begun
            TitledSection {
                ForEach(begun, id: \.item.key) { one in
                    let item = connection.merged(one.item)
                    BegunRow(item: item, part: connection.progress(of: one.item), isBold: chosen(item))
                        .itemRow(item.key, selected: chosen(item), isLast: one.item.key == begun.last?.item.key)
                        .modifier(ItemActions(connection: connection, item: item, work: work))
                }
            } header: { SectionTitle("继续阅读", isFirst: true) }
        } else if !isNews, let resumed = connection.resumed {
            TitledSection {
                ResumedRow(title: resumed.item.title, part: connection.progress(of: resumed.item) ?? 0, isBold: chosen(resumed.item))
                    .itemRow(resumed.item.key, selected: chosen(resumed.item), top: 4, bottom: 4, isLast: true)
                    .modifier(ItemActions(connection: connection, item: connection.merged(resumed.item), work: work))
            } header: { SectionTitle("继续阅读") }
        }
        // The last ones that were read give way as well.
        if recommends, !hasColumn {
            // A phone, and a window without the column, has only what is new.
            if !isNews { recommended(picks) }
        } else if isBlank {
            TitledSection {
                ForEach(Adding.first) { start in
                    if start != .feed || session.subscriptions != nil {
                        Button { adding = start } label: {
                            let symbol = Image(systemName: start.symbol).foregroundStyle(Color.tone(.accent))
                                .frame(width: BlueTopMeasure.startIcon).accessibilityHidden(true)
                            HStack(spacing: BlueTopMeasure.startGap) {
                                if !alignsToday { symbol }
                                Text(start.title).lettered(.shelf).foregroundStyle(Color.tone(.ink))
                                Spacer(minLength: 0)
                                if alignsToday { symbol } else { Chevron() }
                            }
                            .frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain).linedRow(top: 5, bottom: 5, isLast: start == Adding.first.last)
                    }
                }
            } header: { SectionTitle("开始", textInset: alignsToday ? 0 : BlueTopMeasure.startIcon + BlueTopMeasure.startGap) }
        } else if offersLater {
            // Reports and notes may still be unread, but nothing is left to recommend.
            let later = connection.list(ShelfFilter(list: .later)), items = laters
            TitledSection {
                ForEach(items, id: \.key) { line($0, isUnderDay: false, isLast: $0.key == items.last?.key) }
                if later.loaded, items.isEmpty { Text("暂无文章").lettered(.summary).foregroundStyle(Color.tone(.muted)).plainRow() }
            } header: {
                SectionTitle("稍后再读", action: ("全部", { (place.shelf, place.base, place.tab) = (nil, ShelfFilter(list: .later), .shelf) }))
            }
            .task(id: connection.stamp) {
                // Every letter of a note counts as a change.
                if later.loaded, (try? await Task.sleep(for: .milliseconds(400))) == nil { return }
                await later.reload()
            }
        }
    }

    private func widening(_ widen: @escaping () -> Void) -> some View {
        Button("搜索全部资料", action: widen).buttonStyle(RoomyButton()).plainRow()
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
        if search != nil { return "\((list.items.count + noted.count + list.unlisted).words)篇" + (list.searching || list.hasMore || list.isCut ? "以上" : "") }
        if list.onlyToday { return Date().formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh-Hans"))) }
        if !list.query.isEmpty { return "「\(list.query)」找到\(list.items.count + noted.count + list.unlisted)\(list.searching || list.hasMore || list.isCut ? "篇以上" : "篇")" }
        let unread = list.filter == list.base ? connection.unread(of: list.base) ?? 0 : 0
        return connection.count(of: list.filter).map { "\($0.words)篇" + (unread > 0 ? "，\(unread.words)篇未读" : "") } ?? (list.loaded && !list.hasMore ? "\(list.items.count)篇" : list.items.isEmpty ? "" : "\(list.items.count)篇以上")
    }

    private var sortMenu: some View {
        let words = [connection.isLocal ? order.title : "筛选", list.filter.list == .unread && list.base.list != .unread ? "未读" : nil, list.filter.source == list.base.source ? nil : list.filter.source].compactMap { $0 }.joined(separator: "，")
        return Menu { arranging } label: {
            HStack(spacing: 4) { Text(verbatim: words).lineLimit(1); Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true) }
                .fontWeight(.semibold).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel("排序和筛选：\(words)")
    }

    /// The header of 「今天」 stands on the blue top.
    private var isOnBlue: Bool { list.onlyToday && search == nil }

    @ViewBuilder private var header: some View {
        Group {
            if search != nil { SectionTitle(headline) } else if isPhone {
                let words = headline, hasPlaces = PlaceMenu.isChoice(connection, session), sorts = !list.onlyToday && list.query.isEmpty
                // Large words need a line of their own each.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { Text(words); Spacer(minLength: 0); if hasPlaces { PlaceMenu(connection: connection).tint(isOnBlue ? Color.onBlue : nil) }; if sorts { sortMenu } }
                    VStack(alignment: .leading, spacing: 0) { Text(words); if hasPlaces { PlaceMenu(connection: connection).tint(isOnBlue ? Color.onBlue : nil) }; if sorts { sortMenu } }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .lettered(.status)
            } else {
                HStack {
                    if connection.isLocal { Text(headline) } else {
                        PlaceMenu(connection: connection).tint(isOnBlue ? Color.onBlue : nil)
                        Spacer()
                        if list.onlyToday || !list.query.isEmpty { Text(headline) }
                    }
                }
                .font(.meta)
            }
        }
        .foregroundStyle(isOnBlue ? Color.onBlueFaint : Color.tone(.muted))
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: search != nil ? 16 : isPhone ? 3 : 6, leading: 21, bottom: isPhone ? 0 : 6, trailing: 21))
    }

    @ViewBuilder private var empty: some View {
        if list.onlyToday {
            Note(text: "还没有别的资料。")
        } else if list.query.isEmpty, list.filter != ShelfFilter() {
            Note(text: "这里还没有资料。", action: list.filter == list.base ? nil : ("取消筛选", { Task { await list.choose(list.base) } }))
        } else if list.query.isEmpty {
            Note(text: connection.isLocal ? "还没有资料。在「今天」点＋，或在其他 App 里点「分享」，选「Spark」。" : "这个空间里还没有资料。收录或整理后，会显示在这里。")
        } else {
            Note(text: "没有找到「\(list.query)」。" + (list.filter == ShelfFilter()
                ? "搜索范围是" + (connection.isLocal ? "标题、正文、笔记、划线和文字记录" + (connection.guests.map { "，包括 \($0.name) 上的标题和正文" } ?? "") + "。" : "你在 \(connection.title) 上有权限阅读的标题和正文，以及这台设备上的笔记。") : "现在只搜索筛选出的资料。"))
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

    /// The library of this phone also lists what the service has, so only the service alone needs a name. 「我的」 leads there and back.
    static func isChoice(_ connection: Connection, _ session: MobileSession) -> Bool { session.hasLibrary && !connection.isLocal }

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

extension EnvironmentValues {
    @Entry var todayTextInset: CGFloat = 0
}

private struct PageRowInsets: ViewModifier {
    @Environment(\.todayTextInset) private var inset
    let top, bottom: CGFloat
    func body(content: Content) -> some View {
        content.listRowInsets(EdgeInsets(top: top, leading: BlueTopMeasure.margin + inset,
                                        bottom: bottom, trailing: BlueTopMeasure.margin))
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
        listRowBackground(PageRowGround()).listRowSeparator(.hidden)
            .modifier(PageRowInsets(top: 8, bottom: 8))
    }

    /// Like `itemRow`, for a row that is a button of its own.
    func linedRow(top: CGFloat = 13, bottom: CGFloat = 14, isLast: Bool = false) -> some View {
        selectionDisabled().listRowBackground(RowBackground(selected: false, isLast: isLast)).listRowSeparator(.hidden)
            .modifier(PageRowInsets(top: top, bottom: bottom))
    }

    func itemRow(_ key: some Hashable, selected: Bool, top: CGFloat = 13, bottom: CGFloat = 14, isLast: Bool = false) -> some View {
        tag(key)
            .listRowBackground(RowBackground(selected: selected, isLast: isLast)).listRowSeparator(.hidden)
            .modifier(PageRowInsets(top: top, bottom: bottom))
    }
}

/// With the line below the row. That of the system is thinner than the design wants.
struct RowBackground: View {
    let selected: Bool
    /// The title of the next section needs no line above it.
    var isLast = false

    var body: some View {
        PageRowGround()
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.chosen)
                        .overlay(alignment: .leading) { Color.tone(.signal).frame(width: 3).padding(.vertical, 12) }
                        .padding(.horizontal, 9)
                }
            }
            .overlay(alignment: .bottom) { if !isLast { Color.tone(.rule).frame(height: 1).padding(.horizontal, 21) } }
    }
}
