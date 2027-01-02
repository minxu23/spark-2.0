import SparkMobile
import SwiftUI

extension FeedResult {
    var isAwaiting:Bool {awaitingTranscription == true}
    var isBacklog:Bool {older == true && status == .pending && !isAwaiting}
    var isRecorded:Bool {status != .pending && !isAwaiting}
    var isLinkOnly:Bool {status == .link && needsCaptions != true && !isAwaiting}

    var resultLabel:String {
        if isAwaiting {return "待转写"}
        if ignored==true {return "已忽略"}
        if uncertain==true {return "待核对"}
        if isRecorded && needsCaptions == true {return "已收录视频"}
        switch status {
        case .pending: return isBacklog ? "往期":"待选"
        case .link: return video != nil ? "仅链接 · 可补下载" : (vtt == nil ? "仅链接":"仅链接 · 可补文字稿")
        case .known: return "库中已有"
        case .stored: return "已收录"
        }
    }

    func canCollect(_ mode:EpisodeMode)->Bool {
        if status == .link && video == nil { return selectable && mode == .subtitles }
        return selectable && (status == .pending || mode != .link)
    }
}

struct SubscriptionResults:View {
    let workspace:Workspace
    @Bindable var jobs:LibraryJobs
    let onClose:()->Void
    @Environment(ReaderPreferences.self) private var prefs
    @State private var selected=Set<String>()
    @State private var changes=Set<String>()
    @State private var query=""
    @State private var mode=EpisodeMode.subtitles
    @State private var scope="全部"
    @State private var plan:SubscriptionPlan?
    @State private var group:String?
    @State private var tasks=false
    @State private var consent:ModelConnection?
    @State private var retryRow:FeedResult?
    @State private var retryGeneration:UUID?
    @State private var retryTarget:ModelConnection?
    @State private var confirmCloudRetry=false
    @State private var confirmRetry=false
    @State private var confirmSummaries=false
    @State private var summaryRows:[FeedResult]=[]
    @State private var summaryTarget:ModelConnection?
    @State private var remoteRow:FeedResult?
    @State private var translateRow:FeedResult?
    @State private var missing=false

    private var feeds:[Subscription] {
        let ids=Set(jobs.presentedFeeds)
        return jobs.subscriptions.filter{ids.contains($0.id)}
    }
    private func back() {jobs.presentedFeeds=[]}
    private func recordedArticle(_ row:FeedResult)->Article? {
        workspace.local?.articles.first(where:{$0.originals[row.path] != nil})
    }
    private func open(_ row:FeedResult) {
        guard let item=recordedArticle(row) else {missing=true;return}
        back()
        onClose()
        workspace.open(item)
    }
    private func visibleResults(_ feeds:[Subscription], _ unique:[UUID:[FeedResult]]) -> [(Subscription,[FeedResult])] {
        var ready=[(Subscription,[FeedResult])]()
        var other=[(Subscription,[FeedResult])]()
        for feed in feeds {
            let rows=(unique[feed.id] ?? []).filter{matches($0,feed)}
            let actionable=rows.filter{$0.canCollect(mode) && $0.ignored != true}
            if actionable.isEmpty {other.append((feed,rows))}
            else {ready.append((feed, actionable + rows.filter{!$0.canCollect(mode) || $0.ignored==true}))}
        }
        return ready+other
    }

    private func matches(_ row:FeedResult,_ feed:Subscription)->Bool {
        if let group,group != feed.groupName {return false}
        let group = (scope=="已忽略" && row.ignored==true) || (scope=="失败" && row.error != nil) ||
            (scope=="待核对" && row.uncertain==true) || scope=="全部" || (scope=="往期" && row.isBacklog) || (scope=="待选" && row.waiting) ||
            (scope=="待转写" && row.isAwaiting) || (scope=="仅链接" && row.isLinkOnly) || (scope=="已收录" && row.isRecorded)
        return group && (query.isEmpty || row.title.localizedCaseInsensitiveContains(query) || feed.title.localizedCaseInsensitiveContains(query))
    }
    static func modes(for sources:[Subscription],rows:[UUID:[FeedResult]]) -> [EpisodeMode] {
        guard !sources.isEmpty,sources.allSatisfy({!$0.isYouTube && $0.kind=="播客"}) else {
            return EpisodeMode.allCases
        }
        let hasText = sources.contains { feed in
            rows[feed.id]?.contains { $0.vtt != nil && $0.canCollect(.subtitles) } == true
        }
        return hasText ? [.subtitles,.link] : [.link]
    }

