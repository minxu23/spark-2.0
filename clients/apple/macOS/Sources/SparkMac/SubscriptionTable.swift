import SparkMobile
import SwiftUI

/// One source as the table shows it. Made once for a pass, so that no cell reads dates again.
struct SourceRow: Identifiable {
    let feed: Subscription
    /// New ones that wait to be chosen, and older ones of the list, counted apart.
    var pending = 0, back = 0
    var latest: Date?
    /// What opens the episodes when nothing waits to be chosen. Nil while there are none.
    var opens: String?
    var id: UUID { feed.id }
    var title: String { feed.title }
    var group: String { feed.legacyGroup ?? "" }
    var minutes: Int { feed.minutes }
    var newest: Date { latest ?? .distantPast }
    var every: String {
        switch feed.minutes {
        case 0: "手动"
        case 60: "每小时"
        case 360: "每6小时"
        default: "每天"
        }
    }
    /// When an automatic one is looked at next.
    var next: String {
        guard feed.automatic else { return "" }
        guard let date = feed.nextCheck, date > Date() else { return "等待下次唤醒" }
        return "下次约" + date.dayAndClock
    }
    var takes: String {
        if feed.captionsSince != nil { return "字幕" }
        if feed.download == true { return "音频" }
        return feed.kind == "信息" && !feed.isYouTube ? "正文" : "链接"
    }
    var shorts: String { feed.isYouTube ? (feed.leavesShorts ? "跳过" : "保留") : "—" }
    /// Nothing new for a month as of the last look. A source that was not looked at says nothing about this.
    var isStale: Bool {
        guard let latest, let checked = feed.lastChecked else { return false }
        return checked.timeIntervalSince(latest) > 30 * 86400
    }
    var state: String {
        if feed.failed == true { return feed.result ?? "检查失败" }
        var parts = [String]()
        if pending > 0 { parts.append("待选\(pending)") }
        if back > 0 { parts.append("往期\(back)") }
        if isStale { parts.append("很久没更新") }
        if parts.isEmpty { return opens ?? (feed.lastChecked == nil ? "尚未检查" : "正常") }
        return parts.joined(separator: " · ")
    }

    init(_ feed: Subscription, results: [FeedResult]) {
        self.feed = feed
        if !results.isEmpty { opens = feed.isYouTube ? "查看节目" : feed.showsNewResults(results) ? "查看新增" : "最近收录" }
        pending = results.pendingIDs.count
        back = results.count { $0.status == .pending && $0.selectable && $0.ignored != true && $0.error == nil && $0.older == true }
        latest = results.compactMap { Article.contentDate(["published": $0.published], "") }.max()
    }
}

enum SourceState: String, CaseIterable, Identifiable {
    case all = "全部状态", automatic = "自动", manual = "手动", pending = "有待选", stale = "很久没更新", failed = "失败"
    var id: Self { self }
    func holds(_ row: SourceRow) -> Bool {
        switch self {
        case .all: true
        case .automatic: row.feed.automatic
        case .manual: !row.feed.automatic
        case .pending: row.pending > 0
        case .stale: row.isStale
        case .failed: row.feed.failed == true
        }
    }
}

extension LibraryJobs {
    /// One write for any number of sources.
    @discardableResult func changeSources(_ ids: Set<UUID>, _ body: (inout Subscription) -> Void) -> Bool {
        guard canEditSources, service.permits(service.location) else { return false }
        var next = subscriptions
        for i in next.indices where ids.contains(next[i].id) { body(&next[i]) }
        if next != subscriptions { subscriptions = next }
        return true
    }

    /// How often, which also makes a manual one automatic. Never turns on the collection of captions.
    func setFrequency(_ ids: Set<UUID>, minutes: Int) {
        changeSources(ids) { ($0.automatic, $0.interval) = (true, minutes) }
    }

    func setAutomatic(_ ids: Set<UUID>, _ isOn: Bool) {
        changeSources(ids) {
            $0.automatic = isOn
            if isOn, ($0.interval ?? 0) <= 0 { $0.interval = 1440 }
        }
    }

    /// An empty name is kept as one: 「不分组」 then also clears what older notes say of themselves on the shelf.
    @discardableResult func setGroup(_ ids: Set<UUID>, _ name: String) -> Bool {
        let group = SubscriptionDesk.normalizedGroup(name)
        return changeSources(ids) { $0.legacyGroup = group }
    }

    /// Only channels and playlists have short videos.
    func setShorts(_ ids: Set<UUID>, skips: Bool) {
        guard canEditSources, service.permits(service.location) else { return }
        let videos = Set(subscriptions.filter { ids.contains($0.id) && $0.isYouTube }.map(\.id))
        changeSources(videos) { $0.skipShorts = skips }
        if skips {
            for id in videos where results[id] != nil { results[id]?.removeAll { $0.selectable && $0.short == true } }
        }
    }

