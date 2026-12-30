import SparkCore
import SparkMobile
import SwiftUI

extension View {
    /// The top of such a page: its title, or for the notes and the reports both side by side, and the search of this one, unless
    /// the page has its own.
    func besidePages(_ current: ReviewChoice, search: String = "", action: (() -> Void)? = nil) -> some View { modifier(BesidePages(current: current, search: search, action: action)) }
}

private struct BesidePages: ViewModifier {
    let current: ReviewChoice
    let search: String
    let action: (() -> Void)?
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.isPhone) private var isPhone

    func body(content: Content) -> some View {
        // On an open Duo the bar at the side has one search already, which searches what this page lists.
        let isSearchAside = !isPhone && UIDevice.current.userInterfaceIdiom != .pad && place.showsColumn
        // The notes left and the reports right, like the two buttons of 「复盘」 that lead here, and like the Mac. Both need
        // the library of this phone. The research stands alone, under its title.
        let pages: [(title: String, value: ReviewChoice)] = current == .research || session.episodes == nil || session.current?.isLocal != true ? [] : [("读书笔记", .notes), ("复盘报告", .reports)]
        let title = current == .research ? "研究项目" : current == .notes ? "读书笔记" : "复盘报告"
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if pages.isEmpty { SmallTitle(title: title) } else {
                    ToolbarItem(placement: .principal) { Siblings(pages: pages, current: current) { place.review = $0 } }
                }
                if let action, !isSearchAside { ToolbarItem(placement: .topBarTrailing) { Button(search, image: .search, action: action).tint(Color.tone(.ink)) } }
            }
            .subPage()
    }
}

extension View {
    /// A pushed page with its own field or end at the bottom: the bar of the tabs stays away from it.
    func countsAsReading() -> some View { modifier(CountedReading()) }
}

private struct CountedReading: ViewModifier {
    @Environment(Place.self) private var place

    func body(content: Content) -> some View {
        content.onAppear { place.readers += 1 }.onDisappear { place.readers -= 1 }
    }
}

/// An earlier highlight, or one of the topic of the week, with the way to where it stands.
extension Connection {
    func page(of quote: LookBack.Quote, seeking: Bool = true) -> ReaderPage {
        let page = page(quote.article) ?? page(kind: quote.article.kind, id: quote.article.id, title: quote.title, updated: 0)
        if seeking { page.seek(quote.words, ShelfHit(id: quote.article.id, place: .quote, excerpt: quote.words, mark: quote.mark)) }
        return page
    }
}

/// The research and, at the bottom, the reports and the notes. Without a service that can do research the blue leads to where
/// one is connected, and the card of the research says what it takes.
struct ReviewOverview: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.isPhone) private var isPhone
    @State private var connects = false
    @State private var studyOpen = false

    var body: some View {
        let research = session.research, lack = NoResearchData.now(session)
        List {
            if let research {
                ResearchTop.row(research, asks: session.episodes != nil, articles: connection.count(of: ShelfFilter())) { find }
            } else if let lack {
                // A service without research still answers to questions about the library.
                NoResearchRow(lack: lack, asks: lack == .notSupported && session.episodes != nil, connect: { connects = true }, buttons: find)
            }
            if connection.isLocal, session.current === connection, let episodes = session.episodes {
                Button { studyOpen = true } label: {
                    HStack {
                        Label("研究主题", systemImage: "doc.text.magnifyingglass")
                        Spacer()
                        if let run = episodes.study, run.archiveID == nil {
                            Text(run.running ? (run.stream?.draft == nil ? "研究中" : "初稿可读") : "已暂停").font(.meta)
                        }
                        Image(systemName: "chevron.right").font(.caption)
                    }.frame(minHeight: 44).contentShape(.rect)
                }.buttonStyle(.plain).listRowBackground(PageRowGround())
            }
            ReviewDoors(connection: connection) { place.review = $0 }.listRowInsets(EdgeInsets(top: isPhone ? 16 : 8, leading: 21, bottom: 0, trailing: 21))
                .listRowSeparator(.hidden).listRowBackground(PageRowGround())
            if let research {
                ResearchFront(research: research)
            } else if let lack {
                RecentCard(title: "最近的研究") {
                    RecentNone(words: lack.words)
                    // What the phone follows by itself is on that page.
                    AllRow(title: "全部研究项目", count: nil) { place.study() }
                }
            }
            reportsCard
        }
        .pageList()
        .refreshable { await research?.load(); await research?.loadFront() }
        .bluePage("复盘", buttons: { if !isPhone { find } }) { if !place.showsColumn { ToolbarItem(placement: .topBarTrailing) { find.tint(Color.tone(.ink)) } } }
        .sheet(isPresented: $studyOpen) {
            if connection.isLocal, session.current === connection, let episodes = session.episodes {
                BrainStudyView(episodes: episodes).id(ObjectIdentifier(episodes))
            }
        }
        .sheet(isPresented: $connects) { AddServiceView().environment(session) }
        // Counted again whenever something was marked, read or tagged.
        .task(id: connection.stamp) {
            await connection.facets.load()
            // Its own page reads on where it stands, so it is not begun again beside it.
            if place.review != .reports { await connection.reports.reload() }
        }
    }

    private var find: some View { Button("搜索", image: .search) { place.search(ShelfFilter(), isPhone: width == .compact) } }

    /// The two newest reports and the way to all, below the research.
    private var reportsCard: some View {
        let reports = Array(connection.reports.items.prefix(2)), writes = session.episodes != nil && session.current?.isLocal == true
        return RecentCard(title: "最近的报告", add: writes ? ("生成报告", { place.review = .reports }) : nil) {
            ForEach(reports, id: \.key) { item in
                RecentRow { place.review = .report(item.key) } words: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(simplified: item.title).lettered(.tag).fontWeight(.semibold).foregroundStyle(Color.tone(.ink)).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(Date(timeIntervalSince1970: Double(item.updated)).listWords).lettered(.tally).foregroundStyle(Color.tone(.muted)).monospacedDigit().lineLimit(1).fixedSize()
                    }
                }
            }
            if reports.isEmpty { RecentNone(words: "还没有报告") } else {
                AllRow(title: "全部复盘报告", count: connection.count(of: ShelfFilter(category: "报告"))) { place.review = .reports }
            }
        }
    }
}

