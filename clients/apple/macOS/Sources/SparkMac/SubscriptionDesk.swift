import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

extension Subscription {
    func showsNewResults(_ rows:[FeedResult])->Bool {
        // A resumed run or an audio retry can leave older rows beside this batch.
        !isYouTube && failed != true && !rows.isEmpty && result == "新增 \(rows.count) 篇"
    }
}

struct SubscriptionDesk:View {
    let workspace:Workspace
    let library:LocalLibrary
    @Bindable var jobs:LibraryJobs
    let onClose:()->Void
    @Environment(ReaderPreferences.self) private var prefs
    @State private var query=""
    @State private var collapsed=Set<String>()
    @State private var editing:Subscription?
    @State private var groupDraft=""
    @State private var kind="全部"
    @State private var panel:Panel?
    @State private var removing:Subscription?
    @State private var batch=[Subscription]()
    @State private var confirm=false
    @State private var pendingImport=[Subscription]()
    @State private var showImport=false
    @State private var error=""
    enum Panel:String, Identifiable {
        case add="添加订阅", settings="更新设置", tasks="任务记录"
        var id:Self { self }
    }
    static func normalizedGroup(_ input:String)->String {
        let trimmed=input.trimmingCharacters(in:.whitespacesAndNewlines)
        return String(trimmed.prefix(40)).trimmingCharacters(in:.whitespacesAndNewlines)
    }
    static func filter(_ rows:[Subscription],kind:String,query:String)->[Subscription] {
        let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
        return rows.filter { row in
            let match = kind=="全部" || row.kind==kind || (kind=="失败" && row.failed==true)
            return match && (term.isEmpty || [row.title,row.url.host ?? "",row.legacyGroup ?? ""].contains{$0.localizedCaseInsensitiveContains(term)})
        }
    }
    private var visible:[Subscription] { Self.filter(jobs.subscriptions,kind:kind,query:query) }
    private func show(_ feeds:[Subscription],scope:String="全部") {
        jobs.resultScope=scope
        jobs.importSummary=""
        jobs.presentedFeeds=feeds.map(\.id)
    }
    private func refresh(_ rows:[Subscription]) {
        guard !rows.isEmpty,!jobs.busy else { return }
        if rows.count>1 { batch=rows; confirm=true }
        else { jobs.checkSubscriptions(rows,workspace:workspace) }
    }
    var body:some View {
        let rows=visible
        if !jobs.presentedFeeds.isEmpty {
            SubscriptionResults(workspace:workspace,jobs:jobs,onClose:onClose).id(ObjectIdentifier(jobs))
        } else {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:18) {
                Text("订阅").font(.system(size:26,weight:.bold))
                Text("\(jobs.subscriptions.count) 个来源").foregroundStyle(Theme.muted)
                Spacer()
                Button {panel = .add} label:{Label("添加订阅",systemImage:"plus")}
                if jobs.busy {
                    BatchControls(jobs:jobs).foregroundStyle(prefs.accent)
                } else {
                    Button {refresh(rows)} label:{
                        Label(kind=="全部" && query.isEmpty ? "检查更新":"刷新所列",systemImage:"arrow.clockwise")
                            .padding(.horizontal,13).frame(height:32).foregroundStyle(Theme.onControl)
                            .background(prefs.control,in:.rect(cornerRadius:8))
                    }.disabled(rows.isEmpty).keyboardShortcut("r",modifiers:.command)
                }
                Button(action:onClose){ Image(systemName:"xmark").frame(width:26,height:26).foregroundStyle(Theme.muted).background(Theme.sidebar,in:Circle()) }
                    .accessibilityLabel("关闭").keyboardShortcut(.cancelAction)
            }.buttonStyle(.plain).font(.system(size:14,weight:.medium)).padding(.horizontal,26).padding(.top,23)
            overview
            HStack(spacing:12) {
                SectionTabs(categories:["全部","信息","播客","会议","失败"],choice:$kind,inset:7)
                HStack {
                    Image(systemName:"magnifyingglass")
                    TextField("搜索名称、分组或域名",text:$query).accessibilityIdentifier("subscriptions.search").accessibilityLabel("搜索订阅").textFieldStyle(.plain)
                    if !query.isEmpty {Button {query=""} label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain).accessibilityLabel("清除搜索")}
                }.foregroundStyle(Theme.muted).padding(.horizontal,11).frame(width:218,height:32).background(Theme.sidebar,in:.rect(cornerRadius:8))
            }.padding(.horizontal,24).padding(.top,18).padding(.bottom,10)
            Divider()
            if !jobs.subscriptionWarning.isEmpty {Text(jobs.subscriptionWarning).foregroundStyle(.red).padding(10)}
            if rows.isEmpty {
                VStack(spacing:14) {
                    Image(systemName:jobs.subscriptions.isEmpty ? "dot.radiowaves.left.and.right":"magnifyingglass").font(.system(size:28)).foregroundStyle(Theme.muted)
                    Text(jobs.subscriptions.isEmpty ? "本资料库还没有订阅" : (kind=="失败" && query.isEmpty ? "没有刷新失败的来源":"没有匹配的订阅")).font(.title3.bold())
                    if jobs.subscriptions.isEmpty {
                        Button("导入 Spark 1.0 订阅清单…"){importList()}.buttonStyle(.link)
                    } else { Button("查看全部"){query="";kind="全部"}.buttonStyle(.link) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    let sections=Dictionary(grouping:rows) { $0.kind + ($0.kind=="信息" ? "  ·  "+$0.groupName : "") }
                    LazyVStack(spacing:0,pinnedViews:[.sectionHeaders]) {
                        ForEach(sections.keys.sorted(),id:\.self) { name in
                            let members=sections[name] ?? []
                            let expanded = !collapsed.contains(name) || !query.isEmpty
                            Section {
                                if expanded {
                                    ForEach(members) { feed in
                                        SubscriptionLine(feed:feed,jobs:jobs,show:{show([feed])},refresh:{refresh([feed])},remove:{removing=feed},editGroup:{
                                            groupDraft=feed.legacyGroup ?? ""
                                            editing=feed
                                        })
                                        Divider()
                                    }
                                }
                            } header: {
                                HStack(spacing:10) {
                                    Button {
                                        if !collapsed.insert(name).inserted {collapsed.remove(name)}
                                    } label: {
                                        Image(systemName:expanded ? "chevron.down":"chevron.right").frame(width:12)
                                        Text(name).fontWeight(.semibold)
                                        Text("\(members.count)").foregroundStyle(Theme.muted)
                                    }.disabled(!query.isEmpty)
                                    Spacer()
                                    Button("刷新本组"){refresh(members)}.foregroundStyle(prefs.accent).disabled(jobs.busy)
                                }.buttonStyle(.plain).font(.system(size:13)).frame(height:40).background(Theme.paper)
                            }
                        }
                    }.padding(.horizontal,26)
                }.id(kind+query).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            Divider()
            HStack(spacing:14) {
                if jobs.busy {
                    ProgressView().controlSize(.small).accessibilityLabel("更新进度").accessibilityValue("\(jobs.completed) / \(jobs.total)")
                    Text(jobs.currentFeed==nil ? "正在处理任务…" : "刷新中  \(min(jobs.total,jobs.completed+1)) / \(jobs.total)")
                    if let active=jobs.subscriptions.first(where:{$0.id==jobs.currentFeed}) {Text(active.title).lineLimit(1)}
                } else {
                    Text("显示 \(rows.count) 个").foregroundStyle(Theme.muted).fixedSize()
                    if !jobs.unfinished.isEmpty {
                        Button("继续未完成的 \(jobs.unfinished.count) 个"){refresh(jobs.unfinished)}.foregroundStyle(prefs.accent)
                    } else if let last=jobs.log.first { Text(last).foregroundStyle(Theme.muted).lineLimit(1) }
                }
                Spacer()
                Button{panel = .tasks} label:{Label("任务记录",systemImage:"clock.arrow.circlepath")}.fixedSize()
                Button{panel = .settings} label:{Label("更新设置",systemImage:"gearshape")}.fixedSize()
            }.buttonStyle(.plain).font(.system(size:13)).padding(.horizontal,26).frame(height:53)
        }.background(Theme.paper).foregroundStyle(Theme.ink)
        .onAppear {
            if !jobs.busy {jobs.readOutcomes()}
            let request=jobs.wantsRefresh
            jobs.wantsRefresh=false
            if request && !jobs.subscriptions.isEmpty && !jobs.busy {
                batch=jobs.subscriptions
                confirm=true
            } else {
                pendingImport=jobs.loadLegacy(library.location)
                showImport = !pendingImport.isEmpty
            }
        }
        .sheet(item:$panel) { choice in
            if choice == .add {
                AddSubscription(jobs:jobs){query="";kind="全部"}
            } else {
                SubscriptionActions(workspace:workspace,library:library,jobs:jobs,history:choice == .tasks){
                    panel=nil
                    importList()
                }
            }
        }
        .confirmationDialog("刷新 \(batch.count) 个订阅？只检查更新，不写入文章或启动转写。",isPresented:$confirm) {
            Button("开始刷新"){jobs.checkSubscriptions(batch,workspace:workspace)}
        }
        .confirmationDialog("从本机订阅中移除该来源？已收录文章和旧版设置都会保留。",isPresented:Binding(get:{removing != nil},set:{if !$0 {removing=nil}}),presenting:removing){ row in
            Button("退订「"+row.title+"」",role:.destructive){jobs.subscriptions.removeAll{$0.id==row.id}}
        }
        .confirmationDialog("将 \(pendingImport.count) 个 Spark 1.0 订阅加入本资料库？导入后默认手动刷新。",isPresented:$showImport) {
            Button("导入"){jobs.mergeFeeds(pendingImport);jobs.acknowledgeLegacy();jobs.subscriptionWarning="";query="";kind="全部"}
        } message:{Text(SourceReach.importNote)}
        .alert("信息分组",isPresented:Binding(get:{editing != nil},set:{if !$0 {editing=nil}}),presenting:editing) { feed in
            TextField("填写分组名称，留空为未分组",text:$groupDraft)
            Button("取消",role:.cancel){}
            Button("保存"){
                if let i=jobs.subscriptions.firstIndex(where:{$0.id==feed.id}) {
                    jobs.subscriptions[i].legacyGroup=Self.normalizedGroup(groupDraft)
                }
            }
        } message:{feed in Text(feed.title)}
        .alert("导入订阅",isPresented:Binding(get:{!error.isEmpty},set:{if !$0 {error=""}})){}message:{Text(error)}
    }
    }
    private var overview:some View {
        let sources=jobs.subscriptions
        let pending=sources.filter{jobs.results[$0.id]?.contains(where:{$0.waiting}) == true}
        let failed=sources.filter{$0.failed==true}
        let saved=sources.filter{(jobs.results[$0.id]?.savedCount ?? 0)>0}
        return ViewThatFits(in:.horizontal) {
            overviewLinks(pending,saved,failed,compact:false).fixedSize(horizontal:true,vertical:false)
            overviewLinks(pending,saved,failed,compact:true)
        }.font(.callout).padding(.horizontal,24).padding(.top,14).help("按来源统计")
    }
    private func overviewLinks(_ pending:[Subscription],_ saved:[Subscription],_ failed:[Subscription],compact:Bool)->some View {
        HStack(spacing:compact ? 10:18) {
                if !compact { Text("工作概览").foregroundStyle(Theme.muted) }
                Button("需处理 \(pending.count)"){show(pending,scope:"待选")}.disabled(pending.isEmpty)
                Button("失败 \(failed.count)"){query="";kind="失败";collapsed=[]}
                Button("任务"){panel = .tasks}
                Button("成果 \(saved.count)"){show(saved,scope:"已收录")}.disabled(saved.isEmpty)
            }.buttonStyle(.plain).foregroundStyle(prefs.accent).padding(.horizontal,14).padding(.vertical,8)
                .background(Theme.sidebar,in:.rect(cornerRadius:9))
    }
    private func importList() {
        let picker=NSOpenPanel()
        picker.allowedContentTypes=[.json]
        picker.message="选择旧版 subscriptions.json 文件"
        guard picker.runModal() == .OK,let url=picker.url else{return}
        do {
            let existing=Set(jobs.subscriptions.map(\.url))
            pendingImport=try FeedSource.legacy(Data(contentsOf:url),location:library.location,explicit:true).filter{!existing.contains($0.url)}
            if pendingImport.isEmpty {error="没有能添加的新订阅。"} else {showImport=true}
        } catch {self.error="无法识别此清单，请检查文件格式。"}
    }
}

