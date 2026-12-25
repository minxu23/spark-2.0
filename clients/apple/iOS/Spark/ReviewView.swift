import SparkCore
import SparkMobile
import SwiftUI

enum ReviewChoice: Hashable {
    case session(String)
    case report(ShelfItem.Key)
    /// Questions to the library of this phone.
    case discussion
    /// All tags, and the articles with one of them.
    case topics
    case topic(String)
}

/// Discussions and reports. The library of this phone makes its own; those of a service were made elsewhere, and asking there stays hidden until AI questions open on phones.
struct ReviewView: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var wish: ReviewWish?
    @State private var work = RowWork()
    @State private var topics: Topics?
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            listing
                .paperBehindTabs()
                .listWidth(upTo: place.fold)
        } detail: {
            switch place.review {
            case .report(let key): ReadingColumn(connection: connection, selection: key)
            case .session(let id):
                NavigationStack { SessionView(connection: connection, id: id, review: connection.review(id)) }
                    .besideFold()
                    .id(id)
                    .toolbar(width == .compact ? .hidden : .automatic, for: .tabBar)
            case .discussion:
                if let episodes {
                    NavigationStack { DiscussionView(discussion: episodes.discussion(.library)) }
                        .besideFold()
                        .toolbar(width == .compact ? .hidden : .automatic, for: .tabBar)
                }
            case .topics:
                if let episodes {
                    NavigationStack { AllTopicsView(connection: connection, episodes: episodes) }
                        .besideFold()
                        .toolbar(width == .compact ? .hidden : .automatic, for: .tabBar)
                }
            case .topic(let name):
                if let episodes {
                    NavigationStack { TopicView(name: name, connection: connection, episodes: episodes) }
                        .besideFold()
                        .id(name)
                        .toolbar(width == .compact ? .hidden : .automatic, for: .tabBar)
                }
            case nil:
                ContentUnavailableView(connection.isLocal ? "选一篇复盘，或开始讨论" : "选一次讨论或一篇报告", systemImage: Place.Tab.review.symbol)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.tone(.paper))
                    .besideFold()
            }
        }
        .navigationSplitViewStyle(.balanced)
        .columns($columns, fitting: place.leavesList(on: .review) ? .detailOnly : .all, article: place.review)
        // What was interrupted goes on, as on the page of all tasks.
        .task { episodes?.resume() }
        .task(id: TopicsKey(connection, session)) { if let new = await episodes?.topics() { topics = new } }
        .task { if !connection.reports.loaded, connection.sessions.value == nil { await load() } }
    }

    private var episodes: Episodes? { connection.isLocal ? session.episodes : nil }

    /// Reports of this phone that are not there yet.
    private var writing: [Episodes.Job] { episodes?.jobs.filter { $0.isReview && $0.state != .done } ?? [] }

    private var listing: some View {
        @Bindable var place = place
        let sessions = connection.sessions, reports = connection.reports
        return List(selection: $place.review) {
            if let episodes {
                ReviewTiles { wish = $0 } discuss: { place.review = .discussion }.plainRow()
                if let halt = episodes.halt, !writing.isEmpty { Note(text: halt, action: ("继续", episodes.goOn)).plainRow() }
                if !writing.isEmpty {
                    Section { ForEach(writing) { ReviewJobRow(job: $0, episodes: episodes).plainRow() } } header: { SectionTitle(writing.contains(where: \.isOpen) ? "正在写" : "没有写成") }
                }
            }
            if episodes != nil, let topics { TopicsSection(topics: topics) { place.review = $0 } }
            if let problem = sessions.problem ?? reports.problem {
                Note(text: problem, action: ("重试", { Task { await load() } })).plainRow()
            }
            if let items = sessions.value, !items.isEmpty {
                Section {
                    ForEach(items) { item in
                        if let id = item.target.id {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: item.title).font(.rowTitle).fontWeight(chosen(.session(id)) ? .bold : nil).foregroundStyle(Color.tone(.ink))
                                Text(Date(timeIntervalSince1970: Double(item.confirmedAt)), format: .dateTime.year().month().day())
                                    .font(.meta).foregroundStyle(Color.tone(.muted))
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                            .itemRow(ReviewChoice.session(id), selected: chosen(.session(id)))
                        }
                    }
                } header: {
                    SectionTitle("讨论")
                }
            }
            if !reports.items.isEmpty {
                Section {
                    ForEach(reports.items, id: \.key) { item in
                        let row = ItemRow(item: item, style: .shelf, selected: chosen(.report(item.key))).itemRow(ReviewChoice.report(item.key), selected: chosen(.report(item.key)))
                        if connection.isLocal { row.modifier(ItemActions(connection: connection, item: item, work: work, choosesMany: false)) } else { row }
                    }
                    if reports.hasMore, reports.problem == nil {
                        HStack { Spacer(); ProgressView(); Spacer() }
                            .plainRow().id(reports.items.count)
                            .onAppear { Task { await reports.loadMore() } }
                    }
                } header: {
                    SectionTitle(connection.isLocal ? "复盘和报告" : "报告")
                }
            }
            if !loading, sessions.problem == nil, reports.problem == nil, sessions.value?.isEmpty ?? true, reports.items.isEmpty {
                Note(text: connection.isLocal ? "写好的复盘会列在这里。" : "还没有讨论和报告。在 Mac 上同步的讨论，以及传到 \(connection.service.title) 的报告，会显示在这里。").plainRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.tone(.paper).ignoresSafeArea())
        .overlay { if loading, sessions.value == nil, reports.items.isEmpty { ProgressView("正在读取…") } }
        .refreshable { await load() }
        .navigationTitle("复盘")
        .modifier(RowQuestions(connection: connection, work: work, items: reports.items))
        .sheet(item: $wish) { wish in if let episodes { ReviewSheet(wish: wish, episodes: episodes) } }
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
private struct SessionView: View {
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
                                Button("原文 \(index + 1)") { open(session.sources[index]) }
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
