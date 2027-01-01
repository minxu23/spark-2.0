import SparkCore
import SparkMobile
import SwiftUI

struct MorningPage: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(StudyCatalog.self) private var catalog
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @Environment(\.scenePhase) private var phase
    @State private var day = Date.now

    private var list: ShelfList { connection.today }

    private var navigation: some View {
        @Bindable var place = place
        @Bindable var chrome = chrome
        @Bindable var desk = MorningDesk.inWindow(chrome)
        return NavigationStack(path: $desk.path) {
            VStack(spacing: 0) {
                SparkPageHeader {
                    if !connection.isLocal || connection.facets.value?.total != 0 || !list.items.isEmpty {
                        Button { chrome.focusing = true } label: {
                            HStack(spacing: 5) {
                                if form != .phone { Image(systemName: "viewfinder") }
                                Text("专注阅读").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            }.frame(minWidth: 44, minHeight: 44).foregroundStyle(Color.tone(.accent)).layoutPriority(1)
                                .contentShape(.rect)
                        }
                    }
                }
                ShelfListing(connection: connection, list: list, marks: false, selection: $place.today, todayDate: day)
                    .padding(.horizontal, margin - 21)
            }
            .sparkHomeColumn(.today)
            .background(Color.tone(.paper))
            .navigationDestination(for: MorningRoute.self) { route in
                MorningDetail(connection: connection, route: route, desk: desk)
            }
            .navigationDestination(isPresented: $chrome.focusing) {
                FocusQueue(connection: connection)
            }
            .navigationDestination(item: $place.today) { key in
                Group {
                    if let page = connection.page(key) { ReaderView(page: page) }
                    else { ContentUnavailableView("资料不可用", systemImage: "doc").pageBar() }
                }
            }
        }
    }

    private var sessionPage: some View {
        let desk = MorningDesk.inWindow(chrome)
        return navigation
        .onChange(of: desk.path) {
            if !desk.path.contains(.passage) { desk.passage = nil }
            if desk.path.isEmpty { desk.selected = nil; desk.problem = nil }
        }
        .onChange(of: session.connection?.id, initial: true) { old, new in
            if old != new || desk.store == nil || desk.store !== MorningStore.open(in: session, for: connection) {
                bindTracking()
            }
        }
        .onChange(of: session.current?.id) { bindTracking() }
        .onChange(of: chrome.focusing) {
            updatePanel()
            if !chrome.focusing { Task { await connection.refreshResumed() } }
        }
        .onChange(of: desk.path.last) { updatePanel() }
        .onChange(of: phase) {
            if phase != .active { desk.source = nil; desk.decisions = [:]; desk.passage = nil }
        }
        .onChange(of: session.librarySync?.last) {
            desk.source = nil
            desk.passage = nil
            Task { await loadTopics() }
        }
    }

    var body: some View {
        sessionPage
        .onChange(of: MorningSource(connection)) {
            MorningDesk.inWindow(chrome).passage = nil
            guard phase == .active, connection.isLocal else { return }
            Task { await loadTopics() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            day = .now
            if phase == .active { Task { await refresh() } }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            day = .now
            let store = MorningDesk.inWindow(chrome).store
            if store?.loaded == false { store?.reload() }
            MorningReminders.shared.refresh(session)
            if !list.loaded || list.isYesterday() { await refresh() }
            else {
                await connection.refreshResumed()
                await loadTopics()
            }
        }
        .onChange(of: place.today) {
            if place.today == nil { Task { await connection.refreshResumed() } }
        }
        .onChange(of: place.tab) {
            if place.tab == .today { updatePanel(); Task { await loadTopics() } }
        }
        .onChange(of: session.episodes?.study?.archiveID) {
            Task { await loadTopics() }
        }
    }

    private func bindTracking() {
        let desk = MorningDesk.inWindow(chrome)
        desk.reset()
        desk.store = MorningStore.open(in: session, for: connection)
        desk.watch = connection.isLocal ? session.library.map(PhoneWatch.of) : nil
        if session.current === connection && phase == .active { Task { await loadTopics() } }
    }

    private func updatePanel() {
        guard place.tab == .today else { return }
        chrome.shelfPanel = chrome.focusing || MorningDesk.inWindow(chrome).path.last == .materials
    }

    private func loadTopics() async {
        if connection.isLocal, let episodes = session.episodes, session.current === connection, phase == .active {
            let desk = MorningDesk.inWindow(chrome)
            var previous = desk.priorInputs
            for report in catalog.reports where report.id == catalog.featured?.id || report.id == desk.selected {
                previous[report.id] = report.inputs?.ids
            }
            let account = session.connection?.id
            let requested = MorningSource(connection)
            await catalog.load(episodes)
            guard !Task.isCancelled, phase == .active, session.current === connection,
                  requested == MorningSource(connection), session.connection?.id == account, !catalog.loading else { return }
            let readable = Set(catalog.reports.map(\.id))
            let access = MorningAccess.forConnection(connection)
            for id in readable { access.allow(id) }
            desk.blocked.subtract(readable)
            if !catalog.failed {
                desk.priorInputs = [:]
                for report in catalog.reports where report.id == catalog.featured?.id || report.id == desk.selected {
                    desk.priorInputs[report.id] = report.inputs?.ids
                }
            }
            for (id, ids) in previous where !catalog.failed && !readable.contains(id) {
                await desk.reject(id, ids: ids, connection: connection, episodes: episodes)
                guard !Task.isCancelled, session.current === connection, session.connection?.id == account,
                      requested == MorningSource(connection), phase == .active else { return }
            }
            if let report = catalog.featured {
                let decisions = try? await episodes.studyDecisions(report)
                guard !Task.isCancelled, phase == .active, session.current === connection,
                      requested == MorningSource(connection), session.connection?.id == account, catalog.featured?.id == report.id else { return }
                desk.decisions = decisions.map { [report.id: $0] } ?? [:]
            } else { desk.decisions = [:] }
            desk.source = requested
            if let watch = desk.watch { await watch.check(desk.followed) }
        }
    }

    private func refresh() async {
        await connection.refreshToday()
        await loadTopics()
    }
}