private struct SubscriptionLine:View {
    let feed:Subscription
    let jobs:LibraryJobs
    let show:()->Void
    let refresh:()->Void
    let remove:()->Void
    let editGroup:()->Void
    @State private var confirmCaptions=false
    @State private var editingHost=false
    @State private var hostDraft=""
    private func schedule(_ minutes:Int,captions:Bool) {
        guard jobs.canEditSources,jobs.service.permits(jobs.service.location),let i=jobs.subscriptions.firstIndex(of:feed) else {return}
        var next=feed
        next.automatic=minutes>0
        next.interval=minutes
        next.captionsSince=captions && minutes>0 && feed.supportsCaptions ? (feed.captionsSince ?? Date()) : nil
        jobs.subscriptions[i]=next
    }
    @State private var hover=false
    @Environment(ReaderPreferences.self) private var prefs
    private var active:Bool {jobs.currentFeed==feed.id}
    private func toggle(_ field:WritableKeyPath<Subscription,Bool?>) {
        guard let i=jobs.subscriptions.firstIndex(where:{$0.id==feed.id}) else{return}
        jobs.subscriptions[i][keyPath:field] = feed[keyPath:field] != true
    }
    var body:some View {
        HStack(spacing:14) {
            Image(systemName:feed.kind=="播客" ? "waveform":feed.kind=="会议" ? "person.3":"newspaper")
                .font(.system(size:16)).foregroundStyle(Theme.muted).frame(width:36,height:36).background(Theme.sidebar,in:.rect(cornerRadius:9))
            VStack(alignment:.leading,spacing:5) {
                Text(feed.title).font(.system(size:15,weight:.semibold)).fixedSize(horizontal:false,vertical:true).help(feed.title)
                HStack {
                if active {Text("刷新中").foregroundStyle(prefs.accent)}
                else if let result=feed.result {Text(result).foregroundStyle(feed.failed==true ? Color.red:Theme.muted).help(result)}
                Text(feed.url.host ?? "")
                    .font(.system(size:12)).foregroundStyle(Theme.muted).lineLimit(1)
                }.font(.system(size:12)).lineLimit(1)
                if let note=SourceReach.note(feed.url) {Text(note).font(.system(size:12)).foregroundStyle(Theme.muted)}
            }.frame(maxWidth:.infinity,alignment:.leading)
            if let results=jobs.results[feed.id],!results.isEmpty {
                let n=results.pendingIDs.count
                let label=feed.isYouTube ? "查看节目":(feed.showsNewResults(results) ? "查看新增":"最近收录")
                Button(n>0 ? "待选 \(n) 期":label,action:show)
                    .buttonStyle(.link).foregroundStyle(prefs.accent)
            }

            VStack(alignment:.trailing,spacing:3){
                if feed.automatic {
                    Text("每\(feed.minutes/60)小时 · "+(feed.captionsSince == nil ? "仅发现":"收字幕"))
                    if let date=feed.nextCheck,date>Date() {
                        Text("下次约 "+date.formatted(.dateTime.month().day().hour().minute()))
                    } else {Text("等待下次唤醒")}
                } else if let date=feed.lastChecked { Text(date,format:.dateTime.month().day().hour().minute()).foregroundStyle(Theme.muted) }
                else if feed.result==nil && !active { Text("尚未刷新").foregroundStyle(Theme.muted) }
            }.lineLimit(1).font(.system(size:12)).frame(width:148,alignment:.trailing)
            Button(action:refresh){Image(systemName:"arrow.clockwise").frame(width:30,height:30).foregroundStyle(prefs.accent)}
                .buttonStyle(.plain).disabled(jobs.busy).help("刷新 "+feed.title).accessibilityLabel("刷新 "+feed.title)
            Menu {
                Menu("自动更新") {
                    ForEach([0,60,360,1440],id:\.self) { minutes in
                        Button((feed.minutes==minutes ? "✓ ":"")+(minutes==0 ? "关闭":"每\(minutes/60) 小时")) {
                            schedule(minutes,captions:feed.captionsSince != nil)
                        }
                    }
                    if feed.supportsCaptions && feed.automatic {
                        Divider()
                        if feed.captionsSince==nil {
                            Button("自动收录新视频字幕…"){confirmCaptions=true}
                        } else {Button("改为仅发现"){schedule(feed.minutes,captions:false)}}
                    }
                }
                if feed.kind=="信息" {Button("设置分组…",action:editGroup)}
                if feed.supportsMedia {
                    Button(feed.download==true ? "关闭音频下载":"更新时下载音频"){toggle(\.download)}
                    Button("音频托管域名…"){hostDraft=feed.mediaHost ?? "";editingHost=true}
                }
                if !feed.isYouTube {
                    Button(feed.isPrivate ? "不再按私人订阅处理":"按私人订阅处理") {
                        guard let i=jobs.subscriptions.firstIndex(where:{$0.id==feed.id}) else {return}
                        jobs.subscriptions[i].privateFeed = !feed.isPrivate
                    }.help("私人订阅的音频地址和密钥不写进笔记")
                }
                Divider()
                Button("退订…",role:.destructive,action:remove)
            } label:{Image(systemName:"ellipsis").frame(width:26,height:28)}
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(!jobs.canEditSources)
            .help(jobs.canEditSources ? "更多操作":"正在收录或整理，结束后可以更改来源").accessibilityLabel(feed.title+" 更多操作")
        }.padding(.vertical,10).frame(minHeight:67).padding(.horizontal,12).background(hover ? Theme.soft:Color.clear,in:.rect(cornerRadius:6)).padding(.horizontal,-12)
        .confirmationDialog("允许「"+feed.title+"」自动收录此后发布的新视频字幕？",isPresented:$confirmCaptions,titleVisibility:.visible) {
            Button("允许自动收录字幕"){schedule(feed.minutes,captions:true)}
        } message:{Text("只保存字幕，不下载音轨、不调用模型。发布时间无法确认的节目留待手选。")}
        .alert("音频托管域名",isPresented:$editingHost) {
            TextField("例如 media.example.com",text:$hostDraft)
            Button("取消",role:.cancel){}
            Button("保存"){
                guard let host=SubscriptionDesk.mediaHost(hostDraft),let i=jobs.subscriptions.firstIndex(where:{$0.id==feed.id}) else {return}
                jobs.subscriptions[i].mediaHost=host
            }.disabled(SubscriptionDesk.mediaHost(hostDraft)==nil)
        } message:{Text("音频和订阅地址不在同一个网站时填写，有多个就用逗号隔开。留空表示只从订阅地址所在的网站下载。")}
        .onHover{hover=$0}
    }
}

