import SparkCore
import SparkMobile
import SwiftUI

enum ReviewChoice: Hashable {
    case session(String)
    case report(ShelfItem.Key)
    /// Questions to the library of this phone.
    case discussion
    /// The two pages that stand beside each other.
    case notes, reports
    /// The research projects of the service, and what the phone follows by itself.
    case research
    /// The highlights about the topic of the week.
    case marks
    case study(StudyDesk)
    /// Research that Team or Cloud does while this device is off.
    case cloud

    /// Whether it takes the whole screen of a phone. The others are lists, with the bar of the tabs below.
    var usesStudyBar: Bool {
        if case .study = self { return true }
        return false
    }

    var isReading: Bool {
        switch self {
        case .session, .report, .discussion: true
        case .notes, .reports, .research, .marks, .study, .cloud: false
        }
    }
    /// The shell can give the reader its own inspector while the topic stays on the stack.
    @MainActor var showsReader: Bool {
        switch self {
        case .report: true
        case .study(let desk): desk.readingSource
        case .session, .discussion, .notes, .reports, .research, .marks, .cloud: false
        }
    }
}

struct ReviewView: View {
    let connection: Connection
    @Environment(\.sparkForm) private var form
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.scenePhase) private var phase
    @Environment(\.sparkMargin) private var margin
    @StudyLanguage private var t
    @Environment(StudyCatalog.self) private var catalog
    @State private var wish: ReviewWish?
    @State private var work = RowWork()
    @State private var showAll = false
    @State private var showReports = false
    @State private var showSessions = false
    @State private var starting = false
    @State private var judging: ResearchArchive?
    @State private var verdictNote = ""
    @State private var verdictBusy = false
    @State private var leadAccess: Episodes.CitationAccess?
    @State private var verdictAccess: Episodes.CitationAccess?
    @State private var leadID: UUID?
    @State private var leadDecisions = [StudyDecision]()
    private struct LeadRequest: Equatable {
        let id: UUID?
        let access: Episodes.CitationAccess?
        let active: Bool
    }
    @State private var judgingAfter: UUID?
    @State private var judgingText = ""

    private var episodes: Episodes? { connection.isLocal && session.current === connection ? session.episodes : nil }
    private var service: Connection { connection.isLocal ? session.connection ?? connection : connection }
    private var writing: [Episodes.Job] { episodes?.jobs.filter { $0.isReview && $0.state != .done } ?? [] }
    private var sessions: [ContinuityActivity] {
        service.hasReviews && service.sessions.problem == nil ? service.sessions.value ?? [] : []
    }
    private var reports: ShelfList { connection.reports }
    private var hasResearch: Bool {
        episodes.map { $0.study?.archiveID == nil && $0.study != nil || catalog.featured != nil || !catalog.drafts.isEmpty || !catalog.reports.isEmpty } == true
    }
    private var loading: Bool { service.sessions.loading || reports.loading || catalog.loading }

    var body: some View {
        @Bindable var place = place
        NavigationStack {
            VStack(spacing: 0) {
                SparkPageHeader(t("研究主题", "Research")) {
                    // Without any research the page itself has the button for it. There is one of them at a time.
                    if hasResearch {
                        Button { starting = true } label: {
                            HStack(spacing: 5) {
                                Text(t("新建", "New")).lineLimit(1).fixedSize()
                                if form != .phone { Image(systemName: "plus").accessibilityHidden(true) }
                            }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color.tone(.accent))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityLabel(t("新建研究主题", "New research topic"))
                    }
                }
                listing
            }
            .sparkHomeColumn(.review)
            .background(Color.tone(.paper))
            .navigationDestination(item: $place.review) { choice in
                reviewPage(choice)
            }
        }
        .id(connection.id)
        .tint(Color.tone(.accent))
        .task { episodes?.resume() }
        .task(id: LeadRequest(id: catalog.featured?.id, access: episodes?.citationAccess,
                              active: phase == .active && place.review == nil && place.tab == .review)) {
            leadID = nil
            leadDecisions = []
            guard let episodes, let access = episodes.citationAccess, let report = catalog.featured, phase == .active,
                  place.review == nil, place.tab == .review else { return }
            let decisions = try? await episodes.studyDecisions(report)
            guard !Task.isCancelled, self.episodes === episodes, phase == .active,
                  catalog.featured?.id == report.id, episodes.citationAccess == access else { return }
            leadAccess = access
            leadID = report.id
            leadDecisions = decisions ?? []
        }
        .sheet(isPresented: $starting) {
            StudyStart { question in
                starting = false
                var frame = ResearchDialogue()
                frame.question = question
                start(StudyDesk(draft: frame))
            }
        }
        .sheet(item: $judging) { archive in
            if phase == .active, let verdictAccess, episodes?.citationAccess == verdictAccess {
                StudyVerdict(text: judgingText) { action in
                    judging = nil
                    submitVerdict(action, archive: archive)
                }
            }
        }
        .onChange(of: phase) { if phase != .active { resetVerdict() } }
        .onChange(of: session.librarySync?.last) { resetVerdict() }
        .onChange(of: session.connection?.id) {
            resetVerdict()
            // A local connection can outlive a paired account, including its open judgment editor.
            if case .study(let root) = place.review {
                var node: StudyDesk? = root
                while let desk = node {
                    if desk.archiveID != nil {
                        desk.decisions = []
                        desk.proposed = ""
                        desk.reason = ""
                        desk.archive = nil
                        place.review = nil
                        break
                    }
                    node = desk.child
                }
            }
        }
        .onChange(of: place.review) { _, choice in
            if choice != nil, place.tab == .review, chrome.form != .pad { chrome.closePanel() }
        }
    }

    private func reviewPage(_ choice: ReviewChoice) -> some View {
        destination(choice)
            .systemBar(!choice.usesStudyBar)
            .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func destination(_ choice: ReviewChoice) -> some View {
        if session.current === connection {
            switch choice {
            case .report(let key):
                if connection.hasFilters, let page = connection.page(key) { ReaderView(page: page) }
                else { unavailable }
            case .session(let id):
                if service.hasReviews {
                    SessionView(connection: service, id: id, review: service.review(id)).id(id).id(service.id).pageBar()
                }
                else { unavailable }
            case .discussion:
                if let episodes { DiscussionView(discussion: episodes.discussion(.library)).pageBar() }
                else { unavailable }
            case .research: ResearchStack()
            case .notes: NotedPage(connection: connection).pageBar()
            case .reports:
                if let episodes { ReportsPage(connection: connection, episodes: episodes).pageBar() } else { unavailable }
            case .marks: WeekMarksPage(connection: connection).pageBar()
            case .cloud: CloudResearchPage(connection: service).id(service.id).pageBar()
            case .study(let desk):
                if let episodes { StudyWorkspace(episodes: episodes, desk: desk).id(ObjectIdentifier(desk)) }
                else { unavailable }
            }
        } else { unavailable }
    }

    private var unavailable: some View {
        ContentUnavailableView(t("当前资料不可用", "Content unavailable"), systemImage: "doc.badge.ellipsis").pageBar()
    }

    private var listing: some View {
        List {
            VStack(alignment: .leading, spacing: 0) {
                if let error = service.sessions.problem ?? reports.problem {
                    Note(text: error, action: (t("重试", "Retry"), { Task { await refresh() } }))
                }
                if connection.isLocal, catalog.failed {
                    Note(text: t("未能读取本机档案。", "Could not load local research."),
                         action: (t("重试", "Retry"), { Task { await refresh() } }))
                }
                if episodes != nil {
                    if !verdictNote.isEmpty {
                        StudyLabel(text: verdictNote).padding(.top, 14)
                    }
                    localLead
                    continuation
                } else {
                    serviceLead
                }
                archiveLinks
                if connection.isLocal {
                    Divider().padding(.vertical, 12)
                    Button("全部研究项目") { place.study() }.buttonStyle(RoomyButton())
                    NavigationLink("阅读回顾与批注") { ReviewOverview(connection: connection) { AnyView(reviewPage($0)) }.pageBar() }
                        .padding(.vertical, 12)
                }
            }.studyRow(margin)
            if !connection.isLocal, let research = session.research {
                ResearchFront(research: research)
            }
            if showSessions, service.hasReviews { conversationRows }
            if showReports, connection.hasFilters { reportRows }
            if let episodes {
                VStack(alignment: .leading, spacing: 0) {
                    StudyHeading(text: t("快速复盘", "Quick reviews")).padding(.top, 16)
                    ReviewTiles { wish = $0 } discuss: { place.review = .discussion }
                }.studyRow(margin)
                if let halt = episodes.halt, !writing.isEmpty {
                    Note(text: halt, action: (t("继续", "Resume"), episodes.goOn)).studyRow(margin)
                }
                ForEach(writing) { job in
                    ReviewJobRow(job: job, episodes: episodes).padding(.vertical, 10).studyRow(margin)
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .modifier(NoIndicatorByTheRail())
        .background(Color.tone(.paper).ignoresSafeArea()).foregroundStyle(Color.tone(.ink))
        .modifier(RowQuestions(connection: connection, work: work, items: reports.items))
        // Without the history it is a sheet with 「取消」 and 「开始」. With it, it is a page for a stack, and a sheet has no way out of that.
        .sheet(item: $wish) { wish in if let episodes { ReviewSheet(wish: wish, episodes: episodes) } }
        .refreshable { await refresh() }
        .onChange(of: service.id) {
            showSessions = false
            if phase == .active, service.hasReviews, service.sessions.value == nil {
                Task { await service.sessions.load() }
            }
        }
        .task(id: phase) {
            guard phase == .active, session.current === connection else { return }
            if !connection.isLocal || (connection.hasFilters && !reports.loaded) || (service.hasReviews && service.sessions.value == nil) {
                await refresh()
            } else if let episodes {
                await catalog.load(episodes)
            }
        }
        .onChange(of: episodes?.study?.archiveID) {
            if let episodes, phase == .active { Task { await catalog.load(episodes) } }
        }
        .onChange(of: session.librarySync?.last) {
            if let episodes, phase == .active { Task { await catalog.load(episodes) } }
        }
    }

    @ViewBuilder private var localLead: some View {
        if let run = episodes?.study, run.archiveID == nil, phase == .active {
            StudyLead(label: t("本轮研究", "Research"),
                      title: run.running ? (run.stream?.draft == nil ? t("正在研究", "In progress") : t("初稿可读，后台审阅中", "Draft ready · reviewing")) : t("研究已暂停", "Paused"),
                      summary: "", pending: !run.running) {
                Button(t("查看进展", "View progress")) {
                    let topic = StudyDesk(section:.report)
                    topic.studyID = run.id
                    start(topic)
                }.buttonStyle(StudyAction())
            }
        } else if let archive = catalog.featured {
            let records = leadID == archive.id && leadAccess == episodes?.citationAccess ? leadDecisions : []
            let pending = archive.pendingClaims(after: records)
            let count = pending.count
            let lead = pending.first ?? archive.studyPending.first ?? archive.claims.first
            let last = records.last { $0.claim == lead?.id }
            let revision = records.last { $0.claim == lead?.id && $0.action == .revise }
            StudyLead(label: count > 0 ? t("\(count) 项待复核", "\(count) to review") : last?.label(t) ?? t.status(archive.versions?.current?.status),
                      title: lead?.chapter.hasSuffix("？") == true ? lead?.chapter ?? archive.studyTitle : archive.studyTitle,
                      summary: revision?.text ?? lead.map { archive.studyText($0) } ?? archive.studyLead, pending: count > 0) {
                Button(count > 0 ? t("复核判断", "Review claims") : t("查看记录", "View history")) {
                    let desk = StudyDesk(archive: archive.id, section: .overview,
                                         detail: count > 0 ? .decisions : last == nil ? .history : .judgments)
                    desk.reviewing = lead?.id
                    start(desk)
                }.buttonStyle(StudyAction())
                Button(t("打开研究主题", "Open topic")) {
                    start(StudyDesk(archive: archive.id, section: .overview))
                }.buttonStyle(RoomyButton())
            }
        } else if let draft = catalog.drafts.first {
            StudyLead(label: t("本机草稿", "Local draft"), title: draft.dialogue.question,
                      summary: draft.dialogue.plan.isEmpty ? t.step(draft.dialogue.step) : draft.dialogue.plan) {
                Button(t("继续研究", "Continue")) { start(StudyDesk(draft: draft.dialogue)) }.buttonStyle(StudyAction())
                Button(t("查证原段", "Find passages")) { start(StudyDesk(draft: draft.dialogue, section: .materials)) }.buttonStyle(RoomyButton())
            }
        } else if catalog.loading {
            ProgressView().padding(.vertical)
        } else {
            StudyLead(label: t("本机研究", "Local research"), title: t("想查证什么问题？", "What would you like to verify?"),
                      summary: t("写下问题，查找书架原文，再核对判断。", "Start with a question and check it against passages in your library.")) {
                Button(t("新建研究主题", "New topic")) { start() }.buttonStyle(StudyAction())
            }
        }
    }

    @ViewBuilder private var serviceLead: some View {
        if let item = sessions.first, let id = item.target.id {
            StudyLead(label: t("最近讨论", "Recent discussion"), title: item.title, summary: connection.service.title) {
                Button(t("继续复盘", "Continue review")) { place.review = .session(id) }.buttonStyle(StudyAction())
            }
        } else if reports.problem == nil, let item = reports.items.first {
            StudyLead(label: t("最近报告", "Latest report"), title: item.title, summary: item.summary ?? "") {
                Button(t("打开报告", "Read report")) { place.review = .report(item.key) }.buttonStyle(StudyAction())
            }
        } else if loading {
            ProgressView().padding()
        } else {
            Note(text: t("当前服务还没有可查看的讨论或报告。", "No discussions or reports available on this service."))
        }
    }

    private var continuation: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudyHeading(text: hasResearch ? t("继续研究", "Continue") : t("从资料开始", "Start from your library")).padding(.top, 15)
            StudyTopics(catalog: catalog, all: $showAll) { start($0) }
            if !catalog.reports.isEmpty || !catalog.drafts.isEmpty {
                Button(t("全部研究主题", "All research topics")) {
                    let desk = StudyDesk()
                    desk.listing = true
                    start(desk)
                }.buttonStyle(RoomyButton())
            }
            if let archive = catalog.reports.first(where: { !$0.claims.isEmpty }) {
                Button(t("复核我的判断", "Review my judgment")) { presentVerdict(archive) }
                    .buttonStyle(RoomyButton()).disabled(verdictBusy)
            }
            if catalog.drafts.isEmpty, catalog.reports.isEmpty {
                StudyLine(label: t("观点检验", "Check claims"), tone: .muted, title: t("回看之前的判断", "Revisit earlier judgments"),
                          detail: t("选择时间范围，对照后来的资料", "Choose a period and compare later sources")) {
                    wish = ReviewWish(kind: .claims)
                }
            }
            StudyLine(label: t("其他研究", "Other research"), tone: .muted, title: t("从书架选材", "Find sources"),
                      detail: t("在本机查证，再加入研究框架", "Search locally and add passages to your research")) {
                chooseStudySources()
            }
        }
    }

    @ViewBuilder private var archiveLinks: some View {
        StudyHeading(text: t("研究档案", "Archives")).padding(.top, 16)
        if connection.hasLists {
            Button { place.review = .notes } label: { StudyShortcut(title: t("读书笔记", "Reading notes"), icon: "note.text") }
                .buttonStyle(.plain)
        }
        // It stays here without a service too, and its page says what is missing.
        Button { place.review = .cloud } label: { StudyShortcut(title: t("云端研究", "Cloud research"), icon: "icloud") }
            .buttonStyle(.plain)
        if service.hasReviews {
            Button { showSessions.toggle() } label: {
                StudyShortcut(title: t("讨论记录", "Discussions"), icon: "bubble.left.and.bubble.right",
                              value: String(sessions.count), expanded: showSessions)
            }.buttonStyle(.plain)
        }
        if connection.hasFilters {
            Button { showReports.toggle() } label: {
                StudyShortcut(title: t("复盘报告", "Review reports"), icon: "doc.text",
                              value: reports.problem == nil ? String(reports.items.count) + (reports.hasMore ? "+" : "") : "",
                              expanded: showReports)
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private var conversationRows: some View {
        ForEach(sessions) { item in
            if let id = item.target.id {
                StudyLine(label: t("讨论", "Discussion"), title: item.title,
                          detail: Date(timeIntervalSince1970: Double(item.confirmedAt)).formatted(date: .abbreviated, time: .omitted)) {
                    place.review = .session(id)
                }.studyRow(margin)
            }
        }
        if sessions.isEmpty && !loading { FormWords(t("暂无讨论。", "No discussions yet.")).studyRow(margin) }
    }

    @ViewBuilder private var reportRows: some View {
        if reports.problem == nil {
            ForEach(reports.items, id: \.key) { item in
                let row = Button { place.review = .report(item.key) } label: {
                    ItemRow(item: item, style: .shelf, selected: false).contentShape(.rect)
                }.buttonStyle(.plain).padding(.vertical, 9).studyRow(margin)
                if connection.isLocal { row.modifier(ItemActions(connection: connection, item: item, work: work, choosesMany: false)) }
                else { row }
            }
            if reports.hasMore {
                ProgressView().frame(maxWidth: .infinity).studyRow(margin).id(reports.items.count)
                    .task { await reports.loadMore() }
            } else if reports.items.isEmpty && !loading {
                FormWords(t("写好的复盘会列在这里。", "Your finished reports will appear here.")).studyRow(margin)
            }
        }
    }

    private func resetVerdict() {
        judging = nil; judgingAfter = nil; judgingText = ""; verdictNote = ""; verdictAccess = nil
    }

    private func presentVerdict(_ archive: ResearchArchive) {
        guard let episodes, let access = episodes.citationAccess, phase == .active, !verdictBusy,
              let claim = archive.studyPending.first ?? archive.claims.first else { return }
        verdictBusy = true
        Task { @MainActor in
            defer { verdictBusy = false }
            guard episodes.citationAccess == access else { return }
            let records = try? await episodes.studyDecisions(archive)
            guard self.episodes === episodes, episodes.citationAccess == access, phase == .active else { return }
            guard let records else {
                verdictNote = t("原段或档案已不可用，请重新核对。", "Check the source or archive again.")
                return
            }
            verdictAccess = access
            judgingAfter = records.last?.id
            judgingText = records.last { $0.claim == claim.id && $0.action == .revise }?.text ?? archive.studyText(claim)
            judging = archive
        }
    }

    private func submitVerdict(_ action: StudyDecision.Action, archive: ResearchArchive) {
        guard let episodes, let access = verdictAccess, access == episodes.citationAccess, phase == .active, !verdictBusy,
              let claim = archive.studyPending.first ?? archive.claims.first else { return }
        let last = judgingAfter
        verdictBusy = true
        Task { @MainActor in
            defer { verdictBusy = false }
            do {
                let updated = try await episodes.recordDecision(archive, claim: claim.id, action: action, text: "", reason: "", after: last, access: access)
                guard self.episodes === episodes, episodes.citationAccess == access, phase == .active, let entry = updated.last else { return }
                if archive.id == catalog.featured?.id {
                    leadAccess = access
                    leadID = archive.id
                    leadDecisions = updated
                }
                verdictNote = t("已复核 · ", "Reviewed · ") + entry.label(t) + " · " + archive.studyTitle
            } catch {
                if self.episodes === episodes, episodes.citationAccess == access { verdictNote = t("未保存，请重新核对判断。", "Not saved. Check the claim again.") }
            }
        }
    }

    private func chooseStudySources() {
        let desk = StudyDesk(section: .materials)
        desk.choosingSources = true
        start(desk)
    }

    private func start(_ desk: StudyDesk? = nil) {
        guard episodes != nil, phase == .active else { return }
        place.review = .study(desk ?? StudyDesk())
    }

    private func refresh() async {
        guard session.current === connection, phase == .active else { return }
        async let conversations: Void = service.hasReviews ? service.sessions.load() : ()
        async let articles: Void = connection.hasFilters ? connection.reports.reload() : ()
        if let episodes { await catalog.load(episodes) }
        if !connection.isLocal, let research = session.research { await research.load(); await research.loadFront() }
        _ = await (conversations, articles)
    }
}

/// One discussion as it was synced, with the passages it quotes.
struct ReviewTiles: View {
    @StudyLanguage private var t
    let choose: (ReviewWish) -> Void
    let discuss: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 10) {
            if size.isAccessibilitySize { tile(.reading); tile(.clips); tile(.topic); tile(.claims) } else {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow { tile(.reading); tile(.clips) }
                    GridRow { tile(.topic); tile(.claims) }
                }
            }
            Button(action: discuss) {
                HStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(Color.tone(.accent)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("讨论", "Discussion")).font(.body.weight(.semibold))
                        Text(t("向整个资料库提问，回答注明出处", "Ask across the library and check sources")).font(.meta).foregroundStyle(Color.tone(.muted))
                    }
                    Spacer(minLength: 0)
                }
                .modifier(Card())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }

    private func tile(_ kind: Review.Kind) -> some View {
        Button { choose(ReviewWish(kind: kind)) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Image(systemName: kind.icon).foregroundStyle(Color.tone(.accent)).frame(minHeight: 22).accessibilityHidden(true)
                Text(kind.name).font(.body.weight(.semibold))
                Text(kind.about).font(.meta).foregroundStyle(Color.tone(.muted)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .modifier(Card())
        }
        .buttonStyle(.plain)
    }

    private struct Card: ViewModifier {
        func body(content: Content) -> some View {
            content.foregroundStyle(Color.tone(.ink)).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 12)).contentShape(.rect)
        }
    }
}

/// A report that is being written, or that failed.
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
