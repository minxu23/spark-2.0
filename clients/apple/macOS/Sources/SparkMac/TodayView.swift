import SwiftUI

struct TodayView: View {
    @Bindable var workspace: Workspace
    @Environment(ReaderPreferences.self) private var prefs
    let wide: Bool

    var body: some View {
        TimelineView(.everyMinute) { tick in content(tick.date) }
    }

    @ViewBuilder private func content(_ now:Date) -> some View {
        let edition=TodayEdition(workspace,now:now)
        let hasRail = !workspace.isLocal || edition.resumeID != nil || workspace.articles.contains{$0.kind=="报告"}
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                HStack {
                    Text("今天").font(.system(size: 35, weight: .bold)).offset(y: -2).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(workspace.isLocal ? now.formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN"))) : "12 月 15 日　星期二").foregroundStyle(Theme.muted)
                }.frame(minHeight: 45)
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        if workspace.isLocal {
                            LocalBrief(workspace:workspace,edition:edition)
                            if !wide && workspace.canResume { ContinueReading(workspace: workspace).padding(.top, 22) }
                        } else if workspace.quietDay {
                            Text("关注的主题今天暂无重要变化。").foregroundStyle(Theme.muted)
                            ContinueReading(workspace: workspace, featured: true).padding(.vertical, 18)
                        } else {
                            DailyBrief(workspace: workspace)
                            if !wide { ContinueReading(workspace: workspace).padding(.top, 22) }
                        }
                        rule.padding(.top, workspace.briefRead ? 18 : 16)
                        Text(workspace.isLocal ? "最近收录":"最新更新").font(.system(size: 18, weight: .bold)).padding(.top, 26)
                            .accessibilityAddTraits(.isHeader)
                        SectionTabs(categories: workspace.isLocal ? Article.shelfTabs : ["全部","信息","会议","论文","播客","剪藏"], choice: $workspace.todayCategory)
                            .padding(.top, 12).padding(.bottom, 10)
                        let updates = edition.list(workspace)
                        if workspace.isLocal && updates.isEmpty { Text(workspace.articles.isEmpty ? "暂无资料":"没有更多资料").foregroundStyle(Theme.muted) }
                        LazyVStack(spacing:0) {
                            ForEach(updates) { article in ResultRow(workspace: workspace, article: article).id(article.id) }
                        }.scrollTargetLayout()
                        if !wide { notes.padding(.top, 28) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    .scrollTargetLayout()
                    .accessibilityElement(children: .contain)
                    if wide && hasRail {
                        Rectangle().fill(Theme.rule).frame(width: 1).padding(.leading, 47).padding(.trailing, 31)
                        VStack(alignment: .leading, spacing: 31) {
                            if !workspace.quietDay && workspace.canResume { ContinueReading(workspace: workspace) }
                            notes
                        }.frame(width: 223).accessibilityElement(children: .contain)
                    }
                }
            }
            .padding(.horizontal, wide ? 52 : 28).padding(.vertical, 36)
            .frame(maxWidth: hasRail ? 1220:960, alignment: .leading).frame(maxWidth: .infinity)
        }.scrollIndicators(.never)
        .scrollPosition(id: $workspace.todayPosition)
        .onChange(of: workspace.todayCategory) { workspace.todayPosition = nil }
    }

    private var rule: some View { Rectangle().fill(Theme.rule).frame(height: 1) }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 16) {
            if workspace.quietDay {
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

            if let report = workspace.articles.first(where: { $0.kind == "报告" && (!workspace.isLocal || $0.id != workspace.continuation?.id) }) {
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
    var lead:Article?
    var freshCount=0
    var pending=[UUID]()
    var pendingCount=0
    var resumeID:String?

    init(_ workspace:Workspace,now:Date = .now) {
        guard workspace.isLocal else {return}
        resumeID=workspace.continuation?.id
        if let jobs=workspace.jobs {
            var ids=Set<String>()
            for feed in jobs.subscriptions where feed.isYouTube {
                let rows=(jobs.results[feed.id] ?? []).filter{$0.status == .pending}
                if !rows.isEmpty {
                    pending.append(feed.id)
                    ids.formUnion(rows.map(\.id))
                }
            }
            pendingCount=ids.count
        }
        let pool=workspace.articles.filter{
            $0.kind != "报告" && workspace.jobs?.organization.entries[$0.id]?.folded != true
        }
        let fresh=BriefScope(pool,now:now).fresh
        freshCount=fresh.count
        let unread=fresh.filter{$0.id != resumeID && (workspace.progress[$0.id] ?? 0)<100}
        lead=unread.first{$0.kind=="简报"} ?? unread.first
    }

    func list(_ workspace:Workspace)->[Article] {
        guard workspace.isLocal else {return workspace.updates}
        return workspace.updates.filter{$0.id != lead?.id && $0.id != resumeID}
    }
}

struct LocalBrief: View {
    @Environment(ReaderPreferences.self) private var colors
    let workspace:Workspace
    let edition:TodayEdition

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            if let item=edition.lead {
                VStack(alignment:.leading,spacing:14) {
                    HStack(spacing:8) {
                        ToolbarIcon(symbol:"sun.horizon").foregroundStyle(colors.signal)
                        Text(item.kind=="简报" ? "今日简报":"今日首读").font(.system(size:14,weight:.semibold))
                        Spacer()
                        Text(item.source).lineLimit(1).foregroundStyle(Theme.muted)
                    }
                    Button {workspace.open(item)} label:{
                        VStack(alignment:.leading,spacing:9) {
                            Text(item.title).font(.system(size:23,weight:.bold)).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
                            if !item.summary.isEmpty && item.summary != item.title {
                                Text(item.summary).font(.system(size:14)).lineSpacing(5).lineLimit(2).foregroundStyle(Theme.muted)
                            }
                        }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    HStack(spacing:22) {
                        Button("开始阅读 →"){workspace.open(item)}.foregroundStyle(colors.accent)
                        Button(workspace.selection.contains(item.id) ? "已加入复盘":"加入复盘"){
                            workspace.selection.insert(item.id)
                        }.disabled(workspace.selection.contains(item.id)).foregroundStyle(Theme.muted)
                    }.font(.system(size:13,weight:.medium)).buttonStyle(.plain)
                }.padding(22).background(Theme.soft,in:.rect(cornerRadius:10))
            }
            if let jobs=workspace.jobs,edition.pendingCount>0 {
                Button {
                    jobs.presentedFeeds=edition.pending
                    jobs.importSummary=""
                    workspace.tools("订阅")
                } label:{
                    HStack(spacing:10) {
                        Image(systemName:"play.rectangle").foregroundStyle(colors.accent)
                        Text("\(edition.pendingCount) 期节目待选").fontWeight(.semibold)
                        Text("来自 \(edition.pending.count) 个订阅").foregroundStyle(Theme.muted)
                        Spacer()
                        Text("选择节目 →").foregroundStyle(colors.accent)
                    }.padding(.horizontal,18).frame(height:54).background(Theme.soft,in:.rect(cornerRadius:9))
                }.buttonStyle(.plain).disabled(jobs.busy)
            } else if edition.lead==nil {
                HStack {
                    Text(edition.freshCount==0 ? "今天暂无更新":"今天更新了 \(edition.freshCount) 篇").foregroundStyle(Theme.muted)
                    Spacer()
                    Button {
                        workspace.jobs?.presentedFeeds=[]
                        workspace.jobs?.wantsRefresh=true
                        workspace.tools("订阅")
                    } label:{Label("检查订阅",systemImage:"arrow.clockwise")}
                        .buttonStyle(.plain).foregroundStyle(colors.accent)
                }.frame(minHeight:26)
            }
        }
    }
}