    @discardableResult func unsubscribe(_ ids: Set<UUID>) -> Bool {
        guard canEditSources, service.permits(service.location) else { return false }
        subscriptions.removeAll { ids.contains($0.id) }
        return true
    }

    /// Adds what is not subscribed by now, also among themselves. Returns the addresses that are there afterwards.
    func addSources(_ feeds: [Subscription]) -> Set<String> {
        guard canEditSources, service.permits(service.location) else { return [] }
        var known = subscriptions.reduce(into: Set<String>()) { $0.formUnion($1.keys) }, new = [Subscription]()
        for feed in feeds where known.isDisjoint(with: feed.keys) {
            known.formUnion(feed.keys)
            new.append(feed)
        }
        if !new.isEmpty { subscriptions.insert(contentsOf: new, at: 0) }
        return Set(feeds.map(\.url.absoluteString))
    }
}

extension Subscription {
    /// A channel, whose whole past can be listed. A playlist is read whole at every check anyway.
    var canListEverything: Bool {
        isYouTube && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { ["list", "playlist_id"].contains($0.name) } != true
    }
}

/// The table of the sources, and what can be done to several at once.
struct SourceTable: View {
    let workspace: Workspace
    @Bindable var jobs: LibraryJobs
    let rows: [SourceRow]
    @Binding var selection: Set<UUID>
    let show: (Subscription) -> Void
    /// Asked first when there are several.
    let check: ([Subscription]) -> Void
    @Environment(ReaderPreferences.self) private var prefs
    @State private var order = [KeyPathComparator<SourceRow>]()
    @State private var grouping = false
    @State private var groupDraft = ""
    @State private var removing = [Subscription]()
    @State private var listing = [Subscription]()
    /// A task began while a question was open.
    @State private var refused = false

    /// What is ticked and also shown. What a filter hides is left alone.
    private var chosen: [Subscription] { rows.filter { selection.contains($0.id) }.map(\.feed) }

