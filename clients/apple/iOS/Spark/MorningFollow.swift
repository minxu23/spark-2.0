import SparkCore
import SparkMobile
import SwiftUI

/// All suggestions are derived from this connection. No research titles cross accounts.
struct FollowingPanel: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @Environment(StudyCatalog.self) private var catalog
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @State private var sources = false
    @Environment(\.scenePhase) private var phase

    private var desk: MorningDesk { MorningDesk.inWindow(chrome) }
    private var report: ResearchArchive? {
        guard connection.isLocal, phase == .active, session.current === connection,
              desk.source == MorningSource(connection), desk.blocked.isEmpty else { return nil }
        return desk.report(catalog)
    }

    @ViewBuilder var body: some View {
        if place.tab == .today, !chrome.focusing, let route = desk.path.last {
            switch route {
            case .intake, .receipt:
                savedNotes
            case .discovery, .question:
                if let report { research(report) } else { following }
            case .change, .passage:
                if let report { evidence(report) } else { following }
            default: following
            }
        } else { following }
    }

    private var savedNotes: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudyHeading(text: "已有书摘")
            if let report, let ids = report.inputs?.ids, let excerpts = report.excerpts {
                let marked = excerpts.indices.filter { index in
                    ids.indices.contains(index) && connection.store.record(.init(kind: .doc, id: ids[index])).hasNotes
                }
                if marked.isEmpty { FormWords("这些研究资料暂无书摘。") }
                ForEach(marked, id: \.self) { index in
                    let notes = connection.store.record(.init(kind: .doc, id: ids[index]))
                    StudyLine(label: "读书笔记", title: excerpts[index].title,
                              detail: "\(notes.highlights.count) 条划线", compact: true) {
                        chrome.drawer = false
                        Task { await desk.locate(index, report: report, connection: connection, session: session, place: place) }
                    }
                }
            }
            Button("查看读书笔记") {
                chrome.drawer = false
                place.open(ShelfFilter(list: .notes))
            }.buttonStyle(RoomyButton())
        }
    }

    private func research(_ report: ResearchArchive) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            StudyHeading(text: "当前主题")
            StudyLine(label: "研究主题", title: report.studyTitle,
                      detail: StudyWords(english: false).status(report.versions?.current?.status), compact: true) {
                show(.study(StudyDesk(archive: report.id, section: .overview)))
            }
            StudyHeading(text: "研究档案").padding(.top, 15)
            Button { navigate(.materials) } label: {
                StudyShortcut(title: "研究材料", value: String(report.excerpts?.count ?? 0))
            }
            Button { show(.study(StudyDesk(archive: report.id, section: .report))) } label: {
                StudyShortcut(title: "研究报告")
            }
            Button { show(.study(StudyDesk(archive: report.id, section: .overview, detail: .history))) } label: {
                StudyShortcut(title: "版本记录", value: String(report.versions?.versions.count ?? 0))
            }
            StudyHeading(text: "跟踪").padding(.top, 15)
            Button("管理关注") { navigate(.following) }.buttonStyle(RoomyButton())
        }
    }

    @ViewBuilder private func relation(_ report: ResearchArchive, index: Int) -> some View {
        let group = report.groupedSources.first { $0.contains(index) }
        let anchors = report.evidence?.anchors.filter { $0.source == index + 1 } ?? []
        let linked = report.claims.filter { claim in anchors.contains { $0.claim == claim.id } }
        if anchors.isEmpty {
            StudyLabel(text: "背景材料")
            let reason = report.backgroundSource == index ? report.morningDiscovery?.reason : nil
            FormWords(reason ?? "这份资料没有直接支持本版判断。")
        } else if let group {
            StudyLabel(text: "同组观测")
            FormWords("这组观测有" + String(group.count) + "份相关资料，核对时只计一次。")
        } else {
            StudyLabel(text: "引用依据")
            FormWords("本版判断引用了这份材料，请对照原段核实适用范围。")
        }
        if !linked.isEmpty {
            StudyHeading(text: "涉及的判断").padding(.top, 12)
            ForEach(linked, id: \.id) { claim in
                StudyLine(label: claim.chapter, title: report.studyText(claim), compact: true) {
                    let study = StudyDesk(archive: report.id, section: .overview)
                    study.openReview(.review, claim: claim.id)
                    show(.study(study))
                }
            }
        }
    }

    private func evidence(_ report: ResearchArchive) -> some View {
        let excerpts = report.excerpts ?? []
        return VStack(alignment: .leading, spacing: 0) {
            if desk.path.last == .passage, let citation = desk.passage, citation.archive == report.id {
                relation(report, index: citation.index)
            }
            StudyHeading(text: desk.path.last == .passage ? "相关资料" : "核对原文")
            ForEach(excerpts.indices.filter { $0 != desk.passage?.index }, id: \.self) { n in
                let shared = report.groupedSources.contains { $0.contains(n) }
                let label = n == report.backgroundSource ? "背景材料" : shared ? "同组观测" : "引用依据"
                StudyLine(label: label, title: excerpts[n].title, detail: report.morningQuote(n) ?? "原段待核对", compact: true) {
                    chrome.drawer = false
                    Task { await desk.locate(n, report: report, connection: connection, session: session, place: place) }
                }
            }
            Button("研究材料") { show(.study(StudyDesk(archive: report.id, section: .materials))) }
                .buttonStyle(RoomyButton())
        }
    }

    private var otherTopics: [ResearchArchive] {
        guard desk.blocked.isEmpty, desk.source == MorningSource(connection) else { return [] }
        var names = Set([report?.studyTitle].compactMap { $0 })
        return catalog.reports.filter { names.insert($0.studyTitle).inserted }
    }

    private var following: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                StudyHeading(text: "我的关注")
                Button("管理") {
                    if place.tab == .today && connection.isLocal { navigate(.following) }
                    else { chrome.sheet = .following }
                }.font(.subheadline).buttonStyle(RoomyButton()).fixedSize()
            }
            if connection.isLocal && phase == .active && session.current === connection && desk.blocked.isEmpty {
                if let report {
                    let state = MorningBulletin.make(report: report, desk: desk, feeds: session.subscriptions)
                    StudyLine(label: "研究主题", title: report.studyTitle, detail: state?.state ?? "", compact: true) {
                        show(.study(StudyDesk(archive: report.id, section: .overview)))
                    }
                    if let question = report.openQuestion, place.tab == .today {
                        StudyLine(label: "待查证", tone: .warm, title: question,
                                  detail: desk.deadline(report).map { $0.dayWords + " 到期" } ?? "", compact: true) {
                            navigate(.question)
                        }
                    }
                }
                ForEach(session.focusTopics.prefix(3), id: \.name) { topic in
                    StudyLine(label: "最近关注", title: topic.name, detail: topic.lines.first?.text ?? "", compact: true) {
                        chrome.drawer = false
                        place.study(.focus(topic.name))
                        place.tab = .review
                    }
                }
                ForEach(otherTopics.prefix(3)) { report in
                    StudyLine(label: "研究主题", title: report.studyTitle, detail: report.studyPending.isEmpty ? "" : "\(report.studyPending.count) 项待复核", compact: true) {
                        show(.study(StudyDesk(archive: report.id, section: .overview)))
                    }
                }
                ForEach(catalog.drafts.prefix(2)) { draft in
                    StudyLine(label: "研究草稿", title: draft.dialogue.question, detail: draft.dialogue.step.rawValue, compact: true) {
                        show(.study(StudyDesk(draft: draft.dialogue)))
                    }
                }
                if catalog.drafts.isEmpty && catalog.reports.isEmpty && !catalog.loading {
                    Button("新建研究主题") { show(.study(StudyDesk())) }.buttonStyle(RoomyButton())
                }
            }
            if !connection.isLocal, let brief = connection.brief.value, connection.brief.problem == nil {
                ForEach(brief.items.prefix(2), id: \.key) { item in
                    StudyLine(label: item.categoryTitle, title: item.title, detail: item.source ?? "", compact: true) {
                        chrome.drawer = false
                        place.today = item.key
                    }
                }
            }
            if connection.isLocal, session.subscriptions != nil || !desk.blocked.isEmpty {
                StudyHeading(text: "来源检查").padding(.top, 14)
                if !desk.blocked.isEmpty {
                    StudyLine(label: "访问已变更", tone: .warm, title: "有来源权限或内容变化",
                              detail: "请重新核对引用资料", compact: true) { navigate(.checks) }
                } else if let feeds = session.subscriptions {
                    let checks = desk.checks(feeds)
                    let time = checks.compactMap(\.checked).max()
                    StudyLine(label: time.map { "上次检查 · " + $0.clockWords } ?? "",
                              title: checks.isEmpty ? "添加订阅" : "\(checks.filter(\.complete).count) / \(checks.count) 个来源已检查",
                              detail: feeds.problem ?? (checks.isEmpty ? feeds.status : "检查计划 · " + desk.plan), compact: true) {
                        if place.tab == .today { navigate(.checks) } else { sources = true }
                    }
                }
                if place.tab == .today {
                    Button("跟踪设置") { navigate(.settings) }.buttonStyle(RoomyButton())
                }
            }
        }
        .sheet(isPresented: $sources) { StatusSheet(page: .feeds) }
    }

    private func navigate(_ route: MorningRoute) {
        chrome.drawer = false
        if desk.path.last != route { desk.open(route, for: report) }
    }

    private func show(_ choice: ReviewChoice) {
        chrome.drawer = false
        place.review = choice
        place.tab = .review
    }
}

