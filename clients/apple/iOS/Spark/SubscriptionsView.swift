import SparkCore
import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

/// What a line at the head of 「今天」 leads to.
enum StatusPage: Identifiable {
    case feeds, jobs
    /// Those of the service.
    case tasks
    /// Where the model of the daily brief is chosen.
    case assistant
    var id: Self { self }
}

struct StatusSheet: View {
    let page: StatusPage
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .feeds: if let subscriptions = session.subscriptions { SubscriptionsView(subscriptions: subscriptions) { dismiss() } }
                case .jobs: if let episodes = session.episodes { JobsView(episodes: episodes) }
                case .tasks: if let service = session.connection { TasksView(connection: service) }
                case .assistant: if let episodes = session.episodes { AssistantView(assistant: episodes.assistant) }
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .modifier(ModalReadingTools())
    }
}

extension Subscriptions {
    var hasStatus: Bool { !feeds.isEmpty || problem != nil }

    var status: String {
        if let progress { return "正在检查订阅，\(progress.done)/\(progress.total)" }
        guard let lastChecked else { return "订阅还没有检查过" }
        return lastChecked.formatted(.relative(presentation: .named)) + "检查过订阅" + (result.map { "，" + $0 } ?? "")
    }
}

/// This page is pushed from My Library or presented by the existing status/shelf sheets.
struct SubscriptionsView: View {
    @StudyLanguage private var t
    let subscriptions: Subscriptions
    /// Closes the sheet around it before the shelf opens.
    let leave: () -> Void
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.sparkMargin) private var margin
    @State private var kind: String
    /// The person chose a type, so a new subscription starts with it. Otherwise the source tells.
    @State private var choseKind = false
    @State private var words = ""
    @State private var scope = Scope.all
    @State private var group: String?
    @State private var adding = false
    @State private var picking = false
    @State private var listing: Subscriptions.Listing?
    @State private var problem: String?
    @State private var changing: Feed.ID?
    @State private var choosing: PendingRoute?
    @State private var organizing: Sources?
    @State private var counted = false
    @AppStorage("feeds.order") private var order = Subscriptions.Order.newest

    init(subscriptions: Subscriptions, initialKind: String = "播客", leave: @escaping () -> Void = {}) {
        self.subscriptions = subscriptions
        self.leave = leave
        _kind = State(initialValue: Feed.kinds.contains(initialKind) ? initialKind : "播客")
    }

    private enum Scope: String, CaseIterable {
        case all, paused, empty, failed

        func title(_ t: StudyWords) -> String {
            switch self {
            case .all: t("全部", "All")
            case .paused: t("暂停", "Paused")
            case .empty: t("未收录", "Uncollected")
            case .failed: t("检查失败", "Failed")
            }
        }
    }

    private struct Sources: Hashable {
        let ids: [Feed.ID]
    }

    private struct PendingRoute: Hashable {
        let ids: Set<Feed.ID>
        let kind: String
    }

    private struct Counted: Equatable {
        let stamp: Int?
        let busy: Bool
        let result: String?
    }

    private var types: [String] { ["播客", "信息"] + Feed.kinds.filter { $0 != "播客" && $0 != "信息" } }
    private var typeFeeds: [Feed] { subscriptions.feeds.filter { $0.kind == kind } }
    private var searched: [Feed] {
        let query = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return typeFeeds.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.group.localizedCaseInsensitiveContains(query)
        }
    }

    private func matches(_ feed: Feed, _ scope: Scope) -> Bool {
        switch scope {
        case .all: true
        case .paused: feed.paused
        case .empty: counted && subscriptions.tally(feed) == nil
        case .failed: feed.failure != nil
        }
    }

    private var scoped: [Feed] { searched.filter { matches($0, scope) } }
    private var groups: [String] { Set(scoped.map(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private var groupFeeds: [Feed] {
        guard let group else { return [] }
        return typeFeeds.filter { $0.group == group }
    }

    private var shown: [Feed] {
        subscriptions.sorted(scoped.filter { group == nil || $0.group == group }, by: order)
    }

    var body: some View {
        let pending = Dictionary(grouping: subscriptions.pending(Set(typeFeeds.map(\.id))), by: \.feed)
        let displayed = shown
        let pendingCount = displayed.reduce(0) { $0 + (pending[$1.id]?.count ?? 0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                typeTabs
                searchRow
                commandRow(for: displayed, pendingCount: pendingCount)
                if let problem = problem ?? subscriptions.problem {
                    Text(simplified: problem).font(.footnote).foregroundStyle(Color.tone(.warm))
                } else if let result = subscriptions.result, !result.isEmpty {
                    AccountNote(result)
                }
                filters
                if displayed.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(displayed) { feed in
                            SubscriptionPaneRule()
                            FeedRow(feed: feed, tally: subscriptions.tally(feed), counted: counted,
                                    pendingCount: pending[feed.id]?.count ?? 0) { changing = feed.id }
                                .contextMenu { feedActions(feed) }
                        }
                        SubscriptionPaneRule()
                    }
                }
                Button(t("导入订阅清单", "Import subscriptions"), systemImage: "arrow.right") { picking = true }
                    .labelStyle(SubscriptionPaneTrailingIcon())
                    .buttonStyle(RoomyButton())
                if subscriptions.damaged > 0 {
                    Note(text: t("有\(subscriptions.damaged)个订阅读不出来，文件仍在这台设备上。", "Could not read \(subscriptions.damaged) subscriptions. Their files are still on this device."))
                }
                if !subscriptions.failed.isEmpty, subscriptions.progress == nil {
                    Button(t("重试没有打开的\(subscriptions.failed.count)个", "Retry \(subscriptions.failed.count) failed sources")) {
                        check(subscriptions.failed)
                    }.buttonStyle(RoomyButton())
                }
                if session.episodes != nil, counted, subscriptions.unread(in: displayed) > 0 {
                    Button(t("整理未读", "Process unread"), systemImage: "chevron.right") { organize(displayed) }
                        .labelStyle(SubscriptionPaneTrailingIcon())
                        .buttonStyle(RoomyButton())
                }
                if !subscriptions.feeds.isEmpty { automatic }
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.tone(.paper))
        .sparkDetailColumn()
        .tint(Color.tone(.accent))
        .navigationTitle(t("订阅管理", "Subscriptions"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Counted(stamp: session.local?.store.stamp, busy: subscriptions.progress != nil, result: subscriptions.result)) {
            guard subscriptions.open(), subscriptions.progress == nil else { return }
            guard let connection = session.local, session.current === connection,
                  (try? await connection.client.shelf()) != nil, !Task.isCancelled else { return }
            await subscriptions.count()
            if !Task.isCancelled, session.current === connection { counted = true }
        }
        .onChange(of: words) { group = nil }
        .onChange(of: groups) { if let group, !groups.contains(group) { self.group = nil } }
        .navigationDestination(item: $changing) { id in
            FeedView(subscriptions: subscriptions, id: id, open: open).pageBar()
        }
        .navigationDestination(item: $choosing) { route in
            if let connection = session.local, session.current === connection {
                SubscriptionPanePending(subscriptions: subscriptions, connection: connection, sourceIDs: route.ids, kind: route.kind)
                    .environment(session).pageBar()
            }
        }
        .navigationDestination(item: $organizing) { route in
            if let connection = session.local, let episodes = session.episodes {
                SubscriptionPaneSelection(subscriptions: subscriptions, connection: connection, episodes: episodes, sourceIDs: route.ids).pageBar()
            }
        }
        .refreshable {
            let ids = Set(typeFeeds.filter { !$0.paused }.map(\.id))
            guard subscriptions.progress == nil, !ids.isEmpty else { return }
            await subscriptions.check(ids)
        }
        .sheet(isPresented: $adding) {
            SubscriptionAddFeedView(subscriptions: subscriptions, preferredKind: choseKind ? kind : nil)
        }
        .sheet(isPresented: Binding(get: { listing != nil }, set: { if !$0 { listing = nil } })) {
            if let listing { ImportFeedsView(subscriptions: subscriptions, listing: listing) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.xml, .json, .data]) { read($0) }
    }

    private var typeTabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                ForEach(types, id: \.self) { type in
                    SubscriptionPaneTab(title: t.feedKind(type), selected: type == kind) {
                        (kind, scope, group, words, choseKind) = (type, .all, nil, "", true)
                    }
                }
            }
        }.scrollIndicators(.hidden)
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
                TextField(kind == "播客" ? t("搜索节目或分类", "Search shows or groups") : t("搜索来源或分类", "Search sources or groups"), text: $words)
                    .font(.subheadline)
                    .foregroundStyle(Color.tone(.ink))
                if !words.isEmpty {
                    Button { words = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.tone(.muted))
                    .accessibilityLabel(t("清除搜索", "Clear search"))
                }
            }
            .padding(.leading, 13)
            .frame(minHeight: 46)
            .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 12))
            Button { adding = true } label: {
                Label(t("订阅", "Subscribe"), systemImage: "plus")
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.tone(.accent))
            .accessibilityLabel(t("添加订阅", "Add subscription"))
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 13) { scopeTabs; Spacer(minLength: 0); filterMenu }
                VStack(alignment: .leading, spacing: 0) {
                    ScrollView(.horizontal) { HStack(spacing: 13) { scopeTabs } }.scrollIndicators(.hidden)
                    filterMenu
                }
            }
            if let group {
                Button(group.isEmpty ? t("未分组", "Ungrouped") : group, systemImage: "xmark.circle") { self.group = nil }
                    .font(.footnote).buttonStyle(RoomyButton())
                    .accessibilityHint(t("清除分类筛选", "Clear group filter"))
            }
        }
    }

    @ViewBuilder private var scopeTabs: some View {
        ForEach(Scope.allCases.filter { $0 != .failed || scope == .failed || searched.contains { $0.failure != nil } }, id: \.self) { value in
            let feeds = searched.filter { matches($0, value) && (group == nil || $0.group == group) }
            let title = value.title(t)
            SubscriptionPaneTab(title: value == .empty && !counted ? title : "\(title) \(feeds.count)", selected: scope == value) {
                (scope, group) = (value, nil)
            }
            .disabled(value == .empty && !counted)
        }
    }

    private var filterMenu: some View {
        Menu {
            if !groups.isEmpty {
                Menu(t("分类", "Groups")) {
                    Button(t("全部分类", "All groups")) { group = nil }
                    ForEach(groups, id: \.self) { name in
                        let count = scoped.filter { $0.group == name }.count
                        Button("\(name.isEmpty ? t("未分组", "Ungrouped") : name) · \(count)") { group = name }
                    }
                }
            }
            Menu(t("检查订阅", "Check subscriptions")) {
                Button(t("检查全部类型", "Check all types")) { check(subscriptions.feeds) }
                    .disabled(subscriptions.progress != nil || subscriptions.feeds.allSatisfy(\.paused))
                if group != nil {
                    Button(t("只检查当前分类", "Check this group")) { check(groupFeeds) }
                        .disabled(subscriptions.progress != nil || groupFeeds.allSatisfy(\.paused))
                }
            }
            Picker(t("排序", "Sort"), selection: $order) {
                ForEach(Subscriptions.Order.allCases, id: \.self) { Text($0.title(t)).tag($0) }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease").frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel(t("筛选与排序", "Filter and sort"))
    }

    private func commandRow(for feeds: [Feed], pendingCount: Int) -> some View {
        HStack(spacing: 8) {
            if pendingCount > 0 {
                Button {
                    choosing = PendingRoute(ids: Set(feeds.map(\.id)), kind: kind)
                } label: {
                    let amount = kind == "播客" ? "\(pendingCount)期" : "\(pendingCount)篇"
                    Label(t("待选\(amount)", "\(pendingCount) to select"), systemImage: "chevron.right")
                        .labelStyle(SubscriptionPaneTrailingIcon())
                }
                .buttonStyle(RoomyButton())
                .disabled(session.local == nil || session.current !== session.local)
                .accessibilityIdentifier("spark.subscriptions.pending")
            } else {
                Text(t("新内容直接进书架", "New items go to your library"))
                    .font(.footnote).foregroundStyle(Color.tone(.muted))
            }
            Spacer(minLength: 0)
            if let progress = subscriptions.progress {
                ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                    .frame(maxWidth: 74).accessibilityLabel(t("刷新进度", "Refresh progress"))
                Button(t("停止", "Stop"), action: subscriptions.stop).buttonStyle(RoomyButton())
            } else {
                let recent = typeFeeds.compactMap(\.checked).max().map { abs($0.timeIntervalSinceNow) < 60 } ?? false
                Button { check(typeFeeds) } label: {
                    Label(recent ? t("刚刚刷新", "Just checked") : t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(RoomyButton()).disabled(typeFeeds.allSatisfy(\.paused))
                .accessibilityLabel(t("刷新", "Refresh"))
                .accessibilityHint(t("检查这个类型下未暂停的订阅", "Check active subscriptions in this category"))
            }
        }
        .frame(minHeight: 44)
        .accessibilityValue(Text(simplified: subscriptions.status))
    }

    private var emptyState: some View {
        Text(typeFeeds.isEmpty ? t("还没有这一类型的订阅。", "No subscriptions in this category yet.") : t("没有符合筛选条件的订阅。", "No subscriptions match these filters."))
            .font(.subheadline)
            .foregroundStyle(Color.tone(.muted))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
    }

    private var automatic: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(t("打开 Spark 时自动检查", "Check when Spark opens"), isOn: Binding(get: { subscriptions.isAutomatic }, set: { subscriptions.isAutomatic = $0 }))
                .toggleStyle(.palette).frame(minHeight: 44)
            FormWords(t("所有未暂停的订阅共用此设置。距上次检查满一小时才会再检查，新内容直接进书架。",
                        "Applies to active subscriptions. Checks run at most once an hour and add new items to your library."))
                .font(.footnote)
        }
        .padding(.top, 8)
    }

    @ViewBuilder private func feedActions(_ feed: Feed) -> some View {
        Button(t("现在检查", "Check now")) { check([feed]) }.disabled(subscriptions.progress != nil || feed.paused)
        Button(feed.paused ? t("恢复更新", "Resume updates") : t("暂停更新", "Pause updates")) {
            subscriptions.setPaused(feed.id, !feed.paused)
        }
        Button(feed.manual ? t("恢复自动更新", "Resume automatic updates") : t("只手动更新", "Update only by hand")) {
            subscriptions.setManual(feed.id, !feed.manual)
        }
        if !subscriptions.pending([feed.id]).isEmpty {
            Button(t("查看待选", "View pending")) { choosing = PendingRoute(ids: [feed.id], kind: feed.kind) }
        }
        Button(t("整理未读", "Process unread")) { organize([feed]) }
            .disabled(session.episodes == nil || subscriptions.unread(in: [feed]) == 0)
        Button(t("查看书架", "View in library")) { open(feed) }
    }

    private func check(_ feeds: [Feed]) {
        let ids = Set(feeds.filter { !$0.paused }.map(\.id))
        guard subscriptions.progress == nil, !ids.isEmpty else { return }
        subscriptions.forgetProblem()
        problem = nil
        Task { await subscriptions.check(ids) }
    }

    private func organize(_ feeds: [Feed]) {
        guard session.local != nil, session.episodes != nil else { return }
        organizing = Sources(ids: feeds.map(\.id))
    }

    private func open(_ feed: Feed) {
        guard let connection = session.local, session.current === connection else { return }
        leave()
        place.open(source: feed.title, category: feed.kind, feedID: feed.id)
    }

    private func read(_ choice: Result<URL, any Error>) {
        guard case .success(let url) = choice else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        problem = nil
        guard let data = try? Data(contentsOf: url), let list = subscriptions.listing(data) else {
            return problem = subscriptions.problem ?? t("这个文件里没有订阅清单。请选择 OPML 文件，或 Spark 1.0的订阅清单。", "Choose an OPML file or a Spark 1.0 subscription list.")
        }
        listing = list
    }
}

private extension Subscriptions.Order {
    func title(_ t: StudyWords) -> String {
        switch self {
        case .newest: t("按最近更新", "Most recently updated")
        case .name: t("按名称", "By name")
        case .unread: t("未读多的在前", "Most unread first")
        }
    }
}

/// A source remains listed even before its first successful collection.
private struct FeedRow: View {
    @StudyLanguage private var t
    let feed: Feed
    let tally: LocalLibrary.Tally?
    let counted: Bool
    let pendingCount: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 11) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: feed.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.ink)).lineLimit(2)
                    Text(simplified: detail).font(.footnote).foregroundStyle(Color.tone(feed.failure == nil ? .muted : .warm)).lineLimit(2).tightDigits()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    if pendingCount > 0 {
                        let amount = feed.kind == "播客" ? "\(pendingCount)期待选" : "\(pendingCount)篇待选"
                        Text(t(amount, "\(pendingCount) pending"))
                            .font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.accent)).tightDigits()
                    }
                    if feed.paused {
                        Text(t("已暂停", "Paused")).font(.footnote).foregroundStyle(Color.tone(.muted))
                    } else if feed.manual {
                        Text(t("手动更新", "By hand")).font(.footnote).foregroundStyle(Color.tone(.muted))
                    }
                }
                .monospacedDigit()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 12)
            .frame(minHeight: 74)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var detail: String {
        let category = feed.group.isEmpty ? [] : [feed.group]
        if let failure = feed.failure { return (category + [failure]).joined(separator: " · ") }
        let unit = feed.kind == "播客" ? "期" : "篇"
        let count = tally.map { t("\($0.count)\(unit)已收录", "\($0.count) collected") }
        let status = count ?? (feed.checked == nil ? t("尚未检查", "Never checked") : counted ? t("尚无收录", "Nothing collected yet") : t("已检查", "Checked"))
        return (category + [status]).joined(separator: " · ")
    }
}