/// The local connection can outlive a paired service or an individual grant.
struct MorningSource: Equatable {
    let service: Connection.ID?
    let checked: Date?
    let revision: Int
    let day: Date

    @MainActor init(_ connection: Connection) {
        service = connection.guests?.service.id
        checked = connection.guests?.last
        revision = connection.revision
        day = Calendar.current.startOfDay(for: .now)
    }
}

/// A single selection feeds the headline, watch list and exclusions from recent arrivals.
@MainActor struct MorningItems {
    let edition: ShelfItem?
    let resumes: [Connection.Resumed]
    let elsewhere: ContinuityActivity?
    let suggestions: [ShelfItem]
    let excluded: Set<ShelfItem.Key>

    /// The same article may have both a local and a service key.
    static func identity(_ item: ShelfItem, in connection: Connection) -> ShelfItem.Key {
        guard item.away != nil, let id = connection.localID(of: item) else { return item.key }
        return ShelfItem.Key(kind: item.kind, id: id)
    }

    init(connection: Connection, local: Edition?) {
        let brief = connection.brief.problem == nil ? connection.brief.value : nil
        let first = connection.isLocal ? local?.item : brief?.edition
        func present(_ item: ShelfItem) -> Bool {
            item.away == nil || !connection.isGone(item)
        }
        var seen = MorningAccess.forConnection(connection).excluded
        if let first, present(first), seen.insert(Self.identity(first, in: connection)).inserted {
            edition = connection.merged(first)
        } else { edition = nil }
        let started = connection.begun.isEmpty ? [connection.resumed].compactMap { $0 } : connection.begun
        resumes = started.filter { present($0.item) && seen.insert(Self.identity($0.item, in: connection)).inserted }
        if started.isEmpty, connection.reading.problem == nil, let activity = connection.stoppedElsewhere,
           let kind = ResourceKind(rawValue: activity.target.kind), let id = activity.target.id,
           seen.insert(ShelfItem.Key(kind: kind, id: id)).inserted {
            elsewhere = activity
        } else { elsewhere = nil }
        let items = connection.isLocal ? connection.picks?.map(\.item) : brief?.items
        suggestions = (items ?? []).map(connection.merged).filter {
            present($0) && $0.read != true && !Gatherings.remoteSummary($0) && !connection.isFolded($0) && seen.insert(Self.identity($0, in: connection)).inserted
        }
        excluded = seen
    }
}