struct TodayFollowing: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(StudyCatalog.self) private var catalog
    @Environment(\.dismiss) private var dismiss
    @State private var status: StatusPage?
    @State private var topic: String?
    @State private var all = false

    var body: some View {
        NavigationStack {
            List {
                if connection.isLocal {
                    Section("最近关注与定期跟踪") {
                        RecentFocusRow { topic = $0 }
                    }
                    Section("研究主题") {
                        StudyTopics(catalog: catalog, all: $all) { desk in open(desk) }
                        Button("新建研究主题") { open(StudyDesk()) }
                    }
                    Section("简报与来源") {
                        if session.episodes != nil {
                            Button("今日简报设置与重写") { status = .assistant }
                            Button("整理任务") { status = .jobs }
                        }
                        if session.subscriptions != nil {
                            Button("管理订阅来源") { status = .feeds }
                        }
                    }
                }
                if connection.hasLists {
                    Section("收藏") {
                        Button("星标") { show(.starred) }
                        Button("稍后再读") { show(.later) }
                    }
                }
                if !connection.foldedNames.isEmpty {
                    Section("已折叠的来源") {
                        ForEach(connection.foldedNames.sorted(), id: \.self) { name in
                            Button("展开「\(name)」") { Task { await connection.setFolded(name, false) } }
                        }
                    }
                }
                PlaceMenu(connection: connection)
            }
            .navigationTitle("管理关注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .navigationDestination(item: $topic) { FocusPage(name: $0) }
            .sheet(item: $status) { StatusSheet(page: $0) }
        }
    }

    private func show(_ list: ShelfFilter.Collected) {
        place.open(ShelfFilter(list: list))
        dismiss()
    }

    private func open(_ desk: StudyDesk) {
        place.review = .study(desk)
        place.tab = .review
        dismiss()
    }
}

