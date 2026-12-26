import SparkCore
import SparkMobile
import SwiftUI

enum ReviewChoice: Hashable {
    case session(String)
    case report(ShelfItem.Key)
    /// Questions to the library of this phone.
    case discussion
    /// The three pages that stand beside each other.
    case notes, reports, topics
    /// The research projects of the service, beside those three.
    case research
    /// The highlights about the topic of the week.
    case marks

    /// Whether it takes the whole screen of a phone. The others are lists, with the bar of the tabs below.
    var isReading: Bool {
        switch self {
        case .session, .report, .discussion: true
        case .notes, .reports, .topics, .research, .marks: false
        }
    }
}

/// What the person read and marked lately, an earlier highlight, and the ways to everything else. A service alone has its discussions and reports here.
struct ReviewView: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @State private var columns = NavigationSplitViewVisibility.all
    /// The pages here are opened by buttons, not by a list's selection, so a phone is told which column to show.
    @State private var front = NavigationSplitViewColumn.sidebar
    /// Whether the overview is on the screen.
    @State private var overviewShown = false
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $front) {
            Group {
                if connection.isLocal { ReviewOverview(connection: connection) } else { ServiceReview(connection: connection) }
            }
            // As in 「书架」.
            .ignoresSafeArea(.container, edges: place.showsColumn && !place.isFull ? .trailing : [])
            .columnButton(!place.showsColumn)
            .paperBehindTabs()
            .listWidth(upTo: place.fold)
            .onAppear { overviewShown = true }
            .onDisappear { overviewShown = false }
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .besideColumn(!place.isFull, washed: place.review == nil) {
            ReviewColumn(connection: connection).edgeButtons {
                Button("搜索", image: .search) {
                    let filter = switch place.review {
                    case .notes: ShelfFilter(list: .notes)
                    case .reports: ShelfFilter(category: "报告")
                    default: ShelfFilter()
                    }
                    place.search(filter, isPhone: width == .compact)
                }
            }
        }
        .onChange(of: place.review, initial: true) { front = place.review == nil ? .sidebar : .detail }
        // Going back on a phone closes what was open. A page that goes back inside the column says the same
        // while the overview is not there. Without a correction the column would lose what it shows.
        .onChange(of: front) {
            guard front == .sidebar, width == .compact else { return }
            if overviewShown { place.review = nil } else if place.review != nil { front = .detail }
        }
        .columns($columns, fitting: place.leavesList(on: .review) ? .detailOnly : .all, article: place.review)
        // What was interrupted goes on, as on the page of all tasks.
        .task { episodes?.resume() }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var episodes: Episodes? { connection.isLocal ? session.episodes : nil }

    /// The service that was synced, whose discussions stand beside those of this phone.
    private var service: Connection { connection.isLocal ? session.connection ?? connection : connection }

    @ViewBuilder private var detail: some View {
        switch place.review {
        case .report(let key): ReadingColumn(connection: connection, selection: key)
        case .session(let id):
            NavigationStack { SessionView(connection: service, id: id, review: service.review(id)) }
                .besideFold()
                .id(id)
        case .discussion:
            if let episodes {
                NavigationStack { DiscussionView(discussion: episodes.discussion(.library)) }
                    .besideFold()
            }
        case .notes, .reports, .topics, .marks:
            if let episodes, let choice = place.review {
                NavigationStack { side(choice, episodes).columnButton(isPad) }
                    .besideFold()
                    .id(choice)
            }
        case .research:
            ResearchStack().besideFold()
        case nil:
            ContentUnavailableView(connection.isLocal ? "选一项复盘内容" : "选一次讨论或一篇报告", systemImage: Place.Tab.review.symbol)
                .foregroundStyle(Color.tone(.muted))
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.tone(.paper))
                .besideFold()
        }
    }

    @ViewBuilder private func side(_ choice: ReviewChoice, _ episodes: Episodes) -> some View {
        switch choice {
        case .notes: NotedPage(connection: connection)
        case .reports: ReportsPage(connection: connection, episodes: episodes)
        case .topics: TopicsPage(connection: connection, episodes: episodes)
        case .marks: WeekMarksPage(connection: connection)
        case .session, .report, .discussion, .research: EmptyView()
        }
    }
}

