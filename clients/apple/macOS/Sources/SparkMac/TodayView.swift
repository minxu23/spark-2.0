import SwiftUI

struct TodayView: View {
    @Bindable var workspace: Workspace
    @Environment(ReaderPreferences.self) private var prefs
    let wide: Bool

    @State private var checkedLibrary: UUID?
    @State private var libraryAvailable = false

    var body: some View {
        TimelineView(.everyMinute) { tick in
            if let library = workspace.local {
                Group {
                    if checkedLibrary != library.generation {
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

    @ViewBuilder private func content(_ now: Date) -> some View {
        let edition = TodayEdition(workspace, now: now)
        ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                HStack {
                    Text("今天").font(.system(size: 35, weight: .bold)).offset(y: -2).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(workspace.isLocal ? now.formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN"))) : "12 月 15 日　星期二").foregroundStyle(Theme.muted)
                }.frame(minHeight: 45)
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        InvestmentToday(workspace: workspace)
                        if workspace.isLocal {
                            LocalBrief(workspace: workspace, edition: edition)
                        } else if workspace.quietDay {
                            Text("关注的主题今天暂无重要变化。").foregroundStyle(Theme.muted)
                        } else {
                            DailyBrief(workspace: workspace)
                        }
                        if !wide {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .top, spacing: 24) {
                                    railItems(edition).frame(minWidth: 240)
                                }
                                rail(edition)
                            }.padding(.top, 24)
                        }
                        Text(workspace.isLocal ? "最近收录" : "最新更新").font(.system(size: 18, weight: .bold)).padding(.top, 26)
                            .accessibilityAddTraits(.isHeader)
                        TodayFilters(choice: $workspace.todayCategory)
                            .padding(.top, 16).padding(.bottom, 13)
                        let updates = edition.list(workspace)
                        if workspace.isLocal && updates.isEmpty {
                            Text(workspace.articles.isEmpty ? "暂无资料" : "此分类暂无其他资料")
                                .foregroundStyle(Theme.muted)
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(updates) { article in TodayUpdate(workspace: workspace, article: article).id(article.id) }
                        }.scrollTargetLayout()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    if wide {
                        Rectangle().fill(Theme.rule).frame(width: 1).padding(.leading, 38).padding(.trailing, 25)
                        rail(edition).frame(width: 210)
                    }
                }
            }
            .padding(.horizontal, wide ? 52 : 28).padding(.vertical, 36)
            .frame(maxWidth: wide ? 1220 : 960, alignment: .leading).frame(maxWidth: .infinity)
        }.scrollIndicators(.never)
        .scrollPosition(id: $workspace.todayPosition)
        .onChange(of: workspace.todayCategory) { workspace.todayPosition = nil }
    }

    private func rail(_ edition: TodayEdition) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            railItems(edition)
        }.accessibilityElement(children: .contain)
    }

    @ViewBuilder private func railItems(_ edition: TodayEdition) -> some View {
        TodayEvents(workspace: workspace, events: edition.events)
        if let resume = edition.resume {
            TodayResume(workspace: workspace, article: resume)
        }
        if workspace.quietDay { notes(report: edition.report) }
    }

    private func notes(report: Article?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if !workspace.isLocal && workspace.quietDay {
                Text("上次留下的问题").font(.system(size: 16, weight: .semibold))
                let question = workspace.previousQuestion
                Text(question).font(.custom("STSongti-SC-Regular", size: 17))
                    .lineSpacing(7).fixedSize(horizontal: false, vertical: true)
                Text("摘自 12 月 8 日的复盘").foregroundStyle(Theme.muted)
                Button {
                    workspace.resumeDiscussion()
                } label: {
                    HStack { SparkMark().frame(width: 17,height: 17); Text("继续讨论") }
                        .foregroundStyle(prefs.accent).frame(minHeight: 26)
                }.buttonStyle(.plain)
            }

            if let report {
                Text("最近的复盘").font(.system(size: 16, weight: .bold)).padding(.top, workspace.quietDay ? 19 : 3)
                Button { workspace.open(report) } label: {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(report.dateLabel).foregroundStyle(Theme.muted)
                        Text(report.title).font(.system(size: 16, weight: .bold)).tracking(0.16)
                            .multilineTextAlignment(.leading).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    }
                }.buttonStyle(.plain).padding(.top, 3)
            }
        }.font(.system(size: 13))
    }
}

@MainActor struct TodayEdition {
    let events: [TodayEvent]
    let highlights: [Article]
    var lead: Article? { highlights.first }
    let leadRead: Bool
    let freshCount: Int
    let updates: [Article]
    let resume: Article?
    var resumeID: String? { resume?.id }
    let report: Article?
    let pending: [UUID]
    let pendingCount: Int

    init(_ workspace: Workspace, now: Date = .now) {
        let pool = workspace.articles.filter { workspace.jobs?.organization.entries[$0.id]?.folded != true }
        events = TodayEvent.upcoming(pool, local: workspace.isLocal, now: now)
        let fresh = BriefScope(pool.filter { $0.kind != "报告" && $0.kind != "简报" }, now: now).fresh
        let brief = pool.compactMap { item -> (article: Article, date: Date)? in
            guard item.kind == "简报", let date = item.briefDate, date <= now,
                  Calendar.current.isDate(date, inSameDayAs: now) else { return nil }
            return (item, date)
        }.max { $0.date < $1.date }?.article
        let continuation = workspace.shelfContinuation(excluding: brief?.id)
        if !workspace.isLocal {
            highlights = []
        } else if let brief {
            highlights = [brief]
        } else {
            highlights = Array(fresh.lazy.filter {
                $0.id != continuation?.id && (workspace.progress[$0.id] ?? 0) < 100
            }.prefix(3))
        }
        leadRead = brief.map { workspace.hasReadBrief($0) } ?? false
        resume = continuation
        freshCount = fresh.count
        updates = pool
        let resumed = continuation?.id
        report = workspace.quietDay ? pool.first { $0.kind == "报告" && $0.id != resumed } : nil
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

    func list(_ workspace: Workspace) -> [Article] {
        var shown = Set(highlights.map(\.id) + [resumeID, report?.id].compactMap { $0 })
        return updates.filter { article in
            if !workspace.isLocal && ["简报", "报告", "随手记"].contains(article.kind) && workspace.todayCategory != article.kind { return false }
            return (workspace.todayCategory == "全部" || article.kind == workspace.todayCategory) && shown.insert(article.id).inserted
        }
    }
}