    var body:some View {
        let sources=feeds
        let modes=Self.modes(for:sources,rows:jobs.results)
        let outputMode=modes.contains(mode) ? mode : EpisodeMode.link
        let unique=FeedResult.uniqueRows(sources,results:jobs.results)
        let list=sources.flatMap{unique[$0.id] ?? []}
        let visible=visibleResults(sources, unique)
        let available=Set(sources.flatMap{feed in (unique[feed.id] ?? []).filter{$0.canCollect(mode)}.map{$0.choice(feed)}})
        let selection=selected.intersection(available).subtracting(changes)
        let choices=Set(visible.flatMap{feed,rows in rows.filter{$0.canCollect(mode) && $0.ignored != true && !changes.contains($0.choice(feed))}.map{$0.choice(feed)}})
        let groups=Set(sources.map(\.groupName)).sorted()
        let pending=list.pendingIDs.count
        let awaiting=list.filter(\.isAwaiting).count
        let hasBacklog=list.contains(where:\.isBacklog)
        let tabs=["全部","待选"] + (awaiting>0 ? ["待转写"]:[]) + (hasBacklog ? ["往期"]:[]) + ["仅链接","已收录"]
        let extra=["失败","已忽略","待核对"]
        let podcast = sources.contains { feed in
            feed.isYouTube && feed.usesEpisodeModel && unique[feed.id]?.contains(where:{selection.contains($0.choice(feed)) && $0.canCollect(mode)}) == true
        }
        let cloud = mode != .link && podcast && jobs.episodeTarget.provider != .local ? jobs.episodeTarget : nil
        let linked=list.filter(\.isLinkOnly).count
        let recorded=list.filter(\.isRecorded).count
        let failed=sources.filter{$0.failed==true && ($0.result=="检查失败，已保留上次结果" || jobs.results[$0.id]?.contains(where:{$0.error != nil}) != true)}
        let stopped=visible.flatMap{feed,rows in feed.usesEpisodeModel ? rows.filter{$0.needsSummary==true && !$0.isAwaiting}.map{(feed:feed,row:$0)} : []}
        let failedRows=visible.flatMap{feed,rows in rows.filter{$0.error != nil && $0.canCollect(mode) && $0.ignored != true && !changes.contains($0.choice(feed))}.map{$0.choice(feed)}}
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:14) {
                Button(action:back){Label("订阅",systemImage:"chevron.left")}.buttonStyle(.plain).foregroundStyle(prefs.accent)
                    .keyboardShortcut(.cancelAction)
                Divider().frame(height:16)
                Text(sources.count==1 ? sources[0].title:"刷新结果").font(.system(size:21,weight:.semibold)).lineLimit(1)
                Spacer()
                if jobs.busy {
                    ProgressView().controlSize(.small)
                    BatchControls(jobs:jobs)
                } else if !failed.isEmpty {
                    Button("重试失败来源"){confirmRetry=true}
                }
                // A channel's feed names its latest only. A playlist is read whole at every check.
                if !jobs.busy && sources.count==1 && sources[0].isYouTube && URLComponents(url:sources[0].url,resolvingAgainstBaseURL:false)?.queryItems?.contains(where:{["list","playlist_id"].contains($0.name)}) != true {
                    Button("列出全部往期"){jobs.checkSubscriptions(sources,workspace:workspace,read:FeedSource.everything)}
                        .help("连同订阅源里没有的旧视频一起列出，在「往期」里挑着收录")
                }
                if !jobs.busy && !failedRows.isEmpty {
                    Button("选择失败节目"){selected.formUnion(failedRows)}
                }
                // What a stop or a quit left over is ticked again, and goes through the plan like any other choice.
                if !jobs.busy && !jobs.leftChosen.isDisjoint(with:available) {
                    Button("选择上次没做完的\(jobs.leftChosen.intersection(available).count)期"){selected.formUnion(jobs.leftChosen.intersection(available))}
                }
                // Those whose words are saved and whose summary stopped cannot be ticked again.
                if !jobs.busy && stopped.count>1 {
                    Button("继续整理\(stopped.count)期"){
                        summaryRows=stopped.map(\.row)
                        let target=jobs.target(.episode)
                        summaryTarget=target.provider != .local ? target : nil
                        confirmSummaries=true
                    }
                }
            }.padding(.top,20)
            if jobs.busy {
                Text(jobs.importProgress.isEmpty ? "正在刷新\(jobs.completed) / \(jobs.total)个来源…":jobs.importProgress).lineLimit(1).tightDigits().padding(.vertical,10)
            } else {
                Text("\(sources.count)个来源　·　\(pending)期待选" + (awaiting>0 ? "　·　\(awaiting)期待转写":"") + "　·　\(recorded)条已收录" + (linked>0 ? "（含\(linked)期仅链接）":""))
                    .foregroundStyle(Theme.muted).tightDigits().padding(.vertical,10)
                if !jobs.importSummary.isEmpty {
                    Text(jobs.importSummary).foregroundStyle(Theme.muted).padding(.bottom,10)
                }
            }
            HStack {
                SectionTabs(categories:tabs+extra,choice:$scope,inset:6)
                if groups.count>1 {
                    Menu(group ?? "全部分组") {
                        Button("全部分组"){group=nil}
                        ForEach(groups,id:\.self){name in Button(name){group=name}}
                    }.frame(maxWidth:150)
                }
                Button("查看任务"){tasks=true}
                Spacer()
                HStack {
                    Image(systemName:"magnifyingglass")
                    TextField("搜索节目或来源",text:$query).textFieldStyle(.plain)
                }.foregroundStyle(Theme.muted).padding(.horizontal,10).frame(width:195,height:30).background(Theme.sidebar,in:.rect(cornerRadius:7))
            }.padding(.bottom,10)
            Divider()
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0,pinnedViews:[.sectionHeaders]) {
                    ForEach(visible,id:\.0.id) { feed,rows in
                        if !rows.isEmpty || feed.failed==true {
                            Section {
                                ForEach(rows) { row in
                                    result(row,feed:feed)
                                    Divider()
                                }
                            } header:{
                                let allRows=unique[feed.id] ?? []
                                let isNew = !jobs.busy && feed.showsNewResults(allRows)
                                let label=allRows.isEmpty ? "刷新结果":(allRows.contains(where:\.selectable) ? "检查结果":feed.isYouTube ? "节目列表":(isNew ? "本次新增":"最近收录"))
                                VStack(alignment:.leading,spacing:4) {
                                    Text(sources.count==1 ? label:feed.title).fontWeight(.semibold).fixedSize(horizontal:false,vertical:true)
                                    let outcome=feed.result ?? ""
                                    let detail = sources.count>1 && !feed.isYouTube && !allRows.isEmpty
                                        ? (isNew ? "本次"+outcome : [label,outcome].filter{!$0.isEmpty}.joined(separator:"　·　")) : outcome
                                    if !detail.isEmpty {
                                        Text(detail).foregroundStyle(feed.failed==true ? Color.red:Theme.muted).fixedSize(horizontal:false,vertical:true)
                                    }
                                }.font(.system(size:12)).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,10).background(Theme.paper)
                            }
                        }
                    }
                    if visible.allSatisfy({$0.1.isEmpty}) && !jobs.busy && failed.isEmpty {
                        Text(list.isEmpty ? "没有新内容":"没有符合条件的节目").foregroundStyle(Theme.muted).frame(maxWidth:.infinity).padding(.top,85)
                    }
                }
            }
            Divider()
            if !available.isEmpty || list.contains(where:\.selectable) {
                HStack(spacing:14) {
                    Button(!choices.isEmpty && choices.isSubset(of:selection) ? "取消当前结果":"全选当前结果"){
                        if choices.isSubset(of:selected) {selected.subtract(choices)} else {selected.formUnion(choices)}
                    }.disabled(choices.isEmpty).buttonStyle(.link)
                    Text(verbatim: "已选\(selection.count)期").tightDigits()
                    if !changes.isEmpty { Text(verbatim: "待更改\(changes.count)").tightDigits() }
                    Text(verbatim: "筛选外\(selection.subtracting(choices).count)").foregroundStyle(Theme.muted).tightDigits()
                    Spacer()
                    if outputMode != .link {
                        Text(cloud?.provider.rawValue ?? "本机整理").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Picker("收录方式",selection:Binding(get:{outputMode},set:{mode=$0})) {
                        ForEach(modes,id:\.self){Text($0.rawValue).tag($0)}
                    }.secondaryPicker().labelsHidden().frame(width:156)
                    Button("输出计划"){
                        consent=cloud
                        let daily = mode != .link && sources.contains { feed in
                            feed.isYouTube && !feed.usesEpisodeModel &&
                            jobs.results[feed.id]?.contains { selection.contains($0.choice(feed)) } == true
                        }
                        plan=SubscriptionPlan(feeds:sources,rows:jobs.results,selected:selection,
                            scope:changes.intersection(available),mode:outputMode,target:jobs.episodeTarget,
                            dailyTarget:daily ? jobs.target(.summary) : nil)
                    }.buttonStyle(.borderedProminent).tint(prefs.control).disabled(selection.isEmpty && changes.isEmpty)
                }.frame(height:60)
            }
            TaskBar(board:jobs.board,jobs:jobs,workspace:workspace).padding(.horizontal,-24)
        }.padding(.horizontal,24).background(Theme.paper).foregroundStyle(Theme.ink)
        .onAppear {scope=jobs.resultScope}
        .onChange(of:available){_,ids in selected.formIntersection(ids);changes.formIntersection(ids)}
        .onChange(of:tabs){_,values in if !(values+extra).contains(scope) {scope="全部"}}
        .sheet(isPresented:$tasks) {
            TaskPage(board:jobs.board,jobs:jobs,workspace:workspace)
        }
        .sheet(isPresented:Binding(get:{plan != nil},set:{if !$0 {plan=nil}})) {
            if let plan {output(plan)}
        }
        .confirmationDialog("继续整理\(summaryRows.count)期？",isPresented:$confirmSummaries,titleVisibility:.visible) {
            Button("发送并整理") { jobs.retrySummaries(summaryRows,workspace:workspace,approval:summaryTarget) }
            Button("取消",role:.cancel) {}
        } message: { Text(summaryTarget.map { "发送至 " + $0.description + "。" + CallBudget.notice(episodes: summaryRows.count, target: $0) + "。已译的段落和已整理的分段不重发。" } ?? "用本机模型整理，不花钱。") }
        .confirmationDialog("继续整理这份文稿？",isPresented:$confirmCloudRetry,titleVisibility:.visible) {
            Button("发送并整理") {
                guard let retryRow, let retryTarget, let retryGeneration,
                      workspace.local?.generation == retryGeneration, workspace.jobs === jobs else {
                    jobs.importSummary = "资料库已变化，请重新确认。"
                    return
                }
                jobs.retrySummary(retryRow,workspace:workspace,approval:retryTarget)
            }
            Button("取消",role:.cancel) {}
        } message: { Text(retryTarget.map { "将完整字幕或转写正文（播客另含节目标题、节目名和稿件开头的简介）分批发送至 " + $0.description + " 生成摘要或节目整理稿。此1份文稿会发起多次请求，最多\(CallBudget.perEpisode)次，到了就停；可能产生费用。" } ?? "") }
        .confirmationDialog("重新检查\(failed.count)个失败来源？仅检查，不消耗模型额度。",isPresented:$confirmRetry) {
            Button("确认刷新"){jobs.checkSubscriptions(failed,workspace:workspace,retry:true)}
        }
        .sheet(item:$remoteRow) { ServicePanel(workspace:workspace,initialTab:"远端任务",initialVideo:$0.video ?? "") }
        .sheet(item:$translateRow) { EpisodeTranslation(job:jobs,row:$0) }
        .alert("当前书架未找到该条目，请重新扫描资料库。",isPresented:$missing){Button("好"){}}
    }

    private func output(_ snapshot:SubscriptionPlan)->some View {
        let restore=snapshot.feeds.contains{feed in snapshot.rows[feed.id]?.contains{$0.ignored==true && snapshot.selected.contains($0.choice(feed))}==true}
        return VStack(alignment:.leading,spacing:16) {
            Text("输出计划 · "+snapshot.mode.rawValue).font(.title2)
            let asked=jobs.asked(snapshot), paying=LibraryJobs.paying(asked)
            Text("\(asked.count)期 · \(Set(asked.map(\.0.id)).count)个来源 · "
                 + (jobs.estimate(snapshot.mode,episodes:asked.count).map{"预计约 "+BatchRun.span($0)} ?? "还没有可参考的用时"))
                .font(.headline).monospacedDigit()
            if let consent, paying>0 { Text(CallBudget.notice(episodes:paying,target:consent)+"。").fixedSize(horizontal:false,vertical:true) }
            ScrollView {Text(snapshot.preview).frame(maxWidth:.infinity,alignment:.leading)}
            Text("保存只应用明确标记的忽略和恢复，其他条目不变。确认任务只处理已选内容。普通 RSS 播客保存节目简介和链接，不下载音频。")
            if restore || !snapshot.scope.isEmpty {Text("请先保存更改，再确认任务。")}
            if let consent {
                Text(consent.disclosure)
                Text("本批已选\(snapshot.selected.count)项。每期云端整理会发起多次请求，次数和费用见上。")
                    .fixedSize(horizontal:false, vertical:true)
            }
            if snapshot.includesYouTube && snapshot.mode == .fallback {Text("无字幕时下载音轨并在本机转写，每期最多120 MiB。")}
            if snapshot.includesYouTube && snapshot.mode == .video {Text("每期最多下载120 MB，请确认有权保存视频。")}
            HStack {
                Button("取消"){plan=nil}
                Spacer()
                Button("保存计划"){
                    if jobs.savePlan(snapshot,workspace:workspace) { selected.subtract(changes); changes.removeAll() }
                    plan=nil
                }.disabled(jobs.busy)
                let start=jobs.busy || jobs.chain ? "加入队列":"确认任务"
                Button(snapshot.includesYouTube && snapshot.mode == .fallback ? start+"及无字幕转写":start){
                    if consent == jobs.paidModel(snapshot) { if jobs.enqueue(snapshot,workspace:workspace) { selected.subtract(snapshot.selected) } }
                    else {jobs.importSummary="模型已变化，请重新确认。"}
                    plan=nil
                }.disabled(snapshot.selected.isEmpty || restore || !snapshot.scope.isEmpty)
            }
        }.padding(24).frame(width:550,height:480)
    }

    private func result(_ row:FeedResult, feed:Subscription)->some View {
        let information = feed.kind == "信息" && row.isRecorded
        let articleBody = information ? recordedArticle(row).flatMap {ArticleBody(article:$0,path:row.path)} : nil
        let label = articleBody?.status.label ?? row.resultLabel
        return HStack(spacing:12) {
            if row.selectable {
                Toggle(row.title,isOn:Binding(get:{selected.contains(row.choice(feed)) && !changes.contains(row.choice(feed))},set:{isOn in
                    if isOn {selected.insert(row.choice(feed))} else {selected.remove(row.choice(feed))}
                })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("选择 "+row.title)
                    .disabled(!row.canCollect(mode) || changes.contains(row.choice(feed)) || row.ignored==true)
            } else {Image(systemName:row.isAwaiting ? "clock":"checkmark.circle").foregroundStyle(Theme.muted).accessibilityHidden(true)}
            VStack(alignment:.leading,spacing:5) {
                Text(row.title).font(.system(size:14,weight:.medium)).fixedSize(horizontal:false,vertical:true)
                HStack {
                    if !row.published.isEmpty {Text(String(row.published.prefix(10)))}
                    Text(label)
                        .foregroundStyle(row.status == .pending ? prefs.accent:Theme.muted)
                    if let error=row.error {Text(error).foregroundStyle(Color.red)}
                }.font(.system(size:12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if row.selectable && row.status == .pending {
                let key=row.choice(feed)
                Button(changes.contains(key) ? "撤销" : (row.ignored==true ? "恢复":"忽略")) {
                    if !changes.insert(key).inserted { changes.remove(key) }
                }.buttonStyle(.link).disabled(jobs.busy)
            }
            if row.isRecorded && row.video != nil && (row.status == .stored || row.status == .known),
               workspace.local?.canTranslate(row) == true {
                Button("对照翻译"){translateRow=row}.buttonStyle(.link).disabled(jobs.busy)
            }
            if row.video != nil && row.selectable && !workspace.services.isEmpty {
                Button("交给服务…"){remoteRow=row}.buttonStyle(.link)
            }
            if row.needsSummary==true && !row.isAwaiting {
                Button("继续整理"){
                    let selected = jobs.target(feed.usesEpisodeModel ? .episode : .summary)
                    if feed.isYouTube && selected.provider != .local {
                        retryRow=row
                        retryGeneration=workspace.local?.generation
                        retryTarget=selected
                        confirmCloudRetry=true
                    } else {jobs.retrySummary(row,workspace:workspace)}
                }.disabled(jobs.busy).help("使用已保存的原稿继续整理，不重新下载")
            }
            if row.isRecorded && workspace.local?.records[row.path] != nil {
                let openLabel = articleBody?.status == .linkOnly || row.isLinkOnly ? "打开链接记录" :
                    (information && articleBody?.status != .reviewed ? "打开已存内容" : "打开")
                Button(openLabel){open(row)}.buttonStyle(.link)
                    .help(articleBody?.url != nil && articleBody?.status != .reviewed
                        ? "打开后点「编辑」，可补取网页正文" : openLabel)
            }
            if let url=row.url {Link(destination:url){Image(systemName:"arrow.up.right.square")}.accessibilityLabel("在 YouTube 查看 "+row.title)}
        }.padding(.vertical,11)
    }
}