/// Freeze the order for this reading session. Toggling a flag must not move the current article.
struct FocusQueue: View {
    let connection: Connection
    var origin: Place.Tab = .today
    var shelfList: ShelfList?
    @Environment(Place.self) private var place
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @State private var returnToColumn = ColumnReturn()
    @State private var article: ReaderPage?
    @State private var source: MorningSource?
    private struct QueueRequest: Equatable {
        let source: MorningSource
        let shelfLoaded: Bool
    }
    @State private var queueItems = [ShelfItem]()
    @State private var shelfKeys: [ShelfItem.Key]?

    // Only the order is frozen. Never reuse a cached shelf row after a
    // revocation, failed refresh or replacement of the underlying list.
    private var currentItems: [ShelfItem] {
        guard let shelfKeys else { return queueItems }
        guard let shelfList, shelfList.loaded, !shelfList.accessLost, shelfList.problem == nil else { return [] }
        return shelfKeys.compactMap { key in shelfList.items.first { $0.key == key } }
    }

    private var items: [ShelfItem] {
        let excluded = MorningAccess.forConnection(connection).excluded
        return currentItems.filter {
            ($0.away == nil || !connection.isGone($0)) && !excluded.contains(MorningItems.identity($0, in: connection))
        }
    }
    @ScaledMetric(relativeTo: .title) private var titleSize = 28.0
    @ScaledMetric(relativeTo: .largeTitle) private var padTitleSize = 32.0
    @State private var index = 0

