import SparkCore
import SparkMobile
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

extension EnvironmentValues {
    @Entry var libraryToolsHostWidth: CGFloat?
}

struct LibraryTools:View {
    private struct ConflictDisk: Identifiable {
        let id = UUID()
        let read: Result<String, Error>
    }

    struct Drafts {
        struct Capture: Codable {
            var title = ""
            var address = ""
            var sourceNames: [String: String] = [:]
            var body = ""
            var kind = "随手记"
            var reportState = "草稿"
            var reportType = "阅读复盘"
            var video:OfflineCapture.Asset?
            var pdf:OfflineCapture.Asset?
            /// What the page at `publishedAddress` says about its date.
            var published:String?
            var publishedAddress:String?

            var publishedDate: String { publishedAddress == address ? published ?? "" : "" }

            private enum CodingKeys: String, CodingKey { case title, address, sourceNames, body, kind, reportState, reportType, published, publishedAddress }

            var isEmpty: Bool {
                title.isEmpty && address.isEmpty && body.isEmpty && !hasAttachment && sourceNames.values.allSatisfy(\.isEmpty)
            }
            func says(_ other: Capture) -> Bool {
                title == other.title && address == other.address && body == other.body && kind == other.kind && !hasAttachment && !other.hasAttachment
            }

            /// The title, or the first line of the text.
            var name: String {
                let given = title.trimmingCharacters(in: .whitespacesAndNewlines)
                return given.isEmpty ? DefaultTitle.note(body) : given
            }

            var hasAttachment:Bool { video != nil || pdf != nil }

            func source(for kind: String) -> String {
                let name = sourceNames[kind]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return name.isEmpty ? (URL(string: address)?.host ?? "") : name
            }

            mutating func applyPage(_ page: WebCapture.Page) {
                body = page.markdown
                if SitePages.articleURL(page.url) != nil || SitePages.isPost(page.url), !page.author.isEmpty, sourceNames[kind, default: ""].isEmpty {
                    sourceNames[kind] = page.author
                }
                address = page.url.absoluteString
                (published, publishedAddress) = (page.published, address)
                if title.isEmpty { title = page.title.isEmpty ? (DefaultTitle.link(address) ?? "") : page.title }
            }
            mutating func applyArchivePage(_ found: WebCapture.ArchivePage) {
                applyPage(found.page)
                if found.isPaper {
                    kind = "论文"
                    pdf = found.pdf
                }
            }

        }

        var capture = Capture()
        var originals:[String:String] = [:]
        var edits:[String:String] = [:]

        var hasEdits: Bool { edits.contains { originals[$0.key] != $0.value } }
        var hasChanges: Bool { !capture.isEmpty || hasEdits }

        func subscriptionReturn(to previousTab:String)->String? {
            hasChanges ? previousTab : nil
        }
    }

    let workspace:Workspace
    let library:LocalLibrary
    @Bindable var jobs:LibraryJobs
    @Environment(\.dismiss) private var dismiss
    @Environment(\.libraryToolsHostWidth) private var hostWidth
    @Environment(\.sparkReconnectOriginal) private var reconnectOriginal
    @State private var drafts = Drafts()
    /// The manuscript chosen in 导入文稿.
    @State private var imported: Drafts.Capture?
    @State private var importedFrom = ""
    /// The note as it was when the window opened.
    @State private var opened = Drafts.Capture()
    /// The kept note that a report from 复盘 displaced in the editor.
    @State private var displaced: Drafts.Capture?
    @State private var more = false
    @State private var error = ""
    @State private var savedCopy = ""
    @State private var savedForLater = ""
    @State private var saving = false
    @State private var editTarget:Article?
    @State private var conflictFile: String?
    @State private var confirming = false
    @State private var file = ""
    @State private var signIn = false
    @State private var bodyPage:WebCapture.Page?
    @State private var reviewingBody=false
    @State private var discard = false
    @State private var keepImages=false
    @State var tab:String
    /// The pane that 订阅 was opened from in this window.
    @State private var previousTab: String?
    @State private var conflictDisk: ConflictDisk?
    @State private var comparisonError = ""
    private var subscriptionWidth: CGFloat {
        if let hostWidth { return min(850, hostWidth - 32) }
        return min(850, max(640, (NSScreen.main?.visibleFrame.width ?? 1024) - 140))
    }

