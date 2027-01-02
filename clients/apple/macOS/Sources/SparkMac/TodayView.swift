import SparkMobile
import SwiftUI

struct TodayView: View {
    @Bindable var workspace: Workspace

    @State private var checkedLibrary: UUID?
    @State private var libraryAvailable = false

    /// The way back to the panel that looked only while the page was open: `defaults write <app> Spark.Today.EarlierPanel -bool YES`.
    private static let keepsEarlierPanel = UserDefaults.standard.bool(forKey: "Spark.Today.EarlierPanel")

    var body: some View {
        TimelineView(.everyMinute) { tick in
            if let library = workspace.local {
                Group {
                    // Only the first check covers the page. A reload keeps it on screen while it is checked again.
                    if checkedLibrary == nil {
                        ProgressView("正在检查本机资料库…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if libraryAvailable {
                        content(.now)
                    } else {
                        ContentUnavailableView("本机资料库不可用", systemImage: "folder.badge.questionmark",
                            description: Text("请检查磁盘连接和读取权限，再按 ⌘R 刷新或重新打开资料库。"))
                    }
                }.task(id: AccessCheck(generation: library.generation, minute: Int(tick.date.timeIntervalSince1970 / 60))) {
                    let location = library.location
                    let available = await Task.detached { (try? LibraryLocation(location.folder)) == location }.value
                    guard !Task.isCancelled else { return }
                    libraryAvailable = available
                    checkedLibrary = library.generation
                }
            } else {
                content(.now)
            }
        }
    }

    private struct AccessCheck: Equatable {
        let generation: UUID
        let minute: Int
    }

    private func content(_ now: Date) -> some View {
        let edition = TodayEdition(workspace, now: now)
        return PageFrame(spot: workspace.todaySpot) { shape in
            PageTitle("今天")
            PageStatus(text: status(edition, now)) {
                if let brief = edition.brief {
                    PageLink("今日简报" + (edition.briefRead ? "，已读" : "")) { open(brief, read: edition.briefRead) }
                        .contextMenu { briefMenu(brief, read: edition.briefRead) }
                        .publicSceneIdentifier("today.brief", label: "今日简报")
                }
            }
            if edition.pendingCount > 0, let jobs = workspace.jobs { waiting(edition, jobs) }
            if workspace.isLocal, let watch = workspace.watch, !Self.keepsEarlierPanel {
                TodayNoteworthy(workspace: workspace, watch: watch)
            } else if let jobs = workspace.jobs, let library = workspace.local, workspace.isLocal {
                BrainTodayPanel(workspace: workspace, jobs: jobs, location: library.location,
                                ids: edition.updates.prefix(40).map(\.id)).id(library.generation)
            }
            if let resume = edition.resume { TodayResume(workspace: workspace, article: resume) }
            if !shape.hasColumn, !workspace.picks.isEmpty {
                PageHeading(text: "推荐") {
                    if workspace.canPickOthers { PageLink("换一批") { workspace.pick(others: true) } }
                }
                ForEach(workspace.picks) { ArticleLine(workspace: workspace, article: $0).placed("pick:" + $0.id) }
            }
            // Without the column, what it holds stands in the text.
            if !shape.hasColumn { categories }
            InvestmentToday(workspace: workspace)
            if !shape.hasColumn {
                TodayEvents(workspace: workspace, events: edition.events, inColumn: false)
                if workspace.quietDay { notes(report: edition.report) }
            }
            ForEach(edition.days(excluding: workspace.pickedIDs)) { day in
                PageHeading(day.title).placed("day:" + day.title)
                ForEach(day.articles) { ArticleLine(workspace: workspace, article: $0).placed($0.id) }
            }
            if workspace.articles.isEmpty { Text("暂无资料").foregroundStyle(Theme.muted).padding(.vertical, 18) }
        } side: {
            ColumnPicks(workspace: workspace)
            if !workspace.picks.isEmpty { ColumnRule() }
            categories
            TodayEvents(workspace: workspace, events: edition.events, inColumn: true)
            if workspace.quietDay { notes(report: edition.report) }
        }
        .task(id: PickKey(generation: workspace.local?.generation, resumed: edition.resume?.id)) { workspace.pick() }
    }

    private struct PickKey: Equatable {
        let generation: UUID?
        let resumed: String?
    }

    private func status(_ edition: TodayEdition, _ now: Date) -> String {
        let date = workspace.isLocal ? now.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))) : "12月15日"
        let unread = workspace.unreadByKind["全部"] ?? 0
        return date + (workspace.articles.isEmpty ? "" : unread > 0 ? "，\(unread)篇未读" : "，全部已读")
    }

    private func open(_ brief: Article, read: Bool) {
        if workspace.isLocal { workspace.openTodayBrief(brief, fromStart: read) } else { workspace.open(brief) }
    }

    @ViewBuilder private func briefMenu(_ brief: Article, read: Bool) -> some View {
        if workspace.isLocal {
            ForEach(brief.briefHeadings, id: \.self) { heading in
                Button(heading) { workspace.openTodayBrief(brief, heading: heading) }
            }
            Divider()
            if !read { Button("标为已读") { workspace.markTodayBriefRead(brief) } }
            Button(workspace.selection.contains(brief.id) ? "从本次复盘移除" : "加入本次复盘") { workspace.toggleMaterial(brief) }
        }
    }

    /// Episodes that wait for a choice. They are neither read nor unread yet.
    private func waiting(_ edition: TodayEdition, _ jobs: LibraryJobs) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(edition.pendingCount)期节目待选，来自\(edition.pending.count)个订阅").font(.system(size: 14)).foregroundStyle(Theme.muted).tightDigits()
            Spacer(minLength: 0)
            PageLink("选择节目") {
                jobs.presentedFeeds = edition.pending
                jobs.importSummary = ""
                workspace.tools("订阅")
            }
        }.frame(minHeight: 28)
    }

    @ViewBuilder private var categories: some View {
        if workspace.isLocal, let library = workspace.local {
            FocusColumn(workspace: workspace, desk: FocusFolder.desk(for: library.location.folder)).id(library.location.folder)
        }
        let unread = workspace.unreadByKind
        ColumnHeading("分类").padding(.top, 8)
        ForEach(Article.todayKinds, id: \.self) { kind in
            ColumnLine(title: kind, detail: unread[kind].map { "\($0)篇未读" } ?? "", id: "today.category." + kind) {
                workspace.resetFilters()
                workspace.libraryScope = kind
                workspace.go(.library)
            }
        }
    }

    private func notes(report: Article?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ColumnRule()
            if !workspace.isLocal {
                ColumnHeading("上次留下的问题")
                Text(workspace.previousQuestion).font(.system(size: 14.5)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                Text("摘自12月8日的复盘").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                PageLink("继续讨论") { workspace.resumeDiscussion() }
            }
            if let report {
                ColumnHeading("最近的复盘")
                ColumnArticle(workspace: workspace, article: report)
            }
        }
    }
}

