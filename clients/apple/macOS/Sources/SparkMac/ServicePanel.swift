import AppKit
import SparkCore
import SwiftUI
import UniformTypeIdentifiers

/// Credentials and permission-scoped results are confined to this window's workspace.
@MainActor
struct ServicePanel: View {
    @Bindable var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    var initialTab = "连接"
    var initialVideo = ""
    var initialConnectionMethod = "访问令牌"
    var initialService: UUID? = nil
    /// Opens straight on the send preview of one local article. Nothing is sent before confirmation.
    var sharedArticle: Article? = nil
    var sharedAudience = Audience.mine
    @State private var articleShare: ArticleShare?
    @State private var recommending: RecommendedCopy?
    @State private var tab = "连接"
    @State private var recipient = ""
    @State private var pendingShare: ShareConfirmation?
    @State private var address = ""
    @State private var token = ""
    @State private var recoveryCode = ""
    @State private var recoveryInFlight = false
    @State private var recoveryCredential = ""
    @State private var revealRecoveryCredential = false
    @State private var recoveryUnconfirmed = false
    @State private var issued = ""
    /// The invitation being accepted and the credential chosen for it, kept until the outcome is known.
    @State private var joining: (invitation: String, credential: String)?
    /// Asked before a credential goes that can't be shown again.
    @State private var leavingCredential = false
    @State private var pairingDigits = ""
    @State private var method = "访问令牌"
    @State private var selected = ""
    @State private var message = ""
    @State private var busy = false
    @State private var compact = false
    @State private var task: Task<Void,Never>?
    @State private var searchTask: Task<Void,Never>?
    @State private var query = ""
    @State private var local = [Article]()
    @State private var localGeneration: UUID?
    @State private var searchGeneration = UUID()
    @State private var didSearch = false
    @State private var searchedAllSpaces = false
    @State private var searchResults = ServiceSearchResults()
    @State private var detail: Hit?
    @State private var video = ""
    @State private var audio = false
    @State private var preview: ServiceConnection.Preview?
    @State private var request = ""
    @State private var jobs = [ServiceConnection.Job]()
    @State private var result: ServiceConnection.Job?
    @State private var openedJobResult: ServiceConnection.JobResult?
    @State private var taskID = ""
    @State private var publishing: Article?
    @State private var pulling: PullPreview?
    @State private var taskInfo: ServiceConnection.Info?
    @State private var taskSession: UUID?
    @State private var pendingJob: String?
    @State private var retryPlan: JobConfirmation?
    @State private var batchPlan: BatchConfirmation?
    @State private var batchMode = false
    @State private var batchSelection = Set<String>()
    @State private var showTaskForm = false
    /// A request that was sent and not answered yet.
    @State private var unconfirmed: String?
    @State private var workSection: RemoteWorkSection = .overview
    @State private var overviewInbox: RemoteSubscription?
    @State private var subscriptionScope: RemoteSubscriptionScope = .all

    private struct BatchConfirmation {
        let session: UUID
        let batch: RemoteJobBatch
        let remaining: Int
        let model, provider: String?
    }

    private struct JobConfirmation {
        let session: UUID
        let id: String
        let action: ServiceConnection.Job.Action
        let remaining: Int
        let model, provider: String?
    }
    @State private var draft = ""
    @State private var detailDraftSession: UUID?
    @State private var chosenFiles = Set<URL>()
    @State private var readsDetail = false
    @State private var editKey = ""
    @State private var editRequest = ""

    private struct SearchCheck: Equatable {
        let generation: UUID
        let sources: [ServiceSearchResults.Source]
    }

    private struct PullPreview: Identifiable {
        let id = UUID()
        let plan: ServiceSync.Download
        let location: LibraryLocation
        var saved: ServiceSync.SavedDownload?
        var conflict = false
        var notice = ""
    }

    enum Audience: String, CaseIterable {
        case mine = "仅自己", members = "成员", square = "广场"

        func available(on link: ServiceLink) -> Bool {
            switch self {
            case .mine: true
            case .members: !link.info.paired && ["owner","member"].contains(link.info.role)
            case .square: link.info.canUsePublicSources
            }
        }
        func explanation(on link: ServiceLink) -> String {
            switch self {
            case .mine: "只存一份私人副本，其他人看不到。"
            case .members: link.info.service == "team"
                ? "先存私人副本，下一步选择整个团队或一位成员，再确认共享。"
                : "先存私人副本，下一步填写成员编号，再确认共享，一小时后失效。"
            case .square: "先存私人副本，下一步预览公开内容并填写昵称，再确认公开。"
            }
        }
    }

    private struct ArticleShare {
        var article: Article
        var generation: UUID?
        /// A new number discards the attachments chosen for an earlier text.
        var edition = 0
        var audience = Audience.mine
        var sent: (link: ServiceLink, revision: ServiceConnection.Revision)?
    }

    private struct RecommendedCopy: Identifiable {
        let id: String
        let session: UUID
    }

    private struct ShareConfirmation: Identifiable {
        let id = UUID()
        let hit: Hit
        let session: UUID
        let recipient: String
        var scope: String { recipient.isEmpty ? "team" : "member" }
    }

