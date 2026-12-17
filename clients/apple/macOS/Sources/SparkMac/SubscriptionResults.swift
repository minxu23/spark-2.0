import SwiftUI

struct SubscriptionResults:View {
    let workspace:Workspace
    @Bindable var jobs:LibraryJobs
    let onClose:()->Void
    @Environment(ReaderPreferences.self) private var prefs
    @State private var selected=Set<String>()
    @State private var query=""
    @State private var mode=EpisodeMode.subtitles
    @State private var scope="全部"
    @State private var confirm=false
    @State private var confirmRetry=false
    @State private var remoteRow:FeedResult?
    @State private var translateRow:FeedResult?
    @State private var missing=false

    private var feeds:[Subscription] {
        let ids=Set(jobs.presentedFeeds)
        return jobs.subscriptions.filter{ids.contains($0.id)}
    }
    private func back() {jobs.presentedFeeds=[]}
    private func open(_ row:FeedResult) {
        guard let item=workspace.local?.articles.first(where:{$0.originals[row.path] != nil}) else {missing=true;return}
        back()
        onClose()
        workspace.open(item)
    }
    private func matches(_ row:FeedResult,_ feed:Subscription)->Bool {
        let group = scope=="全部" || (scope=="待选" && row.status == .pending) ||
            (scope=="仅链接" && row.status == .link && row.needsCaptions != true) || (scope=="已收录" && row.status != .pending)
        return group && (query.isEmpty || row.title.localizedCaseInsensitiveContains(query) || feed.title.localizedCaseInsensitiveContains(query))
    }
    var body:some View {
        let sources=feeds
        let list=sources.flatMap{jobs.results[$0.id] ?? []}
        let visible=sources.map{feed in (feed,(jobs.results[feed.id] ?? []).filter{matches($0,feed)})}
        let choices=Set(visible.flatMap{$0.1}.filter{$0.selectable && ($0.status == .pending || mode != .link)}.map(\.id))
        let pending=list.pendingIDs.count
        let linked=list.filter{$0.status == .link && $0.needsCaptions != true}.count
        let failed=sources.filter{$0.failed==true && jobs.results[$0.id]?.contains(where:{$0.error != nil}) != true}
        let failedRows=list.filter{$0.error != nil && choices.contains($0.id)}
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:14) {
                Button(action:back){Label("订阅",systemImage:"chevron.left")}.buttonStyle(.plain).foregroundStyle(prefs.accent)
                    .keyboardShortcut(.cancelAction)
                Divider().frame(height:16)
                Text(sources.count==1 ? sources[0].title:"刷新结果").font(.system(size:21,weight:.semibold)).lineLimit(1)
                Spacer()
                if jobs.busy {
                    ProgressView().controlSize(.small)
                    Button("停止"){jobs.task?.cancel()}
                } else if !failed.isEmpty {
                    Button("重试失败来源"){confirmRetry=true}
                }
                if !jobs.busy && !failedRows.isEmpty {
                    Button("选择失败节目"){selected=Set(failedRows.map(\.id))}
                }
            }.padding(.top,20)
            if jobs.busy {
                Text(jobs.importProgress.isEmpty ? "正在刷新 \(jobs.completed) / \(jobs.total) 个来源…":jobs.importProgress).lineLimit(1).padding(.vertical,10)
            } else {
                Text(jobs.importSummary.isEmpty ? "\(sources.count) 个来源　·　\(pending) 期待选　·　\(list.savedCount) 条已收录" + (linked>0 ? "（含 \(linked) 期仅链接）":""):jobs.importSummary)
                    .foregroundStyle(Theme.muted).padding(.vertical,10)
            }
            HStack {
                SectionTabs(categories:["全部","待选","仅链接","已收录"],choice:$scope,inset:6)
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
                                    result(row)
                                    Divider()
                                }
                            } header:{
                                if sources.count>1 || feed.failed==true || feed.isYouTube { VStack(alignment:.leading,spacing:4) {
                                    Text(sources.count==1 ? "本次刷新":feed.title).fontWeight(.semibold).fixedSize(horizontal:false,vertical:true)
                                    Text(feed.result ?? "").foregroundStyle(feed.failed==true ? Color.red:Theme.muted).fixedSize(horizontal:false,vertical:true)
                                }.font(.system(size:12)).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,10).background(Theme.paper) }
                            }
                        }
                    }
                    if visible.allSatisfy({$0.1.isEmpty}) && !jobs.busy && failed.isEmpty {
                        Text(list.isEmpty ? "没有新内容":"没有符合条件的节目").foregroundStyle(Theme.muted).frame(maxWidth:.infinity).padding(.top,85)
                    }
                }
            }
            Divider()
            if sources.contains(where:{$0.isYouTube}) {
                HStack(spacing:14) {
                    Button(!choices.isEmpty && choices.isSubset(of:selected) ? "取消所列":"全选所列"){
                        if choices.isSubset(of:selected) {selected.subtract(choices)} else {selected.formUnion(choices)}
                    }.disabled(choices.isEmpty).buttonStyle(.link)
                    Text("已选 \(selected.count) 期").foregroundStyle(Theme.muted)
                    Spacer()
                    if mode != .link {
                        Text(jobs.episodeModel.isEmpty ? "仅摘录 · 可补摘要":"本机摘要").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Picker("收录方式",selection:$mode) {
                        ForEach(EpisodeMode.allCases,id:\.self){Text($0.rawValue).tag($0)}
                    }.labelsHidden().frame(width:156)
                    Button("收录所选"){
                        if mode == .video || mode == .fallback {confirm=true}
                        else {jobs.collect(selected,mode:mode,workspace:workspace)}
                    }.buttonStyle(.borderedProminent).tint(prefs.control).disabled(selected.isEmpty)
                }.disabled(jobs.busy).frame(height:60)
            }
        }.padding(.horizontal,24).background(Theme.paper).foregroundStyle(Theme.ink)
        .onChange(of:jobs.busy){_,busy in if !busy {selected.removeAll()}}
        .onChange(of:mode){_,new in if new == .link {selected.subtract(list.filter{$0.status == .link}.map(\.id))}}
        .onChange(of:scope){_,_ in selected.removeAll()}
        .onChange(of:query){_,_ in selected.removeAll()}
        .confirmationDialog(mode == .fallback ? "优先读取字幕。仅当 YouTube 确认无字幕时下载音轨（每期最多 120 MiB），在本机转写。请确认有权处理所选内容。" : "下载所选 \(selected.count) 期视频？每期最多 120 MB。仅下载有权保存的视频。",isPresented:$confirm){
            Button(mode == .fallback ? "继续收录":"下载视频"){jobs.collect(selected,mode:mode,workspace:workspace)}
        }
        .confirmationDialog("重新刷新所列的 \(failed.count) 个失败来源并将新文稿和已授权音频写入本机库？",isPresented:$confirmRetry) {
            Button("确认刷新"){jobs.run(failed,workspace:workspace)}
        }
        .sheet(item:$remoteRow) { ServicePanel(workspace:workspace,initialTab:"远端任务",initialVideo:$0.video ?? "") }
        .sheet(item:$translateRow) { EpisodeTranslation(job:jobs,row:$0) }
        .alert("当前书架未找到该节目，请重新扫描资料库。",isPresented:$missing){Button("好"){}}
    }

    private func result(_ row:FeedResult)->some View {
        HStack(spacing:12) {
            if row.selectable {
                Toggle(row.title,isOn:Binding(get:{selected.contains(row.id)},set:{isOn in
                    if isOn {selected.insert(row.id)} else {selected.remove(row.id)}
                })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("选择 "+row.title)
                    .disabled(jobs.busy || (row.status == .link && mode == .link))
            } else {Image(systemName:"checkmark.circle").foregroundStyle(Theme.muted)}
            VStack(alignment:.leading,spacing:5) {
                Text(row.title).font(.system(size:14,weight:.medium)).fixedSize(horizontal:false,vertical:true)
                HStack {
                    if !row.published.isEmpty {Text(String(row.published.prefix(10)))}
                    Text(row.needsCaptions == true ? "已收录视频":row.status == .pending ? "待选":row.status == .link ? "仅链接 · 可补下载":row.status == .known ? "库中已有":"已收录")
                        .foregroundStyle(row.status == .pending ? prefs.accent:Theme.muted)
                    if let error=row.error {Text(error).foregroundStyle(Color.red)}
                }.font(.system(size:12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if row.video != nil && (row.status == .stored || row.status == .known),
               workspace.local?.canTranslate(row) == true {
                Button("对照翻译"){translateRow=row}.buttonStyle(.link).disabled(jobs.busy)
            }
            if row.video != nil && row.selectable && !workspace.services.isEmpty {
                Button("交给服务…"){remoteRow=row}.buttonStyle(.link).disabled(jobs.busy)
            }
            if row.needsSummary==true {
                Button("补摘要"){jobs.retrySummary(row,workspace:workspace)}
                    .disabled(jobs.busy).help("使用本机模型，仅处理已保存的整理稿")
            }
            if row.status != .pending {Button("打开"){open(row)}.buttonStyle(.link).disabled(jobs.busy)}
            if let url=row.url {Link(destination:url){Image(systemName:"arrow.up.right.square")}.accessibilityLabel("在 YouTube 查看 "+row.title)}
        }.padding(.vertical,11)
    }
}
