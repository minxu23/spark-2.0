import SwiftUI

/// Credentials and permission-scoped results are confined to this window's workspace.
struct ServicePanel: View {
    @Bindable var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    var initialTab = "连接"
    var initialVideo = ""
    @State private var tab = "连接"
    @State private var recipient = ""
    @State private var stale = false
    @State private var confirmShare = false
    @State private var address = ""
    @State private var token = ""
    @State private var issued = ""
    @State private var method = "访问令牌"
    @State private var selected = ""
    @State private var message = ""
    @State private var busy = false
    @State private var task: Task<Void,Never>?
    @State private var query = ""
    @State private var local = [Article]()
    @State private var hits = [Hit]()
    @State private var detail: Hit?
    @State private var video = ""
    @State private var audio = false
    @State private var preview: ServiceConnection.Preview?
    @State private var request = ""
    @State private var jobs = [ServiceConnection.Job]()
    @State private var result: ServiceConnection.Job?
    @State private var publishing: Article?
    @State private var checkGeneration = UUID()
    @State private var draft = ""
    @State private var editKey = ""
    @State private var editRequest = ""

    struct Hit: Identifiable {
        let link: ServiceLink
        let doc: ServiceConnection.Document
        var id: String { link.id + "/" + doc.id }
    }
    private var current: ServiceLink? { workspace.services.first { $0.id == selected } }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("资料与服务").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("", selection:$tab) {
                ForEach(["连接","统一搜索","远端任务","成员与设备"],id:\.self) { Text($0) }
            }.labelsHidden().pickerStyle(.segmented).disabled(busy)
            Group {
                switch tab {
                case "连接": connections
                case "统一搜索": search
                case "成员与设备":
                    destination
                    if let link = current { ServiceMembers(link:link).id(link.id) }
                default: tasks
                }
            }.disabled(busy).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            Text(message).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding(24).frame(width:680,height:504).background(Theme.paper)
        .onAppear { selected = workspace.services.first?.id ?? ""; tab = initialTab; video = initialVideo }
        .onDisappear { task?.cancel(); token = "" }
        .onChange(of:tab) { clear(); message = ""; issued = ""; token = "" }
        .task(id:checkGeneration) {
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(5)) } catch { return }
                if busy {continue}
                if tab == "统一搜索" && detail == nil && publishing == nil && !hits.isEmpty {
                    // Only recheck matched IDs. Do not resend the query in the background.
                    for link in workspace.services where hits.contains(where:{$0.link.id == link.id}) {
                        do {
                            let valid = try await link.api.visibleVersions(hits.filter{$0.link.id == link.id}.map{$0.doc.id})
                            guard !Task.isCancelled else {return}
                            if busy { continue }
                            hits.removeAll { $0.link.id == link.id && valid[$0.doc.id] != $0.doc.rev }
                        } catch {
                            if !Task.isCancelled { hits.removeAll { $0.link.id == link.id } }
                        }
                    }
                } else if tab == "远端任务", let link=current, result != nil || !jobs.isEmpty {
                    do {
                        _ = try await link.api.capabilities()
                    } catch {
                        if !Task.isCancelled { jobs = []; result = nil; message = "任务授权无法核实。" }
                    }
                }
            }
        }
        .onChange(of:selected) { preview = nil; jobs = []; result = nil; detail = nil }
        .onChange(of:query) { hits = []; local = []; detail = nil }
        .onChange(of:video) { preview = nil }
        .onChange(of:audio) { preview = nil }
        .confirmationDialog("共享原始正文与附件？",isPresented:$confirmShare) {
            if let hit = detail {
                Button("确认共享") { share(hit,scope:recipient.isEmpty ? "team":"member") }
                Button("取消",role:.cancel) {}
            }
        } message: { Text(recipient.isEmpty ? "所有当前及以后加入的团队成员都可阅读。" : "授权给 "+recipient+"，一小时后失效。") }
        .task(id:detail?.id) {
            while let hit = detail, !Task.isCancelled {
                do {
                    try await Task.sleep(for:.seconds(5))
                    if busy {continue}
                    let latest = try await hit.link.api.visibleVersions([hit.doc.id])
                    guard !Task.isCancelled else {return}
                    if latest[hit.doc.id] != hit.doc.rev {
                        if hit.doc.owner == hit.link.info.member && draft != hit.doc.body {
                            stale = true; message = "版本已变化。请复制草稿后再返回。"
                        } else { clear(); message = "版本已变化，请重新搜索。" }
                        return
                    }
                } catch {
                    guard !Task.isCancelled else {return}
                    if error is URLError && hit.doc.owner == hit.link.info.member && draft != hit.doc.body {
                        hits = []; message = "连接中断，已保留当前草稿。恢复后可重试。"
                        continue
                    }
                    clear(); message = "当前授权无法核实，已关闭正文。"
                    return
                }
            }
        }
    }

    private func clear() {
        checkGeneration = UUID()
        detail = nil; local = []; hits = []; jobs = []; result = nil
        publishing = nil; draft = ""; preview = nil; recipient = ""; stale = false
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else {return}
        message = ""; busy = true
        task = Task { @MainActor in
            defer { busy = false; task = nil }
            do { try await action() }
            catch {
                if let failure = error as? ServiceConnection.Failure, failure.code == 409 {
                    message = failure.localizedDescription
                } else if error is URLError {
                    hits = []; jobs = []; result = nil
                    if detail?.doc.owner != detail?.link.info.member { detail = nil }
                    message = "连接中断。提交结果未确认，可用原请求重试。"
                } else {
                    clear()
                    message = error.localizedDescription
                }
            }
        }
    }

    private var connections: some View {
        VStack(alignment:.leading,spacing:12) {
            Label("本机资料库",systemImage:"internaldrive").font(.headline)
            ForEach(workspace.services) { link in
                HStack {
                    Label(link.label,systemImage:"network")
                    Spacer()
                    Button("断开") {
                        workspace.services.removeAll { $0.id == link.id }
                        selected = workspace.services.first?.id ?? ""
                        clear()
                    }
                }
            }
            Divider()
            if !issued.isEmpty {
                Text("请安全保存你的个人访问令牌，仅显示一次。")
                HStack {
                    Text(verbatim:issued).textSelection(.enabled)
                    Button("隐藏") {issued=""}
                }
            }
            Text("连接 Spark Team 或 Spark Cloud").font(.headline)
            TextField("HTTPS 服务地址",text:$address)
            Picker("凭据",selection:$method) {
                Text("访问令牌").tag("访问令牌")
                Text("设备配对码").tag("设备配对码")
                Text("邀请凭据").tag("邀请凭据")
            }.pickerStyle(.segmented).labelsHidden()
            SecureField(method,text:$token)
            Text("凭据仅在本次会话中使用。连接后不会自动上传本机资料。").foregroundStyle(.secondary)
            Button("连接") {
                run {
                    var api = try ServiceConnection(address:address,token:token)
                    token = ""
                    if method == "邀请凭据" {
                        let key:ServiceConnection.Credential = try await api.call("join")
                        api = try ServiceConnection(address:address,token:key.token)
                        issued = key.token
                    } else if method == "设备配对码" {
                        let key:ServiceConnection.Credential = try await api.call("redeem",["label":"Mac"])
                        api = try ServiceConnection(address:address,token:key.token)
                    }
                    let info = try await api.capabilities()
                    let link = ServiceLink(api:api,info:info)
                    guard !workspace.services.contains(where:{$0.id == link.id}) else {
                        message = "该空间已连接。切换账号请先断开。"; return
                    }
                    workspace.services.append(link)
                    selected = link.id
                    address = ""
                    message = "已连接 " + link.label
                }
            }.disabled(address.isEmpty || token.isEmpty)
        }.textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private var destination: some View {
        if workspace.services.isEmpty {Text("请先连接服务。").foregroundStyle(.secondary)}
        else {
            Picker("执行位置",selection:$selected) {
                ForEach(workspace.services) { link in Text(link.label).tag(link.id) }
            }
        }
    }

    @ViewBuilder private var search: some View {
        if let hit = detail {
            HStack {
                Button("返回") { detail = nil; draft = "" }
                Text(hit.link.label).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if hit.doc.owner == hit.link.info.member {
                    Button("同步到本机") { pull(hit) }.disabled(stale || draft != hit.doc.body)
                    Button("保存到原空间") {
                        run {
                            let key = LibraryWriter.hash(draft)
                            if editKey != key { editRequest = UUID().uuidString; editKey = key }
                            _ = try await hit.link.api.save(id:hit.doc.id,base:hit.doc.rev,title:hit.doc.title,body:draft,request:editRequest)
                            clear(); message = "已保存为私人版本。"
                        }
                    }.disabled(stale || draft == hit.doc.body || draft.isEmpty)
                }
            }
            Text(verbatim:hit.doc.title).font(.headline)
            Text(hit.doc.owner == hit.link.info.member ? "我的正文 · 可编辑" : "分享者 " + hit.doc.owner + " · 仅阅读").foregroundStyle(.secondary)
            if hit.doc.owner == hit.link.info.member {
                Text("编辑后仅自己可见，原共享授权将失效。").foregroundStyle(.secondary)
                TextEditor(text:$draft)
                if !hit.link.info.paired {
                    HStack {
                        TextField(hit.link.info.service == "team" ? "成员编号，留空共享给整个团队" : "成员编号",text:$recipient)
                        Button("共享…") { confirmShare = true }
                            .disabled(hit.link.info.service != "team" && recipient.isEmpty)
                        Button("转为私有") { share(hit,scope:"private") }
                    }.disabled(stale || draft != hit.doc.body)
                }
            } else {
                ScrollView { Text(verbatim:hit.doc.body ?? "").textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
            }
        } else if let article = publishing {
            destination
            Text("发送下方标题与正文。已同步的内容会更新远端版本，并转为私有。").foregroundStyle(.secondary)
            Text(article.title).font(.headline)
            ScrollView { Text(verbatim:article.sections.joined(separator:"\n\n")).textSelection(.enabled) }
            HStack {
                Button("返回") { publishing = nil }
                if let link = current {
                    Button("确认发送至 " + link.name) {
                        run {
                            guard let library = workspace.local else {throw LibraryIssue.unavailable}
                            _ = try await ServiceSync(link:link,library:library,book:workspace.receipts).send(article)
                            clear(); message = "私人副本已保存。"
                        }
                    }.disabled(link.info.role == "guest")
                }
            }
        } else {
            HStack {
                TextField("搜索本机和已连接的空间",text:$query).textFieldStyle(.roundedBorder)
                Button("搜索") { find() }.keyboardShortcut(.defaultAction)
            }
            Text("点击搜索会把查询词发送到所有已连接的空间。").foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:12) {
                    ForEach(hits) { hit in
                        Button {
                            run {
                                let doc = try await hit.link.api.read(hit.doc.id)
                                hits = []; detail = Hit(link:hit.link,doc:doc)
                                editKey = ""; draft = doc.body ?? ""; stale = false; recipient = ""
                            }
                        } label: { Text(hit.link.name + "　" + hit.doc.title) }.buttonStyle(.plain)
                    }
                    ForEach(local) { article in
                        HStack {
                            Button("本机　" + article.title) { dismiss(); workspace.open(article) }.buttonStyle(.plain)
                            Spacer()
                            if current != nil && !article.sections.isEmpty {
                                Button("发送副本…") { publishing = article }
                            }
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }

    private func pull(_ hit:Hit) {
        run {
            guard let library = workspace.local, let jobs = workspace.jobs,
                  jobs.accepts(library.location) else {throw LibraryIssue.unavailable}
            let doc = try await hit.link.api.read(hit.doc.id)
            guard doc.rev == hit.doc.rev, jobs.accepts(library.location) else {throw LibraryIssue.changed}
            try ServiceSync(link:hit.link,library:library,book:workspace.receipts).accept(doc)
            let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
            guard jobs.service.permits(library.location) else {throw LibraryIssue.changed}
            workspace.reload(fresh)
            message = "已同步到本机随手记的「服务同步」目录。"
        }
    }

    private func share(_ hit: Hit, scope:String) {
        run {
            let _:ServiceConnection.Revision = try await hit.link.api.call("share",["id":hit.doc.id,"rev":hit.doc.rev,"scope":scope,"member":recipient])
            clear()
            message = "共享范围已更新。"
        }
    }

    private func find() {
        run {
            clear()
            local = try await workspace.local?.matching(query) ?? []
            var data = [Hit]()
            var failed = [String]()
            for link in workspace.services {
                do {
                    let items = try await link.api.search(query)
                    data += items.map { Hit(link:link,doc:$0) }
                } catch { failed.append(link.name) }
            }
            try Task.checkCancellation()
            hits = data
            message = failed.isEmpty ? "共 \(local.count+hits.count) 篇" : "无法访问 " + failed.joined(separator:"、")
        }
    }

    @ViewBuilder private var tasks: some View {
        destination
        if let link = current {
            HStack {
                TextField("YouTube 视频编号或链接",text:$video).textFieldStyle(.roundedBorder)
                Toggle("确认无字幕时转写",isOn:$audio)
                Button("预览") {
                    run {
                        guard let id = EpisodeIndex.video(video) else {message = "请检查视频编号。";return}
                        preview = try await link.api.call("preview",["video":id,"allowAudio":audio])
                        guard preview?.video == id, preview?.allowAudio == audio else {
                            preview = nil; throw ServiceConnection.Failure(code:400)
                        }
                        request = link.episodeRequest(video:id,audio:audio)
                    }
                }.disabled(!link.info.episode)
            }
            Text("预览仅发送视频编号和转写选项。不会上传本机音视频。").foregroundStyle(.secondary)
            if let plan = preview {
                Text("私人结果 · 授权额度剩余 \(plan.remaining) 次 · 服务端下载量未知 · 不调用付费模型")
                Button("提交到 " + link.name) {
                    run {
                        let job:ServiceConnection.Job = try await link.api.call("submit",["request":request,"video":plan.video,"allowAudio":plan.allowAudio])
                        result = job; preview = nil; message = "服务已接收任务 " + job.id
                    }
                }.disabled(plan.paidModel || plan.result != "private" || plan.service != link.info.service)
            }
            HStack {
                Button("刷新任务") {
                    run {
                        let page: ServiceConnection.ListPage<ServiceConnection.Job> = try await link.api.call("jobs")
                        jobs = page.items; result = nil
                    }
                }
                if !link.info.episode { Text("当前连接不能提交任务。").foregroundStyle(.secondary) }
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:10) {
                    if let job = result {
                        taskRow(link,job)
                        if job.state == "done" && job.transcript != nil {
                            Button("收录到本机书架") { collect(link,job) }
                        }
                        if let summary = job.summary { Text(verbatim:summary).textSelection(.enabled) }
                        if let body = job.transcript { Text(verbatim:body).textSelection(.enabled) }
                    }
                    ForEach(jobs.filter{$0.id != result?.id}) { job in
                        taskRow(link,job)
                    }
                }
            }
        }
    }

    private func collect(_ link:ServiceLink,_ job:ServiceConnection.Job) {
        run {
            guard let library = workspace.local, let queue = workspace.jobs, queue.accepts(library.location),
                  let video = job.video else {throw LibraryIssue.unavailable}
            let confirmed:ServiceConnection.Job = try await link.api.call("status",["id":job.id])
            guard confirmed.video == video, queue.accepts(library.location) else {throw LibraryIssue.changed}
            let feed = queue.subscriptions.first { queue.results[$0.id]?.contains(where:{$0.video==video}) == true }
            let row = feed.flatMap { queue.results[$0.id]?.first(where:{$0.video==video}) }
            queue.busy = true
            defer { queue.busy = false }
            let next = try await ServiceSync(link:link,library:library,book:workspace.receipts).importEpisode(confirmed,title:row?.title ?? "YouTube "+video,kind:feed?.kind ?? "播客")
            guard queue.service.permits(library.location) else {return}
            workspace.reload(next)
            if let feed, let index = queue.results[feed.id]?.firstIndex(where:{$0.video==video}),
               let path = EpisodeIndex(next).videos[video] {
                queue.results[feed.id]?[index].status = .stored
                queue.results[feed.id]?[index].path = path
                queue.results[feed.id]?[index].error = nil
                queue.updateSummary(feed)
            }
            message = "已收录到本机书架。"
        }
    }

    private func taskRow(_ link:ServiceLink,_ job:ServiceConnection.Job) -> some View {
        ServiceTaskRow(job:job,action:{ command in update(link,job,command) })
    }

    private func update(_ link:ServiceLink,_ job:ServiceConnection.Job,_ command:String) {
        run {
            let latest: ServiceConnection.Job = try await link.api.call(command,["id":job.id])
            result = latest
            jobs.removeAll { $0.id == latest.id }
        }
    }
}

private struct ServiceTaskRow: View {
    let job:ServiceConnection.Job
    let action:(String)->Void
    private var state:String {
        ["queued":"等待中","running":"处理中","cancelling":"正在取消","cancelled":"已取消","failed":"失败","done":"已完成"][job.state] ?? "未知"
    }
    var body: some View {
        HStack {
            Text(job.video ?? String(job.id.prefix(12)))
            Text(job.stage == "collect" ? "获取字幕" : "生成摘要")
            Text(state).foregroundStyle(.secondary)
            if let error = job.error {Text(error).font(.caption)}
            Spacer()
            Button("查看"){action("status")}
            if ["queued","running"].contains(job.state) { Button("取消"){action("cancel")} }
            if ["failed","cancelled"].contains(job.state) { Button("重试"){action("retry")} }
        }
    }
}