/// The highlights about the topic of the week.
struct WeekMarksPage: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @State private var back: LookBack?
    @State private var opened: ReaderPage?

    var body: some View {
        let quotes = back?.top?.quotes ?? []
        // By article, in the order of the newest mark of each.
        let articles = quotes.reduce(into: [ShelfItem.Key]()) { if !$0.contains($1.article) { $0.append($1.article) } }
        List {
            if back != nil {
                HStack {
                    Text("近7天，\(quotes.count.words)处划线").lettered(.status).foregroundStyle(Color.tone(.muted))
                    Spacer(minLength: 0)
                    Button("全部文章") { place.review = .notes }.buttonStyle(RoomyButton()).font(.callout.weight(.semibold))
                }
                .linedRow()
            }
            ForEach(articles, id: \.self) { article in
                let marks = quotes.filter { $0.article == article }
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: marks[0].title).lettered(.title).foregroundStyle(Color.tone(.ink))
                        Text(verbatim: "\(marks.count.words)处划线，\(marks[0].created.dayWords)").lettered(.meta).foregroundStyle(Color.tone(.muted))
                    }
                    ForEach(marks) { quote in
                        QuoteRecord(words: quote.words, note: quote.note) { opened = connection.page(of: quote) }
                    }
                }
                .linedRow(top: 20, bottom: 20, isLast: article == articles.last)
            }
        }
        .pageList().centred().solidTop()
        .smallTitle(back?.top?.name ?? "划线")
        .subPage()
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .task(id: connection.stamp) { if let new = await connection.lookBack() { back = new } }
    }
}