/// The same visible articles feed the cards, the selection rows and the batch bar.
@MainActor struct MorningCards {
    let connection: Connection
    let items: MorningItems
    let local: Edition?
    let session: MobileSession
    let desk: MorningDesk
    let catalog: StudyCatalog
    let phase: ScenePhase

    var report: ResearchArchive? {
        guard phase == .active, connection.isLocal, session.current === connection,
              desk.source == MorningSource(connection) else { return nil }
        return desk.report(catalog)
    }
    var bulletin: MorningBulletin? {
        guard phase == .active, connection.isLocal, session.current === connection else { return nil }
        return MorningBulletin.make(report: report, desk: desk, feeds: session.subscriptions)
    }
    var lead: ShelfItem? {
        guard bulletin == nil else { return nil }
        return items.edition ?? offers.first
    }
    var offers: [ShelfItem] {
        let candidates = items.suggestions.filter { !desk.preferences.starred || $0.starred == true }
        return desk.preferences.personal ? candidates.sorted { desk.preferred($0) && !desk.preferred($1) } : candidates
    }
    var otherItems: [ShelfItem] {
        let excluded = lead?.key
        let featured = bulletin
        let candidates = [items.edition].compactMap { $0 } + offers
        return candidates.filter { item in
            guard item.key != excluded else { return false }
            guard let featured else { return true }
            if item.categoryTitle == "简报" || (item.key == items.edition?.key && local?.kind == .brief) { return false }
            if item.title == featured.title || item.title == report?.morningTitle { return false }
            if let index = report?.backgroundSource, item.id == report?.inputs?.ids[index] { return false }
            return true
        }
    }
    var resumes: [Connection.Resumed] {
        items.resumes.filter { item in
            guard let bulletin else { return true }
            return item.item.title != bulletin.title && item.item.title != report?.morningTitle
        }
    }

    var hasWatch: Bool {
        let visible = bulletin?.showWatch != false && desk.blocked.isEmpty ? report : nil
        return !otherItems.isEmpty || !catalog.drafts.isEmpty || visible?.backgroundSource != nil || visible?.openQuestion != nil
    }

    var showsWatch: Bool {
        (connection.facets.value?.total != 0 || !connection.today.items.isEmpty) && (connection.isLocal || hasWatch)
    }

    var articles: [ShelfItem] {
        var rows = [lead].compactMap { $0 }
        if showsWatch {
            rows.append(contentsOf: resumes.map { connection.merged($0.item) })
            rows.append(contentsOf: otherItems)
        }
        return rows
    }
}

