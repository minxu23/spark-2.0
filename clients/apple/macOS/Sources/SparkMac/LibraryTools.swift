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
    @State private var editTarget:Article?
    @State private var conflictFile: String?
    @State private var confirming = false
    @State private var file = ""
    @State private var originals:[String:String] = [:]
    @State private var edits:[String:String] = [:]
    @State private var capture = ""
    @State private var discard = false
    @State private var video:OfflineCapture.Asset?
    @State private var pdf:OfflineCapture.Asset?
    @State private var keepImages=false
    @State private var reportState="草稿"
    @State private var reportType="阅读复盘"
    @State var tab:String
    private var hasDrafts:Bool { !capture.isEmpty || edits.contains(where:{ originals[$0.key] != $0.value }) }
    @State private var comparing=false
    @State private var disk=""
    private var comparison:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("核对版本").font(.title2.bold())
                Spacer()
                Button("返回编辑"){ comparing=false }.keyboardShortcut(.cancelAction)
            }
            HStack(alignment:.top) {
                version("原文", originals[file] ?? "")
                version("磁盘新版",disk)
                version("本机草稿",draft)
            }
            if let item=editTarget,let part=item.documents.firstIndex(where:{$0.path==file}) {
                let marks=workspace.extracts(item).filter{$0.part==part}
                Text("原文划线与批注 · \(marks.count) 处").font(.headline)
                ScrollView {
                    ForEach(marks.indices,id:\.self) { i in
                        let mark=marks[i]
                        let found = !mark.text.isEmpty && disk.ranges(of:mark.text).count == 1
                        Text((found ? "新版含唯一匹配　":"未定位　")+mark.text+"　"+mark.comment)
                            .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                    }
                }.frame(height:98)
            }
        }.padding(24).frame(width:810,height:580).background(Theme.paper)
    }
    private func version(_ heading:String,_ body:String)->some View {
        VStack(alignment:.leading) {
            Text(heading).font(.headline)
            ScrollView { Text(body).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
        }.frame(maxWidth:.infinity)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            if tab == "订阅" {
                SubscriptionDesk(workspace:workspace,library:library,jobs:jobs,onClose:{
                    if hasDrafts {tab="收录"} else {dismiss()}
                })
            } else {
            HStack {
                Text(library.location.folder.lastPathComponent).font(.headline)
                Spacer()
                Button("关闭") {
                    remember()
                    if hasDrafts {
                        discard = true
                    } else { dismiss() }
                }.disabled(saving)
                    .confirmationDialog("放弃未保存的内容？",isPresented:$discard) {
                        Button("放弃草稿",role:.destructive) { dismiss() }
                    }
            }
            Picker("工具",selection:$tab) {
                Text("收录").tag("收录")
                if editTarget != nil || jobs.reportTarget != nil || workspace.selected != nil { Text("编辑原文").tag("编辑") }
                Text("订阅与任务").tag("订阅")
            }.pickerStyle(.segmented).labelsHidden().disabled(saving)
                if tab == "编辑" {
                    if let item = editTarget {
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
                        }.frame(width:146).disabled(saving || pdf != nil || video != nil)
                        TextField("标题",text:$title).disabled(saving)
                    }
                    if kind=="报告" {
                        Picker("报告类型",selection:$reportType) { ForEach(["阅读复盘","专题研究","周期复盘"],id:\.self){Text($0)} }
                        Picker("状态",selection:$reportState) { Text("草稿").tag("草稿"); Text("已完成").tag("已完成") }.pickerStyle(.segmented)
                    }
                    HStack {
                        TextField("原文链接（可选）",text:$address).disabled(saving || video != nil || pdf != nil)
                        Button("读取网页") { fetch() }.disabled(saving || address.isEmpty || !draft.isEmpty || video != nil || pdf != nil)
                        Button("导入文稿…") { loadFile() }.disabled(saving || !draft.isEmpty || video != nil || pdf != nil)
                    }
                }
                if tab=="收录" {
                    HStack {
                        Toggle("保存同站图片",isOn:$keepImages)
                        Button("下载论文 PDF"){ fetchAttachment(false) }
                        Menu("已授权的 YouTube 内容") {
                            Button("读取字幕"){fetchAttachment(true)}
                            Button("保存视频和可用字幕（最多 120 MiB）"){fetchAttachment(true,includeVideo:true)}
                        }
                    }.disabled(saving || address.isEmpty || !draft.isEmpty || video != nil || pdf != nil)
                    if video != nil { Button("移除视频附件"){video=nil} }
                    if pdf != nil { Text("已附 PDF 原件").font(.caption); Button("移除附件"){pdf=nil} }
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
            if conflictFile == file && tab == "编辑" {
                HStack {
                Button("核对版本与批注") {
                    do { disk=try LibraryWriter.latest(library.location,path:file); comparing=true }
                    catch {self.error=error.localizedDescription}
                }.sheet(isPresented:$comparing){comparison}
                Button("另存草稿，稍后处理") {
                    do {
                        let path=try LibraryWriter.saveConflict(library.location,path:file,draft:draft)
                        jobs.log.insert("待核对 · "+path,at:0)
                        jobs.saveStatus()
                        conflictFile=nil
                        error="草稿已另存至 "+path+"。请关闭后刷新书架。"
                        edits[file]=originals[file]
                        draft=originals[file] ?? ""
                    } catch { self.error=error.localizedDescription }
                }.disabled(saving)
                }
            }
        }.padding(tab=="订阅" ? 0:24)
            .frame(width:tab=="订阅" ? min(850,max(640,(NSScreen.main?.visibleFrame.width ?? 1024)-140)):660,
                   height:tab=="订阅" ? min(640,max(450,(NSScreen.main?.visibleFrame.height ?? 800)-115)):540)
            .background(Theme.paper)
            .interactiveDismissDisabled(saving || !draft.isEmpty)
            .onAppear {
                let target = jobs.reportTarget ?? workspace.selected
                editTarget=target
                file = target?.documents.first?.path ?? ""
                originals = target?.originals ?? [:]
                if tab == "编辑" {
                    draft = originals[file] ?? ""
                    if jobs.reportTarget != nil {
                        draft += "\n\n---\n\n"+jobs.report
                        jobs.report=""
                        jobs.reportTarget=nil
                    }
                }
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
    private func fetchAttachment(_ subtitle:Bool,includeVideo:Bool=false) {
        guard draft.isEmpty, let url=URL(string:address),LocalTasks.valid(url) else {error="请先保存草稿，并输入 HTTPS 原文地址。";return}
        saving=true; error=""
        Task {
            defer {saving=false}
            do {
                if subtitle {
                    if includeVideo {
                        let clip=try await OfflineCapture.video(url)
                        do {draft=EpisodeNotes(try await OfflineCapture.subtitles(url)).markdown}
                        catch {
                            try Task.checkCancellation()
                            draft="视频已保存到草稿，"+error.localizedDescription
                        }
                        video=clip
                    } else {draft=EpisodeNotes(try await OfflineCapture.subtitles(url)).markdown}
                    kind="会议"
                } else {
                    let asset=try await OfflineCapture.download(url,type:"application/pdf",limit:50000000)
                    let result=try await Task.detached { try OfflineCapture.paper(asset) }.value
                    pdf=asset; draft=result.1; kind="论文"
                    if title.isEmpty { title=result.0 }
                }
                if title.isEmpty {title=url.deletingPathExtension().lastPathComponent}
            } catch {self.error=error.localizedDescription}
        }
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
        var text = edit ? draft : LibraryWriter.document(title,kind:kind,source:URL(string:address)?.host ?? "本机",body:draft,link:address)
        if !edit && kind=="报告" {
            text="---\nstatus: \(reportState)\nreport_type: \(reportType)\n"+text.dropFirst(4)
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                if !edit,let video {
                    try OfflineCapture.store(video,at:path,library:library)
                    text="---\nspark_youtube: true\nvideo_file: \(video.name)\n"+text.dropFirst(4)+"\n\n[播放视频](<\(video.name)>)\n"
                }
                if !edit,let pdf {
                    try OfflineCapture.store(pdf,at:path,library:library)
                    text="---\npdf: \(pdf.name)\n"+text.dropFirst(4)
                }
                if !edit, keepImages, let url=URL(string:address) {
                    text=try await OfflineCapture.images(in:text,origin:url,path:path,library:library)
                }
                try Task.checkCancellation()
                try LibraryWriter.write(library.location,path:path,text:text,expected:expected)
                if edit { originals[file] = text; edits[file] = text }
                else { capture = ""; draft = ""; pdf=nil; video=nil }
                let refreshed = try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
                workspace.reload(refreshed,editedPath:edit ? path:nil)
                if hasDrafts {
                    error = "当前稿件已保存，另有草稿未保存。"
                    return
                }
                if !edit, let item = refreshed.articles.first(where: { $0.originals[path] != nil }) { workspace.open(item) }
                dismiss()
            } catch let conflict as LibraryWriter.Conflict {
                conflictFile=path
                error=conflict.localizedDescription
            } catch { self.error = error.localizedDescription }
        }
    }

}