/// The four ways to a report, those that are being written, and those that are there, with the discussions that were synced.
struct ReportsPage: View {
    let connection: Connection
    let episodes: Episodes
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.horizontalSizeClass) private var width
    @State private var kind: Review.Kind?
    @State private var work = RowWork()
    @State private var opened: ReaderPage?
    @State private var talk: String?
    /// What Spark 1.0 wrote about one theme of several episodes. It stays with its programme, and is listed here as well.
    @State private var roundups = [(talk: Talk, show: String)]()
    @State private var allRoundups = false
    @Environment(\.dynamicTypeSize) private var textSize

    /// Where discussions were synced from a Mac.
    private var service: Connection? { session.connection.flatMap { $0.hasReviews ? $0 : nil } }

    /// Reports of this phone that are not there yet.
    private var writing: [Episodes.Job] { episodes.jobs.filter { $0.isReview && $0.state != .done } }

    var body: some View {
        let reports = connection.reports, sessions = service?.sessions, talks = sessions?.value ?? []
        List {
            ways.listRowInsets(EdgeInsets(top: 18, leading: 21, bottom: 4, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
            if let halt = episodes.halt, !writing.isEmpty { Note(text: halt, action: ("继续", episodes.goOn)).plainRow() }
            if !writing.isEmpty {
                TitledSection { ForEach(writing) { ReviewJobRow(job: $0, episodes: episodes).plainRow() } } header: { SectionTitle(writing.contains(where: \.isOpen) ? "正在写" : "没有写成") }
            }
            if !roundups.isEmpty {
                let listed = Array(roundups.prefix(allRoundups ? roundups.count : 3))
                TitledSection {
                    ForEach(listed, id: \.talk.id) { one in
                        Button { opened = connection.page(connection.merged(one.talk.item)) } label: {
                            PlainRow(one.talk.title, one.show + "，" + Date(timeIntervalSince1970: Double(one.talk.moment)).dayWords)
                        }
                        .buttonStyle(.plain).linedRow(isLast: one.talk.id == listed.last?.talk.id && listed.count == roundups.count)
                    }
                    if listed.count < roundups.count { Button("显示全部\(roundups.count)篇") { allRoundups = true }.buttonStyle(RoomyButton()).plainRow() }
                } header: { SectionTitle("主题综述", detail: "\(roundups.count)篇") }
            }
            TitledSection {
                if let problem = reports.problem ?? sessions?.problem { Note(text: problem, action: ("重试", { Task { await load() } })).plainRow() }
                ForEach(talks) { item in
                    if let id = item.target.id {
                        Button { talk = id } label: { PlainRow(item.title, "讨论，" + Date(timeIntervalSince1970: Double(item.confirmedAt)).dayWords) }
                            .buttonStyle(.plain).linedRow(isLast: id == talks.last?.target.id && reports.items.isEmpty)
                    }
                }
                ForEach(reports.items, id: \.key) { item in
                    Button { opened = connection.page(item) } label: { ItemRow(item: item, style: .shelf, selected: false) }
                        .buttonStyle(.plain).linedRow(isLast: item.key == reports.items.last?.key && !reports.hasMore)
                        .modifier(ItemActions(connection: connection, item: item, work: work, choosesMany: false))
                }
                if reports.hasMore, reports.problem == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }.plainRow().id(reports.items.count).onAppear { Task { await reports.loadMore() } }
                }
                if reports.loaded, reports.items.isEmpty, talks.isEmpty, reports.problem == nil { Note(text: "写好的复盘会列在这里。").plainRow() }
            } header: {
                SectionTitle("历史报告", detail: (connection.count(of: ShelfFilter(category: "报告")) ?? (reports.loaded && !reports.hasMore ? reports.items.count : nil)).map { "\($0.words)篇" } ?? "")
            }
        }
        .pageList().centred().solidTop()
        .refreshable { await load() }
        .modifier(RowQuestions(connection: connection, work: work, items: reports.items))
        .besidePages(.reports, search: "搜索复盘报告") { place.search(ShelfFilter(category: "报告"), isPhone: width == .compact) }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationDestination(item: $talk) { id in
            if let service { SessionView(connection: service, id: id, review: service.review(id)).countsAsReading() }
        }
        .navigationDestination(item: $kind) { kind in
            ReviewSheet(wish: ReviewWish(kind: kind), episodes: episodes, history: reports, reader: { connection.page($0) })
        }
        .onChange(of: service?.id) { talk = nil }
        .task(id: connection.stamp) {
            guard let groups = try? await connection.gathered("播客") else { return }
            roundups = groups.flatMap { group in group.roundups.map { (talk: $0, show: group.title) } }.sorted { ($0.talk.moment, $1.talk.item.id) > ($1.talk.moment, $0.talk.item.id) }
        }
        .task(id: service?.id) {
            await connection.facets.load()
            if !reports.loaded { await reports.reload() }
            if let service, service.sessions.value == nil { await service.sessions.load() }
        }
    }

    /// The four kinds of report, two in a row.
    private var ways: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: textSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach([Review.Kind.reading, .clips, .topic, .claims], id: \.self) { one in
                Button { kind = one } label: {
                    HStack(spacing: 10) {
                        Image(systemName: one.icon).font(.system(size: 17)).foregroundStyle(Color.tone(.accent)).frame(width: 20).accessibilityHidden(true)
                        Text(one.name).lettered(.reportName).foregroundStyle(Color.tone(.ink))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 52)
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 16, style: .continuous)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityHint(one.about)
            }
        }
    }

    private func load() async {
        async let own: Void = connection.reports.reload()
        async let there: Void = service?.sessions.load() ?? ()
        _ = await (own, there)
    }
}
