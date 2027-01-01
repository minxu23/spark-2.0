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
    @Environment(\.openReview) private var open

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
            .pageMiddle {
                if pages.isEmpty { SmallTitle.words(title) } else { Siblings(pages: pages, current: current) { choice in if let open { open(choice) } else { place.review = choice } } }
            }
            .pageTools { if let action, !isSearchAside { Button(search, image: .search, action: action).tint(Color.tone(.ink)) } }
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

extension EnvironmentValues {
    /// Opens another page of 「复盘」 where `Place.review` would take away the page this one was opened from.
    @Entry var openReview: ((ReviewChoice) -> Void)?
}

/// 「阅读回顾与批注」: the ways to the notes, the reports and the projects, with the newest of each. Lines on paper, like 「复盘」 itself.
struct ReviewOverview: View {
    let connection: Connection
    /// A page of 「复盘」, as its first page shows it.
    let page: (ReviewChoice) -> AnyView
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.sparkMargin) private var margin
    @State private var connects = false
    @State private var adding = false
    /// Pushed from here, so that back comes here again. `Place.review` would put it in the place of this page.
    @State private var next: ReviewChoice?

    private func study(_ spot: ResearchSpot? = nil) {
        (place.studies, place.studied) = ([], spot)
        next = .research
    }

    var body: some View {
        let research = session.research
        List {
            VStack(alignment: .leading, spacing: 0) {
                door("读书笔记", icon: "note.text", value: connection.count(of: ShelfFilter(list: .notes)).map { "\($0.words)篇" } ?? "") { next = .notes }
                StudyRule()
                door("复盘报告", icon: "doc.text", value: reportsValue) { next = .reports }
                StudyRule()
                studies(research)
                reports
            }
            .studyRow(margin)
        }
        .pageList().centred()
        .refreshable { await research?.load(); await research?.loadFront(); await connection.reports.reload() }
        .smallTitle("阅读回顾与批注")
        .pageTools { Button("搜索", image: .search) { place.search(ShelfFilter(), isPhone: width == .compact) }.tint(Color.tone(.ink)) }
        .subPage()
        .navigationDestination(item: $next) { page($0).environment(\.openReview) { next = $0 } }
        .sheet(isPresented: $connects) { AddServiceView().environment(session) }
        .sheet(isPresented: $adding) { if let research { NewProjectForm(research: research) { study(.project($0)) } } }
        .task(id: research?.frontStamp) { await research?.loadFront() }
        // Counted again whenever something was marked, read or tagged.
        .task(id: connection.stamp) {
            await connection.facets.load()
            // Its own page reads on where it stands, so it is not begun again beside it.
            if next != .reports { await connection.reports.reload() }
        }
    }

    /// A report that is being written comes first, then those of the last days that were not opened yet.
    private var reportsValue: String {
        if session.episodes?.jobs.contains(where: { $0.isReview && $0.isOpen }) == true { return "生成中" }
        let fresh = connection.freshReports
        return fresh > 0 ? "\(fresh.words)篇新" : connection.count(of: ShelfFilter(category: "报告")).map { "\($0.words)篇" } ?? ""
    }

    private func door(_ title: String, icon: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { StudyShortcut(title: title, icon: icon, value: value) }.buttonStyle(.plain)
    }

    @ViewBuilder private func studies(_ research: Research?) -> some View {
        StudyHeading(text: "最近的研究").padding(.top, 20)
        if let research {
            if let problem = research.frontProblem { Note(text: problem, action: ("重试", { Task { await research.load(); await research.loadFront() } })) }
            if let lead = research.lead, lead.isDue || lead.fresh > 0 {
                StudyLine(label: lead.project.name + "，" + ResearchWords.state(of: lead, due: research.dueCount), title: lead.statement,
                          detail: ResearchWords.counts(of: lead) ?? "") { study(.judgement(project: lead.project.id, id: lead.thesis)) }
            }
            ForEach(research.recent) { one in
                Button { study(.project(one.id)) } label: {
                    ProjectLines(recent: one).padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityElement(children: .combine)
                StudyRule()
            }
            if research.recent.isEmpty, research.projects != nil { FormWords("还没有研究项目") }
            HStack(spacing: 20) {
                if research.projects?.isEmpty == false { Button("全部研究项目") { study() } }
                Button("新建研究项目") { adding = true }
                Spacer(minLength: 0)
            }
            .buttonStyle(RoomyButton())
        } else if let lack = NoResearchData.now(session) {
            FormWords(lack.words)
            if lack == .notConnected { Button("连接服务") { connects = true }.buttonStyle(RoomyButton()) }
        }
    }

    /// The two newest reports and the way to all, below the research.
    @ViewBuilder private var reports: some View {
        let newest = Array(connection.reports.items.prefix(2))
        StudyHeading(text: "最近的报告").padding(.top, 20)
        ForEach(newest, id: \.key) { item in
            Button { next = .report(item.key) } label: {
                ItemRow(item: item, style: .shelf, selected: false).padding(.vertical, 13).contentShape(.rect)
            }
            .buttonStyle(.plain)
            StudyRule()
        }
        if newest.isEmpty, connection.reports.loaded { FormWords("还没有报告") }
        if let problem = connection.reports.problem { Note(text: problem, action: ("重试", { Task { await connection.reports.reload() } })) }
        Button(newest.isEmpty ? "生成报告" : "全部复盘报告") { next = .reports }.buttonStyle(RoomyButton())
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
    @Environment(\.sparkMargin) private var margin
    @Environment(MobileSession.self) private var session
    @Environment(\.horizontalSizeClass) private var width
    @State private var kind: Review.Kind?
    @State private var work = RowWork()
    @State private var opened: ReaderPage?
    @State private var talk: String?
    /// What Spark 1.0 wrote about one theme of several episodes. It stays with its programme, and is listed here as well.
    @State private var roundups = [(talk: Talk, show: String)]()
    @State private var allRoundups = false

    /// Where discussions were synced from a Mac.
    private var service: Connection? { session.connection.flatMap { $0.hasReviews ? $0 : nil } }

    /// Reports of this phone that are not there yet.
    private var writing: [Episodes.Job] { episodes.jobs.filter { $0.isReview && $0.state != .done } }

    var body: some View {
        let reports = connection.reports, sessions = service?.sessions, talks = sessions?.value ?? []
        List {
            if let halt = episodes.halt, !writing.isEmpty { Note(text: halt, action: ("继续", episodes.goOn)).plainRow(margin: margin) }
            if !writing.isEmpty {
                TitledSection { ForEach(writing) { ReviewJobRow(job: $0, episodes: episodes).plainRow(margin: margin) } } header: { SectionTitle(writing.contains(where: \.isOpen) ? "正在写" : "没有写成", margin: margin) }
            }
            if !roundups.isEmpty {
                let listed = Array(roundups.prefix(allRoundups ? roundups.count : 3))
                TitledSection {
                    ForEach(listed, id: \.talk.id) { one in
                        Button { opened = connection.page(connection.merged(one.talk.item)) } label: {
                            PlainRow(one.talk.title, one.show + "，" + Date(timeIntervalSince1970: Double(one.talk.moment)).dayWords)
                        }
                        .buttonStyle(.plain).linedRow(isLast: one.talk.id == listed.last?.talk.id && listed.count == roundups.count, margin: margin)
                    }
                    if listed.count < roundups.count { Button("显示全部\(roundups.count)篇") { allRoundups = true }.buttonStyle(RoomyButton()).plainRow(margin: margin) }
                } header: { SectionTitle("主题综述", detail: "\(roundups.count)篇", margin: margin) }
            }
            TitledSection {
                if let problem = reports.problem ?? sessions?.problem { Note(text: problem, action: ("重试", { Task { await load() } })).plainRow(margin: margin) }
                ForEach(talks) { item in
                    if let id = item.target.id {
                        Button { talk = id } label: { PlainRow(item.title, "讨论，" + Date(timeIntervalSince1970: Double(item.confirmedAt)).dayWords) }
                            .buttonStyle(.plain).linedRow(isLast: id == talks.last?.target.id && reports.items.isEmpty, margin: margin)
                    }
                }
                ForEach(reports.items, id: \.key) { item in
                    Button { opened = connection.page(item) } label: { ItemRow(item: item, style: .shelf, selected: false) }
                        .buttonStyle(.plain).linedRow(isLast: item.key == reports.items.last?.key && !reports.hasMore, margin: margin)
                        .modifier(ItemActions(connection: connection, item: item, work: work, choosesMany: false))
                }
                if reports.hasMore, reports.problem == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }.plainRow(margin: margin).id(reports.items.count).onAppear { Task { await reports.loadMore() } }
                }
                if reports.loaded, reports.items.isEmpty, talks.isEmpty, reports.problem == nil { Note(text: "写好的复盘会列在这里。").plainRow(margin: margin) }
            } header: {
                SectionTitle("历史报告", detail: (connection.count(of: ShelfFilter(category: "报告")) ?? (reports.loaded && !reports.hasMore ? reports.items.count : nil)).map { "\($0.words)篇" } ?? "", margin: margin)
            }
        }
        .pageList().centred().solidTop()
        .refreshable { await load() }
        .modifier(RowQuestions(connection: connection, work: work, items: reports.items))
        .besidePages(.reports, search: "搜索复盘报告") { place.search(ShelfFilter(category: "报告"), isPhone: width == .compact) }
        .pageTools {
            Group {
                Menu {
                    ForEach([Review.Kind.reading, .clips, .topic, .claims], id: \.self) { one in
                        Button { kind = one } label: { Label(one.name, systemImage: one.icon) }
                            .accessibilityHint(one.about)
                    }
                } label: { Label("生成报告", systemImage: "plus") }
            }
        }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationDestination(item: $talk) { id in
            if let service { SessionView(connection: service, id: id, review: service.review(id)).countsAsReading().pageBar() }
        }
        .navigationDestination(item: $kind) { kind in
            ReviewSheet(wish: ReviewWish(kind: kind), episodes: episodes, history: reports, reader: { connection.page($0) }).pageBar()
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

    private func load() async {
        async let own: Void = connection.reports.reload()
        async let there: Void = service?.sessions.load() ?? ()
        _ = await (own, there)
    }
}