/// A service without the library of this phone, such as before one was opened.
private struct ServiceReview: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.isPhone) private var isPhone

    var body: some View {
        @Bindable var place = place
        Group {
            if let research = session.research {
                List(selection: $place.review) {
                    ResearchTop.row(research, asks: false, articles: nil) { find }
                    ResearchFront(research: research)
                    rows
                }
                .pageList()
                .refreshable { await research.load(); await research.loadFront(); await load() }
                .bluePage("复盘", buttons: { if !isPhone { find } }) { if !place.showsColumn { ToolbarItem(placement: .topBarTrailing) { find.tint(Color.tone(.ink)) } } }
            } else {
                List(selection: $place.review) {
                    BlueTop("复盘", buttons: { find }, lines: { EmptyView() }) { newest }
                    rows
                }
                .pageList()
                .overlay(alignment: .bottom) { if loading, connection.sessions.value == nil, connection.reports.items.isEmpty { ProgressView("正在读取…").padding(.bottom, 90) } }
                .refreshable { await load() }
                .bluePage("复盘", buttons: { if !isPhone { find } }) { if !place.showsColumn { ToolbarItem(placement: .topBarTrailing) { find.tint(Color.tone(.ink)) } } }
            }
        }
        .task { if !connection.reports.loaded, connection.sessions.value == nil { await load() } }
    }

    private var find: some View { Button("搜索", image: .search) { place.search(ShelfFilter(), isPhone: width == .compact) } }

    /// A service without research has no judgement to show on the blue, so the newest report stands there.
    private var newest: some View {
        let report = connection.reports.items.first
        return VStack(alignment: .leading, spacing: 8) {
            if let report {
                Button { place.review = .report(report.key) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("最新的报告").font(.footnote.weight(.semibold)).foregroundStyle(Color.onBlueFaint)
                        Text(simplified: report.title).font(.title2.weight(.bold)).lineLimit(3).minimumScaleFactor(0.7).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityElement(children: .combine)
            }
            EvidencePicture(evidence: [], seed: 4).padding(.horizontal, -21)
        }
        .foregroundStyle(Color.onBlue).padding(.top, 8).dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder private var rows: some View {
        let sessions = connection.sessions, reports = connection.reports
        if let problem = sessions.problem ?? reports.problem {
            Note(text: problem, action: ("重试", { Task { await load() } })).plainRow()
        }
        if let items = sessions.value, !items.isEmpty {
            TitledSection {
                ForEach(items) { item in
                    if let id = item.target.id {
                        PlainRow(item.title, Date(timeIntervalSince1970: Double(item.confirmedAt)).dateWords, isBold: chosen(.session(id)))
                            .accessibilityAddTraits(.isButton).itemRow(ReviewChoice.session(id), selected: chosen(.session(id)), isLast: id == items.last?.target.id)
                    }
                }
            } header: {
                SectionTitle("讨论")
            }
        }
        if !reports.items.isEmpty {
            TitledSection {
                ForEach(reports.items, id: \.key) { item in
                    ItemRow(item: item, style: .shelf, selected: chosen(.report(item.key))).itemRow(ReviewChoice.report(item.key), selected: chosen(.report(item.key)))
                }
                if reports.hasMore, reports.problem == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .plainRow().id(reports.items.count)
                        .onAppear { Task { await reports.loadMore() } }
                }
            } header: {
                SectionTitle("报告")
            }
        }
        if !loading, sessions.problem == nil, reports.problem == nil, sessions.value?.isEmpty ?? true, reports.items.isEmpty {
            Note(text: "还没有讨论和报告。在 Mac 上同步的讨论，以及传到 \(connection.service.title) 的报告，会显示在这里。").plainRow()
        }
    }

    private var loading: Bool { connection.sessions.loading || connection.reports.loading }

    private func chosen(_ choice: ReviewChoice) -> Bool { place.review == choice && width != .compact }

    private func load() async {
        async let sessions: Void = connection.hasReviews ? connection.sessions.load() : ()
        async let reports: Void = connection.hasFilters ? connection.reports.reload() : ()
        _ = await (sessions, reports)
    }
}

/// One discussion as it was synced, with the passages it quotes.
struct SessionView: View {
    let connection: Connection
    let id: String
    let review: Remote<ReviewSession>
    @State private var opened: ReaderPage?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if let problem = review.problem {
                    Note(text: problem, action: ("重试", { Task { await review.load() } }))
                }
                if let session = review.value {
                    Text(verbatim: session.content.title).font(.pageTitle).accessibilityAddTraits(.isHeader)
                    ForEach(session.content.messages) { message in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(message.role == .user ? "我" : "Spark").font(.meta.weight(.semibold)).foregroundStyle(Color.tone(.muted))
                            Text(verbatim: message.text).lineSpacing(6).textSelection(.enabled)
                            ForEach(message.sourceIndices, id: \.self) { index in
                                Button("原文\(index + 1)") { open(session.sources[index]) }
                                    .buttonStyle(RoomyButton())
                                    .accessibilityHint("回到引用的段落")
                            }
                        }
                    }
                    Text("引用的原文").font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 8)
                    ForEach(Array(session.sources.enumerated()), id: \.offset) { index, source in
                        Button { open(source) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(index + 1)").monospacedDigit().foregroundStyle(Color.tone(.muted))
                                Text(ArticleText.inline(source.quote.replacing(/^[ \t]*(?:>[ \t]?|#{1,6}[ \t]+|[-*+][ \t]+)+/.anchorsMatchLineEndings(), with: ""))).lineLimit(4).multilineTextAlignment(.leading)
                                    .foregroundStyle(Color.tone(.ink))
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("回到引用的段落")
                    }
                } else if review.loading {
                    ProgressView("正在读取…").frame(maxWidth: .infinity)
                }
            }
            .foregroundStyle(Color.tone(.ink))
            .frame(maxWidth: 666, alignment: .leading)
            .padding(21)
            .frame(maxWidth: .infinity)
        }
        .background(Color.tone(.paper))
        .navigationBarTitleDisplayMode(.inline)
        .task { await review.load() }
        .handsOver(review.value == nil ? nil : id) { [connection, id] in await connection.handOver(review: id) }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
    }

    private func open(_ source: ReviewSource) {
        let page = connection.page(kind: source.kind, id: source.id, title: "", updated: 0)
        page.jump(to: source)
        opened = page
    }
}