    var body: some View {
        VStack(spacing: 0) {
            Table(order.isEmpty ? rows : rows.sorted(using: order), selection: $selection, sortOrder: $order) {
                TableColumn("来源", value: \.title) { row in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).lineLimit(1).help(row.title + "\n" + (row.feed.url.host ?? ""))
                        if let note = SourceReach.note(row.feed.url) { Text(note).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1).help(note) }
                    }
                }.width(min: 110, ideal: 150)
                TableColumn("类型") { row in Text(row.feed.kind).foregroundStyle(Theme.muted) }.width(34)
                TableColumn("分组", value: \.group) { row in Text(row.group.isEmpty ? "—" : row.group).foregroundStyle(Theme.muted).lineLimit(1) }.width(min: 40, ideal: 50)
                TableColumn("更新", value: \.minutes) { row in Text(row.every).tightDigits().help(row.next) }.width(54)
                TableColumn("内容") { row in Text(row.takes) }.width(32)
                TableColumn("短视频") { row in Text(row.shorts) }.width(44)
                TableColumn("最近一期", value: \.newest) { row in Text(row.latest.map(Self.day) ?? "—").tightDigits() }.width(min: 70, ideal: 72)
                TableColumn("状态", value: \.pending) { row in
                    HStack(spacing: 6) {
                        if jobs.currentFeed == row.id { Text("刷新中").foregroundStyle(prefs.accent) }
                        else {
                            Button(row.state) { show(row.feed) }.buttonStyle(.plain).disabled(jobs.results[row.id]?.isEmpty != false)
                                .foregroundStyle(row.feed.failed == true ? Color.red : row.pending > 0 || row.opens != nil ? prefs.accent : Theme.muted)
                                .lineLimit(1).help(row.feed.result ?? row.state)
                        }
                    }
                }.width(min: 80, ideal: 130)
                TableColumn("") { row in SubscriptionMenu(feed: row.feed, jobs: jobs, check: { check([row.feed]) }, show: { show(row.feed) }) }.width(28)
            }
            .font(.system(size: 12.5)).monospacedDigit()
            .contextMenu(forSelectionType: UUID.self) { _ in EmptyView() } primaryAction: { ids in
                if let row = rows.first(where: { ids.contains($0.id) }), jobs.results[row.id]?.isEmpty == false { show(row.feed) }
            }
            if !chosen.isEmpty { bar }
        }
        .alert("移到分组", isPresented: $grouping) {
            TextField("分组名称，留空为不分组", text: $groupDraft)
            Button("取消", role: .cancel) {}
            Button("保存") { if !jobs.setGroup(Set(chosen.map(\.id)), groupDraft) { refused = true } }
        } message: { Text("已选的\(chosen.count)个来源。") }
        .confirmationDialog("退订\(removing.count)个来源？", isPresented: .init(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } }), titleVisibility: .visible) {
            Button("退订\(removing.count)个", role: .destructive) { if jobs.unsubscribe(Set(removing.map(\.id))) { selection = [] } else { refused = true } }
        } message: {
            Text(removing.prefix(5).map(\.title).joined(separator: "、") + (removing.count > 5 ? " 等" : "")
                 + "。打开了「同步订阅」的手机和平板也会退订。已收录文章都会保留。")
        }
        .alert("这次没有改动", isPresented: $refused) {} message: { Text("有任务正在进行，结束后再试。勾选还在。") }
        .confirmationDialog("列出\(listing.count)个频道的全部往期？", isPresented: .init(get: { !listing.isEmpty }, set: { if !$0 { listing = [] } }), titleVisibility: .visible) {
            Button("开始列出") { list(listing) }
        } message: { Text("每个频道都要向 YouTube 读多页，次数多了可能被暂时限制。只列出清单，不收录。") }
    }

    private var bar: some View {
        let chosen = chosen, ids = Set(chosen.map(\.id))
        let videos = chosen.count { $0.isYouTube }, channels = chosen.filter(\.canListEverything)
        let groups = Set(jobs.subscriptions.compactMap(\.legacyGroup).filter { !$0.isEmpty }).sorted()
        return HStack(spacing: 8) {
            Text(verbatim: "已选\(chosen.count)个").fixedSize().tightDigits()
            Group {
                Menu("更新频率") {
                    Button("每天") { jobs.setFrequency(ids, minutes: 1440) }
                    Button("每6小时") { jobs.setFrequency(ids, minutes: 360) }
                    Button("每小时") { jobs.setFrequency(ids, minutes: 60) }
                    Divider()
                    Button("改为手动") { jobs.setAutomatic(ids, false) }
                    Button("恢复自动（原来的频率）") { jobs.setAutomatic(ids, true) }
                }
                Menu("分组") {
                    ForEach(groups, id: \.self) { name in Button(name) { jobs.setGroup(ids, name) } }
                    if !groups.isEmpty { Divider() }
                    Button("新分组…") { groupDraft = ""; grouping = true }
                    Button("不分组") { jobs.setGroup(ids, "") }
                }
                Menu("短视频") {
                    Button("跳过（适用\(videos)个）") { jobs.setShorts(ids, skips: true) }
                    Button("保留（适用\(videos)个）") { jobs.setShorts(ids, skips: false) }
                }.disabled(videos == 0)
            }.fixedSize().disabled(!jobs.canEditSources)
            Button("现在检查") { check(chosen) }.disabled(jobs.busy)
            Button("列出往期") { if channels.count > 1 { listing = channels } else { list(channels) } }.disabled(jobs.busy || channels.isEmpty)
                .help("只适用于 YouTube 频道")
            Spacer()
            Button("取消选择") { selection = [] }.buttonStyle(.link)
            Button("退订…", role: .destructive) { removing = chosen }.disabled(!jobs.canEditSources)
        }
        .font(.system(size: 12.5)).padding(.horizontal, 26).frame(height: 40).background(Theme.sidebar)
    }

    private func list(_ feeds: [Subscription]) {
        jobs.checkSubscriptions(feeds, workspace: workspace, read: FeedSource.everything)
    }

    static func day(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "—" }
        return year == Calendar.current.component(.year, from: Date()) ? "\(month)月\(day)日" : "\(year)/\(month)/\(day)"
    }
}

/// One pasted line and what became of it.
struct PastedSource: Identifiable {
    let id: Int
    let line: String
    var url: URL?
    var found: FeedCheck?
    /// Why it is not added. Empty while it can be.
    var problem = ""