/// The articles of one day, or all of today under 「最新」.
struct TodayDay: Identifiable {
    let title: String
    let articles: [Article]
    var id: String { title }
}

@MainActor struct TodayEdition {
    let events: [TodayEvent]
    /// The brief of this day, if there is one.
    let brief: Article?
    let briefRead: Bool
    let resume: Article?
    let updates: [Article]
    let report: Article?
    let pending: [UUID]
    let pendingCount: Int
    private let now: Date

    init(_ workspace: Workspace, now: Date = .now) {
        self.now = now
        let pool = workspace.articles.filter { !workspace.isFolded($0) && !$0.isAbout }
        events = TodayEvent.upcoming(pool, local: workspace.isLocal, now: now)
        if workspace.isLocal {
            brief = pool.compactMap { item -> (article: Article, date: Date)? in
                guard item.kind == "简报", let date = item.briefDate, date <= now,
                      Calendar.current.isDate(date, inSameDayAs: now) else { return nil }
                return (item, date)
            }.max { $0.article.isWrittenBrief == $1.article.isWrittenBrief ? $0.date < $1.date : $1.article.isWrittenBrief }?.article
        } else { brief = pool.first { $0.kind == "简报" } }
        briefRead = brief.map { workspace.isRead($0) } ?? false
        let continuation = workspace.shelfContinuation(excluding: brief?.id)
        resume = continuation
        // The shelf has the person's own notes, the reports and the earlier briefs.
        let latest = pool.filter { !["报告", "随手记", "简报"].contains($0.kind) && $0.id != continuation?.id }
        updates = workspace.isLocal ? latest.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) } : latest
        report = workspace.quietDay ? pool.first { $0.kind == "报告" && $0.id != continuation?.id } : nil
        var feeds = [UUID]()
        var episodes = Set<String>()
        if let jobs = workspace.jobs {
            for feed in jobs.subscriptions where feed.isYouTube {
                let waiting = (jobs.results[feed.id] ?? []).filter { $0.waiting }
                if !waiting.isEmpty {
                    feeds.append(feed.id)
                    episodes.formUnion(waiting.map(\.id))
                }
            }
        }
        pending = feeds
        pendingCount = episodes.count
    }

    /// The other articles by day. What stands under 「推荐」 is not shown twice.
    func days(excluding shown: [String]) -> [TodayDay] {
        let calendar = Calendar.current, today = calendar.startOfDay(for: now), shown = Set(shown)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        var days = [(date: Date?, articles: [Article])]()
        for article in updates where !shown.contains(article.id) {
            // A date in the future is one of the content, not of its arrival.
            let day = article.modified.map { min(calendar.startOfDay(for: $0), today) }
            if let last = days.last, last.date == day { days[days.count - 1].articles.append(article) } else { days.append((day, [article])) }
        }
        return days.map { day in
            guard let date = day.date else { return TodayDay(title: days.count == 1 ? "最新" : "日期未知", articles: day.articles) }
            if date == today { return TodayDay(title: "最新", articles: day.articles) }
            if date == yesterday { return TodayDay(title: "昨天", articles: day.articles) }
            let style = Date.FormatStyle.dateTime.month().day().locale(Locale(identifier: "zh_CN"))
            let sameYear = calendar.isDate(date, equalTo: today, toGranularity: .year)
            return TodayDay(title: date.formatted(sameYear ? style : style.year()), articles: day.articles)
        }
    }
}