    private var canWrite: Bool {
        workspace.local?.location == library.location && jobs.service.permits(library.location)
    }
    private var draftBinding:Binding<String> {
        guard tab == "编辑" else { return note.body }
        let path = file
        return Binding(get:{drafts.edits[path] ?? drafts.originals[path] ?? ""},
                       set:{drafts.edits[path] = $0})
    }
    static let panes = ["网页链接", "随手记", "导入文稿", "添加订阅"]
    private var pane: String { Self.panes.contains(tab) ? tab : "网页链接" }
    /// What 随手记 or 导入文稿 holds.
    private var note: Binding<Drafts.Capture> {
        guard pane == "导入文稿" else { return $drafts.capture }
        return Binding(get: { imported ?? .init() }, set: { imported = $0 })
    }
    private var draft:String {
        get { draftBinding.wrappedValue }
        nonmutating set { draftBinding.wrappedValue = newValue }
    }
    private func comparison(_ snapshot: ConflictDisk) -> some View {
        let marks = editTarget.flatMap { item in
            item.documents.firstIndex(where: { $0.path == file }).map { part in
                workspace.extracts(item).filter { $0.part == part }
            }
        } ?? []
        return LibraryConflictComparison(
            title: editTarget?.title ?? file,
            original: drafts.originals[file] ?? "",
            disk: snapshot.read,
            draft: draft,
            marks: marks,
            canSave: canWrite && !saving,
            error: comparisonError,
            later: { conflictDisk = nil },
            keepBoth: { keepConflictCopy() }
        )
    }

    private func keepConflictCopy() {
        do {
            guard canWrite else { throw LibraryIssue.changed }
            let path = try LibraryWriter.saveConflict(library.location, path: file, draft: draft)
            jobs.log.insert("待核对 · " + path, at: 0)
            jobs.saveStatus()
            conflictFile = nil
            drafts.edits.removeValue(forKey: file)
            error = ""
            savedCopy = path
            conflictDisk = nil
        } catch {
            comparisonError = error.localizedDescription
        }
    }