    /// Reads one line after the other. What is already subscribed, or pasted twice, is not read again.
    @MainActor static func check(_ text: String, existing: [Subscription], read: @Sendable (URL) async throws -> FeedCheck,
                                 progress: ([PastedSource]) -> Void = { _ in }) async -> [PastedSource] {
        var known = existing.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        var rows = [PastedSource]()
        for (number, line) in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }).enumerated() {
            if Task.isCancelled { break }
            var row = PastedSource(id: number, line: line)
            if let url = FeedCheck.address(line), url.user == nil, url.password == nil {
                if SourceReach.isUnreadable(url) { row.problem = SourceReach.refusal }
                else if known.contains(FeedKey.of(url.absoluteString)) { row.problem = "已订阅或重复。" }
                else {
                    do {
                        let found = try await read(url)
                        let keys = Set([url, found.url, found.resolved].compactMap { $0 }.map { FeedKey.of($0.absoluteString) })
                        if known.isDisjoint(with: keys) {
                            (row.url, row.found) = (found.url, found)
                            known.formUnion(keys)
                        } else { row.problem = "已订阅或重复。" }
                    } catch {
                        row.problem = (error as? LibraryWriter.Failure)?.errorDescription ?? "没有读到这个地址。"
                    }
                }
            } else { row.problem = "不是可用的地址。" }
            rows.append(row)
            progress(rows)
        }
        return rows
    }

    /// What stays in the box after adding: every line that is not there as a subscription now, checked or not.
    static func left(_ text: String, checked: [PastedSource], added: Set<String>) -> String {
        let done = Set(checked.filter { row in row.url.map { added.contains($0.absoluteString) } == true }.map(\.line))
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !done.contains($0) }.joined(separator: "\n")
    }

    func subscription(kind: String?, minutes: Int, group: String) -> Subscription? {
        guard let url, let found else { return nil }
        let name = found.title.isEmpty ? url.host ?? "" : found.title
        let group = SubscriptionDesk.normalizedGroup(group)
        var feed = Subscription(title: String(name.prefix(200)), kind: kind ?? (found.format == "youtube" || found.hasAudio ? "播客" : "信息"),
                                url: url, mediaHost: "", format: found.format, legacyGroup: group.isEmpty ? nil : group)
        feed.automatic = minutes > 0
        feed.interval = minutes
        return feed
    }
}

/// Several addresses at once.
struct BulkAddSheet: View {
    let jobs: LibraryJobs
    let added: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var rows = [PastedSource]()
    @State private var checking: Task<Void, Never>?
    @State private var kind = ""
    @State private var minutes = 0
    @State private var group = ""

    /// A line that was taken out of the box after the check is not added.
    private var ready: [Subscription] {
        let lines = Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
        return rows.filter { lines.contains($0.line) }.compactMap { $0.subscription(kind: kind.isEmpty ? nil : kind, minutes: minutes, group: group) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("批量添加").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("一行一个地址：网站、播客、RSS 或 YouTube 频道。").font(.callout).foregroundStyle(Theme.muted)
            TextEditor(text: $text).font(.system(size: 12.5)).frame(height: 120).overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.muted.opacity(0.35))).disabled(checking != nil)
            HStack {
                if checking == nil { Button("检查", action: check).disabled(text.allSatisfy(\.isWhitespace)) }
                else {
                    ProgressView().controlSize(.small)
                    Text("已检查\(rows.count)行")
                    Button("停止") { checking?.cancel() }
                }
                Spacer()
            }
            List(rows) { row in
                HStack {
                    Text(row.found.map { $0.title.isEmpty ? row.line : $0.title } ?? row.line).lineLimit(1).help(row.line)
                    Spacer()
                    Text(row.problem.isEmpty ? "可添加" : row.problem).foregroundStyle(row.problem.isEmpty ? Theme.muted : Color.red).lineLimit(1).help(row.problem)
                }.font(.system(size: 12.5))
            }.frame(minHeight: 120)
            HStack(spacing: 14) {
                Picker("类型", selection: $kind) {
                    Text("按内容判断").tag("")
                    ForEach(["信息", "播客", "会议"], id: \.self) { Text($0).tag($0) }
                }.fixedSize()
                Picker("检查频率", selection: $minutes) {
                    Text("仅手动").tag(0); Text("每天").tag(1440); Text("每6小时").tag(360); Text("每小时").tag(60)
                }.fixedSize()
                TextField("分组（选填）", text: $group).textFieldStyle(.roundedBorder)
            }
            HStack {
                if !jobs.canEditSources { Text("正在收录或整理，结束后可以添加。").font(.callout).foregroundStyle(Theme.muted) }
                Spacer()
                Button("添加\(ready.count)个", action: add).buttonStyle(.borderedProminent)
                    .disabled(ready.isEmpty || checking != nil || !jobs.canEditSources)
            }
        }
        .padding(24).frame(width: 600, height: 560).background(Theme.paper)
        .onDisappear { checking?.cancel() }
    }

    private func check() {
        let text = text, existing = jobs.subscriptions
        rows = []
        checking = Task {
            defer { checking = nil }
            rows = await PastedSource.check(text, existing: existing, read: { try await FeedCheck.read($0) }) { rows = $0 }
        }
    }

    private func add() {
        let there = jobs.addSources(ready)
        guard !there.isEmpty else { return }
        // What is not in the list stays, to be checked or corrected.
        text = PastedSource.left(text, checked: rows, added: there)
        rows.removeAll { $0.url.map { there.contains($0.absoluteString) } == true }
        added()
        if text.isEmpty { dismiss() }
    }
}
