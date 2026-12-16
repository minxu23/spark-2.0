import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

struct LibraryTools:View {
    let workspace:Workspace
    let library:LocalLibrary
    @Bindable var jobs:LibraryJobs
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var draft = ""
    @State private var kind = "随手记"
    @State private var address = ""
    @State private var error = ""
    @State private var saving = false
    @State private var confirming = false
    @State private var file = ""
    @State private var originals:[String:String] = [:]
    @State private var edits:[String:String] = [:]
    @State private var capture = ""
    @State private var discard = false
    @State private var background = false
    @State private var feedKind = "信息"
    @State private var feedName = ""
    @State private var feedURL = ""
    @State var tab:String
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text(library.location.folder.lastPathComponent).font(.headline)
                Spacer()
                Button("关闭") {
                    remember()
                    if !capture.isEmpty || edits.contains(where:{ originals[$0.key] != $0.value }) {
                        discard = true
                    } else { dismiss() }
                }.disabled(saving)
                    .confirmationDialog("放弃未保存的内容？",isPresented:$discard) {
                        Button("放弃草稿",role:.destructive) { dismiss() }
                    }
            }
            Picker("工具",selection:$tab) {
                Text("收录").tag("收录")
                if workspace.selected != nil { Text("编辑原文").tag("编辑") }
                Text("订阅与任务").tag("订阅")
            }.pickerStyle(.segmented).labelsHidden().disabled(saving)
            if tab == "订阅" { subscriptions } else {
                if tab == "编辑" {
                    if let item = workspace.selected {
                        Picker("稿件",selection:Binding(get:{file},set:{ new in
                            remember(); file = new; draft = edits[new] ?? originals[new] ?? ""
                        })) {
                            ForEach(item.documents,id:\.path) { Text($0.path).tag($0.path) }
                        }.disabled(saving)
                    }
                    Text("保存将修改原 Markdown，并在同目录保留隐藏的 .spark2-…bak 备份。").foregroundStyle(.secondary)
                } else {
                    HStack {
                        Picker("类型",selection:$kind) {
                            ForEach(["随手记","剪藏","信息","会议","播客","论文","报告"],id:\.self) { Text($0) }
                        }.frame(width:146)
                        TextField("标题",text:$title)
                    }
                    HStack {
                        TextField("原文链接（可选）",text:$address)
                        Button("读取网页") { fetch() }.disabled(saving || address.isEmpty || !draft.isEmpty)
                        Button("导入文稿…") { loadFile() }.disabled(!draft.isEmpty)
                    }
                }
                TextEditor(text:$draft).disabled(saving).font(.system(size:14,design:.monospaced)).padding(8)
                    .background(.background,in:RoundedRectangle(cornerRadius:8))
                HStack {
                    Text("\(draft.count) 字").foregroundStyle(.secondary)
                    Spacer()
                    Button(tab == "编辑" ? "写回原文…" : "保存到资料库") {
                        if tab == "编辑" { confirming = true } else { save() }
                    }.buttonStyle(.borderedProminent).disabled(saving || jobs.busy || draft.isEmpty || (tab != "编辑" && title.isEmpty))
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }.padding(24).frame(width:660,height:540)
            .interactiveDismissDisabled(saving || !draft.isEmpty)
            .onAppear {
                file = workspace.selected?.documents.first?.path ?? ""
                originals = workspace.selected?.originals ?? [:]
                if tab == "编辑" { draft = originals[file] ?? "" }
                if !jobs.report.isEmpty && tab == "收录" {
                    title = "阅读复盘 " + Date().formatted(date:.numeric,time:.shortened)
                    kind = "报告"; draft = jobs.report; jobs.report = ""
                }
            }
            .onChange(of:tab) { old,new in
                if old == "编辑" { edits[file] = draft }
                if old == "收录" { capture = draft }
                draft = new == "编辑" ? (edits[file] ?? originals[file] ?? "") : capture
                error = ""
            }
            .confirmationDialog("写回 \(file)？",isPresented:$confirming) {
                Button("备份并写回") { save() }
            }
    }
    private func remember() {
        if tab == "编辑" { edits[file] = draft }
        if tab == "收录" { capture = draft }
    }
    private func loadFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText,UTType(filenameExtension:"md") ?? .text]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0 <= LocalLibrary.perFile else { throw LibraryIssue.noReadableFiles }
            draft = try String(contentsOf:url,encoding:.utf8)
            title = url.deletingPathExtension().lastPathComponent
        } catch { self.error = error.localizedDescription }
    }
    private func fetch() {
        guard let url = URL(string:address), LocalTasks.valid(url) else { error = "请输入 HTTPS 地址。"; return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let page = try await WebCapture().capture(url)
                draft = page.markdown
                address = page.url.absoluteString
                kind = "剪藏"
                if title.isEmpty { title = page.title }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func save() {
        let edit = tab == "编辑"
        let path = edit ? file : LibraryWriter.path(library,kind:kind,title:title)
        remember()
        let expected = edit ? originals[file] : nil
        guard !edit || expected != nil else { error = "请重新选择稿件。"; return }
        let text = edit ? draft : LibraryWriter.document(title,kind:kind,source:URL(string:address)?.host ?? "本机",body:draft,link:address)
        saving = true
        Task {
            defer { saving = false }
            do {
                try LibraryWriter.write(library.location,path:path,text:text,expected:expected)
                if edit { originals[file] = text; edits[file] = text }
                else { capture = ""; draft = "" }
                let refreshed = try await LocalLibrary.load(LocalLibrary.scan(library.location))
                workspace.reload(refreshed)
                if !capture.isEmpty || edits.contains(where:{ originals[$0.key] != $0.value }) {
                    error = "当前稿件已保存，另有草稿未保存。"
                    return
                }
                if !edit, let item = refreshed.articles.first(where: { $0.originals[path] != nil }) { workspace.open(item) }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private var subscriptions:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Picker("类型",selection:$feedKind) {
                    ForEach(["信息","播客","会议"],id:\.self) { Text($0) }
                }.frame(width:130)
                TextField("订阅名称",text:$feedName)
                TextField("HTTPS RSS 或 Atom 地址",text:$feedURL)
                Button("添加") {
                    guard let url = URL(string:feedURL),LocalTasks.valid(url),!feedName.isEmpty,
                          !jobs.subscriptions.contains(where:{$0.url == url}) else { error = "检查订阅名称、地址或重复项。"; return }
                    jobs.subscriptions.append(.init(title:feedName,kind:feedKind,url:url))
                    feedName = ""; feedURL = ""; error = ""
                }
            }
            Text("更新会将最新 50 条中的新条目写入本机库。开启自动更新后，打开此库期间每小时检查。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("转写音视频…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.audio,.movie]
                    if panel.runModal() == .OK, let file = panel.url { jobs.run([],workspace:workspace,media:file) }
                }
                Toggle("更新时自动转写库内音视频",isOn:$jobs.autoTranscribe)
            }.disabled(jobs.busy)
            Text("转写使用本机 ffmpeg 和 Qwen3-ASR。自动模式会处理库中所有支持的音视频，结果存入「转写」。").font(.caption)
            Toggle("退出后每小时更新此库（替换之前的后台库）", isOn:Binding(get:{ background },set:{ enabled in
                do {
                    try BackgroundRefresh.configure(enabled,library:library.location)
                    background = enabled
                } catch { background = false; self.error = error.localizedDescription }
            })).onAppear { background = BackgroundRefresh.target(.standard) == library.location }
            if background && BackgroundRefresh.service.status != .enabled {
                Button("请在系统设置允许后台项目") { SMAppService.openSystemSettingsLoginItems() }
            }
            List {
                ForEach($jobs.subscriptions) { $feed in
                    HStack {
                        Text(feed.kind).foregroundStyle(.secondary)
                        Text(feed.title).help(feed.url.absoluteString)
                        Spacer()
                        Toggle("自动",isOn:$feed.automatic)
                        Button("更新") { jobs.run([feed],workspace:workspace) }
                        Button("退订") { let id = feed.id; jobs.subscriptions.removeAll { $0.id == id } }.help("保留已收录文件")
                    }
                }
            }.disabled(jobs.busy)
            HStack {
                Button("全部更新") { jobs.run(jobs.subscriptions,workspace:workspace) }.disabled(jobs.busy)
                if jobs.busy { ProgressView().controlSize(.small); Button("停止") { jobs.task?.cancel() } }
            }
            ScrollView {
                VStack(alignment:.leading) {
                    ForEach(jobs.log.indices,id:\.self) { Text(jobs.log[$0]).font(.callout) }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:110)
        }
    }
}