    private typealias Hit = ServiceSearchResults.Hit
    private var searchSources: [ServiceSearchResults.Source] { workspace.services.map(\.searchSource) }
    private var current: ServiceLink? { workspace.services.first { $0.id == selected } }
    private var showsCredential: Bool { !issued.isEmpty || !recoveryCredential.isEmpty }
    private var hasShareRecipient: Bool { !recipient.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private var controlRow: AnyLayout {
        compact ? AnyLayout(VStackLayout(alignment:.leading, spacing:8)) : AnyLayout(HStackLayout(spacing:12))
    }

    private func panelCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment:.leading, spacing:12, content:content)
            .frame(maxWidth:.infinity, alignment:.leading)
            .padding(16)
            .background(Theme.soft, in:RoundedRectangle(cornerRadius:10))
            .overlay {
                RoundedRectangle(cornerRadius:10).strokeBorder(Theme.rule)
                    .allowsHitTesting(false)
            }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                Text(articleShare == nil ? "资料与服务" : "分享文章").font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if articleShare == nil, let link = current {
                    ReviewEntry(link: link, drafts: workspace.publicDrafts).id(link.connectionSession)
                }
                if busy || searchTask != nil { ProgressView().controlSize(.small) }
                Button("关闭") {
                    if showsCredential || joining != nil { leavingCredential = true } else { closeDetail(); dismiss() }
                }.keyboardShortcut(.cancelAction).disabled(recoveryInFlight)
                .alert(showsCredential ? "凭据保存好了吗？" : "还不知道加入是否成功",isPresented:$leavingCredential) {
                    Button("返回",role:.cancel) {}
                    Button("仍然关闭",role:.destructive) { closeDetail(); dismiss() }
                } message: {
                    Text(showsCredential ? "这份凭据只显示这一次。关闭后无法再查看，退出 Spark 后要用它重新连接。"
                         : "只有在这个页面里用同一个邀请凭据再连接一次，才能确认结果。关闭后可能需要所有者重新邀请。")
                }
            }
            .padding(.bottom, 12)
            if articleShare == nil {
                Picker("", selection:$tab) {
                    ForEach((["连接","统一搜索","远端任务"] + (workspace.services.contains { $0.info.canSubscribe } ? ["订阅"] : []) + ["成员与设备"]),id:\.self) { Text($0) }
                }.secondaryPicker().labelsHidden().pickerStyle(.segmented).disabled(busy || showsCredential)
                .help(showsCredential ? "请先保存凭据，再关闭凭据提示。" : "")
                .padding(.bottom, 14)
            }
            Divider()
            VStack(alignment:.leading, spacing:12) {
                if let articleShare { sharing(articleShare) } else { switch tab {
                case "连接": connections
                case "统一搜索": search
                case "订阅":
                    destination
                    if let link = current, link.info.canSubscribe {
                        RemoteSubscriptionView(link: link, initialScope: subscriptionScope, single: { url in
                            workSection = .jobs
                            tab = "远端任务"
                            video = url
                            showTaskForm = true
                        }, openTasks: { id in
                            workSection = .jobs
                            pendingJob = id
                            tab = "远端任务"
                        })
                        .id(link.connectionSession)
                        .id(workspace.local?.generation)
                    } else {
                        Text("当前连接未开放订阅。")
                    }
                case "成员与设备":
                    destination
                    if let link = current { ServiceMembers(link:link).id(link.id) }
                default: tasks
                } }
            }.disabled(busy).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .padding(.top, 20)
            if !message.isEmpty {
                Divider().padding(.top, 8)
                Text(message).foregroundStyle(Theme.muted).textSelection(.enabled)
                    .fixedSize(horizontal:false, vertical:true)
                    .padding(.top, 8)
            }
        }
        .padding(20)
        .frame(maxWidth:800)
        .frame(minWidth:440, idealWidth:800, maxWidth:.infinity,
               minHeight:360, idealHeight:600, maxHeight:.infinity, alignment:.top)
        .onGeometryChange(for:Bool.self) { $0.size.width < 680 } action: { compact = $0 }
        .background(Theme.paper)
        .tint(PaletteSelection.app.value.controlColor)
        .interactiveDismissDisabled(recoveryInFlight || showsCredential || joining != nil)
        .keepsUnsaved("只显示一次的访问凭据", when: showsCredential)
        .keepsUnsaved("没有写回服务的正文", when: detail?.isEdited(draft) == true)
        .onAppear {
            let initial = workspace.services.first { $0.connectionSession == initialService }
            selected = (initial ?? workspace.services.first)?.id ?? ""
            tab = sharedArticle == nil ? initialTab : "统一搜索"
            articleShare = sharedArticle.map { ArticleShare(article:$0,generation:workspace.local?.generation,audience:sharedAudience) }
            video = initialVideo
            method = initialConnectionMethod
            if !initialVideo.isEmpty {
                workSection = .jobs
                showTaskForm = true
            }
        }
        .onDisappear {
            task?.cancel(); clearSearch(); token = ""
            recoveryCode = ""; issued = ""; clearRecoveryCredential()
        }
        .onChange(of:tab) {
            clear(); message = ""; issued = ""; token = ""; recoveryCode = ""; revealRecoveryCredential = false
            if tab != "订阅" { subscriptionScope = .all }
        }
        .onChange(of:method) { token = ""; recoveryCode = "" }
        .task(id:SearchCheck(generation:searchGeneration,sources:searchSources)) {
            await withTaskGroup(of:Void.self) { group in
                for link in workspace.services {
                    group.addTask { await checkSearchSource(link) }
                }
            }
        }
        .onChange(of:searchSources) {
            searchResults.retainSources(Set(searchSources))
            closeInvalidDetail()
        }
        .onChange(of:workspace.local?.generation) {
            local = []; localGeneration = nil; publishing = nil
            refreshShare()
        }
        .onChange(of: current?.connectionSession) {
            preview = nil
            pendingJob = nil
            taskID = ""
            clearJobs()
            closeDetail()
            if current == nil { selected = workspace.services.first?.id ?? "" }
        }
        .onChange(of:query) { clearSearch(); message = "" }
        .onChange(of:video) { preview = nil }
        .onChange(of:audio) { preview = nil }
        .onChange(of:recipient) { pendingShare = nil }
        .sheet(item:$pendingShare) { plan in
            shareSheet(plan)
        }
        .sheet(item:$recommending) { copy in
            PublicationHistoryView(workspace:workspace,title:"公开到广场",initialService:copy.session,
                                   start:.recommend,document:copy.id)
        }
    }

    @ViewBuilder private func sharing(_ state: ArticleShare) -> some View {
        if state.sent == nil, state.generation != nil, let library = workspace.local {
            ArticleSendBar(article:state.article,library:library,files:files(state.article).filter { chosenFiles.contains($0.url) })
                .id(state.edition)
            if workspace.services.isEmpty {
                ArticleFileChoice(files:files(state.article),chosen:$chosenFiles,limit:nil)
            }
            Divider()
            Text("存到 Spark Cloud 或 Team").font(.headline).accessibilityAddTraits(.isHeader)
        }
        if workspace.services.isEmpty || !issued.isEmpty || !recoveryCredential.isEmpty {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text(verbatim:state.article.title).font(.headline)
                    Text(workspace.services.isEmpty
                         ? "先连接自己的 Spark Cloud 或 Spark Team。连接后会显示发送预览，确认后才发送。"
                         : "已连接。先保存凭据并关闭提示，再核对发送预览。")
                        .foregroundStyle(Theme.muted).fixedSize(horizontal:false,vertical:true)
                    panelCard { connectionForm }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,6)
            }
        } else if let sent = state.sent {
            sentCopy(state.article,sent.link,sent.revision)
        } else if state.generation == nil {
            Text("这篇资料已不在当前资料库中，没有发送。").foregroundStyle(Theme.muted)
        } else {
            destination
            if current?.info.role == "guest" {
                Label("访客只能阅读，不能发送。请选择其他位置。",systemImage:"lock").foregroundStyle(Theme.gold)
            }
            if let link = current, link.info.role != "guest" { audiencePicker(state,link) }
            ServiceSendPreview(plan:ServiceSync.Outgoing(state.article),pictures:pictures(state.article),
                               files:files(state.article),chosenFiles:$chosenFiles,
                               sentBefore:sentBefore(state.article),link:current,compact:compact,
                               backTitle:"取消",back:{ dismiss() },send:sendShared)
                .id("\(current?.id ?? "")-\(state.edition)")
        }
    }

    private func audience(_ state: ArticleShare, on link: ServiceLink) -> Audience {
        state.audience.available(on:link) ? state.audience : .mine
    }

    private func audiencePicker(_ state: ArticleShare, _ link: ServiceLink) -> some View {
        let chosen = audience(state,on:link)
        return VStack(alignment:.leading,spacing:6) {
            Picker("分享给",selection:Binding(get:{ chosen },set:{ articleShare?.audience = $0 })) {
                ForEach(Audience.allCases.filter { $0.available(on:link) },id:\.self) { Text($0.rawValue).tag($0) }
            }.secondaryPicker().pickerStyle(.segmented).fixedSize()
                .accessibilityIdentifier("service.share.audience")
            Text(chosen.explanation(on:link)).font(.callout).foregroundStyle(Theme.muted)
                .fixedSize(horizontal:false,vertical:true)
        }
    }

    private func sentCopy(_ article: Article, _ link: ServiceLink, _ revision: ServiceConnection.Revision) -> some View {
        let connected = workspace.services.contains { $0.connectionSession == link.connectionSession }
        return VStack(alignment:.leading,spacing:14) {
            Label("已发送到 " + link.label,systemImage:"checkmark.circle").font(.headline)
                .accessibilityIdentifier("service.share.sent")
            Text(verbatim:article.title)
            Text("这是只有你能看到的私人副本 · 版本 \(revision.rev)。本机原件不变。")
                .foregroundStyle(Theme.muted).fixedSize(horizontal:false,vertical:true)
            controlRow {
                if !link.info.paired {
                    Button("共享给成员…") { openSent(revision.id,on:link) }
                        .publicSceneIdentifier("service.share.members", label: "共享给成员")
                }
                if link.info.canUsePublicSources {
                    Button("公开到广场…") { recommending = .init(id:revision.id,session:link.connectionSession) }
                        .publicSceneIdentifier("service.share.square", label: "公开到广场")
                }
            }
            .disabled(!connected)
            if link.info.canUsePublicSources || !link.info.paired {
                Text("这两步都会先显示范围，再由你确认。").font(.callout).foregroundStyle(Theme.muted)
            }
            Spacer(minLength:0)
            Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                .frame(maxWidth:.infinity,alignment:.trailing)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }

    /// Keeps the preview on the text that would really be sent.
    private func refreshShare() {
        guard let state = articleShare, state.sent == nil else { return }
        guard let article = workspace.local?.articles.first(where:{ $0.id == state.article.id }) else {
            articleShare?.generation = nil
            return
        }
        articleShare?.generation = workspace.local?.generation
        guard ServiceSync.Outgoing(article) != ServiceSync.Outgoing(state.article) else { return }
        articleShare?.article = article
        articleShare?.edition += 1
        message = "文章已更新，请重新核对预览。"
    }

    private func pictures(_ article: Article) -> [ArticlePicture] {
        workspace.local.map { ArticlePicture.shown(in:article,library:$0) } ?? []
    }

    private func files(_ article: Article) -> [ArticleFile] {
        workspace.local.map { ArticleFile.attached(to:article,library:$0) } ?? []
    }

    private func sentBefore(_ article: Article) -> Bool {
        guard let library = workspace.local, let link = current else { return false }
        return ServiceSync(link:link,library:library,book:workspace.receipts).hasSent(article.id)
    }

    private func sendShared(_ plan: ServiceSync.Outgoing, _ link: ServiceLink,
                            attachments: ServiceAttachments, replacing: Bool) {
        run {
            guard let library = workspace.local, let state = articleShare, state.generation == library.generation,
                  ServiceSync.Outgoing(state.article).matches(plan), current?.searchSource == link.searchSource else { return }
            do {
                let revision = try await ServiceSync(link:link,library:library,book:workspace.receipts)
                    .send(plan,attachments:attachments,replacingAttachments:replacing)
                try Task.checkCancellation()
                articleShare?.sent = (link,revision)
                // The copy is private at this point. Each wider audience has its own confirmation.
                switch audience(state,on:link) {
                case .mine: break
                case .members: try await showSent(revision.id,on:link)
                case .square: recommending = .init(id:revision.id,session:link.connectionSession)
                }
            } catch {
                guard !Task.isCancelled else { return }
                message = error is URLError
                    ? (articleShare?.sent == nil ? "连接中断。可以用当前预览重试。" : "连接中断。副本已保存，可以重试下一步。")
                    : error.localizedDescription
            }
        }
    }

    private func openSent(_ id: String, on link: ServiceLink) {
        run {
            do { try await showSent(id,on:link) }
            catch {
                guard !Task.isCancelled else { return }
                message = error is URLError ? "连接中断。副本已保存，可以重试。" : error.localizedDescription
            }
        }
    }

    /// Shows the stored copy with the usual sharing controls.
    private func showSent(_ id: String, on link: ServiceLink) async throws {
        guard let session = workspace.serviceDraftSession(for:link) else { throw ServiceConnection.Failure(code:403) }
        let doc = try await link.api.read(id)
        try Task.checkCancellation()
        guard doc.owner.utf8.elementsEqual(link.info.member.utf8), !doc.archived,
              workspace.serviceDraftSession(for:link) == session else { throw ServiceConnection.Failure(code:404) }
        searchResults.add([doc],from:link)
        detail = Hit(link:link,doc:doc)
        detailDraftSession = session
        draft = doc.body ?? ""
        articleShare = nil
        message = "私人副本已保存。选择共享对象后点「共享…」，确认后对方才能看到。"
    }

    private func clear() {
        clearSearch()
        clearJobs()
        preview = nil
    }

    private func clearJobs() {
        jobs = []
        result = nil
        openedJobResult = nil
        taskInfo = nil
        taskSession = nil
        retryPlan = nil
        batchPlan = nil
        batchMode = false
        batchSelection = []
        overviewInbox = nil
    }

    private func clearSearch() {
        searchTask?.cancel(); searchTask = nil
        searchGeneration = UUID()
        didSearch = false; searchedAllSpaces = false; local = []; localGeneration = nil
        searchResults = ServiceSearchResults(); publishing = nil
        closeDetail()
    }

    @discardableResult
    private func closeDetail(keepingDraft: Bool = true) -> Bool {
        let kept: Bool
        if keepingDraft, let hit = detail, let session = detailDraftSession {
            kept = workspace.keepServiceDraft(draft,for:hit,session:session)
        } else { kept = false }
        pulling = nil
        detail = nil; detailDraftSession = nil; draft = ""; recipient = ""; pendingShare = nil
        editKey = ""; editRequest = ""
        return kept
    }

    private func isCurrent(_ hit: Hit) -> Bool {
        tab == "统一搜索" && searchSources.contains(hit.link.searchSource) && searchResults.contains(hit)
    }

    private func closeInvalidDetail() {
        if let hit = detail, !isCurrent(hit) || workspace.serviceDraftSession(for:hit.link) != detailDraftSession {
            message = closeDetail()
                ? "正文已关闭。草稿已保留，重新打开有编辑权限的原文后可恢复。"
                : "当前结果已失效，已关闭正文。"
        }
    }

    private func checkSearchSource(_ link: ServiceLink) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for:.seconds(5)) } catch { return }
            guard tab == "统一搜索", searchSources.contains(link.searchSource) else { continue }
            let ids = searchResults.ids(for:link)
            guard !ids.isEmpty else { continue }
            let generation = searchGeneration
            // Recheck the matched IDs even while a result is open or another source is offline.
            let versions = try? await ServiceSearchResults.visibleVersions(ids,on:link)
            guard !Task.isCancelled, generation == searchGeneration,
                  searchSources.contains(link.searchSource) else { continue }
            searchResults.reconcile(link, versions:versions)
            closeInvalidDetail()
        }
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
                    clearJobs()
                    message = "连接中断。提交结果未确认，可用原请求重试。"
                } else {
                    clear()
                    message = error.localizedDescription
                }
            }
        }
    }

    private var connections: some View {
        ScrollView {
            VStack(alignment:.leading, spacing:18) {
                VStack(alignment:.leading, spacing:10) {
                    Text("连接与服务").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    VStack(alignment:.leading, spacing:0) {
                        HStack(spacing:10) {
                            Label("本机资料库", systemImage:"internaldrive").font(.headline)
                            Spacer()
                            Text(workspace.local == nil ? "未打开" : "本机可用")
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                        .padding(12)
                        ForEach(workspace.services) { link in
                            Divider().overlay(Theme.rule)
                            HStack(spacing:12) {
                                serviceIdentity(link)
                                Spacer(minLength:4)
                                if link.id == selected {
                                    Text("当前空间").font(.caption).foregroundStyle(PaletteSelection.app.value.accentColor)
                                }
                                Button("断开") {
                                    let unsent = workspace.unsent(with:link)
                                    guard unsent.isEmpty || ServiceExit.confirmLoss(unsent) else { return }
                                    workspace.services.removeAll { $0.id == link.id }
                                    selected = workspace.services.first?.id ?? ""
                                    clear()
                                }
                            }
                            .padding(12)
                        }
                    }
                    .background(Theme.soft, in:RoundedRectangle(cornerRadius:10))
                    .overlay {
                        RoundedRectangle(cornerRadius:10).strokeBorder(Theme.rule)
                            .allowsHitTesting(false)
                    }
                    if workspace.services.isEmpty {
                        Label("未连接远端服务", systemImage:"network.slash")
                            .font(.callout).foregroundStyle(Theme.muted)
                    }
                }
                panelCard { connectionForm }
            }
            .frame(maxWidth:.infinity, alignment:.leading)
            .padding(.trailing, 6)
        }
    }

    private func roleLabel(_ link: ServiceLink) -> String {
        let role = ServiceMembership.Role(rawValue:link.info.role)?.title ?? "未知角色"
        return link.info.paired ? role + " · 已配对设备" : role
    }

    private func serviceIdentity(_ link: ServiceLink) -> some View {
        Label {
            VStack(alignment:.leading, spacing:3) {
                Text(link.name).font(.headline)
                Text(roleLabel(link) + " · " + (link.api.endpoint.host ?? "") + " · " + String(link.info.member.prefix(8)))
                    .font(.caption).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal:false, vertical:true)
            }
        } icon: {
            Image(systemName:link.info.service == "team" ? "server.rack" : "cloud")
                .foregroundStyle(PaletteSelection.app.value.signalColor).accessibilityHidden(true)
        }
    }

    private var connectionForm: some View {
        VStack(alignment:.leading,spacing:12) {
            if !issued.isEmpty {
                VStack(alignment:.leading, spacing:8) {
                    Text("请安全保存你的个人访问令牌，仅显示一次。")
                    Text(verbatim:issued).textSelection(.enabled)
                    Button("隐藏") {issued=""}
                }
                .frame(maxWidth:.infinity, alignment:.leading)
                .padding(12).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
            }
            if !recoveryCredential.isEmpty {
                VStack(alignment:.leading,spacing:5) {
                    Text(recoveryUnconfirmed
                         ? "暂时无法核验恢复结果。请先保存这份新凭据，服务恢复后用它验证连接。"
                         : "账号已恢复，请安全保存新的个人主凭据。")
                    if revealRecoveryCredential {
                        Text(verbatim:recoveryCredential).textSelection(.enabled)
                    }
                    HStack {
                        Button(revealRecoveryCredential ? "遮盖新凭据" : "显示新凭据") {
                            revealRecoveryCredential.toggle()
                        }
                        Button("关闭凭据提示") { clearRecoveryCredential() }
                    }
                }
                .frame(maxWidth:.infinity, alignment:.leading)
                .padding(12).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
            }
            if !pairingDigits.isEmpty {
                VStack(alignment:.leading, spacing:8) {
                    HStack(alignment:.firstTextBaseline, spacing:8) {
                        Text("核对数字")
                        Text(verbatim:pairingDigits).font(.system(.title, design:.monospaced).bold())
                        ProgressView().controlSize(.small)
                    }
                    Text("请回到显示配对码的页面，核对数字一致后点「允许」。五分钟内有效。").foregroundStyle(Theme.muted)
                    Button("取消") { task?.cancel() }
                }
                .frame(maxWidth:.infinity, alignment:.leading)
                .padding(12).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
            }
            Text("连接 Spark Team 或 Spark Cloud").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment:.leading, spacing:5) {
                Text("服务地址").font(.subheadline.weight(.semibold))
                TextField("HTTPS 服务地址",text:$address)
            }
            Picker("凭据",selection:$method) {
                Text("访问令牌").tag("访问令牌")
                Text("设备配对码").tag("设备配对码")
                Text("邀请凭据").tag("邀请凭据")
                Text("恢复成员").tag("恢复成员")
            }.secondaryPicker().pickerStyle(.segmented).labelsHidden()
            .frame(maxWidth:.infinity, alignment:.leading)
            SecureField(method == "恢复成员" ? "移除前的个人主凭据" : method,text:$token)
            if method == "恢复成员" {
                SecureField("所有者签发的恢复码",text:$recoveryCode)
                Label("需同时提供原成员的旧主凭据和恢复码。成功后旧主凭据失效。",
                      systemImage:"exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Theme.gold)
            }
            Label("凭据仅在本次会话中使用。连接后不会自动上传本机资料。", systemImage:"lock")
                .font(.callout).foregroundStyle(Theme.muted)
            Button(method == "恢复成员" ? "恢复并连接" : "连接") {
                run {
                    var api = try ServiceConnection(address:address,token:token)
                    let entered = token
                    token = ""
                    if method == "邀请凭据" {
                        guard let key = try await join(api, invitation:entered) else { return }
                        api = try ServiceConnection(address:address,token:key)
                        issued = key
                    } else if method == "设备配对码" {
                        let key:ServiceConnection.PairedDevice = try await api.call("redeem",["label":"Mac"])
                        api = try ServiceConnection(address:address,token:key.token)
                        guard try await allowed(api, key) else { return }
                    } else if method == "恢复成员" {
                        let code = recoveryCode
                        recoveryCode = ""
                        try await recoverConnection(api, code:code)
                        return
                    }
                    let info = try await api.capabilities()
                    attachService(api, info:info)
                }
            }.buttonStyle(.borderedProminent).disabled(address.isEmpty || token.isEmpty ||
                       (method == "恢复成员" && (recoveryCode.isEmpty || !recoveryCredential.isEmpty)))
        }.textFieldStyle(.roundedBorder)
    }

    /// Nil when the outcome is unknown. The same invitation can then be tried again.
    private func join(_ api: ServiceConnection, invitation: String) async throws -> String? {
        let again = joining?.invitation == invitation
        let chosen = try again ? joining?.credential ?? "" : ServiceConnection.makeRecoveryCredential()
        joining = (invitation, chosen)
        do {
            let key = try await api.acceptInvitation(next:chosen, again:again)
            joining = nil
            return key
        } catch let failure as ServiceConnection.Failure where (400..<500).contains(failure.code) && ![408, 429].contains(failure.code) {
            joining = nil
            throw failure
        } catch {
            try Task.checkCancellation()
            message = "没有收到服务的答复。请不要离开本页，连接恢复后用同一个邀请凭据再连接一次。"
            return nil
        }
    }

    /// Waits until the page that issued the code allows this Mac. Older codes need no answer.
    private func allowed(_ api: ServiceConnection, _ device: ServiceConnection.PairedDevice) async throws -> Bool {
        guard device.state == "waiting", let digits = device.digits, device.expires != nil else { return true }
        pairingDigits = digits
        defer { pairingDigits = "" }
        // Only the service knows when the request ends. This Mac may have slept, or its clock may be wrong.
        while true {
            do {
                try await Task.sleep(for:.seconds(2))
                let now: PairingStatus = try await api.call("pair_status")
                if now.state == .allowed { return true }
                if now.state == .denied { message = "配对被拒绝。请核对数字，重新生成配对码再试。"; return false }
            } catch where Task.isCancelled {
                // Cancelling in the middle of a question arrives as a network error.
                let _: ServiceMembership.Receipt? = await Task { try? await api.call("pair_leave") }.value
                message = "已取消配对。"
                return false
            } catch let failure as ServiceConnection.Failure where failure.code == 403 {
                message = "配对请求已失效。请重新生成配对码。"
                return false
            } catch is URLError {
                // The network may come back before the request expires.
            }
        }
    }

    private func recoverConnection(_ previous: ServiceConnection, code: String) async throws {
        guard !workspace.services.contains(where:{ link in
            let endpoint = link.api.endpoint
            return endpoint.scheme == previous.endpoint.scheme && endpoint.host == previous.endpoint.host
                && endpoint.port == previous.endpoint.port
        }) else {
            message = "请先断开此服务，再以原成员身份恢复。"
            return
        }
        recoveryInFlight = true
        defer { recoveryInFlight = false }
        let candidate = try ServiceConnection.makeRecoveryCredential()
        let replacement = try ServiceConnection(address:previous.endpoint.absoluteString, token:candidate)
        let info = try await previous.completeMemberRecovery(invitation:code, next:candidate, replacement:replacement)
        recoveryCredential = candidate
        recoveryUnconfirmed = info == nil
        if let info { attachService(replacement, info:info) }
    }

    private func clearRecoveryCredential() {
        recoveryCredential = ""; revealRecoveryCredential = false; recoveryUnconfirmed = false
    }

    private func attachService(_ api: ServiceConnection, info: ServiceConnection.Info) {
        let link = ServiceLink(api:api,info:info)
        guard !workspace.services.contains(where:{$0.id == link.id}) else {
            message = "该空间已连接。切换账号请先断开。"; return
        }
        workspace.services.append(link)
        selected = link.id
        address = ""
        message = "已连接 " + link.label
    }

    @ViewBuilder private var destination: some View {
        if workspace.services.isEmpty {
            Label("请先连接服务。", systemImage:"network.slash")
                .foregroundStyle(Theme.muted)
                .frame(maxWidth:.infinity, alignment:.leading)
                .padding(12).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
        } else {
            controlRow {
                if let link = current {
                    serviceIdentity(link).frame(maxWidth:.infinity, alignment:.leading)
                }
                Picker("执行位置",selection:$selected) {
                    ForEach(workspace.services) { link in Text(link.label).tag(link.id) }
                }.secondaryPicker()
                .fixedSize(horizontal:false, vertical:true)
                if let link = current, link.info.role != "guest" {
                    ServiceArchiveButton(link:link).id(link.id)
                }
            }
            .frame(maxWidth:.infinity, alignment:.leading)
            .padding(12).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
        }
    }

    @ViewBuilder private var search: some View {
        if let hit = detail, isCurrent(hit), let session = detailDraftSession,
           workspace.serviceDraftSession(for:hit.link) == session {
            controlRow {
                Button("返回") { _ = closeDetail() }
                serviceIdentity(hit.link).frame(maxWidth:.infinity, alignment:.leading)
                if hit.isOwned {
                    HStack(spacing:8) {
                        Button("预览下载…") { previewPull(hit) }
                            .disabled(hit.isEdited(draft))
                            .sheet(item:$pulling) { opened in
                                if let state = pulling, state.id == opened.id, canPull(hit) {
                                    downloadSheet(hit,state)
                                }
                            }
                        Button("保存到原空间") {
                            perform(hit) { generation in
                                let key = LibraryWriter.hash(draft)
                                if editKey != key { editRequest = UUID().uuidString; editKey = key }
                                _ = try await hit.link.api.save(id:hit.doc.id,base:hit.doc.rev,title:hit.doc.title,body:draft,request:editRequest)
                                finishMutation(hit,generation:generation,savedDraft:true,message:"已保存为私人版本。")
                            }
                        }.buttonStyle(.borderedProminent).disabled(!hit.isEdited(draft) || draft.isEmpty)
                    }
                }
            }
            .padding(12).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
            ReviewEntry(link: hit.link, origin: .init(kind: "doc", id: hit.doc.id, rev: hit.doc.rev), drafts: workspace.publicDrafts)
                .id("\(hit.link.connectionSession)-\(hit.doc.id)-\(hit.doc.rev)")
                .disabled(hit.isOwned && hit.isEdited(draft))
            Text(verbatim:hit.doc.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if hit.isOwned {
                Label("我的正文 · 可编辑", systemImage:"pencil").font(.subheadline.weight(.semibold))
                Label("编辑后仅自己可见，原共享授权将失效。", systemImage:"exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Theme.gold)
                if let revision = workspace.serviceDraftRevision(for:hit,session:session) {
                    Button("恢复版本 \(revision) 的草稿…") {
                        perform(hit) { generation in
                            guard let saved = try await workspace.recoverServiceDraft(for:hit,session:session),
                                  generation == searchGeneration, canEdit(hit), !Task.isCancelled else { return }
                            workspace.forgetServiceDraft(for:hit,session:session)
                            draft = saved.text
                            message = saved.revision == hit.doc.rev ? "草稿已恢复。" : "已载入旧版本草稿，请核对后保存。"
                        }
                    }.disabled(hit.isEdited(draft))
                }
                if hit.doc.attachments?.isEmpty == false {
                    Picker("正文",selection:$readsDetail) {
                        Text("编辑").tag(false)
                        Text("带图阅读").tag(true)
                    }.secondaryPicker().pickerStyle(.segmented).fixedSize()
                        .accessibilityIdentifier("service.detail.reading")
                }
                if readsDetail, hit.doc.attachments?.isEmpty == false {
                    ScrollView { StoredText(document:hit.doc).frame(maxWidth:640,alignment:.leading).frame(maxWidth:.infinity) }
                } else {
                    TextEditor(text:$draft)
                }
                if !hit.link.info.paired {
                    controlRow {
                        TextField(hit.link.info.service == "team" ? "成员编号，留空共享给整个团队" : "成员编号",text:$recipient)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing:8) {
                            Button("共享…") { previewShare(hit,session:session) }
                                .disabled(recipient.isEmpty ? hit.link.info.service != "team" : !hasShareRecipient)
                            Button("转为私有") { share(hit,scope:"private") }
                        }
                    }
                    .padding(10).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
                    .disabled(hit.isEdited(draft))
                }
            } else {
                panelCard {
                    Label("仅允许阅读", systemImage:"lock").font(.headline)
                    Text("分享者 " + hit.doc.owner).font(.callout).foregroundStyle(Theme.muted)
                    Text("此面板提供只读正文。共享授权由原资料所有者管理。")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                ScrollView {
                    StoredText(document:hit.doc)
                        .font(.body).lineSpacing(4)
                        .frame(maxWidth:640, alignment:.leading)
                        .padding(.vertical, 8)
                        .frame(maxWidth:.infinity)
                }
            }
        } else if let article = publishing {
            destination
            ServiceSendPreview(plan:ServiceSync.Outgoing(article),pictures:pictures(article),
                               files:files(article),chosenFiles:$chosenFiles,
                               sentBefore:sentBefore(article),link:current,compact:compact,back:{ publishing = nil }) {
                plan,link,attachments,replacing in
                sendPreview(plan,link,attachments:attachments,replacing:replacing)
            }.id(current?.id)
        } else {
            let sources = Set(searchSources)
            let hits = searchResults.hits.filter { sources.contains($0.link.searchSource) }
            let copies = ServiceSearchResults.copies(in:hits)
            let localHits = localGeneration == workspace.local?.generation ? local : []
            controlRow {
                TextField("搜索资料",text:$query).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("搜索资料").accessibilityIdentifier("service.search.query")
                HStack(spacing:8) {
                    Button("搜索本机") { find() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Button("搜索所有空间") { find(includingServices:true) }.disabled(sources.isEmpty)
                }
            }
            if !sources.isEmpty {
                Text("搜索所有空间会将查询词发给已连接的服务。").foregroundStyle(.secondary)
            }
            if didSearch {
                HStack {
                    Text(searchedAllSpaces ? "所有已连接空间" : "本机")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Text("共 \(localHits.count + hits.count) 篇").foregroundStyle(Theme.muted)
                    if Set(hits.map(\.id.workspace)).count > 1 {
                        Button("核对正文副本") { compareCopies(hits) }.disabled(searchTask != nil)
                    }
                }
            }
            if !searchResults.unavailable.isDisjoint(with:sources) {
                VStack(alignment:.leading, spacing:4) {
                    Label("部分空间无法访问，已隐藏该空间的结果。", systemImage:"exclamationmark.circle")
                        .foregroundStyle(Theme.gold)
                    Text(workspace.services.filter { searchResults.unavailable.contains($0.searchSource) }
                        .map(\.label).joined(separator:"、"))
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth:.infinity, alignment:.leading)
                .padding(10).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    if !didSearch {
                        searchSourceList
                    }
                    ForEach(hits) { hit in
                        Button {
                            guard let session = workspace.serviceDraftSession(for:hit.link) else { return }
                            perform(hit) { generation in
                                let doc = try await hit.readCurrent()
                                guard generation == searchGeneration, isCurrent(hit), !Task.isCancelled,
                                      workspace.serviceDraftSession(for:hit.link) == session else { return }
                                closeDetail()
                                searchResults.recordBody(doc,for:hit)
                                detail = Hit(link:hit.link,doc:doc)
                                detailDraftSession = session
                                draft = doc.body ?? ""
                            }
                        } label: {
                            VStack(alignment:.leading, spacing:4) {
                                Text(verbatim:hit.doc.title).font(.headline)
                                Text(hit.link.label + " · " + (hit.isOwned ? "我的正文" : "共享 · 仅阅读"))
                                    .font(.caption).foregroundStyle(Theme.muted)
                                if copies.contains(hit.id) {
                                    Text("跨空间正文副本").font(.caption).foregroundStyle(Theme.muted)
                                }
                            }
                            .frame(maxWidth:.infinity, alignment:.leading)
                            .padding(.vertical, 9).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(hit.link.label + "　" + hit.doc.title)
                        .accessibilityValue((hit.isOwned ? "我的正文" : "共享 · 仅阅读")
                                            + (copies.contains(hit.id) ? " · 跨空间正文副本" : ""))
                        Divider().overlay(Theme.rule)
                    }
                    ForEach(localHits) { article in
                        HStack {
                            Button {
                                guard localGeneration == workspace.local?.generation else { return }
                                dismiss(); workspace.open(article)
                            } label: {
                                VStack(alignment:.leading, spacing:4) {
                                    Text(verbatim:article.title).font(.headline)
                                    Text("本机").font(.caption).foregroundStyle(Theme.muted)
                                }
                                .frame(maxWidth:.infinity, alignment:.leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("本机　" + article.title)
                            Spacer()
                            if current != nil && !article.sections.isEmpty {
                                Button("发送副本…") {
                                    guard localGeneration == workspace.local?.generation else { return }
                                    publishing = article
                                }
                                .accessibilityIdentifier("service.search.send-copy")
                            }
                        }
                        .padding(.vertical, 9)
                        Divider().overlay(Theme.rule)
                    }
                    if didSearch, searchTask == nil, hits.isEmpty, localHits.isEmpty {
                        Text("没有符合条件的资料。").foregroundStyle(Theme.muted)
                            .padding(.vertical, 12)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing, 6)
            }
        }
    }

    private var searchSourceList: some View {
        VStack(alignment:.leading, spacing:10) {
            Text("资料来源").font(.headline).accessibilityAddTraits(.isHeader)
            Label(workspace.local == nil ? "本机资料库未打开" : "本机资料库", systemImage:"internaldrive")
            ForEach(workspace.services) { link in
                Divider().overlay(Theme.rule)
                serviceIdentity(link)
            }
        }
        .frame(maxWidth:.infinity, alignment:.leading)
        .padding(12).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
    }

    private func sendPreview(_ plan: ServiceSync.Outgoing, _ link: ServiceLink,
                             attachments: ServiceAttachments, replacing: Bool) {
        run {
            guard let library = workspace.local, library.generation == localGeneration,
                  current?.searchSource == link.searchSource, publishing?.id == plan.id else { return }
            do {
                let revision = try await ServiceSync(link:link,library:library,book:workspace.receipts)
                    .send(plan,attachments:attachments,replacingAttachments:replacing)
                try Task.checkCancellation()
                clear()
                message = "私人副本已保存 · 版本 \(revision.rev)"
            } catch {
                guard !Task.isCancelled else { return }
                message = error is URLError ? "连接中断。可以用当前预览重试。" : error.localizedDescription
            }
        }
    }

    private func previewPull(_ hit: Hit) {
        perform(hit) { generation in
            guard let library = workspace.local, let jobs = workspace.jobs,
                  jobs.accepts(library.location), canPull(hit) else { throw LibraryIssue.unavailable }
            let doc = try await hit.readCurrent()
            guard generation == searchGeneration, canPull(hit), workspace.jobs === jobs, jobs.accepts(library.location) else {
                throw LibraryIssue.changed
            }
            try Task.checkCancellation()
            let plan = try ServiceSync(link:hit.link,library:library,book:workspace.receipts).previewDownload(doc)
            pulling = PullPreview(plan:plan,location:library.location)
        }
    }

    private func canEdit(_ hit: Hit) -> Bool {
        guard let session = detailDraftSession, workspace.serviceDraftSession(for:hit.link) == session else { return false }
        return isCurrent(hit) && detail?.id == hit.id && detail?.doc.rev == hit.doc.rev &&
            detail?.link.searchSource == hit.link.searchSource && hit.isOwned
    }

    private func canPull(_ hit: Hit) -> Bool {
        canEdit(hit) && !hit.isEdited(draft)
    }

    private func downloadSheet(_ hit: Hit, _ state: PullPreview) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text("下载到本机").font(.title2.bold())
            serviceIdentity(hit.link)
            Text("原始版本 \(state.plan.revision) · 目标 本机资料库").foregroundStyle(Theme.muted)
            Text(verbatim:state.plan.title).font(.headline)
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    ServiceAttachmentList(attachments:state.plan.attachments,empty:"此版本无附件。")
                    Text(verbatim:state.plan.body).textSelection(.enabled)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if !state.notice.isEmpty { Text(state.notice).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                if state.saved != nil {
                    Button("完成") { pulling = nil }.keyboardShortcut(.defaultAction)
                    if let folder = state.saved?.attachmentFolder, workspace.local?.location == state.location {
                        Button("在访达中显示附件") {
                            NSWorkspace.shared.activateFileViewerSelecting([folder])
                        }
                    }
                } else {
                    Button("取消",role:.cancel) { pulling = nil }.keyboardShortcut(.cancelAction)
                    if state.conflict {
                        Button("另存远端副本") { confirmPull(hit,state,separateCopy:true) }
                            .buttonStyle(.borderedProminent).disabled(!canPull(hit))
                    } else {
                        Button("确认下载") { confirmPull(hit,state,separateCopy:false) }
                            .buttonStyle(.borderedProminent).disabled(!canPull(hit))
                    }
                }
                if busy { ProgressView().controlSize(.small) }
            }.disabled(busy)
        }
        .padding(20)
        .frame(minWidth:380, idealWidth:560, maxWidth:.infinity,
               minHeight:300, idealHeight:440, maxHeight:.infinity)
        .background(Theme.paper)
        .interactiveDismissDisabled(busy)
    }

    private func confirmPull(_ hit: Hit, _ state: PullPreview, separateCopy: Bool) {
        run {
            do {
                guard let library = workspace.local, library.location == state.location,
                      let jobs = workspace.jobs, jobs.accepts(state.location) else { throw LibraryIssue.changed }
                let sync = ServiceSync(link:hit.link,library:library,book:workspace.receipts)
                var saved = try await sync
                    .confirmDownload(state.plan,separateCopy:separateCopy) {
                        guard pulling?.id == state.id, canPull(hit), workspace.jobs === jobs,
                              jobs.accepts(state.location) else { throw LibraryIssue.changed }
                    }
                var kept: [String] = []
                // A programme keeps one summary. The older copies that the service replaced leave, once the new one is here.
                if !separateCopy {
                    let retired = try? await sync.retireOlderSummaries(than:saved,of:state.plan) { page, path, text, fresh in
                        jobs.holds(page,path:path,text:text,workspace:workspace,library:fresh)
                            ?? ((try? jobs.checkPodcastWrite(workspace,location:fresh.location,path:path)) == nil ? "现在不能改动" : nil)
                    }
                    if let retired {
                        saved = .init(path:retired.path,attachmentFolder:saved.attachmentFolder)
                        kept = retired.kept
                    }
                }
                guard pulling?.id == state.id else { return }
                pulling?.saved = saved
                pulling?.notice = separateCopy ? "已在「服务同步」另存远端副本。"
                    : "已同步到本机「" + (saved.path as NSString).deletingLastPathComponent + "」。"
                if !kept.isEmpty {
                    pulling?.notice += "旧稿没有移走：" + kept.joined(separator:"；") + "。要不要删请你决定。"
                }
                let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
                if workspace.jobs === jobs, jobs.service.permits(library.location) { workspace.reload(fresh) }
            } catch is LibraryWriter.Conflict {
                guard pulling?.id == state.id else { return }
                pulling?.conflict = true
                pulling?.notice = separateCopy ? "另存位置已有不同内容，已保留现有文件。" : "本机副本或附件已变化。可另存远端版本，保留两份。"
            } catch {
                guard !Task.isCancelled, pulling?.id == state.id else { return }
                if pulling?.saved != nil {
                    pulling?.notice = "文件已下载，书架未能刷新。"
                } else if searchResults.invalidate(hit,after:error) {
                    closeInvalidDetail()
                } else {
                    pulling?.notice = error.localizedDescription
                }
            }
        }
    }

    private func previewShare(_ hit: Hit, session: UUID) {
        let plan = ShareConfirmation(hit:hit,session:session,recipient:recipient)
        guard canConfirmShare(plan) else { return }
        pendingShare = plan
    }

    private func canConfirmShare(_ plan: ShareConfirmation) -> Bool {
        let hit = plan.hit
        return detailDraftSession == plan.session && canEdit(hit) && !hit.isEdited(draft) &&
            !hit.link.info.paired && plan.recipient.utf8.elementsEqual(recipient.utf8) &&
            (plan.scope == "team" ? hit.link.info.service == "team" : hasShareRecipient)
    }

    private func shareSheet(_ plan: ShareConfirmation) -> some View {
        ServiceConfirmationSheet(
            title:"共享原始正文与附件？",
            fields:[
                .init(name:"对象", value:plan.hit.doc.title),
                .init(name:"受影响的来源", value:plan.hit.link.label + " · 版本 \(plan.hit.doc.rev)"),
                .init(name:"阅读范围", value:plan.scope == "team"
                      ? "当前及以后加入的团队成员" : "成员 " + plan.recipient + " · 一小时后失效")
            ],
            note:"确认后，这份来源的原始正文与附件将按所选范围开放阅读。",
            confirmTitle:"确认共享",
            cancel:{ if pendingShare?.id == plan.id { pendingShare = nil } },
            confirm:{
                guard pendingShare?.id == plan.id, canConfirmShare(plan) else { return }
                pendingShare = nil
                share(plan.hit,scope:plan.scope,confirmation:plan)
            })
    }

    private func share(_ hit: Hit, scope:String, confirmation: ShareConfirmation? = nil) {
        guard canEdit(hit), !hit.isEdited(draft), !hit.link.info.paired else { return }
        let member = confirmation?.recipient ?? recipient
        perform(hit) { generation in
            if let confirmation, !canConfirmShare(confirmation) { return }
            let _:ServiceConnection.Revision = try await hit.link.api.call("share",["id":hit.doc.id,"rev":hit.doc.rev,"scope":scope,"member":member])
            finishMutation(hit,generation:generation,message:"共享范围已更新。")
        }
    }

    private func finishMutation(_ hit: Hit, generation: UUID, savedDraft: Bool = false, message: String) {
        guard generation == searchGeneration, !Task.isCancelled else { return }
        if savedDraft {
            if let session = detailDraftSession { workspace.forgetServiceDraft(for:hit,session:session) }
            if canEdit(hit) { closeDetail(keepingDraft:false) }
        }
        searchResults.remove(hit)
        closeInvalidDetail()
        self.message = message
    }

    private func perform(_ hit: Hit, action: @escaping @MainActor (UUID) async throws -> Void) {
        let generation = searchGeneration
        run {
            guard generation == searchGeneration, isCurrent(hit) else { return }
            let versions = try? await ServiceSearchResults.visibleVersions([hit.doc.id],on:hit.link)
            guard generation == searchGeneration, isCurrent(hit), !Task.isCancelled else { return }
            guard let versions else {
                searchResults.reconcile(hit.link,versions:nil)
                closeInvalidDetail()
                return
            }
            do {
                try hit.checkVersion(versions)
                try await action(generation)
            } catch {
                guard generation == searchGeneration, searchSources.contains(hit.link.searchSource), !Task.isCancelled else { return }
                if isCurrent(hit) { message = error.localizedDescription }
                _ = searchResults.invalidate(hit,after:error)
                closeInvalidDetail()
            }
        }
    }

    private func compareCopies(_ hits: [Hit]) {
        let generation = searchGeneration
        run {
            for hit in hits where hit.bodyDigest == nil && isCurrent(hit) {
                guard generation == searchGeneration, !Task.isCancelled else { return }
                do {
                    let doc = try await hit.readCurrent()
                    guard generation == searchGeneration, isCurrent(hit), !Task.isCancelled else { continue }
                    searchResults.recordBody(doc,for:hit)
                } catch {
                    guard generation == searchGeneration, searchSources.contains(hit.link.searchSource), !Task.isCancelled else { continue }
                    _ = searchResults.invalidate(hit,after:error)
                }
            }
        }
    }

    private func find(includingServices: Bool = false) {
        clearSearch()
        searchedAllSpaces = includingServices
        message = ""
        let generation = searchGeneration
        let submittedQuery = query
        let library = workspace.local
        let services = workspace.services
        searchTask = Task { @MainActor in
            defer { if generation == searchGeneration { searchTask = nil } }
            let matches = (try? await library?.matching(submittedQuery)) ?? []
            guard generation == searchGeneration, submittedQuery == query, !Task.isCancelled else { return }
            if library?.generation == workspace.local?.generation {
                local = matches; localGeneration = library?.generation
            }
            didSearch = true
            await ServiceSearchResults.search(submittedQuery,services:services,includingServices:includingServices) { link, documents in
                guard generation == searchGeneration, submittedQuery == query,
                      searchSources.contains(link.searchSource) else { return }
                if let documents { searchResults.add(documents,from:link) }
                else { searchResults.reconcile(link,versions:nil) }
            }
        }
    }

    private var tasks: some View {
        ScrollView {
            VStack(alignment:.leading, spacing:18) {
                Text("远端任务").font(.title.bold()).accessibilityAddTraits(.isHeader)
                destination
                if let link = current {
                    if !link.info.canReadJobs {
                        Text("当前连接无权查看或操作任务。").foregroundStyle(Theme.muted)
                    } else {
                        RemoteWorkNavigation(selection: workSection, select: selectWorkSection)
                        if !batchMode { taskLookup(link) }
                        if workSection == .overview {
                            panelCard {
                                HStack {
                                    Text("工作概览").font(.headline).accessibilityAddTraits(.isHeader)
                                    Spacer()
                                    Button("刷新概览") { refreshTasks(link) }
                                }
                                if taskSession == link.connectionSession {
                                    RemoteWorkOverview(jobs: jobs, inbox: overviewInbox, open: selectWorkSection,
                                        openPending: { openSubscription(.pending) },
                                        openCollected: { openSubscription(.collected) })
                                }
                            }
                        } else {
                            if workSection == .jobs && !batchMode && currentTaskInfo(link).canSubmitJob {
                                DisclosureGroup("提交视频任务", isExpanded: $showTaskForm) { taskForm(link) }
                            }
                            taskHistory(link)
                        }
                    }
                }
            }
            .frame(maxWidth:.infinity, alignment:.leading)
            .padding(.trailing, 6)
        }
        .task(id: current?.connectionSession) {
            guard let link = current, link.info.canReadJobs else { return }
            if let id = pendingJob {
                pendingJob = nil
                taskID = id
                loadJob(link, id: id)
            } else {
                refreshTasks(link)
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !busy, taskSession == link.connectionSession else { continue }
                do {
                    let info = try await checkedTaskInfo(link)
                    if !busy {
                        taskInfo = info
                        if let result, !result.canOpenResult(info: info) { openedJobResult = nil }
                        if !info.canSubscribe { overviewInbox = nil }
                        if !info.canManageJobBatch {
                            batchPlan = nil
                            batchMode = false
                            batchSelection = []
                        }
                    }
                } catch {
                    guard isCurrentTasks(link) else { return }
                    if busy { continue }
                    clearJobs()
                    message = "任务授权无法核实，请刷新。"
                }
            }
        }
        .alert("确认\(retryPlan?.action == .retry ? "重试" : "取消")远端任务？", isPresented: Binding(
            get: { retryPlan != nil }, set: { if !$0 { retryPlan = nil } }
        ), presenting: retryPlan) { plan in
            Button(plan.action == .retry ? "确认重试" : "取消任务",
                   role: plan.action == .cancel ? .destructive : nil) {
                guard let link = current, link.connectionSession == plan.session else { return }
                update(link, id: plan.id, action: plan.action, confirmed: plan)
            }
            Button("返回", role: .cancel) {}
        } message: { plan in
            if plan.action == .retry {
                Text("当前剩余授权额度 \(plan.remaining) 次。重试将消耗 1 次额度。" + Self.price(plan.model))
            }
        }
        .alert("确认批量\(batchPlan?.batch.action == .retry ? "重试" : "取消")？", isPresented: Binding(
            get: { batchPlan != nil }, set: { if !$0 { batchPlan = nil } }
        ), presenting: batchPlan) { plan in
            Button(plan.batch.action == .retry ? "确认重试" : "取消任务",
                   role: plan.batch.action == .cancel ? .destructive : nil) {
                guard let link = current, link.connectionSession == plan.session else { return }
                executeBatch(plan.batch, on: link, confirmed: plan)
            }
            Button("返回", role: .cancel) {}
        } message: { plan in
            if plan.batch.action == .retry {
                Text("已选 \(plan.batch.items.count) 项。预计使用 \(plan.batch.items.count) 次额度，当前剩余 \(plan.remaining) 次。" + Self.price(plan.model))
            } else {
                Text("将取消所选的 \(plan.batch.items.count) 项任务。")
            }
        }
    }

    private static let unansweredSubmit = "上次提交的结果未确认，请先刷新任务核对，再重新预览。"

    private static func price(_ model: String?) -> String {
        model.map(ServiceConnection.EpisodeTerms.note) ?? ""
    }

    private func selectWorkSection(_ section: RemoteWorkSection) {
        guard workSection != section else { return }
        workSection = section
        result = nil
        openedJobResult = nil
        batchSelection = []
        batchMode = false
        if section == .overview, let link = current { refreshTasks(link) }
    }

    private func openSubscription(_ scope: RemoteSubscriptionScope) {
        subscriptionScope = scope
        tab = "订阅"
    }

    private func taskForm(_ link: ServiceLink) -> some View {
        panelCard {
            Text("视频字幕与转写").font(.headline).accessibilityAddTraits(.isHeader)
            controlRow {
                TextField("YouTube 视频编号或链接",text:$video).textFieldStyle(.roundedBorder)
                HStack(spacing:8) {
                    Toggle("确认无字幕时转写",isOn:$audio)
                    Button("预览") {
                        run {
                            guard let id = EpisodeIndex.video(video) else {message = "请检查视频编号。";return}
                            preview = nil
                            guard try await checkedTaskInfo(link).canSubmitJob else {
                                throw ServiceConnection.Failure(code: 403)
                            }
                            let choice = audio
                            let plan: ServiceConnection.Preview = try await link.api.call("preview",["video":id,"allowAudio":choice])
                            guard isCurrentTasks(link), EpisodeIndex.video(video) == id, audio == choice else { return }
                            guard plan.video == id, plan.allowAudio == choice else {
                                throw ServiceConnection.Failure(code:400)
                            }
                            request = link.episodeRequest(video:id,audio:choice,model:plan.ownModel)
                            preview = plan
                        }
                    }.disabled(!link.info.episode)
                }
            }
            Label("预览仅发送视频编号和转写选项。不会上传本机音视频。", systemImage:"lock")
                .font(.callout).foregroundStyle(Theme.muted)
            if let plan = preview {
                Divider()
                Text("提交前核对").font(.subheadline.weight(.semibold))
                Text("执行位置：\(link.label)")
                    .font(.callout).fixedSize(horizontal:false, vertical:true)
                Text("授权额度剩余 \(plan.remaining) 次").font(.callout).foregroundStyle(Theme.muted)
                let permitted = plan.permits(service:link.info.service, video:EpisodeIndex.video(video), audio:audio)
                if permitted {
                    Label(plan.ownModel.map { "私人结果，不上传音频。" + Self.price($0) }
                            ?? "私人结果，不调用付费模型，模型费为零，不上传音频。服务端下载量未知。",
                          systemImage:"exclamationmark.triangle")
                        .font(.callout).foregroundStyle(Theme.gold)
                } else {
                    Label("额度不足或预览与当前服务、字幕策略或费用限制不符，无法提交。",
                          systemImage:"exclamationmark.triangle")
                        .font(.callout).foregroundStyle(Theme.gold)
                }
                Button("提交到 " + link.name) {
                    run {
                        let currentInfo = try await checkedTaskInfo(link)
                        guard currentInfo.canSubmitJob, currentInfo.remaining > 0 else {
                            preview = nil
                            message = unconfirmed == request ? Self.unansweredSubmit : "节目处理条件或额度已变化，请更新服务并重新预览。"
                            return
                        }
                        guard isCurrentTasks(link), preview == plan,
                            plan.permits(service:link.info.service, video:EpisodeIndex.video(video), audio:audio)
                        else { return }
                        guard currentInfo.episodeTerms?.still(plan.ownModel, from:plan.provider) == true else {
                            preview = nil
                            message = ServiceConnection.EpisodeTerms.changed + (unconfirmed == request
                                ? "。" + Self.unansweredSubmit : "，这次没有提交。请重新预览后再确认。")
                            return
                        }
                        var payload:[String:Any] = ["request":request,"video":plan.video,"allowAudio":plan.allowAudio]
                        if let model = plan.ownModel { payload["model"] = model }
                        let job:ServiceConnection.Job
                        unconfirmed = request
                        do { job = try await link.api.call("submit",payload) }
                        catch let error as ServiceConnection.Failure {
                            // The service may have made the task before the answer was lost on the way.
                            if error.code >= 500, error.reason != "worker_disabled" { throw URLError(.badServerResponse) }
                            unconfirmed = nil
                            // The question on screen names the old model.
                            if error.modelChanged, preview == plan { preview = nil }
                            throw error
                        }
                        unconfirmed = nil
                        guard isCurrentTasks(link) else { return }
                        taskInfo = currentInfo
                        taskSession = link.connectionSession
                        showJob(job)
                        if !jobs.contains(where: { $0.id == job.id }) { jobs.insert(job, at: 0) }
                        preview = nil
                        // The same request returns the task that it made before, whatever became of it.
                        message = ["queued", "running"].contains(job.state) ? "服务已接收任务 " + job.id
                            : "这个节目已有任务（\(job.progressLabel)），没有新建。请在任务记录里查看或重试。"
                    }
                }.buttonStyle(.borderedProminent)
                    .disabled(!permitted)
            }
        }
    }

    private func taskHistory(_ link: ServiceLink) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("任务记录").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if taskInfo?.canManageJobBatch == true, workSection != .results, !jobs.isEmpty {
                    Button(batchMode ? "退出批量" : "批量管理") {
                        batchMode.toggle()
                        batchSelection = []
                        if batchMode {
                            result = nil
                            openedJobResult = nil
                        }
                    }
                }
                Button("刷新任务") { refreshTasks(link) }
            }
            if taskSession == link.connectionSession {
                let visible = jobs.filter(workSection.includes)
                let batchInfo = batchMode ? taskInfo : nil
                if let batchInfo { batchToolbar(link, batchInfo, visible) }
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let job = result {
                        taskRow(link, job)
                        HStack {
                            Text("任务编号 " + job.id).font(.caption).textSelection(.enabled)
                            Spacer()
                            Button("关闭详情") {
                                result = nil
                                openedJobResult = nil
                            }
                        }
                        if job.canOpenResult(info: currentTaskInfo(link)),
                           let rev = openedJobResult?.rev ?? job.revision {
                            ReviewEntry(link: link, origin: .init(kind: "job", id: job.id, rev: rev), drafts: workspace.publicDrafts)
                                .id("\(link.connectionSession)-\(job.id)-\(rev)")
                        }
                        if let material = openedJobResult, job.canOpenResult(info: currentTaskInfo(link)) {
                            if job.transcript != nil, job.video.flatMap(EpisodeIndex.video) != nil {
                                Button("收录到本机书架") { collect(link, job) }
                            }
                            if !material.summary.isEmpty { Text(verbatim: material.summary).textSelection(.enabled) }
                            if !material.body.isEmpty { Text(verbatim: material.body).textSelection(.enabled) }
                        }
                    }
                    ForEach(visible.filter { $0.id != result?.id }) { job in
                        if let batchInfo {
                            Toggle(isOn: batchBinding(job)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(job.title ?? job.video ?? job.id).lineLimit(2)
                                    Text(job.progressLabel).font(.caption).foregroundStyle(Theme.muted)
                                }
                            }
                            .toggleStyle(.checkbox)
                            .disabled(!RemoteJobBatch.isSelectable(job, info: batchInfo)
                                || (batchSelection.count >= RemoteJobBatch.limit
                                && !batchSelection.contains(job.id)))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                        } else {
                            taskRow(link, job)
                        }
                    }
                    if visible.isEmpty && result == nil {
                        Text("此分类暂无任务。").font(.callout).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }

    private func currentTaskInfo(_ link: ServiceLink) -> ServiceConnection.Info {
        taskInfo ?? link.info
    }

    private func taskLookup(_ link: ServiceLink) -> some View {
        let id = taskID.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack {
            TextField("任务 ID", text: $taskID)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if !id.isEmpty { loadJob(link, id: id) } }
            Button("查询任务") { loadJob(link, id: id) }.disabled(id.isEmpty)
        }
    }

    private func loadJob(_ link: ServiceLink, id: String, openResult: Bool = false) {
        runJob(link) { info in
            if workSection == .overview { workSection = .jobs }
            let job = try await link.api.job(id)
            guard isCurrentTasks(link) else { return }
            taskSession = link.connectionSession
            showJob(job)
            if openResult {
                let material = try await link.api.jobResult(job, info: info)
                guard isCurrentTasks(link), result?.id == job.id else { return }
                openedJobResult = material
            }
        }
    }

    private func isCurrentTasks(_ link: ServiceLink) -> Bool {
        !Task.isCancelled && tab == "远端任务" && current?.connectionSession == link.connectionSession
    }

    private func checkedTaskInfo(_ link: ServiceLink) async throws -> ServiceConnection.Info {
        let info = try await link.api.capabilities()
        guard isCurrentTasks(link), info.canReadJobs,
              info.workspace.utf8.elementsEqual(link.info.workspace.utf8),
              info.member.utf8.elementsEqual(link.info.member.utf8),
              info.service == link.info.service, info.paired == link.info.paired else {
            throw ServiceConnection.Failure(code: 403)
        }
        return info
    }

    private func runJob(_ link: ServiceLink, work: @escaping @MainActor (ServiceConnection.Info) async throws -> Void) {
        run {
            do {
                let info = try await checkedTaskInfo(link)
                taskInfo = info
                try await work(info)
            } catch {
                guard isCurrentTasks(link) else { return }
                clearJobs()
                let failure = error as? ServiceConnection.Failure
                switch failure?.code {
                case 409 where failure?.modelChanged == true:
                    message = ServiceConnection.EpisodeTerms.changed + "，请刷新任务后重新确认。"
                case 404, 409:
                    message = "任务状态已变化，请刷新核对。"
                case 401, 403, 429, 503:
                    message = error.localizedDescription
                default:
                    message = "无法确认任务状态，请刷新核对结果。"
                }
            }
        }
    }

    private func refreshTasks(_ link: ServiceLink) {
        runJob(link) { info in
            let focused = taskSession == link.connectionSession ? result?.id : nil
            let page = try await link.api.recentJobs()
            var inbox: RemoteSubscription?
            if workSection == .overview, info.canSubscribe, link.info.canSubscribe {
                do {
                    let box: RemoteSubscription = try await link.api.call("subscription_inbox")
                    guard box.service == info.service else { throw ServiceConnection.Failure(code: 403) }
                    inbox = box
                } catch {
                    if isCurrentTasks(link) { message = "订阅概览暂不可用，请刷新。" }
                }
            }
            var detail: ServiceConnection.Job?
            if let focused {
                do {
                    detail = try await link.api.job(focused)
                } catch let error as ServiceConnection.Failure where error.code == 404 {
                    if isCurrentTasks(link) { message = "该任务已不可用。" }
                }
            }
            guard isCurrentTasks(link) else { return }
            jobs = page.items
            overviewInbox = inbox
            batchSelection = []
            result = detail
            openedJobResult = nil
            taskSession = link.connectionSession
        }
    }

    private func batchBinding(_ job: ServiceConnection.Job) -> Binding<Bool> {
        Binding(get: { batchSelection.contains(job.id) }, set: { selected in
            if selected {
                guard batchSelection.count < RemoteJobBatch.limit, job.revision != nil else { return }
                batchSelection.insert(job.id)
            } else {
                batchSelection.remove(job.id)
            }
        })
    }

    private func batchToolbar(_ link: ServiceLink, _ info: ServiceConnection.Info,
                              _ visible: [ServiceConnection.Job]) -> some View {
        let selected = visible.filter { batchSelection.contains($0.id) }
        let selectable = visible.filter { RemoteJobBatch.isSelectable($0, info: info) }
            .prefix(RemoteJobBatch.limit).map(\.id)
        return ViewThatFits(in: .horizontal) {
            HStack {
                batchSelectionControls(selectable)
                batchActions(link, info, selected)
            }
            VStack(alignment: .leading, spacing: 6) {
                batchSelectionControls(selectable)
                batchActions(link, info, selected)
            }
        }.controlSize(.small)
    }

    private func batchSelectionControls(_ selectable: [String]) -> some View {
        HStack {
            Text("已选 \(batchSelection.count) / \(RemoteJobBatch.limit)")
                .foregroundStyle(Theme.muted)
            Button("全选当前") { batchSelection = Set(selectable) }
                .disabled(selectable.isEmpty)
            Button("清空") { batchSelection = [] }.disabled(batchSelection.isEmpty)
        }
    }

    private func batchActions(_ link: ServiceLink, _ info: ServiceConnection.Info,
                              _ selected: [ServiceConnection.Job]) -> some View {
        Menu("批量操作") {
            ForEach(RemoteJobBatch.actions, id: \.self) { action in
                let batch = RemoteJobBatch(action: action, jobs: selected, info: info)
                Button(action == .cancel ? "取消…" : action.title) {
                    guard let batch else { return }
                    if action.requiresConfirmation {
                        runJob(link) { fresh in
                            try checkBatchPermission(batch, info: fresh)
                            batchPlan = BatchConfirmation(session: link.connectionSession, batch: batch,
                                                          remaining: fresh.remaining, model: fresh.episodeTerms?.ownModel, provider: fresh.episodeTerms?.provider)
                        }
                    } else {
                        executeBatch(batch, on: link)
                    }
                }.disabled(batch == nil)
            }
        }.disabled(selected.isEmpty)
    }

    private func executeBatch(_ batch: RemoteJobBatch, on link: ServiceLink, confirmed: BatchConfirmation? = nil) {
        runJob(link) { info in
            try checkBatchPermission(batch, info: info)
            if batch.action == .retry, info.episodeTerms?.still(confirmed?.model, from: confirmed?.provider) != true {
                message = "你选的模型已变化，请重新确认。"
                return
            }
            if batch.action == .retry, info.remaining < batch.items.count {
                message = "剩余额度 \(info.remaining) 次，所选任务需要 \(batch.items.count) 次。"
                return
            }
            let latest = try await link.api.recentJobs()
            guard isCurrentTasks(link) else { return }
            let selected = latest.items.filter { job in
                batch.items.contains { $0.id == job.id && $0.revision == job.revision }
            }
            guard selected.count == batch.items.count,
                  RemoteJobBatch(action: batch.action, jobs: selected, info: info) != nil else {
                jobs = latest.items
                batchSelection = []
                message = "任务状态或授权已变化，请核对后重新选择。"
                return
            }
            let update = try await link.api.applyBatch(batch, model: confirmed?.model, confirmed: confirmed != nil)
            guard isCurrentTasks(link) else { return }
            jobs = update.page.items
            result = nil
            openedJobResult = nil
            batchSelection = []
            message = update.conflict ? "任务版本已变化，已刷新清单。请核对后重新选择。"
                : "已更新 \(batch.items.count) 项任务。"
        }
    }

    private func checkBatchPermission(_ batch: RemoteJobBatch, info: ServiceConnection.Info) throws {
        guard info.canManageJobBatch, ![.retry, .resume].contains(batch.action) || info.canSubmitJob else {
            throw ServiceConnection.Failure(code: 403)
        }
    }

    private func showJob(_ job: ServiceConnection.Job) {
        result = job
        openedJobResult = nil
        if let index = jobs.firstIndex(where: { $0.id == job.id }) { jobs[index] = job }
    }

    private func collect(_ link:ServiceLink,_ job:ServiceConnection.Job) {
        runJob(link) { info in
            guard let library = workspace.local, let queue = workspace.jobs, queue.accepts(library.location),
                  let video = job.video, let shown = openedJobResult else {throw LibraryIssue.unavailable}
            let confirmed = try await link.api.job(job.id)
            let material = try await link.api.jobResult(confirmed, info: info)
            guard isCurrentTasks(link), material.rev == shown.rev, confirmed.revision == material.rev,
                  confirmed.video == video, workspace.jobs === queue,
                  queue.accepts(library.location) else {throw LibraryIssue.changed}
            let feed = queue.subscriptions.first { queue.results[$0.id]?.contains(where:{$0.video==video}) == true }
            let row = feed.flatMap { queue.results[$0.id]?.first(where:{$0.video==video}) }
            queue.busy = true
            defer { queue.busy = false }
            let next = try await ServiceSync(link:link,library:library,book:workspace.receipts).importEpisode(
                confirmed,title:row?.title ?? confirmed.title ?? "YouTube "+video,kind:feed?.kind ?? "播客",feed:feed,published:row?.published ?? "",
                authorized: {
                    current?.connectionSession == link.connectionSession && workspace.jobs === queue
                        && queue.service.permits(library.location)
                })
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

    private func taskRow(_ link: ServiceLink, _ job: ServiceConnection.Job) -> some View {
        ServiceTaskRow(job: job, info: currentTaskInfo(link), action: { action in
            if action == .status { loadJob(link, id: job.id) }
            else { update(link, id: job.id, action: action) }
        }, openResult: { loadJob(link, id: job.id, openResult: true) })
    }

    private func update(_ link: ServiceLink, id: String, action: ServiceConnection.Job.Action, confirmed: JobConfirmation? = nil) {
        runJob(link) { info in
            let currentJob = try await link.api.job(id)
            guard isCurrentTasks(link) else { return }
            showJob(currentJob)
            guard currentJob.allows(action, info: info) else {
                message = "当前任务状态或授权不支持此操作。"
                return
            }
            guard action != .status else { return }
            // A model that was changed after the question needs a new answer.
            if action.requiresConfirmation, confirmed == nil || action == .retry && info.episodeTerms?.still(confirmed?.model, from: confirmed?.provider) != true {
                retryPlan = JobConfirmation(session: link.connectionSession, id: id, action: action,
                                            remaining: info.remaining, model: info.episodeTerms?.ownModel, provider: info.episodeTerms?.provider)
                return
            }
            let updated = try await link.api.applyJobAction(action, to: currentJob, info: info, confirmed: confirmed != nil)
            guard isCurrentTasks(link) else { return }
            showJob(updated)
        }
    }
}

struct ServiceSearchResults {
    struct Source: Hashable, Sendable {
        let workspace: Data
        let endpoint: URL
        let member: Data
        let role: String
        let paired: Bool
        let service: String

        init(workspace: String, endpoint: URL, member: String, role: String, paired: Bool, service: String) {
            self.workspace = Data(workspace.utf8)
            self.endpoint = endpoint
            self.member = Data(member.utf8)
            self.role = role
            self.paired = paired
            self.service = service
        }
    }

    struct Hit: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let workspace: Data
            let document: Data
        }

        let link: ServiceLink
        let doc: ServiceConnection.Document
        fileprivate(set) var bodyDigest: String? = nil

        init(link: ServiceLink, doc: ServiceConnection.Document) {
            self.link = link
            self.doc = doc
        }

        var id: ID { ID(workspace:Data(link.id.utf8),document:Data(doc.id.utf8)) }
        var isOwned: Bool { doc.owner.utf8.elementsEqual(link.info.member.utf8) }

        func isEdited(_ text: String) -> Bool {
            doc.body.map { !$0.utf8.elementsEqual(text.utf8) } ?? false
        }

        func checkVersion(_ versions: [Data:Int]) throws {
            guard let rev = versions[id.document] else { throw ServiceConnection.Failure(code:404) }
            guard rev == doc.rev else { throw ServiceConnection.Failure(code:409) }
        }

        func readCurrent(
            using read: @Sendable (ServiceLink,String) async throws -> ServiceConnection.Document = { try await $0.api.read($1) }
        ) async throws -> ServiceConnection.Document {
            let current = try await read(link,doc.id)
            guard current.id.utf8.elementsEqual(doc.id.utf8), current.owner.utf8.elementsEqual(doc.owner.utf8), !current.archived else {
                throw ServiceConnection.Failure(code:404)
            }
            guard current.rev == doc.rev else { throw ServiceConnection.Failure(code:409) }
            return current
        }

        fileprivate func sameVersion(as other: Hit) -> Bool {
            id == other.id && doc.rev == other.doc.rev && link.searchSource == other.link.searchSource
        }
    }

    private(set) var hits = [Hit]()
    private(set) var unavailable = Set<Source>()

    mutating func add(_ documents: [ServiceConnection.Document], from link: ServiceLink) {
        unavailable.remove(link.searchSource)
        var positions = Dictionary(uniqueKeysWithValues:hits.enumerated().map { ($0.element.id,$0.offset) })
        for doc in documents where !doc.archived {
            // A result row retains metadata only. The body is fetched when opened.
            let metadata = ServiceConnection.Document(id:doc.id,owner:doc.owner,title:doc.title,rev:doc.rev,body:nil,archived:false)
            let hit = Hit(link:link,doc:metadata)
            if let index = positions[hit.id] {
                if hits[index].doc.rev < doc.rev { hits[index] = hit }
            } else {
                positions[hit.id] = hits.count
                hits.append(hit)
            }
        }
    }

    func contains(_ hit: Hit) -> Bool {
        hits.contains { $0.sameVersion(as:hit) }
    }

    mutating func remove(_ hit: Hit) {
        hits.removeAll { $0.sameVersion(as:hit) }
    }

    mutating func recordBody(_ document: ServiceConnection.Document, for hit: Hit) {
        guard document.id.utf8.elementsEqual(hit.doc.id.utf8), document.rev == hit.doc.rev,
              document.owner.utf8.elementsEqual(hit.doc.owner.utf8), !document.archived,
              let body = document.body, !body.isEmpty,
              let index = hits.firstIndex(where:{ $0.sameVersion(as:hit) }) else { return }
        hits[index].bodyDigest = LibraryWriter.hash(body)
    }

    static func copies(in hits: [Hit]) -> Set<Hit.ID> {
        var workspaces = [String:Set<Data>]()
        for hit in hits {
            if let digest = hit.bodyDigest { workspaces[digest,default:[]].insert(hit.id.workspace) }
        }
        return Set(hits.compactMap { hit in
            guard let digest = hit.bodyDigest, let spaces = workspaces[digest], spaces.count > 1 else { return nil }
            return hit.id
        })
    }

    func ids(for link: ServiceLink) -> [String] {
        let source = link.searchSource
        return hits.filter { $0.link.searchSource == source }.map(\.doc.id)
    }

    mutating func reconcile(_ link: ServiceLink, versions: [Data:Int]?) {
        let source = link.searchSource
        if versions == nil { unavailable.insert(source) }
        hits.removeAll { $0.link.searchSource == source && versions?[$0.id.document] != $0.doc.rev }
    }

    @discardableResult
    mutating func invalidate(_ hit: Hit, after error: Error) -> Bool {
        switch (error as? ServiceConnection.Failure)?.code {
        case 404,409: remove(hit)
        case 401,403: reconcile(hit.link,versions:nil)
        default:
            guard error is URLError || error is DecodingError else { return false }
            reconcile(hit.link,versions:nil)
        }
        return true
    }

    mutating func retainSources(_ sources: Set<Source>) {
        hits.removeAll { !sources.contains($0.link.searchSource) }
        unavailable.formIntersection(sources)
    }

    static func visibleVersions(_ ids: [String], on link: ServiceLink) async throws -> [Data:Int] {
        var exact = Set<Data>()
        var equivalent = Set<String>()
        var batch = [String]()
        var collisions = [String]()
        for id in ids where exact.insert(Data(id.utf8)).inserted {
            if equivalent.insert(id).inserted { batch.append(id) }
            else { collisions.append(id) }
        }
        // The v1 response keys are JSON strings. Keep Swift-equivalent IDs in separate responses.
        let primary = try await link.api.visibleVersions(batch)
        var versions = Dictionary(uniqueKeysWithValues:primary.map { (Data($0.key.utf8),$0.value) })
        for id in collisions {
            let response = try await link.api.visibleVersions([id])
            if let (key,rev) = response.first, key.utf8.elementsEqual(id.utf8) { versions[Data(key.utf8)] = rev }
        }
        return versions
    }

    static func loadMatches(_ link: ServiceLink, query: String) async throws -> [ServiceConnection.Document] {
        var after = ""
        var documents = [ServiceConnection.Document]()
        while true {
            let page: ServiceConnection.ListPage<ServiceConnection.Document> = try await link.api.call("search",["query":query,"after":after])
            documents += page.items.filter { !$0.archived }
            guard let next = page.next else { break }
            guard !next.utf8.elementsEqual(after.utf8), documents.count < 100000, !page.items.isEmpty else {
                throw ServiceConnection.Failure(code:400)
            }
            after = next
        }
        let versions = try await visibleVersions(documents.map(\.id),on:link)
        return documents.filter { versions[Data($0.id.utf8)] == $0.rev }
    }

    @MainActor
    static func search(
        _ query: String, services: [ServiceLink], includingServices: Bool = false,
        load: @escaping @Sendable (ServiceLink,String) async throws -> [ServiceConnection.Document] = { link, query in
            try await loadMatches(link,query:query)
        },
        receive: (ServiceLink,[ServiceConnection.Document]?) -> Void
    ) async {
        guard includingServices, !Task.isCancelled else { return }
        await withTaskGroup(of:(ServiceLink,[ServiceConnection.Document]?).self) { group in
            for link in services {
                group.addTask { (link,try? await load(link,query)) }
            }
            for await (link,documents) in group {
                guard !Task.isCancelled else { return }
                receive(link,documents)
            }
        }
    }
}

struct ServiceSearchDrafts {
    struct Draft {
        let revision: Int
        let text: String
    }

    private struct Key: Hashable {
        let source: ServiceSearchResults.Source
        let id: ServiceSearchResults.Hit.ID

        init(_ hit: ServiceSearchResults.Hit) {
            source = hit.link.searchSource
            id = hit.id
        }
    }

    private var drafts = [Key:Draft]()
    func count(_ source: ServiceSearchResults.Source?) -> Int {
        source.map { source in drafts.keys.filter { $0.source == source }.count } ?? drafts.count
    }

    mutating func keep(_ text: String, for hit: ServiceSearchResults.Hit) -> Bool {
        guard hit.isOwned, !hit.doc.archived, hit.isEdited(text) else { return false }
        drafts[Key(hit)] = Draft(revision:hit.doc.rev,text:text)
        return true
    }

    func recovery(for hit: ServiceSearchResults.Hit) -> Draft? {
        guard hit.isOwned, !hit.doc.archived, hit.doc.body != nil else { return nil }
        return drafts[Key(hit)]
    }

    mutating func forget(_ hit: ServiceSearchResults.Hit) {
        drafts.removeValue(forKey:Key(hit))
    }

    mutating func retainSources(_ sources: Set<ServiceSearchResults.Source>) {
        drafts = drafts.filter { sources.contains($0.key.source) }
    }
}

extension ServiceLink {
    var searchSource: ServiceSearchResults.Source {
        .init(workspace:id,endpoint:api.endpoint,member:info.member,role:info.role,paired:info.paired,service:info.service)
    }
}

private struct ServiceSendPreview: View {
    let plan: ServiceSync.Outgoing
    let pictures: [ArticlePicture]
    let files: [ArticleFile]
    @Binding var chosenFiles: Set<URL>
    let sentBefore: Bool
    let link: ServiceLink?
    let compact: Bool
    var backTitle = "返回"
    let back: () -> Void
    let send: (ServiceSync.Outgoing,ServiceLink,ServiceAttachments,Bool) -> Void
    @State private var picking = false
    @State private var parcel: ArticleParcel?
    @State private var removed = Set<URL>()
    @State private var extras = [URL]()
    @State private var replacing = false
    @State private var selectionError: String?
    @State private var convertsPhotos = true
    @State private var preparing: Task<Void,Never>?

    private var wanted: [ArticlePicture] { pictures.filter { !removed.contains($0.url) } }
    private var limit: Int { link?.info.attachmentLimit ?? ServiceAttachments.formerBytes }
    /// Files that are too large for the service stay available for AirDrop and other apps.
    private var added: [URL] { files.filter { chosenFiles.contains($0.url) && $0.bytes <= limit }.map(\.url) + extras }
    private var delivery: ServiceSync.Outgoing {
        var plan = plan
        plan.placed = ArticlePicture.placed(plan.body,pictures:pictures,names:parcel?.names ?? [:])
        return plan
    }
    private var attachments: ServiceAttachments { parcel?.photos.attachments ?? .empty }
    private var converted: Int { parcel?.photos.converted ?? 0 }
    private var isReady: Bool { preparing == nil && selectionError == nil && (parcel != nil || wanted.isEmpty && added.isEmpty) }

    var body: some View {
        VStack(alignment:.leading, spacing:10) {
            preview
        }
        .onAppear { prepare() }
        .onChange(of:pictures) { prepare() }
        .onChange(of:chosenFiles) { prepare() }
        .onDisappear { preparing?.cancel() }
    }

    /// Packs the current choice again. The confirm button stays off until this has finished.
    private func prepare() {
        preparing?.cancel()
        preparing = nil
        selectionError = nil
        let wanted = self.wanted, extras = added, converts = convertsPhotos, limit = self.limit
        guard !wanted.isEmpty || !extras.isEmpty else {
            parcel = nil
            return
        }
        preparing = Task {
            let work = Task.detached(priority:.userInitiated) {
                try ArticleParcel.pack(wanted,adding:extras,converts:converts,limit:limit)
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let packed): parcel = packed
            case .failure(let error):
                parcel = nil
                selectionError = error.localizedDescription
            }
            preparing = nil
        }
    }

    @ViewBuilder private var preview: some View {
        Text("发送预览").font(.headline)
        Text("发送的是私人副本，只有自己可见，不含划线和批注。内容有变化时会更新同一份副本，已有的成员共享随之失效。")
            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                pictureChoice
                extraFiles
                Divider()
                Text(verbatim:plan.title).font(.headline)
                if link?.info.canLabel == true, let shelf {
                    Text(verbatim:shelf).font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("service.send.label")
                }
                let images = Dictionary(uniqueKeysWithValues:(parcel?.names ?? [:]).compactMap { url,name in
                    removed.contains(url) ? nil : parcel?.thumbnails[url].map { (name,$0) }
                })
                PlacedText(parts:AttachmentText.parts(delivery.delivery,names:Set(images.keys)),lazy:true) { name in
                    if let image = images[name] { PlacedPicture(image:image.image,label:name) }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
        let actions = compact ? AnyLayout(VStackLayout(alignment:.trailing, spacing:8)) : AnyLayout(HStackLayout(spacing:8))
        actions {
            Button(backTitle,action:back)
            if let link {
                Button("确认发送至 " + link.label) { send(delivery,link,attachments,replacing) }
                    .buttonStyle(.borderedProminent)
                    .disabled(link.info.role == "guest" || !isReady || delivery.delivery.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    .publicSceneIdentifier("service.send.confirm", label: "确认发送")
            }
        }
        .frame(maxWidth:.infinity, alignment:.trailing)
    }

    private var shelf: String? {
        let parts = [("分类",plan.label.category),("来源",plan.label.source)].filter { !$0.1.isEmpty }
        return parts.isEmpty ? nil : parts.map { $0.0 + "：" + $0.1 }.joined(separator:"　")
    }

    private var pictureSummary: String {
        if pictures.isEmpty { return "文章里没有保存在本机的图片。" }
        if wanted.isEmpty { return "不带图片。" + (sentBefore ? "以前发过的图片会保留在副本里。" : "") }
        guard let parcel else { return preparing == nil ? "图片没有准备好。" : "正在准备文章里的 \(wanted.count) 张图片…" }
        let packed = parcel.pictures.filter(wanted.contains).count
        let left = wanted.count - packed
        return (packed == 0 ? "图片没有带上。" : "已带上文章里的 \(packed) 张图片，不需要的可以去掉。")
            + (left > 0 && preparing == nil ? "有 \(left) 张无法读取或超出大小上限，不会发送。" : "")
    }

    @ViewBuilder private var pictureChoice: some View {
        HStack {
            Text(pictureSummary).fixedSize(horizontal:false,vertical:true)
                .accessibilityIdentifier("service.send.pictures")
            if preparing != nil { ProgressView().controlSize(.small).accessibilityLabel("正在准备图片和附件") }
            if !removed.isDisjoint(with:pictures.map(\.url)) {
                Button("恢复全部图片") { removed = []; prepare() }
                    .publicSceneIdentifier("service.send.pictures.restore", label: "恢复全部图片")
            }
        }
        if let parcel {
            let shown = parcel.pictures.filter { !removed.contains($0.url) }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:84,maximum:84),spacing:10)],alignment:.leading,spacing:10) {
                ForEach(shown) { picture in
                    thumbnail(picture,parcel.thumbnails[picture.url],index:pictures.firstIndex(of:picture) ?? 0)
                }
            }
        }
    }

    private func thumbnail(_ picture: ArticlePicture, _ image: ArticleParcel.Thumbnail?, index: Int) -> some View {
        Group {
            if let image {
                Image(decorative:image.image,scale:8).resizable().scaledToFill()
            } else {
                Image(systemName:"photo")
            }
        }
        .frame(width:84,height:64).background(Theme.soft).clipShape(.rect(cornerRadius:6))
        // Clipping hides the overflow of a wide picture, but it would still cover the neighbour's button.
        .contentShape(.rect)
        .accessibilityElement().accessibilityLabel("第 \(index + 1) 张图片，\(picture.name)")
        .help(picture.name)
        .overlay(alignment:.topTrailing) {
            Button { removed.insert(picture.url); prepare() } label: {
                Image(systemName:"xmark.circle.fill").font(.title3)
                    .symbolRenderingMode(.palette).foregroundStyle(.white,.black.opacity(0.65))
            }
            .buttonStyle(.plain).padding(3)
            .help("不带这张图片")
            .accessibilityLabel("不带第 \(index + 1) 张图片")
            .publicSceneIdentifier("service.send.picture.\(index).remove", label: "不带这张图片")
        }
    }

    @ViewBuilder private var extraFiles: some View {
        ArticleFileChoice(files:files,chosen:$chosenFiles,limit:limit)
        ForEach(extras,id:\.self) { file in
            HStack {
                Label { Text(verbatim:file.lastPathComponent).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName:"paperclip") }
                Button("移除") { extras.removeAll { $0 == file }; prepare() }
                    .accessibilityLabel("移除 " + file.lastPathComponent)
            }
        }
        Button("添加其他文件…") { picking = true }.buttonStyle(.link)
            .fileImporter(isPresented:$picking,allowedContentTypes:[.item],allowsMultipleSelection:true) { result in
                switch result {
                case .success(let files):
                    extras += files.filter { !extras.contains($0) }
                    prepare()
                case .failure(let error): selectionError = error.localizedDescription
                }
            }
        if let selectionError {
            HStack {
                Text(selectionError).foregroundStyle(Theme.gold).fixedSize(horizontal:false,vertical:true)
                if extras.isEmpty { Button("重试") { prepare() } }
            }
        }
        if converted > 0 || !convertsPhotos {
            Toggle("照片转成 JPEG，并缩小到上限以内",isOn:$convertsPhotos)
                .accessibilityIdentifier("service.send.convertPhotos")
                .onChange(of:convertsPhotos) { prepare() }
            Text(!convertsPhotos ? "将发送原件，包括拍摄地点等信息。HEIC 不能公开到广场。"
                 : "\(converted) 张图片已转成 JPEG，不带拍摄地点等信息。本机原件不变。")
                .font(.callout).foregroundStyle(.secondary)
        }
        if sentBefore, !attachments.items.isEmpty {
            Toggle("替换以前发过的图片和附件",isOn:$replacing)
            Text("这篇以前发过。不勾选时，只有图片和附件没有减少或改变才能发送。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
}

private struct ServiceAttachmentList: View {
    let attachments: ServiceAttachments
    let empty: String

    var body: some View {
        if attachments.items.isEmpty {
            Text(empty).foregroundStyle(.secondary)
        } else {
            Text("\(attachments.items.count) 件附件 · 合计 \(attachments.byteCount) 字节").font(.headline)
            ForEach(attachments.items) { item in
                VStack(alignment:.leading,spacing:2) {
                    Text(verbatim:item.label + " · \(item.bytes.count) 字节")
                    Text(verbatim:"SHA-256 " + item.sha256)
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }
}

private struct ServiceTaskRow: View {
    let job: ServiceConnection.Job
    let info: ServiceConnection.Info
    let action: (ServiceConnection.Job.Action) -> Void
    let openResult: () -> Void

    var body: some View {
        VStack(alignment:.leading, spacing:8) {
            ViewThatFits(in: .horizontal) {
                HStack { heading; Spacer(minLength: 8); actions }
                VStack(alignment: .leading, spacing: 6) { heading; actions }
            }
            if let error = job.failureDescription {
                Text(verbatim:error).font(.caption).foregroundStyle(Theme.gold)
                    .fixedSize(horizontal:false, vertical:true)
            }
        }
        .padding(12)
        .background(Theme.soft, in:RoundedRectangle(cornerRadius:8))
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(job.title ?? job.video ?? String(job.id.prefix(12))).font(.headline).lineLimit(2)
            Text(job.progressLabel).font(.caption).foregroundStyle(Theme.muted)
            if let receipt = job.executionReceipt(for: info) {
                let location = receipt.location == "team" ? "Team 执行" : "Cloud 执行"
                let reason = ["worker_disabled": "执行器未启用", "quota_exhausted": "额度已用完",
                              "relay": "等待 Mac 代取字幕", "relay_offline": "代取的 Mac 不在线，等它连上"][receipt.waitReason]
                Text(reason.map { location + " · " + $0 } ?? location)
                    .font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    private var actions: some View {
        HStack {
            Button("复制任务 ID") {
                let board = NSPasteboard.general
                board.clearContents()
                board.setString(job.id, forType: .string)
            }
            if job.canOpenResult(info: info) { Button("打开成果", action: openResult) }
            ForEach(ServiceConnection.Job.Action.allCases, id: \.self) { command in
                if job.allows(command, info: info) {
                    Button(command == .cancel ? "取消…" : command == .retry && job.canSummarize == true ? "补写小结…" : command.title) { action(command) }
                }
            }
        }.controlSize(.small)
    }
}