struct MorningHighlights: View {
    let cards: MorningCards
    let date: Date
    private var connection: Connection { cards.connection }
    private var items: MorningItems { cards.items }
    private var local: Edition? { cards.local }
    let work: RowWork
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(StudyCatalog.self) private var catalog
    @Environment(\.sparkForm) private var form
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .title2) private var compactTitle = 23.0
    @ScaledMetric(relativeTo: .title) private var tabletTitle = 30.0
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var allFound = false
    private var list: ShelfList { connection.today }
    /// The article that stands at the top already.
    private var bulletinItem: String? { cards.lead?.id }
    @Environment(MobileSession.self) private var session
    private var desk: MorningDesk { MorningDesk.inWindow(chrome) }
    private var report: ResearchArchive? { cards.report }
    private var bulletin: MorningBulletin? { cards.bulletin }
    private var lead: ShelfItem? { cards.lead }
    private var editionTitle: String {
        switch local?.kind {
        case .highlight: "最近一条划线"
        case .note: "最近一条随手记"
        default: "今日简报"
        }
    }

    var body: some View {
        // Separate list rows keep each swipe and context menu attached to its own article.
        Group {
            morning
            if let problem = desk.store?.problem { FormWords(problem) }
            watch
        }
        .disabled(work.picked != nil)
    }

    @ViewBuilder private var morning: some View {
        if let bulletin {
            if bulletin.deferred, let report {
                TodayBriefHeading(date: date).padding(.top, 10)
                VStack(alignment: .leading, spacing: 4) {
                    StudyLine(label: "已暂缓", tone: .muted, title: report.studyTitle, detail: bulletin.detail) {
                        desk.open(.change, for: report)
                    }
                    StudyActions {
                        if desk.preferences.paused.contains(report.id) {
                            Button("恢复跟踪") { desk.preferences.paused.remove(report.id) }.buttonStyle(RoomyButton())
                        }
                        Button("现在复核") {
                            enter(StudyDesk(archive: report.id, section: .overview, detail: .decisions))
                        }.buttonStyle(RoomyButton())
                    }
                }
            } else {
                feature(state: bulletin.state, title: bulletin.title,
                        detail: bulletin.detail, action: bulletin.action) {
                    if bulletin.history, let report {
                        enter(StudyDesk(archive: report.id, section: .overview, detail: .judgments))
                    } else { desk.open(bulletin.route, for: report) }
                } more: {
                    if bulletin.route == .change, let report, let index = report.leadSource {
                        Button("查看原段") {
                            Task { await desk.locate(index, report: report, connection: connection, session: session, place: place) }
                        }
                    } else {
                        Button("我的关注") { desk.open(.following, for: report) }
                    }
                }
                if let problem = desk.problem { FormWords(problem) }
            }
        } else if let item = lead {
            let label = items.edition == nil ? "今日选读" : editionTitle
            let words = local?.words ?? ""
            let source = item.away == .shared ? "他人分享" : item.source ?? item.categoryTitle
            let reason = connection.picks?.first(where: { $0.item.key == item.key })?.reason
            let isBrief = items.edition != nil && (local?.kind ?? .brief) == .brief
            feature(fallbackLabel: isBrief ? nil : label, state: source == label ? "" : source,
                    title: item.title, detail: words.isEmpty ? item.summary ?? "" : words, action: "开始阅读",
                    detailLines: local?.kind == .brief ? 4 : 3) {
                open(item)
            } more: {
                if connection.hasLists {
                    Button(item.later == true ? "移出稍后再读" : "稍后再读") {
                        connection.set(.later, item.later != true, of: item)
                    }
                }
            }
            .modifier(ItemActions(connection: connection, item: item, work: work, reason: reason))
        } else {
            TodayBriefHeading(date: date).padding(.top, 10)
            briefPlaceholder
        }
    }

    @ViewBuilder private var briefPlaceholder: some View {
        if list.loaded && list.problem == nil && connection.brief.problem == nil {
            if connection.isLocal && list.items.isEmpty && connection.facets.value?.total == 0 {
                VStack(alignment: .leading, spacing: 12) {
                    Text("先放一篇想读的资料").font(.system(size: form == .pad ? tabletTitle : compactTitle, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("保存一个链接、一篇论文，或写下自己的想法。")
                        .font(.body).foregroundStyle(Color.tone(.muted)).fixedSize(horizontal: false, vertical: true)
                    Button { chrome.sheet = .capture } label: {
                        Text("开始收录").frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.bordered).tint(Color.tone(.accent))
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 22)
            } else {
                Text("今天暂无简报或选读").font(.callout).foregroundStyle(Color.tone(.muted)).padding(.vertical, 16)
                Rule()
            }
        } else if list.loading { ProgressView().frame(maxWidth: .infinity, minHeight: 60) }
    }

    private func feature<More: View>(fallbackLabel: String? = nil, state: String, title: String, detail: String,
                                     action: String, detailLines: Int? = 3, open: @escaping () -> Void, @ViewBuilder more: () -> More) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                TodayBriefHeading(date: date, title: fallbackLabel ?? "今日简报")
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if bulletin != nil {
                    Button(action: open) {
                        HStack(spacing: 6) {
                            Text(verbatim: state).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption2)
                        }.frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }.buttonStyle(.plain).foregroundStyle(Color.tone(.muted))
                } else if fallbackLabel != nil || !state.isEmpty {
                    VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                        if !state.isEmpty { Text(verbatim: state).foregroundStyle(Color.tone(.muted)) }
                    }
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .frame(minWidth: 44, minHeight: 44)
                }
            }.font(.footnote).frame(minHeight: 44)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 13) {
                    Text(simplified: title).font(.system(size: form == .pad ? tabletTitle : compactTitle, weight: .semibold))
                        .tracking(-0.45).lineSpacing(4)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    if !detail.isEmpty && detail != title {
                        Text(simplified: detail).lineLimit(typeSize.isAccessibilitySize ? nil : detailLines).font(.callout).lineSpacing(8)
                            .fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.tone(.muted))
                    }
                }
                .multilineTextAlignment(.leading)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }.buttonStyle(.plain).padding(.top, 3).accessibilityAddTraits(.isHeader)
            HStack(spacing: 20) {
                Button(action: open) { HStack { Text(action); Image(systemName: "arrow.right") } }
                    .foregroundStyle(Color.tone(.accent))
                more().buttonStyle(MorningSecondaryAction())
            }.font(.system(size: 14, weight: .medium)).buttonStyle(RoomyButton()).padding(.top, 11)
        }
        .padding(.top, 10).padding(.bottom, 14)
        .overlay(alignment: .bottom) { Rule() }
    }

    private struct MorningSecondaryAction: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                .foregroundStyle(Color.tone(.muted)).opacity(configuration.isPressed ? 0.6 : 1)
        }
    }

    @ViewBuilder private var watch: some View {
        let showsContent = cards.showsWatch
        let visible = showsContent && bulletin?.showWatch != false && desk.blocked.isEmpty ? report : nil
        let discovery = visible.flatMap { report -> ResearchArchive? in
            guard let background = report.backgroundSource, let ids = report.inputs?.ids,
                  ids.indices.contains(background), !desk.preferences.less.contains(ids[background]),
                  report.discoveryTitle != report.openQuestion else { return nil }
            return report
        }
        let question = visible.flatMap { report -> String? in
            guard !desk.preferences.paused.contains(report.id) || desk.deadline(report) != nil || desk.follows(report) else { return nil }
            return report.openQuestion
        }
        let resumes = showsContent ? cards.resumes : []
        let elsewhere = showsContent ? items.elsewhere : nil
        let found = showsContent && phase == .active ? (desk.watch?.rows(desk.followed) ?? []).filter { $0.item.local != bulletinItem } : []
        let otherItems = showsContent ? cards.otherItems.filter { item in !found.contains { $0.item.local == item.id } } : []
        let draft = showsContent && connection.isLocal && phase == .active && desk.blocked.isEmpty ? catalog.drafts.first : nil
        let count = resumes.count + found.count + otherItems.count + [discovery != nil, question != nil, elsewhere != nil, draft != nil].filter { $0 }.count

        TodaySectionHeading("值得关注", count: count, action: "管理关注") {
            if connection.isLocal { desk.open(.following, for: report) } else { chrome.sheet = .following }
        }
        if list.loaded, count == 0 {
            Text("还没有关注项。可从「管理关注」恢复。")
                .font(.callout).foregroundStyle(Color.tone(.muted))
                .padding(.vertical, 10)
        }
        ForEach(found.prefix(allFound ? found.count : 3)) { row in
            StudyLine(label: row.item.reason == .correction ? "有更正" : "新资料", title: row.title, detail: row.item.words) {
                desk.watch?.finish(row)
                let key = ShelfItem.Key(kind: .doc, id: row.item.local)
                if connection.page(key) == nil { _ = connection.page(kind: .doc, id: row.item.local, title: row.title, updated: 0) }
                place.today = key
            }
            .contextMenu {
                Button("已阅", systemImage: "checkmark") { desk.watch?.finish(row) }
                Button("明天再看", systemImage: "clock") { desk.watch?.postpone(row, until: Calendar.current.startOfDay(for: .now.addingTimeInterval(86_400))) }
            }
        }
        if found.count > 3 { Button(allFound ? "收起" : "全部\(found.count)条") { allFound.toggle() }.buttonStyle(RoomyButton()) }
        if let problem = desk.watch?.problem { FormWords(problem) }
        if let discovery {
            StudyLine(label: "新线索", title: discovery.discoveryTitle, detail: "背景材料 · " + discovery.studyTitle) {
                desk.open(.discovery, for: discovery)
            }
        }
        if let visible, let question {
            let date = desk.deadline(visible)
            StudyLine(label: date == nil ? (desk.follows(visible) ? "跟踪中" : "待查证") : "即将到期", tone: .warm, title: question,
                      detail: date.map { $0.dayWords + "复核" } ?? "仍需补充证据") {
                desk.open(.question, for: visible)
            }
        }
        ForEach(resumes, id: \.item.key) { left in
            let part = connection.progress(of: left.item)
            Button { open(left.item) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("接着读").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted))
                        Spacer()
                        if let part {
                            ProgressView(value: part).frame(width: 48)
                            Text(part, format: .percent.precision(.fractionLength(0))).font(.footnote.monospacedDigit())
                        }
                    }
                    HStack { Text(verbatim: left.item.title).font(.callout.weight(.medium)); Spacer()
                        Image(systemName: "arrow.right").foregroundStyle(Color.tone(.accent)) }
                    Text(left.moved, format: .relative(presentation: .named)).font(.footnote).foregroundStyle(Color.tone(.muted))
                }.multilineTextAlignment(.leading).contentShape(.rect).padding(.vertical, 14)
            }.buttonStyle(.plain).overlay(alignment: .bottom) { Rule() }
            .modifier(ItemActions(connection: connection, item: connection.merged(left.item), work: work))
        }
        if let activity = elsewhere, let kind = ResourceKind(rawValue: activity.target.kind), let id = activity.target.id {
            let date = Date(timeIntervalSince1970: Double(activity.confirmedAt))
            let detail = [activity.deviceLabel, date.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · ")
            StudyLine(label: "接着读", title: activity.title, detail: detail) {
                place.today = ShelfItem.Key(kind: kind, id: id)
            }
        }
        ForEach(otherItems, id: \.key) { item in
            let isEdition = item.key == items.edition?.key
            let reason = connection.picks?.first(where: { $0.item.key == item.key })?.reason
            StudyLine(label: isEdition ? editionTitle : item.categoryTitle, title: item.title,
                      detail: isEdition ? local?.words ?? item.summary ?? "" : reason ?? item.source ?? "") { open(item) }
                .modifier(ItemActions(connection: connection, item: item, work: work, reason: reason))
        }
        if count > 0, showsContent, connection.isLocal, let picks = connection.picks, !picks.isEmpty,
           (connection.facets.value?.lists?.unread ?? 0) > picks.count {
            Button("换一批") { Task { await connection.pick(others: true) } }.buttonStyle(RoomyButton())
        }
        if let draft {
            StudyLine(label: "研究主题", title: draft.dialogue.question, detail: draft.dialogue.step.rawValue) {
                enter(StudyDesk(draft: draft.dialogue))
            }
        }
    }

    private func open(_ item: ShelfItem) {
        _ = connection.page(item)
        place.today = item.key
    }

    private func enter(_ desk: StudyDesk) {
        place.review = .study(desk)
        place.tab = .review
    }
}