extension SubscriptionDesk {
    /// One or more domains. Empty is allowed. Nil when a part is not a domain.
    static func mediaHost(_ text:String)->String? {
        let hosts=text.lowercased().split{",，、;； \t\n".contains($0)}.map(String.init)
        return hosts.allSatisfy{$0.wholeMatch(of:/[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,63}/) != nil} ? hosts.joined(separator:","):nil
    }
}

private struct AddSubscription:View {
    let jobs:LibraryJobs
    let added:()->Void
    @Environment(\.dismiss) private var dismiss
    @State private var name=""
    @State private var group=""
    @State private var address=""
    @State private var kind="信息"
    @State private var host=""
    @State private var message=""
    @State private var format="rss"
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("添加订阅").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 16) {
                GridRow {
                    Text("分类").accessibilityHidden(true)
                    Picker("分类", selection: $kind) {
                        ForEach(["信息","播客","会议"], id: \.self) { Text($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .secondaryPicker()
                    .stretchPicker()
                    .frame(maxWidth: .infinity)
                }
                GridRow {
                    Text("来源").accessibilityHidden(true)
                    Picker("来源", selection: $format) {
                        Text("RSS / Atom").tag("rss")
                        Text("YouTube 频道或播放列表").tag("youtube")
                        Text("网站栏目").tag("article")
                        Text("Substack").tag("substack")
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .secondaryPicker()
                    .stretchPicker()
                    .frame(maxWidth: .infinity)
                }
            }
            TextField("订阅名称",text:$name)
            if kind=="信息" {TextField("信息分组（可选）",text:$group)}
            TextField("HTTPS 订阅地址",text:$address)
            if kind != "信息" && format=="rss" {
                TextField("可选的音频托管域名，多个用逗号隔开",text:$host)
            }
            if let url=URL(string:address.trimmingCharacters(in:.whitespacesAndNewlines)) {
                if url.user != nil || url.password != nil {
                    Text("不支持在地址里写用户名和密码。请到节目网站复制带密钥的私人订阅地址。").foregroundStyle(Theme.gold).font(.callout)
                } else if format=="rss",Subscription.looksPrivate(url) {
                    Text("这是带密钥的私人订阅。地址只保存在这台 Mac 的订阅设置里，笔记里不写音频地址。").foregroundStyle(.secondary).font(.callout)
                }
            }
            Text("添加后默认手动刷新。可在来源右侧的更多菜单里开启自动刷新。").foregroundStyle(.secondary).font(.callout)
            if !message.isEmpty {Text(message).foregroundStyle(.red)}
            HStack{
                Spacer()
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("添加"){
                    let title=name.trimmingCharacters(in:.whitespacesAndNewlines)
                    guard !title.isEmpty, let url=URL(string:address.trimmingCharacters(in:.whitespacesAndNewlines)), LocalTasks.valid(url) else {message="请填写名称和有效的 HTTPS 地址。";return}
                    guard !jobs.subscriptions.contains(where:{$0.url==url}) else {message="已订阅此地址。";return}
                    guard !SourceReach.isUnreadable(url) else {message=SourceReach.refusal;return}
                    guard let domain=(kind=="信息" || format != "rss") ? "" : SubscriptionDesk.mediaHost(host) else {message="请检查托管域名。";return}
                    jobs.subscriptions.insert(.init(title:title,kind:kind,url:url,mediaHost:domain,format:format,legacyGroup:kind=="信息" ? SubscriptionDesk.normalizedGroup(group):nil),at:0)
                    added();dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(26).frame(width:440)
    }
}

private struct SubscriptionActions:View {
    let workspace:Workspace
    let library:LocalLibrary
    @Bindable var jobs:LibraryJobs
    let history:Bool
    let importAction:()->Void
    @Environment(\.dismiss) private var dismiss
    @State private var showModels=false
    @State private var background=false
    @State private var changing=false
    @State private var error=""
    var body:some View {
        VStack(alignment:.leading,spacing:20) {
            HStack {
                Text(history ? "任务记录":"更新设置").font(.title2.bold())
                Spacer()
                Button("完成"){dismiss()}.keyboardShortcut(.cancelAction)
            }
            Divider()
            if history {
                if jobs.log.isEmpty { Text("暂无更新记录").foregroundStyle(Theme.muted) }
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        ForEach(jobs.log.indices,id:\.self){Text(jobs.log[$0]).textSelection(.enabled)}
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:285)
            } else {
                Button("导入 Spark 1.0 订阅清单…",action:importAction)
                Toggle("退出后每小时检查到期来源",isOn:Binding(get:{background},set:{ enabled in
                    background=enabled
                    changing=true
                    Task {
                        defer {changing=false}
                        do {try await BackgroundRefresh.configure(enabled,library:library.location)}
                        catch {
                            background=BackgroundRefresh.target(.standard)==library.location
                            self.error=error.localizedDescription
                        }
                    }
                })).disabled(changing).onAppear{background=BackgroundRefresh.target(.standard)==library.location}
                Text("默认仅发现并保留待选。未获后台权限时仅在应用运行期间检查。启用后将替换原先的后台资料库。").font(.callout).foregroundStyle(Theme.muted)
                if background && !changing && BackgroundRefresh.job.status != .enabled {
                    Button("在系统设置中允许后台项目"){SMAppService.openSystemSettingsLoginItems()}
                }
                Divider()
                HStack {
                    Text("节目整理")
                    Text(jobs.episodeTarget.description).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("模型设置…"){ showModels=true }
                }
                .sheet(isPresented:$showModels) {
                    VStack {
                        Form { ModelPanel(jobs:jobs) }.formStyle(.grouped)
                        Button("完成"){ showModels=false }.keyboardShortcut(.cancelAction)
                    }.padding().frame(width:560,height:630)
                }
                Picker("发言人",selection:$jobs.speakerMode) {
                    ForEach(SpeakerMode.allCases,id:\.self) { Text($0.rawValue) }
                }.secondaryPicker().disabled(jobs.busy)
                if jobs.speakerMode != .plain {
                    Text(jobs.speakerMode == .channels ? "只适合每人各占一个独立声道的录音。":"需预装 pyannote 与离线模型，不自动下载。")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                Button("转写音视频…"){
                    let panel=NSOpenPanel()
                    panel.allowedContentTypes=Transcription.pickable
                    if panel.runModal() == .OK,let file=panel.url {jobs.run([],workspace:workspace,media:file);dismiss()}
                }.disabled(jobs.busy)
                Toggle("更新时自动转写其他音视频（跳过 YouTube 和已有文字稿）",isOn:$jobs.autoTranscribe).disabled(jobs.busy)
                Text("已有稿件可用「转写音视频」手动补做分角色稿。音频下载每源上限 250 MB，单集上限 120 MB。").font(.callout).foregroundStyle(Theme.muted)
                if !error.isEmpty {Text(error).foregroundStyle(.red)}
            }
        }.padding(26).frame(width:480).background(Theme.paper)
    }
}

struct BatchControls:View {
    let jobs:LibraryJobs
    @State private var cancelling=false
    var body:some View {
        HStack {
            if jobs.checkingBatch {
                Text("\(jobs.completed)/\(jobs.total)").monospacedDigit().font(.caption)
                Button(jobs.checksPaused ? "继续":"暂停"){jobs.checksPaused.toggle()}
                    .help("当前来源完成后暂停")
            }
            Button("停止"){cancelling=true}
        }.buttonStyle(.plain).padding(6).background(Theme.sidebar,in:.rect(cornerRadius:6))
        .confirmationDialog("停止本次任务？已完成的结果会保留。",isPresented:$cancelling,titleVisibility:.visible) {
            Button("停止任务",role:.destructive){jobs.task?.cancel()}
        }
    }
}
