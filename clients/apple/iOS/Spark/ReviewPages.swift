import SparkCore
import SparkMobile
import SwiftUI

/// The pages that stand beside each other under 「复盘」. The first needs a service, the others the library of this phone.
@MainActor private func besides(_ session: MobileSession) -> [(title: String, value: ReviewChoice)] {
    (session.connection?.research == nil ? [] : [("研究项目", .research)]) + (session.episodes == nil || session.current?.isLocal != true ? [] : [("读书笔记", .notes), ("复盘报告", .reports), ("主题", .topics)])
}

extension View {
    /// The top of such a page: all of them side by side, and the search of this one, unless the page has its own.
    func besidePages(_ current: ReviewChoice, search: String = "", action: (() -> Void)? = nil) -> some View { modifier(BesidePages(current: current, search: search, action: action)) }
}

private struct BesidePages: ViewModifier {
    let current: ReviewChoice
    let search: String
    let action: (() -> Void)?
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session

    func body(content: Content) -> some View {
        let all = besides(session)
        // The reports left and the notes right, like the two cards of 「复盘」 that lead here.
        let two = [ReviewChoice.reports, .notes]
        // Each row leads only to pages that show the same row, so nothing disappears under a tap.
        let pages = two.contains(current) ? two.compactMap { value in all.first { $0.value == value } } : all.filter { !two.contains($0.value) }
        content
            .navigationTitle(pages.first { $0.value == current }?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Siblings(pages: pages, current: current) { place.review = $0 } }
                if let action { ToolbarItem(placement: .topBarTrailing) { Button(search, image: .search, action: action).tint(Color.tone(.ink)) } }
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
private extension Connection {
    func page(of quote: LookBack.Quote, seeking: Bool = true) -> ReaderPage {
        let page = page(quote.article) ?? page(kind: quote.article.kind, id: quote.article.id, title: quote.title, updated: 0)
        if seeking { page.seek(quote.words, ShelfHit(id: quote.article.id, place: .quote, excerpt: quote.words, mark: quote.mark)) }
        return page
    }
}

/// Words that act as a button of their own, on the ground of a chosen one.
private struct PillButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.callout.weight(.semibold)).foregroundStyle(Color.tone(.accent)).padding(.horizontal, 16)
            .frame(minHeight: 44).background(Color.chosen, in: Capsule()).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The research and, at the bottom, the reports and the notes. Without a connected service the note written last stands on the blue,
/// with the reports of the last days below the two cards.
struct ReviewOverview: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.isPhone) private var isPhone
    /// The note written last. Nil too before the notes were read, which `counted` tells.
    @State private var said: LookBack.Quote?
    @State private var counted = false

    var body: some View {
        Group {
            if let research = session.connection?.research {
                List {
                    ResearchTop.row(research) { find }
                    ResearchFront(research: research, asks: session.episodes != nil, articles: connection.count(of: ShelfFilter()))
                    cards
                }
                .pageList()
                .refreshable { await research.load(); await research.loadFront() }
                .bluePage("复盘", buttons: { if !isPhone { find } }) { if !place.showsColumn { ToolbarItem(placement: .topBarTrailing) { find } } }
            } else {
                List {
                    BlueTop("复盘", buttons: { find }, lines: { EmptyView() }) { NoteTop(said: said, counted: counted) { place.review = .notes } }
                    // A service without research still answers to questions about the library.
                    if session.connection != nil, session.episodes != nil { ask.plainRow() }
                    cards
                    lately
                }
                .pageList()
                .bluePage("复盘", buttons: { if !isPhone { find } }) { if !place.showsColumn { ToolbarItem(placement: .topBarTrailing) { find } } }
            }
        }
        // Counted again whenever something was marked, read or tagged.
        .task(id: connection.stamp) {
            // Not with every letter of a note.
            if counted, (try? await Task.sleep(for: .milliseconds(500))) == nil { return }
            await connection.facets.load()
            // Its own page reads on where it stands, so it is not begun again beside it.
            if place.review != .reports { await connection.reports.reload() }
            guard let all = await connection.articleNotes(), !Task.isCancelled else { return }
            (said, counted) = (all.lastSaid, true)
        }
    }

    private var find: some View { Button("搜索", image: .search) { place.search(ShelfFilter(), isPhone: width == .compact) } }

    private var cards: some View { ReviewCards(connection: connection) { place.review = $0 }.listRowInsets(EdgeInsets(top: 14, leading: 21, bottom: 0, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround()) }

    /// The three newest reports in one card, with the way to another.
    @ViewBuilder private var lately: some View {
        let reports = Array(connection.reports.items.prefix(3)), writes = session.episodes != nil && session.current?.isLocal == true
        if !reports.isEmpty || writes {
            TitledSection {
                ForEach(reports, id: \.key) { item in
                    Button { place.review = .report(item.key) } label: {
                        HStack(spacing: 12) {
                            Text(simplified: item.title).lettered(.reportName).foregroundStyle(Color.tone(.ink)).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(Date(timeIntervalSince1970: Double(item.updated)).listWords).lettered(.status).foregroundStyle(Color.tone(.muted)).monospacedDigit()
                        }
                        .frame(minHeight: 48).padding(.top, item.key == reports.first?.key ? 4 : 0).contentShape(.rect)
                    }
                    .buttonStyle(.plain).selectionDisabled()
                    .cardRow(isFirst: item.key == reports.first?.key, isLast: !writes && item.key == reports.last?.key, radius: 20, inner: 18)
                }
                if writes {
                    Button { place.review = .reports } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus").accessibilityHidden(true)
                            Text("生成报告")
                            Spacer(minLength: 0)
                        }
                        .lettered(.reportName).foregroundStyle(Color.tone(.accent)).frame(minHeight: 52).contentShape(.rect)
                    }
                    .buttonStyle(.plain).selectionDisabled()
                    .cardRow(isFirst: reports.isEmpty, isLast: true, radius: 20, inner: 18)
                }
            } header: {
                SectionTitle("最近的报告").padding(.bottom, 12)
            }
        }
    }

    private var ask: some View {
        Button { place.review = .discussion } label: {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left").accessibilityHidden(true)
                Text("提问")
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.tone(.muted)).padding(.horizontal, 16).frame(minHeight: 46)
            .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 23)).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityHint("向整个资料库提问，回答注明出处")
    }
}