private struct FeedView: View {
    @StudyLanguage private var t
    let subscriptions: Subscriptions
    let id: UUID
    let open: (Feed) -> Void
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @State private var title = ""
    @State private var kind = ""
    @State private var group = ""
    @State private var skipsShorts = false
    @State private var removing = false
    @State private var saving = false
    @State private var selecting = false
    @State private var choosingPending = false
    @State private var listing = false

    private var feed: Feed? { subscriptions.feeds.first { $0.id == id } }

    var body: some View {
        ScrollView {
            if let feed {
                VStack(alignment: .leading, spacing: 13) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: feed.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        let update = feed.paused ? t("已暂停更新", "Updates paused") : feed.manual ? t("只手动更新", "Updated only by hand") :
                            subscriptions.isAutomatic ? t("打开 Spark 时自动检查", "Check when Spark opens") : t("手动检查更新", "Check manually")
                        Text(simplified: [feed.group, update].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(Color.tone(.muted))
                    }
                    let tally = subscriptions.tally(feed)
                    let unit = feed.kind == "播客" ? "期" : "篇"
                    let collected = tally?.count ?? 0
                    let unread = tally?.unread ?? 0
                    let pendingCount = subscriptions.pending([id]).count
                    AccountGroup {
                        Button { open(feed) } label: {
                            AccountRow(label: t("书架已收录", "In library"), icon: "books.vertical",
                                       value: t("\(collected)\(unit)", "\(collected)"), chevron: collected > 0)
                        }
                        .disabled(!isSame || collected == 0)
                        .buttonStyle(.plain)
                        Button { listing = true } label: {
                            AccountRow(label: everything(feed.kind), icon: "list.bullet",
                                       value: t("挑选收录", "Choose"), chevron: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(session.local == nil || session.current !== session.local)
                        .accessibilityIdentifier("spark.subscription.catalogue")
                        // Only what an older version left waiting and could not be stored yet.
                        if pendingCount > 0 {
                            Button { choosingPending = true } label: {
                                AccountRow(label: t("待选", "Pending"), icon: "clock",
                                           value: t("\(pendingCount)\(unit)", "\(pendingCount)"), chevron: true)
                            }
                            .buttonStyle(.plain)
                        }
                        Button { selecting = true } label: {
                            AccountRow(label: t("整理未读", "Process unread"), icon: "text.badge.checkmark",
                                       value: t("\(unread)\(unit)", "\(unread)"), chevron: unread > 0)
                        }
                        .disabled(!isSame || session.episodes == nil || unread == 0)
                        .buttonStyle(.plain)
                    }
                    if collected == 0 {
                        AccountNote(t("首次收录后，书架会显示这个来源。", "This source appears in the library after the first collection."))
                    }
                    AccountGroup(t("更新", "Updates")) {
                        if subscriptions.progress != nil {
                            Button(t("停止刷新", "Stop refresh"), action: subscriptions.stop).buttonStyle(RoomyButton())
                        } else {
                            Button { Task { await subscriptions.check([id]) } } label: {
                                AccountRow(label: t("立即刷新", "Refresh now"), icon: "arrow.clockwise")
                            }
                            .buttonStyle(.plain)
                            .disabled(feed.paused)
                        }
                        AccountRow(label: t("自动检查更新", "Automatic checks"),
                                   value: subscriptions.isAutomatic && !feed.paused && !feed.manual ? t("已开启", "On") : t("已关闭", "Off"))
                        Button {
                            subscriptions.setPaused(id, !feed.paused)
                        } label: {
                            AccountRow(label: feed.paused ? t("恢复更新", "Resume updates") : t("暂停更新", "Pause updates"))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("spark.subscription.pause")
                        Button {
                            subscriptions.setManual(id, !feed.manual)
                        } label: {
                            AccountRow(label: feed.manual ? t("恢复自动更新", "Resume automatic updates") : t("只手动更新", "Update only by hand"))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("spark.subscription.manual")
                    }
                    AccountNote(feed.paused
                        ? t("暂停期间不再检查，已经收录的内容保留。", "Sources are not checked while paused. Saved items stay.")
                        : feed.manual ? t("打开 Spark 和刷新全部时都跳过它，点「立即刷新」才检查。", "Skipped on opening and when all are refreshed. Only “Refresh now” checks it.")
                        : t("刷新后，新内容直接进书架。", "Refreshing adds new items to your library."))
                    if let failure = subscriptions.problem ?? feed.failure {
                        Text(simplified: failure).font(.footnote).foregroundStyle(Color.tone(.warm))
                    } else if let checked = feed.checked {
                        AccountNote(t("上次检查：\(checked.formatted(.relative(presentation: .named)))",
                                      "Last checked \(checked.formatted(.relative(presentation: .named)))"))
                    }
                    Button(t("取消订阅", "Unsubscribe"), role: .destructive) { removing = true }.buttonStyle(RoomyButton())
                    Text(t("来源设置", "Source settings")).font(.headline).padding(.top, 4).accessibilityAddTraits(.isHeader)
                    SubscriptionPaneCard {
                        VStack(alignment: .leading, spacing: 6) {
                            TextField(t("名称", "Name"), text: $title).frame(minHeight: 44)
                            SubscriptionPaneRule()
                            FeedPlace(subscriptions: subscriptions, kind: $kind, group: $group)
                            if feed.address.contains("youtube.com") {
                                Toggle(t("跳过短视频", "Skip shorts"), isOn: $skipsShorts).toggleStyle(.palette).frame(minHeight: 44)
                            }
                        }
                        .padding(.horizontal, 15).padding(.vertical, 5)
                    }
                    FormWords(t("改类型只影响以后收到的内容。", "Changing the type applies to future items.")).font(.footnote)
                    Text(verbatim: feed.address).font(.footnote).foregroundStyle(Color.tone(.muted)).textSelection(.enabled)
                }
                .padding(.horizontal, margin)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.tone(.paper))
        .sparkDetailColumn()
        .tint(Color.tone(.accent))
        .foregroundStyle(Color.tone(.ink))
        .navigationTitle(t("订阅详情", "Subscription"))
        .navigationBarTitleDisplayMode(.inline)
        .pageTools(.confirmationAction) {
            Group {
                if saving { ProgressView() } else {
                    Button(t("保存", "Save"), action: save)
                        .disabled(isSame || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear {
            if let feed, kind.isEmpty {
                (title, kind, group, skipsShorts) = (feed.title, feed.kind, feed.group, feed.leavesShorts)
            }
        }
        .navigationDestination(isPresented: $listing) {
            if let connection = session.local, session.current === connection {
                SubscriptionCatalogueView(subscriptions: subscriptions, id: id).pageBar()
            }
        }
        .navigationDestination(isPresented: $choosingPending) {
            if let connection = session.local, session.current === connection, let feed {
                SubscriptionPanePending(subscriptions: subscriptions, connection: connection, sourceIDs: [id], kind: feed.kind)
                    .environment(session).pageBar()
            }
        }
        .navigationDestination(isPresented: $selecting) {
            if let connection = session.local, let episodes = session.episodes {
                SubscriptionPaneSelection(subscriptions: subscriptions, connection: connection, episodes: episodes, sourceIDs: [id]).pageBar()
            }
        }
        .sheet(isPresented: $removing, onDismiss: { if feed == nil { dismiss() } }) {
            if let feed { unsubscribeSheet(feed) }
        }
    }

    private func everything(_ kind: String) -> String {
        switch kind {
        case "播客": t("全部单集", "All episodes")
        case "会议": t("全部议题", "All talks")
        default: t("全部文章", "All articles")
        }
    }

    private func unsubscribeSheet(_ feed: Feed) -> some View {
        NavigationStack {
            AccountPage(t("取消订阅「\(feed.title)」？", "Unsubscribe from \(feed.title)?")) {
                AccountNote(subscriptions.isShared(id)
                    ? t("Mac 和其他同步订阅的设备也会退订。已经收录的内容和阅读标记会保留在书架。", "This also unsubscribes on your Mac and devices syncing subscriptions. Saved items and reading marks stay in your library.")
                    : t("停止检查更新。已经收录的内容和阅读标记会保留在书架。", "Updates will stop. Collected items and reading marks stay in your library."))
                Button(t("确认取消订阅", "Confirm unsubscribe"), role: .destructive) {
                    subscriptions.forgetProblem()
                    subscriptions.remove(id)
                    removing = false
                }
                .buttonStyle(RoomyButton())
                Button(t("继续订阅", "Keep subscription")) { removing = false }
                    .buttonStyle(RoomyButton())
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(t("关闭", "Close"), systemImage: "xmark") { removing = false }.labelStyle(.iconOnly)
                }
            }
        }
        .catalogPresentation(in: form, height: 260, detents: [.fraction(0.34), .medium, .large])
    }

    private func save() {
        guard let feed, !saving else { return }
        let requested = (title, kind, group, skipsShorts)
        saving = true
        subscriptions.forgetProblem()
        Task {
            await subscriptions.change(id, title: requested.0, kind: requested.1, group: requested.2, skipsShorts: requested.3)
            saving = false
            if let new = self.feed?.title, new != feed.title, place.base == ShelfFilter(source: feed.title) { place.base = ShelfFilter(source: new) }
            if subscriptions.problem == nil { dismiss() }
        }
    }

    private var isSame: Bool {
        guard let feed else { return true }
        return title == feed.title && kind == feed.kind && group == feed.group && skipsShorts == feed.leavesShorts
    }
}

/// The part of the shelf and the group of a subscription.
private struct FeedPlace: View {
    @StudyLanguage private var t
    let subscriptions: Subscriptions
    @Binding var kind: String
    @Binding var group: String

    var body: some View {
        Picker(t("类型", "Type"), selection: $kind) { ForEach(Feed.kinds, id: \.self) { Text(t.feedKind($0)).tag($0) } }
        HStack {
            TextField(t("分组（可选）", "Group (optional)"), text: $group).frame(minHeight: 44)
            if !subscriptions.groups.isEmpty {
                Menu(t("选已有的", "Choose a group")) { ForEach(subscriptions.groups, id: \.self) { name in Button(name) { group = name } } }
            }
        }
    }
}

/// An address first, then what lies there, and only then the subscription.
struct SubscriptionAddFeedView: View {
    let subscriptions: Subscriptions
    var preferredKind: String? = nil
    var initialAddress = ""
    var initialCount = 5
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var offer: Subscriptions.Offer?
    @State private var title = ""
    @State private var kind = ""
    @State private var group = ""
    @State private var start = 5
    @State private var problem: String?
    @State private var search: Task<Void, Never>?
    @State private var saving = false
    /// The subscription whose whole list is chosen from, right after it was added.
    @State private var choosingFrom: UUID?

    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @StudyLanguage private var t

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SubscriptionPaneCard {
                        TextField(t("订阅地址", "Subscription URL"), text: $address, axis: .vertical)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .lineLimit(1...4).frame(minHeight: 44)
                            .padding(.horizontal, 15).padding(.vertical, 2)
                            .onSubmit(look)
                    }
                    if let problem { Note(text: problem) }
                    if let offer {
                        preview(offer)
                    } else {
                        FormWords(t("网站或博客首页、RSS 地址、Apple 播客节目页、YouTube 频道或播放列表。",
                                    "Use a website, an RSS feed, an Apple Podcasts show, or a YouTube channel or playlist."))
                            .font(.footnote)
                        Button(search != nil ? t("正在查找…", "Looking up…") : t("查找来源", "Look up source"), action: look)
                            .buttonStyle(PrimaryButton())
                            .disabled(search != nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(.horizontal, margin).padding(.vertical, 16)
                .frame(maxWidth: 680).frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if offer != nil { confirmationActions }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.tone(.paper))
            .foregroundStyle(Color.tone(.ink))
            .tint(Color.tone(.accent))
            .navigationTitle(offer == nil
                ? (preferredKind == "播客" ? t("添加播客订阅", "Add podcast subscription") : t("添加订阅", "Add subscription"))
                : t("确认订阅", "Confirm subscription"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(t("关闭", "Close"), systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).disabled(saving)
                }
            }
            .onAppear {
                if address.isEmpty, offer == nil { (address, start) = (initialAddress, min(max(0, initialCount), Subscriptions.firstLimit)) }
            }
            .interactiveDismissDisabled(saving)
            .onChange(of: address) {
                search?.cancel()
                (offer, problem, search) = (nil, nil, nil)
            }
            .disabled(saving)
            .onDisappear { search?.cancel() }
            .navigationDestination(item: $choosingFrom) { id in
                SubscriptionCatalogueView(subscriptions: subscriptions, id: id)
                    // The subscription is added by now, so there is nothing to go back to.
                    .navigationBarBackButtonHidden()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(t("完成", "Done")) { dismiss() } } }
            }
        }
        .catalogPresentation(in: form, height: offer == nil ? 285 : 530, detents: [.medium, .large])
    }

    private func preview(_ offer: Subscriptions.Offer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: offer.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            SubscriptionPaneCard {
                VStack(alignment: .leading, spacing: 4) {
                    TextField(t("名称", "Name"), text: $title).frame(minHeight: 44)
                    SubscriptionPaneRule()
                    FeedPlace(subscriptions: subscriptions, kind: $kind, group: $group)
                    SubscriptionPaneRule()
                    Stepper(t("最近\(start) \(kind == "播客" ? "期" : "篇")放进书架", "Add \(start) recent items"),
                            value: $start, in: 0...Subscriptions.firstLimit).frame(minHeight: 44)
                }
                .padding(.horizontal, 15).padding(.vertical, 5)
            }
            if !offer.recent.isEmpty {
                Text(t("最近的内容", "Recent items")).font(.headline).accessibilityAddTraits(.isHeader).padding(.top, 4)
                SubscriptionPaneCard {
                    ForEach(Array(offer.recent.enumerated()), id: \.offset) { index, title in
                        if index > 0 { SubscriptionPaneRule().padding(.horizontal, 15) }
                        Text(verbatim: title).font(.subheadline)
                            .padding(.horizontal, 15).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
            }
            FormWords(refreshExplanation).font(.footnote)
        }
    }

    private var refreshExplanation: String {
        subscriptions.isAutomatic
            ? t("打开 Spark 时，距上次检查满一小时会自动检查。新内容直接进书架。",
                "Spark checks on open once an hour has passed. New items go straight to your library.")
            : t("手动刷新后，新内容直接进书架。",
                "Manual refresh adds new items to your library.")
    }

    private var confirmationActions: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(saving ? t("正在添加…", "Adding…") : t("确认订阅", "Confirm subscription")) { add(picking: false) }
                .buttonStyle(SubscriptionAction())
            Button(t("列出全部，只挑几项收", "List everything and pick")) { add(picking: true) }
                .buttonStyle(RoomyButton())
            Text(t("这样添加后不自动更新，可以在订阅详情里恢复。", "Added this way, it isn't updated. Resume it on its page."))
                .font(.footnote).foregroundStyle(.secondary)
            Button(t("返回订阅地址", "Back to subscription URL")) { offer = nil }
                .buttonStyle(RoomyButton())
        }
        .padding(.horizontal, margin)
        .padding(.top, 8)
        .background(Color.tone(.paper))
    }

    private func look() {
        guard search == nil, offer == nil, !saving, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        problem = nil
        let asked = address
        search = Task {
            do {
                let found = try await subscriptions.look(asked)
                guard !Task.isCancelled, address == asked else { return }
                showOffer(found)
            } catch {
                guard !Task.isCancelled, address == asked else { return }
                problem = error.localizedDescription
            }
            search = nil
        }
    }

    private func showOffer(_ found: Subscriptions.Offer) {
        let type = preferredKind.flatMap { Feed.kinds.contains($0) ? $0 : nil } ?? found.kind
        (offer, title, kind) = (found, found.title, type)
    }

    private func add(picking: Bool) {
        guard let offer, !saving else { return }
        saving = true
        Task {
            let isDone = await subscriptions.add(offer, title: title, kind: kind, group: group, start: picking ? 0 : start, updates: !picking)
            saving = false
            if isDone {
                if picking, let feed = subscriptions.feed(of: offer) { choosingFrom = feed.id } else { dismiss() }
            } else { problem = subscriptions.problem ?? "没有添加成功，请再试一次。" }
        }
    }
}

// The Today actions still use the original name.
typealias AddFeedView = SubscriptionAddFeedView

private struct ImportFeedsView: View {
    let subscriptions: Subscriptions
    let listing: Subscriptions.Listing
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkMargin) private var margin
    @StudyLanguage private var t
    @State private var start = 1

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SubscriptionPaneCard {
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent(t("可以导入", "Ready to import"), value: listing.count.formatted())
                            if listing.known > 0 { LabeledContent(t("已经订阅", "Already subscribed"), value: listing.known.formatted()) }
                            if listing.left > 0 { LabeledContent(t("缺少订阅地址", "Missing a feed URL"), value: listing.left.formatted()) }
                        }.padding(15)
                    }
                    Stepper(t("每个来源检查最近\(start)项", "Check \(start) recent items per source"), value: $start, in: 0...5).frame(minHeight: 44)
                    FormWords(t("导入后逐个检查，新内容直接进书架。可以随时停止检查。",
                                "Spark checks each source after import and adds new items to your library. You can stop the check at any time.")).font(.footnote)
                    Button(t("导入", "Import")) { subscriptions.add(listing, start: start); dismiss() }
                        .buttonStyle(PrimaryButton()).disabled(listing.count == 0)
                }
                .padding(.horizontal, margin).padding(.vertical, 16)
                .frame(maxWidth: 680).frame(maxWidth: .infinity)
            }
            .labeledContentStyle(QuietContent())
            .background(Color.tone(.paper))
            .foregroundStyle(Color.tone(.ink))
            .tint(Color.tone(.accent))
            .navigationTitle(t("导入订阅清单", "Import subscriptions")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("取消", "Cancel")) { dismiss() } }
            }
        }
    }
}

private extension StudyWords {
    func feedKind(_ value: String) -> String {
        switch value {
        case "播客": self(value, "Podcasts")
        case "信息": self(value, "Information")
        case "会议": self(value, "Meetings")
        default: value
        }
    }
}