    var body: some View {
        VStack(spacing: 0) {
            if form == .duo {
                HStack {
                    Button { returnToColumn(dismiss) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.backward").font(.system(size: 15))
                            Text(origin == .shelf ? "书架" : "今天")
                        }
                        .padding(.leading, 10).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).padding(.leading, -12)
                    .background { ColumnReturn.Anchor(owner: returnToColumn).allowsHitTesting(false) }
                    Spacer()
                    if items.indices.contains(index) {
                        Text("\(index + 1) / \(items.count)").font(.footnote)
                            .monospacedDigit().foregroundStyle(Color.tone(.muted))
                    }
                }
                .overlay {
                    Text("专注阅读").fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 72).allowsHitTesting(false)
                }
                .font(.subheadline).padding(.horizontal, margin).frame(minHeight: 58)
                .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
            } else {
                HStack(spacing: 10) {
                    Button { returnToColumn(dismiss) } label: {
                        Label(origin == .shelf ? "书架" : "今天", systemImage: "chevron.left").font(.subheadline)
                            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .background { ColumnReturn.Anchor(owner: returnToColumn).allowsHitTesting(false) }
                    Text("专注阅读").font(.subheadline.weight(.medium))
                    Spacer(minLength: 0)
                    if form == .phone { SparkTools().padding(.trailing, -10) }
                }.padding(.horizontal, margin).frame(minHeight: 56)
            }
            ScrollView {
                if source != MorningSource(connection) {
                    ProgressView("正在读取…").frame(minHeight: 80)
                } else if items.indices.contains(index) {
                    page(connection.merged(items[index])).id(items[index].key)
                } else {
                    ContentUnavailableView("暂无未读资料", systemImage: "books.vertical")
                    Button("去书架选一篇") { dismiss(); place.tab = .shelf }.buttonStyle(RoomyButton())
                }
            }
        }
        .navigationBarBackButtonHidden()
        .sparkHomeColumn(origin)
        .background(Color.tone(.paper))
        .modifier(ColumnEdgeReturn(enabled: article == nil && place.tab == origin && (origin != .today || place.today == nil)) {
            returnToColumn(dismiss)
        })
        .navigationDestination(item: $article) { ReaderView(page: $0) }
        .onChange(of: items.map(\.key)) {
            if !items.indices.contains(index) { index = max(0, items.count - 1) }
        }
        .task(id: QueueRequest(source: MorningSource(connection), shelfLoaded: shelfList?.loaded == true)) {
            let requested = MorningSource(connection)
            guard requested != source || (queueItems.isEmpty && shelfKeys == nil) else { return }
            let previous = items.indices.contains(index) ? items[index].key : nil
            let edition = connection.isLocal ? await connection.edition() : nil
            guard !Task.isCancelled, requested == MorningSource(connection) else { return }
            let morning = MorningItems(connection: connection, local: edition)
            let current = morning.resumes.map(\.item)
            let brief = ([morning.edition].compactMap { $0 } + morning.suggestions).filter { $0.categoryTitle != "简报" }
            let queue = FocusReading.queue([current, brief, connection.today.items.filter { $0.categoryTitle != "简报" }, connection.today.items], merging: connection.merged)
            // A cold launch can go straight to the shelf before Today has loaded.
            // Use the visible list only in that case. Keep the same unread, summary
            // and duplicate filters, and never borrow a stale or revoked list.
            if queue.isEmpty, !connection.today.loaded, let shelfList,
               shelfList.loaded, !shelfList.accessLost, shelfList.problem == nil {
                shelfKeys = FocusReading.queue([shelfList.items], merging: connection.merged).map(\.key)
            } else {
                shelfKeys = nil
            }
            queueItems = queue
            index = items.firstIndex { $0.key == previous } ?? 0
            source = requested
        }
    }

    private func page(_ item: ShelfItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(item.categoryTitle).foregroundStyle(Color.tone(.accent))
                if let source = item.source, !source.isEmpty { Text("·  " + source).lineLimit(1) }
                Spacer()
                if form != .duo { Text(String(format: "%02d  /  %d", index + 1, items.count)).monospacedDigit() }
            }.font(.subheadline).foregroundStyle(Color.tone(.muted))
            if form == .duo {
                Text(simplified: item.title)
                    .font(Font(FontShelf.shared.font(appearance.style.heading, size: appearance.style.size * 4 / 3 * appearance.style.headings.scale, weight: .semibold)))
                    .lineSpacing(appearance.style.size * 0.28).padding(.top, 10)
                    .accessibilityAddTraits(.isHeader)
                if let summary = item.summary, !summary.isEmpty, summary != item.title {
                    Text(simplified: summary).passageFace(appearance.style.size)
                        .lineSpacing(appearance.style.size * max(0, appearance.style.line - 1.24))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 20)
                }
            } else {
                Text(simplified: item.title).font(.system(size: form == .pad ? padTitleSize : titleSize, weight: .semibold)).lineSpacing(6)
                    .padding(.top, 62).accessibilityAddTraits(.isHeader)
                if let summary = item.summary, !summary.isEmpty, summary != item.title {
                    Text(simplified: summary).passageFace(form == .pad ? 24 : 22).lineSpacing(form == .pad ? 16 : 15)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 28)
                }
            }
            Button {
                // Push on the queue so Back restores the current item, even on Today.
                article = connection.page(item)
            } label: {
                HStack { Text("读全文"); Image(systemName: "arrow.right") }
                    .foregroundStyle(Color.sparkGreen).frame(minHeight: 44)
            }.buttonStyle(.plain).padding(.top, 24)
            Rule().padding(.top, 22)
            HStack(spacing: 8) {
                move(-1)
                Spacer(minLength: 0)
                if connection.hasLists {
                    let later = item.later == true
                    Button { connection.set(.later, !later, of: item) } label: {
                        Label(later ? "已加入" : "稍后再读", systemImage: later ? "bookmark.fill" : "bookmark")
                            .frame(minHeight: 44)
                    }
                }
                Spacer(minLength: 0)
                move(1)
            }.font(.subheadline.weight(.medium)).padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, margin).padding(.vertical, form == .duo ? 20 : 24)
    }

    private func move(_ step: Int) -> some View {
        Button {
            if items.indices.contains(index + step) { index += step }
        } label: {
            HStack(spacing: 4) {
                if step < 0 { Image(systemName: "chevron.left") }
                Text(step < 0 ? "上一篇" : "下一篇")
                if step > 0 { Image(systemName: "chevron.right") }
            }.frame(minWidth: 44, minHeight: 44)
        }
        .foregroundStyle(Color.tone(items.indices.contains(index + step) ? .ink : .muted))
        .disabled(!items.indices.contains(index + step))
    }
}