/// What the blue top of 「复盘」 says without a service: the note written last, the words it is about, and the article.
private struct NoteTop: View {
    let said: LookBack.Quote?
    let counted: Bool
    let open: () -> Void
    @Environment(\.isPhone) private var isPhone
    @ScaledMetric(relativeTo: .body) private var quote: CGFloat = 17

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                if let said {
                    Text("最近的批注").lettered(.title).layoutPriority(2)
                    Text(simplified: said.note.replacing("\n", with: " ")).lettered(.headline).lineLimit(3).minimumScaleFactor(0.7).layoutPriority(2).padding(.top, 8)
                    Text(simplified: said.words.replacing("\n", with: " ")).font(.passage(quote)).lineSpacing(5).foregroundStyle(Color.onBlueFaint).lineLimit(3).layoutPriority(1).padding(.top, 10)
                    Spacer(minLength: 8)
                    Text(simplified: said.title).lettered(.meta).foregroundStyle(Color.onBlueFaint).lineLimit(1).layoutPriority(2)
                } else if counted {
                    Text("写下批注，在这里回顾").lettered(.headline).lineLimit(3).minimumScaleFactor(0.7)
                }
            }
            .multilineTextAlignment(.leading).padding(.top, isPhone ? 12 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(Color.onBlue)
        // The height of the top follows the letters only so far.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .combine).accessibilityHint("打开读书笔记")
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
                    Text("近 7 天，\(quotes.count.words) 处划线").lettered(.status).foregroundStyle(Color.tone(.muted))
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
                        Text(verbatim: "\(marks.count.words) 处划线，\(marks[0].created.dayWords)").lettered(.meta).foregroundStyle(Color.tone(.muted))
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

/// Every article with highlights, notes or thoughts.
struct NotedPage: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(\.horizontalSizeClass) private var width
    @State private var onlyRemarked = false
    @State private var back: LookBack?
    @State private var opened: ReaderPage?
    @State private var work = RowWork()
    @State private var shown: UUID?
    @State private var noting: Noting?
    @State private var marking = Marking()

    private struct Noting: Identifiable {
        let page: ReaderPage
        let id: UUID
    }

    var body: some View {
        let list = connection.list(ShelfFilter(list: .notes))
        let rows = list.items.map { connection.merged($0) }.map { ($0, connection.jottings($0)) }.filter { !onlyRemarked || $0.1.hasWords }
        List {
            if let back, !back.quotes.isEmpty { quote(back.quotes) }
            head.plainRow()
            if let problem = list.problem { Note(text: problem, action: ("重试", { Task { await list.reload() } })).plainRow() }
            ForEach(rows, id: \.0.key) { item, jottings in
                Button { opened = connection.page(item) } label: {
                    ItemRow(item: item, style: .shelf, selected: false, about: jottings.description)
                }
                .buttonStyle(.plain).linedRow(isLast: item.key == rows.last?.0.key && !list.hasMore)
                .modifier(ItemActions(connection: connection, item: item, work: work, choosesMany: false))
            }
            if list.hasMore, list.problem == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.plainRow().id(list.items.count).onAppear { Task { await list.loadMore() } }
            }
            if list.loaded, rows.isEmpty, !list.hasMore { Note(text: onlyRemarked ? "暂无批注。" : "暂无笔记。阅读时选中文字，可以划线和写批注。").plainRow() }
        }
        .pageList().centred().solidTop()
        .modifier(RowQuestions(connection: connection, work: work, items: list.items))
        .besidePages(.notes, search: "搜索读书笔记") { place.search(ShelfFilter(list: .notes), isPhone: width == .compact) }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .sheet(item: $noting) { NoteEditor(page: $0.page, id: $0.id, made: [], marking: marking, removable: false) }
        .task(id: connection.stamp) {
            // Not with every letter of a note.
            if list.loaded { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            await list.reload()
            await connection.facets.load()
            if let new = await connection.lookBack() { back = new }
        }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(onlyRemarked ? "有批注的文章" : "有划线的文章")
            HStack(spacing: 18) {
                Group {
                    if let count = connection.count(of: ShelfFilter(list: .notes)), let back { Text("\(count.words) 篇，\(back.marks.words) 处划线") } else { Text(" ") }
                }
                .lettered(.status).foregroundStyle(Color.tone(.muted))
                Spacer(minLength: 0)
                choice("全部", false)
                choice("有批注", true)
            }
        }
    }

    /// An earlier highlight, to come across again.
    @ViewBuilder private func quote(_ all: [LookBack.Quote]) -> some View {
        let at = all.firstIndex { $0.mark == shown } ?? 0, one = all[at]
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("往期划线")
            QuoteRecord(words: one.words, note: one.note) { opened = connection.page(of: one) }.id(one.mark).accessibilityHint("打开这一处")
            Text(verbatim: "\(one.title)，\(one.created.dayWords)").lettered(.meta).foregroundStyle(Color.tone(.muted))
            HStack(spacing: 10) {
                Button(one.note.isEmpty ? "写批注" : "改批注") { noting = Noting(page: connection.page(of: one, seeking: false), id: one.mark) }
                if all.count > 1 { Button("换一条") { shown = all[(at + 1) % all.count].mark } }
            }
            .buttonStyle(PillButton())
        }
        .plainRow()
    }

    private func choice(_ title: String, _ remarked: Bool) -> some View {
        Button(title) { onlyRemarked = remarked }
            .buttonStyle(.plain).lettered(.status).fontWeight(onlyRemarked == remarked ? .semibold : .regular)
            .foregroundStyle(Color.tone(onlyRemarked == remarked ? .accent : .muted))
            .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            .accessibilityAddTraits(onlyRemarked == remarked ? .isSelected : [])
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
    @Environment(\.dynamicTypeSize) private var textSize

    /// Where discussions were synced from a Mac.
    private var service: Connection? { session.connection.flatMap { $0.hasReviews ? $0 : nil } }

    /// Reports of this phone that are not there yet.
    private var writing: [Episodes.Job] { episodes.jobs.filter { $0.isReview && $0.state != .done } }

    var body: some View {
        let reports = connection.reports, sessions = service?.sessions, talks = sessions?.value ?? []
        List {
            ways.plainRow()
            if let halt = episodes.halt, !writing.isEmpty { Note(text: halt, action: ("继续", episodes.goOn)).plainRow() }
            if !writing.isEmpty {
                TitledSection { ForEach(writing) { ReviewJobRow(job: $0, episodes: episodes).plainRow() } } header: { SectionTitle(writing.contains(where: \.isOpen) ? "正在写" : "没有写成") }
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
                SectionTitle("历史报告", detail: connection.count(of: ShelfFilter(category: "报告")).map { "\($0.words) 篇" } ?? "")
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
                    HStack(spacing: 9) {
                        Image(systemName: one.icon).font(.system(size: 17)).foregroundStyle(Color.tone(.accent)).frame(width: 24).accessibilityHidden(true)
                        Text(one.name).lettered(.shelf).foregroundStyle(Color.tone(.ink))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 13).frame(minHeight: 52)
                    .background(Color.tone(.soft), in: .rect(cornerRadius: 14)).contentShape(.rect)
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