    private var articleBody:ArticleBody? {
        editTarget.flatMap {ArticleBody(article:$0,path:file)}
    }
    private func bodyReview(_ page:WebCapture.Page)->some View {
        VStack(alignment:.leading,spacing:12) {
            Text("核对网页正文").font(.title2.bold())
            if !page.title.isEmpty {Text(page.title).font(.headline)}
            Text(page.url.absoluteString).foregroundStyle(.secondary).textSelection(.enabled)
            ScrollView {
                Text(verbatim:page.markdown).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }
            HStack {
                Button("返回编辑"){reviewingBody=false}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("追加到草稿") {
                    do {
                        guard let articleBody else {throw LibraryIssue.changed}
                        draft = try articleBody.appending(page,to:draft)
                        error = ""
                    } catch {self.error=error.localizedDescription}
                    reviewingBody=false
                }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width:620,height:460).background(Theme.paper)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            if let reconnectOriginal {
                HStack {
                    Text("资料库访问已暂停，草稿仍在此窗口。").foregroundStyle(Theme.muted)
                    Spacer()
                    Button("重新选择原文件夹…", action: reconnectOriginal.perform)
                }.padding(tab == "订阅" ? 12 : 0)
            }
            if tab == "订阅" {
                SubscriptionDesk(workspace:workspace,library:library,jobs:jobs,onClose:{
                    if let previousTab, drafts.subscriptionReturn(to: previousTab) != nil || previousTab != "编辑" { tab = previousTab }
                    else { dismiss() }
                })
            } else {
                header
                if tab == "编辑" { editor } else { collector }
            }
            if !savedCopy.isEmpty {
                HStack {
                    Label("草稿已另存", systemImage: "checkmark.circle").fontWeight(.medium)
                    Text(verbatim: savedCopy).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Button("完成") { savedCopy = "" }
                }.foregroundStyle(Theme.muted).help("关闭后刷新书架，原文件保持不变。")
            }
            if !savedForLater.isEmpty {
                Label("已保存到「" + savedForLater + "」，任务结束后出现在书架。", systemImage: "checkmark.circle")
                    .foregroundStyle(Theme.muted).textSelection(.enabled)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if conflictFile == file && tab == "编辑" {
                Button("核对版本与批注") {
                    let snapshot = Result { try LibraryWriter.latest(library.location, path: file) }
                    comparisonError = ""
                    conflictDisk = ConflictDisk(read: snapshot)
                }
                .sheet(item: $conflictDisk) { comparison($0) }
            }
        }.padding(tab=="订阅" ? 0:24)
            .frame(width:tab=="订阅" ? subscriptionWidth:(tab=="编辑" ? 660:600),
                   height:tab=="订阅" ? min(640,max(450,(NSScreen.main?.visibleFrame.height ?? 800)-115)):560)
            .background(Theme.paper)
            .interactiveDismissDisabled(saving || drafts.hasChanges)
            .keepsUnsaved("收录与编辑里没有保存的内容", when: drafts.hasEdits || !drafts.capture.says(opened))
            .onDisappear {
                // A note that was not saved stays as a draft.
                let left = drafts.capture.isEmpty ? displaced : drafts.capture
                jobs.noteDraft = left.flatMap { $0.isEmpty ? nil : $0 }
            }
            .onAppear {
                let target = jobs.reportTarget ?? workspace.selected
                editTarget=target
                file = target?.documents.first?.path ?? ""
                drafts.originals = target?.originals ?? [:]
                drafts.capture = jobs.noteDraft ?? .init()
                if tab == "编辑" && jobs.reportTarget != nil {
                    draft += "\n\n---\n\n"+jobs.report
                    jobs.report=""
                    jobs.reportTarget=nil
                }
                if !jobs.report.isEmpty && tab == "随手记" {
                    if !drafts.capture.isEmpty { displaced = drafts.capture }
                    drafts.capture = .init()
                    drafts.capture.title = jobs.reportTitle.isEmpty ? "阅读复盘 " + (Date().formatted(.iso8601.year().month().day()) + " " + Date().clock) : jobs.reportTitle
                    jobs.reportTitle = ""
                    drafts.capture.kind = "报告"
                    drafts.capture.body = jobs.report
                    jobs.report = ""
                } else { opened = drafts.capture }
                more = !drafts.capture.address.isEmpty || drafts.capture.hasAttachment
            }
            .onChange(of:tab) { error = ""; savedCopy = ""; savedForLater = "" }
            .onChange(of:file) { savedCopy = "" }
            .confirmationDialog("写回 \(file)？",isPresented:$confirming) {
                Button("备份并写回") { save() }
            }
            .sheet(isPresented: $signIn, onDismiss: {
                if bodyPage != nil { reviewingBody = true }
            }) {
                if let original = articleBody?.url {
                    ArticleSignIn(url: original) { page in
                        guard let body = articleBody, body.url == page.url,
                              workspace.local?.location == library.location else { throw LibraryIssue.changed }
                        try body.check(page, before: draft)
                        bodyPage = page
                        error = ""
                    }
                }
            }
            .sheet(isPresented:$reviewingBody,onDismiss:{bodyPage=nil}) {
                if let bodyPage {bodyReview(bodyPage)}
            }
    }
    // MARK: 收录

    private var header: some View {
        HStack {
            Text(tab == "编辑" ? "编辑原文" : "收录").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(library.location.folder.lastPathComponent).font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
                .help(library.location.folder.path)
            Spacer()
            Button {
                // A note stays as a draft. Only words that would be lost ask first.
                if tab == "编辑" ? drafts.hasEdits : displaced != nil && !drafts.capture.isEmpty { discard = true } else { dismiss() }
            } label: { ToolbarIcon(symbol: "xmark").frame(width: 30, height: 30).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("关闭").help("关闭").keyboardShortcut(.cancelAction).disabled(saving)
                .confirmationDialog("放弃未保存的内容？",isPresented:$discard) {
                    Button("放弃草稿",role:.destructive) {
                        if tab == "编辑" { drafts.edits = [:] } else { drafts.capture = .init() }
                        dismiss()
                    }
                    Button("继续编辑",role:.cancel) {}
                }
        }
    }

    @ViewBuilder private var collector: some View {
        PageTabs(names: Self.panes, choice: Binding(get: { pane }, set: { tab = $0 })).padding(.vertical, -12).disabled(saving)
        switch pane {
        case "随手记": noteForm
        case "导入文稿": importForm
        case "添加订阅":
            FeedForm(jobs: jobs, manage: { previousTab = tab; tab = "订阅" }) { dismiss() }
        default:
            CollectLinks(workspace: workspace, jobs: jobs, review: { url, images in
                guard drafts.capture.isEmpty else { error = "随手记里有草稿，请先保存或清空。"; return }
                drafts.capture.kind = "剪藏"
                drafts.capture.address = url.absoluteString
                keepImages = images
                more = true
                tab = "随手记"
                fetch()
            }) { dismiss() }
        }
    }

    private var noteForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    InvestmentLabelled("标题") {
                        TextField("标题", text: $drafts.capture.title, prompt: Text("选填")).textFieldStyle(.roundedBorder).labelsHidden()
                    }
                    InvestmentLabelled("内容") {
                        FormEditor(label: "内容", prompt: "支持 Markdown", text: $drafts.capture.body, height: 190).accessibilityIdentifier("collect.note")
                    }
                    filing(["随手记","剪藏","信息","会议","播客","论文","报告"])
                    MoreSettings(isOpen: $more) { origin.padding(.top, 10) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12)
            }.disabled(saving)
            HStack {
                if !drafts.capture.isEmpty { Button("清空") { drafts.capture = .init() }.buttonStyle(.link).disabled(saving) }
                saver
            }
        }
    }

    private var importForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let imported {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(importedFrom).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                                Text(Int64(imported.body.utf8.count).formatted(.byteCount(style: .file)) + "，约 \(imported.body.count) 字").font(.callout).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Button("移除") { self.imported = nil }.buttonStyle(.link)
                        }
                        InvestmentLabelled("标题") {
                            TextField("标题", text: note.title, prompt: Text("选填")).textFieldStyle(.roundedBorder).labelsHidden()
                        }
                        filing(["随手记","剪藏","信息","会议","播客","论文","报告"])
                        InvestmentLabelled("原文链接") {
                            TextField("原文链接", text: note.address, prompt: Text("选填")).textFieldStyle(.roundedBorder).labelsHidden()
                        }
                        if drafts.capture.isEmpty {
                            Button("修改后再保存") {
                                drafts.capture = imported
                                self.imported = nil
                                tab = "随手记"
                            }.buttonStyle(.link)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12)
                }.disabled(saving)
            } else {
                Button { chooseFile() } label: {
                    VStack(spacing: 6) {
                        Text("选择文件").font(.system(size: 15, weight: .semibold))
                        Text("或把文件拖到这里，支持 Markdown 和 TXT").font(.callout).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity).frame(height: 170)
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.field, style: StrokeStyle(lineWidth: 1, dash: [5, 4])) }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("collect.file")
                Spacer()
            }
            HStack { saver }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !saving, let url = urls.first(where: \.isFileURL) else { return false }
            return load(url)
        }
    }

    /// Where the text goes, with what only some categories ask for.
    @ViewBuilder private func filing(_ kinds: [String]) -> some View {
        let kind = note.wrappedValue.kind
        HStack(alignment: .top, spacing: 14) {
            InvestmentLabelled("分类") {
                Picker("分类", selection: note.kind) { ForEach(kinds, id: \.self) { Text($0) } }
                    .secondaryPicker().labelsHidden().fixedSize().disabled(note.wrappedValue.hasAttachment)
            }
            if ["信息", "播客", "会议"].contains(kind) {
                let label = kind == "会议" ? "会议目录" : (kind == "播客" ? "节目名称" : "来源名称")
                InvestmentLabelled(label) {
                    TextField(label, text: Binding(get: { note.wrappedValue.sourceNames[kind] ?? "" }, set: { note.wrappedValue.sourceNames[kind] = $0 }),
                              prompt: Text(kind == "会议" ? "用 / 分层" : "选填")).textFieldStyle(.roundedBorder).labelsHidden()
                }
            }
        }
        if kind == "报告" {
            HStack(alignment: .top, spacing: 14) {
                InvestmentLabelled("报告类型") {
                    Picker("报告类型", selection: note.reportType) { ForEach(["阅读复盘","专题研究","周期复盘"], id: \.self) { Text($0) } }
                        .secondaryPicker().labelsHidden().fixedSize()
                }
                InvestmentLabelled("状态") {
                    Picker("状态", selection: note.reportState) { Text("草稿").tag("草稿"); Text("已完成").tag("已完成") }
                        .secondaryPicker().pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
        }
    }

    /// The page, paper or programme that a note is about.
    @ViewBuilder private var origin: some View {
        let isFilled = !drafts.capture.body.isEmpty || drafts.capture.hasAttachment
        VStack(alignment: .leading, spacing: 10) {
            InvestmentLabelled("原文链接") {
                TextField("原文链接", text: $drafts.capture.address, prompt: Text("选填")).textFieldStyle(.roundedBorder).labelsHidden()
                    .disabled(drafts.capture.hasAttachment)
            }
            HStack {
                Button("读取网页") { fetch() }
                Button("下载论文 PDF") { fetchAttachment(false) }
                Menu("已授权的 YouTube 内容") {
                    Button("读取字幕"){fetchAttachment(true)}
                    Button("保存视频和可用字幕（最多 120 MiB）"){fetchAttachment(true,includeVideo:true)}
                }.fixedSize()
            }.disabled(drafts.capture.address.isEmpty || isFilled)
            Toggle("保存正文图片", isOn: $keepImages).disabled(drafts.capture.address.isEmpty)
            if drafts.capture.video != nil {
                HStack { Text("已附视频").font(.callout); Button("移除视频附件") { drafts.capture.video = nil }.buttonStyle(.link) }
            }
            if drafts.capture.pdf != nil {
                HStack { Text("已附 PDF 原件").font(.callout); Button("移除附件") { drafts.capture.pdf = nil }.buttonStyle(.link) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var saver: some View {
        let isBlank = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || note.wrappedValue.name.isEmpty
        VStack(alignment: .leading, spacing: 3) {
            if !isBlank {
                let path = captureDestination.path
                Text("保存到  " + path).lineLimit(1).truncationMode(.middle).help(path)
            }
            if jobs.holdsLibrary {
                Text("正在处理其他任务。可以先保存，任务结束后出现在书架。").accessibilityIdentifier("library.tools.waiting")
            }
        }.font(.callout).foregroundStyle(Theme.muted)
        Spacer()
        if saving { ProgressView().controlSize(.small) }
        PageButton("保存到资料库") { save() }.keyboardShortcut(.return, modifiers: .command).disabled(saving || isBlank)
    }

    // MARK: 编辑原文

    @ViewBuilder private var editor: some View {
        if let item = editTarget {
            Picker("稿件",selection:$file) {
                ForEach(item.documents,id:\.path) { Text($0.path).tag($0.path) }
            }.secondaryPicker().disabled(saving)
        }
        if let articleBody {
            HStack {
                Text(articleBody.label(for:draft)).foregroundStyle(.secondary)
                Spacer()
                if let url=articleBody.url, articleBody.canFetch(into:draft) {
                    Button("登录后读取…") { signIn = true }.disabled(saving)
                    Button("补取网页正文…"){fetchBody(articleBody,from:url)}
                        .disabled(saving)
                }
            }
        }
        Text("保存将修改原 Markdown，并在同目录保留隐藏的 .spark2-…bak 备份。").foregroundStyle(.secondary)
        TextEditor(text:draftBinding).id(file)
            .disabled(saving).font(.system(size:14,design:.monospaced)).padding(8)
            .background(.background,in:RoundedRectangle(cornerRadius:8))
        HStack {
            Text("\(draft.count) 字").foregroundStyle(.secondary)
            if jobs.holdsLibrary {
                Text("正在处理其他任务，结束后才能写回。草稿保留在这里。")
                    .font(.callout).foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("library.tools.waiting")
                Button("查看任务") { previousTab = tab; tab = "订阅" }.buttonStyle(.link)
            }
            Spacer()
            PageButton("写回原文…") { confirming = true }
                .disabled(saving || jobs.holdsLibrary || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText,UTType(filenameExtension:"md") ?? .text]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    @discardableResult private func load(_ url: URL) -> Bool {
        error = ""
        do {
            guard ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()) else { throw LibraryWriter.Failure("请选择 Markdown 或 TXT 文件。") }
            guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0 <= LocalLibrary.perFile else { throw LibraryIssue.noReadableFiles }
            var file = Drafts.Capture()
            file.body = try String(contentsOf:url,encoding:.utf8)
            file.title = url.deletingPathExtension().lastPathComponent
            imported = file
            importedFrom = url.lastPathComponent
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    private func fetchAttachment(_ subtitle:Bool,includeVideo:Bool=false) {
        guard draft.isEmpty, let url=URL(string:drafts.capture.address),LocalTasks.valid(url) else {
            error="请先保存草稿，并输入 HTTPS 原文地址。";return
        }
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
                        drafts.capture.video=clip
                    } else {draft=EpisodeNotes(try await OfflineCapture.subtitles(url)).markdown}
                    drafts.capture.kind="会议"
                } else {
                    let asset=try await OfflineCapture.download(url,type:"application/pdf",limit:50000000)
                    let result=try await Task.detached { try OfflineCapture.paper(asset) }.value
                    drafts.capture.pdf=asset; draft=result.1; drafts.capture.kind="论文"
                    if drafts.capture.title.isEmpty { drafts.capture.title=PaperTitle.choose(result.0, text:result.1, url:url) }
                }
                if drafts.capture.title.isEmpty {drafts.capture.title=url.deletingPathExtension().lastPathComponent}
            } catch {self.error=error.localizedDescription}
        }
    }
    private func fetch() {
        var parts = URLComponents(string: drafts.capture.address.trimmingCharacters(in: .whitespacesAndNewlines))
        if parts?.scheme?.lowercased() == "http" { parts?.scheme = "https" }
        guard let url = parts?.url, LocalTasks.valid(url) else { error = "请输入 HTTPS 地址。"; return }
        saving = true; error = ""
        Task {
            defer { saving = false }
            do {
                let found = try await WebCapture().readForArchive(url)
                drafts.capture.applyArchivePage(found)
            } catch { self.error = error.localizedDescription }
        }
    }
    private func fetchBody(_ body:ArticleBody, from url:URL) {
        saving=true; error=""
        Task {
            defer {saving=false}
            do {
                let page = try await WebCapture().read(url)
                guard workspace.local?.location == library.location else {throw LibraryIssue.changed}
                try body.check(page,before:draft)
                bodyPage = page
                reviewingBody = true
            } catch {self.error=error.localizedDescription}
        }
    }
    private var captureDestination: LibraryWriter.ArchiveDestination {
        let capture = note.wrappedValue
        return LibraryWriter.archiveDestination(library, kind: capture.kind, title: capture.name,
                                                source: capture.source(for: capture.kind), reportType: capture.reportType,
                                                date: ["剪藏", "论文"].contains(capture.kind) ? LibraryWriter.contentDay(capture.publishedDate) : Date())
    }

    private func save() {
        guard canWrite else {
            error = "资料库当前无法写入，草稿仍保留在此窗口。请核对原文件夹后再保存。"
            return
        }
        let edit = tab == "编辑"
        let capture = note.wrappedValue, kind = capture.kind, isFile = pane == "导入文稿"
        let destination = captureDestination
        let path = edit ? file : destination.path
        let expected = edit ? drafts.originals[file] : nil
        guard !edit || expected != nil else { error = "请重新选择稿件。"; return }
        let captureSource = capture.source(for: kind)
        var text = edit ? draft : LibraryWriter.document(capture.name,kind:kind,
            source:captureSource.isEmpty ? "本机" : captureSource,body:capture.body,link:capture.address,
            published:capture.publishedDate)
        if !edit && kind=="报告" {
            text="---\nstatus: \(capture.reportState)\nreport_type: \(capture.reportType)\n"+text.dropFirst(4)
        }
        saving = true
        savedForLater = ""
        Task {
            defer { saving = false }
            do {
                guard canWrite, !edit || !jobs.holdsLibrary else { throw LibraryIssue.changed }
                if !edit,let video=capture.video {
                    let link = try OfflineCapture.storeAttachment(video, title:capture.name, at:path, library:library)
                    text="---\nspark_youtube: true\nvideo_file: \(link)\n"+text.dropFirst(4)+"\n\n[播放视频](<\(link)>)\n"
                }
                if !edit,let pdf=capture.pdf {
                    let link = try OfflineCapture.storeAttachment(pdf, title:capture.name, at:path, library:library)
                    text="---\npdf: \(link)\n"+text.dropFirst(4)
                }
                var pictureNotice: String?
                if !edit, !isFile, keepImages, let url=URL(string:capture.address) {
                    let pictures = try await OfflineCapture.images(in:text,origin:url,path:path,library:library)
                    text = pictures.text
                    pictureNotice = pictures.notice
                }
                try Task.checkCancellation()
                guard canWrite, !edit || !jobs.holdsLibrary else { throw LibraryIssue.changed }
                let savedPath: String
                if let expected {
                    try LibraryWriter.write(library.location,path:path,text:text,expected:expected)
                    drafts.originals[path] = LibraryWriter.stored(text, replacing: expected)
                    drafts.edits.removeValue(forKey:path)
                    savedPath = path
                } else {
                    savedPath = try destination.create(text)
                }
                if let pictureNotice {
                    jobs.importSummary = pictureNotice
                    jobs.log.insert(capture.name + " · " + pictureNotice, at: 0)
                }
                if !edit, jobs.holdsLibrary {
                    finishNote(isFile)
                    savedForLater = savedPath
                    workspace.rescanWhenIdle()
                    return
                }
                let refreshed = try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
                if !edit {
                    guard refreshed.articles.contains(where: { $0.originals[savedPath] != nil }) else {
                        error = "已写入「\(savedPath)」，但书架未找到这篇资料。已保留草稿，请先核对文件，避免重复保存。"
                        return
                    }
                    finishNote(isFile)
                }
                workspace.reload(refreshed,editedPath:edit ? savedPath:nil)
                if drafts.hasEdits {
                    error = "当前稿件已保存，另有草稿未保存。"
                    return
                }
                if !edit, let item = refreshed.articles.first(where: { $0.originals[savedPath] != nil }) { workspace.open(item) }
                dismiss()
            } catch let conflict as LibraryWriter.Conflict {
                conflictFile=path
                error=conflict.localizedDescription
            } catch { self.error = error.localizedDescription }
        }
    }

    private func finishNote(_ isFile: Bool) {
        if isFile { imported = nil } else { drafts.capture = .init() }
        opened = drafts.capture
    }
}

extension Workspace {
    var showsEmptyLibrary: Bool {
        isLocal && articles.isEmpty && route.space == .library && route.articleID == nil && route.project == nil &&
            libraryScope == "全部" && shelfQuery.isEmpty && place == "全部" && ownership == "全部"
    }
}

struct PrivacyBackupRequest {
    let active: LibraryLocation
    let backup: LibraryLocation?
    let destination: LibraryLocation

    @MainActor
    func transfer(defaults: UserDefaults) async throws -> (location: LibraryLocation, readingState: Data) {
        let source = backup ?? active
        let target = destination
        guard try LibraryLocation(target.folder) == target else { throw LibraryIssue.changed }
        let state: Data? = backup == nil ? try ReadingJournal.exportState(active, defaults: defaults) : nil
        return try await LibraryBackup.transfer(from: source, to: target.folder, state: state, active: active,
                                                beforePublish: {
            guard try LibraryLocation(target.folder) == target else { throw LibraryIssue.changed }
        })
    }
}

struct PrivacyBackupPanel: View {
    let workspace: Workspace
    let location: LibraryLocation
    private enum Choice { case source, destination }

    @State private var restoring: Bool?
    @State private var picking = false
    @State private var choice = Choice.destination
    @State private var source: LibraryLocation?
    @State private var destination: LibraryLocation?
    @State private var operation: Task<Void, Never>?
    @State private var message = ""

    var body: some View {
        Group { sections }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], onCompletion: selected)
            .onDisappear { operation?.cancel() }
    }

    @ViewBuilder
    private var sections: some View {
        if let restoring {
            confirmation(restoring: restoring)
        } else {
            Section("本机备份") {
                Text("包含资料库的 Markdown、支持的附件、兼容的旧版标签、备注和清单，以及本库的划线、批注与阅读位置。")
                Text("副本未加密。保险箱、废纸篓、搜索缓存、订阅与模型设置和钥匙串凭据均排除。")
                    .foregroundStyle(Theme.muted)
                Button("创建备份…") { begin(restoring: false) }
                    .accessibilityIdentifier("backup.create")
            }
            Section("安全恢复") {
                Text("选择 Spark 备份后，核对清单和校验值，再恢复到当前资料库之外的新文件夹。完成后可手动打开副本。")
                Button("恢复到新目录…") { begin(restoring: true) }
                    .accessibilityIdentifier("backup.restore")
            }
            LibraryPortabilityPanel(workspace: workspace, location: location)
        }
        if !message.isEmpty {
            Section { Text(message).textSelection(.enabled) }
        }
    }

    private func confirmation(restoring: Bool) -> some View {
        Section(restoring ? "确认恢复" : "确认备份") {
            if restoring {
                Text("备份通过校验后，将在所选位置创建新的恢复目录。")
                Button("选择 Spark 备份…") { choose(.source) }.disabled(operation != nil)
                if let source { Text(source.folder.path).textSelection(.enabled) }
            } else {
                LabeledContent("备份来源") { Text(location.folder.path).textSelection(.enabled) }
                Text("将创建未加密的副本。若扫描发现无法读取的项目，创建会停止。")
            }
            Button("选择新副本的存放位置…") { choose(.destination) }
                .disabled(operation != nil || (restoring && source == nil))
            if let destination { Text(destination.folder.path).textSelection(.enabled) }
            HStack {
                if operation != nil { ProgressView().controlSize(.small) }
                Button("取消") {
                    if let operation { operation.cancel() }
                    else { self.restoring = nil; message = "" }
                }
                .accessibilityIdentifier("backup.cancel")
                Button(restoring ? "确认恢复" : "确认创建备份") { start(restoring: restoring) }
                    .buttonStyle(.borderedProminent)
                    .disabled(operation != nil || destination == nil || (restoring && source == nil))
                    .accessibilityIdentifier("backup.confirm")
            }
        }
    }

    private func begin(restoring: Bool) {
        self.restoring = restoring
        source = nil
        destination = nil
        message = ""
    }

    private func choose(_ choice: Choice) {
        self.choice = choice
        picking = true
    }

    private func selected(_ result: Result<URL, Error>) {
        do {
            let folder = try LibraryLocation(result.get())
            switch choice {
            case .source: source = folder
            case .destination: destination = folder
            }
            message = ""
        } catch {
            switch choice {
            case .source: source = nil
            case .destination: destination = nil
            }
            message = error.localizedDescription
        }
    }

    private func start(restoring: Bool) {
        guard operation == nil, let destination, !restoring || source != nil,
              workspace.local?.location == location, let jobs = workspace.jobs,
              restoring ? !jobs.hasServiceWork : jobs.accepts(location),
              let defaults = workspace.journal?.preferences else {
            message = "请确认当前资料库可用且没有正在执行的任务，然后重试。"
            return
        }
        let request = PrivacyBackupRequest(active: location, backup: restoring ? source : nil, destination: destination)
        message = ""
        operation = Task {
            defer { operation = nil }
            do {
                let copy = try await request.transfer(defaults: defaults)
                self.restoring = nil
                message = (restoring ? "已恢复到 " : "已创建备份 ") + copy.location.folder.path
                if restoring && !copy.readingState.isEmpty {
                    do { try ReadingJournal.importState(copy.readingState, into: copy.location, defaults: defaults) }
                    catch { message += "\n阅读记录导入失败：" + error.localizedDescription }
                }
            } catch is CancellationError {
                message = "已取消。未发布副本。"
            } catch {
                message = "未完成。" + error.localizedDescription
            }
        }
    }
}

struct EmptyLibraryStart: View {
    let workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("书架").font(.system(size: 34, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Label("仅本机", systemImage: "internaldrive").foregroundStyle(Theme.muted).font(.callout)
            }
            VStack(spacing: 10) {
                Image(systemName: "books.vertical").font(.system(size: 29))
                    .accessibilityHidden(true)
                Text("这里还没有资料").font(.title3.bold())
                Text("从一篇文章开始，或添加第一个订阅。").foregroundStyle(Theme.muted)
                HStack(spacing: 8) {
                    Button("收录资料") { workspace.tools("网页链接") }
                        .buttonStyle(.borderedProminent).tint(Theme.controlBlue)
                        .accessibilityIdentifier("empty.capture")
                    Button("添加订阅…") {
                        workspace.jobs?.presentedFeeds = []
                        workspace.jobs?.wantsRefresh = false
                        workspace.tools("订阅")
                    }
                    .tint(nil).accessibilityIdentifier("empty.subscribe")
                }.controlSize(.large).padding(.top, 12)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 82)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 36).padding(.top, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.paper)
    }
}
