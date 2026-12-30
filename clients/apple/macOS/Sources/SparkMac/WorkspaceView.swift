import AppKit
import SparkMobile
import SwiftUI

struct WorkspaceView: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.isEnabled) private var isEnabled
    @State private var workspace: Workspace
    @State private var relationIndex = ContentRelationIndex()
    @State private var episodeMenu = EpisodeSupplementMenu()
    @State private var inlinePodcastPlayerID: String?
    @Environment(\.openURL) private var openURL

    let session: LibrarySession?
    init(workspace: Workspace = Workspace(), editingLayout: Bool = false, session: LibrarySession? = nil, initialManagement: ManagementRoute? = nil) {
        _managementPath = State(initialValue: initialManagement.map { [$0] } ?? [])
        self.session = session
        _editingLayout = State(initialValue: editingLayout)
        _workspace = State(initialValue: workspace)
    }

    @AppStorage("demo.assistantName") private var assistantName = "Spark"
    @State private var showSidebar = true
    @State private var showSearch = false
    @State private var sheetWords = ""
    @FocusState private var searching: Bool
    @State private var showServices = false
    @State private var profilePanel: ProfilePanel?
    @State private var pendingProfilePanel: ProfilePanel?
    @State private var managementPath: [ManagementRoute] = []
    @State private var profilePath: [ProfileDestination] = []
    @State private var configurationReturn: ConfigurationReturn?
    @State private var previewAppearanceAfterDismissal = false
    @State private var chooseLibraryAfterDismissal = false
    @State private var searchServices = false
    @State private var listPosition: String?
    @State private var shelfSpots = ScrollSpots<String>()
    @State private var showCapture = false
    @State private var captureURL = ""
    @State private var editingLayout = false
    @State private var textWidth: CGFloat = 840
    @State private var profileTrial = false

    private func finishLayout() {
        editingLayout = false
        if profileTrial { workspace.back() }
        profileTrial = false
    }

    private var displayName: String {
        let trimmed = assistantName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Spark" : trimmed
    }

    private var offersAssistantShortcut: Bool {
        workspace.selected != nil || workspace.route.space != .review
    }

    private var canOpenConfiguration: Bool {
        isEnabled && session?.busy != true && profilePanel == nil && !showServices &&
            !showSearch && !showCapture && !workspace.showTools && workspace.sharing == nil && workspace.previewTitle == nil &&
            workspace.catalog.audio.failure == nil
    }

    private var workspaceContent: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let showDirectory = workspace.catalog.directory && workspace.libraryScope == "播客"
                && workspace.route.space == .library && workspace.selected == nil && workspace.showsGroups
            let formatting = editingLayout && workspace.selected != nil
            let sidebarVisible = showSidebar && !workspace.focus && !formatting && width >= 960
            let compactMedia = width < 1171 && workspace.selected == nil && ["播客","会议"].contains(workspace.libraryScope)
            let sidebarWidth: CGFloat = compactMedia ? 176 : 212
            let split = prefs.layout.split && workspace.route.inspector == nil && !workspace.focus
                && width - (formatting ? 325 : sidebarVisible ? sidebarWidth : 0) >= 666
            HStack(spacing: 0) {
                if sidebarVisible {
                    sidebar.frame(width: sidebarWidth - 1)
                    Rectangle().fill(Theme.rule).frame(width: 1)
                }
                VStack(spacing: 0) {
                    toolbar(sidebarVisible: sidebarVisible, width: width)
                    Rectangle().fill(workspace.selected == nil ? .clear : Theme.rule).frame(height: 1)
                    InvestmentNoticeBar(workspace: workspace)
                    HStack(spacing: 0) {
                        if let article = workspace.selected {
                            if split {
                                LibraryList(workspace: workspace, position: $listPosition)
                                    .frame(width: 254)
                                Divider()
                            }
                            if let library = workspace.local {
                                LibraryReader(workspace: workspace, article: article, library: library, textWidth: $textWidth)
                                    .id(library.generation.uuidString + article.id)
                            } else {
                                ReaderView(workspace: workspace, article: article, assistantName: displayName, textWidth: $textWidth)
                                    .id(article.id)
                            }
                            if formatting {
                                Divider()
                                ReadingPanel(textWidth: textWidth, brief: article.id == "brief", podcast: workspace.local != nil && article.kind == "播客", done: finishLayout).frame(width: 324)
                            } else if let inspector = workspace.route.inspector {
                                Divider()
                                inspectorPanel(inspector, article: article).frame(width: width >= 960 ? 284 : 240)
                            }
                        } else {
                            if hasPageSearch, !workspace.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                SearchPage(workspace: workspace) { searchServices = true; showServices = true }
                            } else { page }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(showDirectory)
            .accessibilityHidden(showDirectory)
            .overlay(alignment: .trailing) {
                if showDirectory {
                    ZStack(alignment: .trailing) {
                        Color.black.opacity(0.12).onTapGesture { workspace.catalog.directory = false }
                        PodcastDirectoryDrawer(ws: workspace).frame(width: 340)
                            .frame(maxHeight: .infinity).background(Theme.paper)
                            .contentShape(Rectangle())
                    }
                }
            }
            .sheet(item: $profilePanel, onDismiss: profilePanelDidDismiss) { panel in
                // Derive presentation size from the host, including on the first frame.
                profilePresentation(panel, hostSize: geometry.size)
            }
            .sheet(isPresented:Binding(get:{ workspace.showTools },set:{ workspace.showTools = $0 })) {
                if let jobs = workspace.jobs, let library = workspace.local {
                    LibraryTools(workspace:workspace,library:library,jobs:jobs,tab:workspace.toolTab)
                }
            }
            .environment(\.libraryToolsHostWidth, width)
        }
    }

    /// Split from `body` so the compiler can type-check it in reasonable time.
    private var presentedContent: some View {
        workspaceContent
        .environment(episodeMenu)
        .ignoresSafeArea(.container, edges: .top)
        .onPreferenceChange(InlinePodcastPlayerID.self) { inlinePodcastPlayerID = $0 }
        .safeAreaInset(edge: .bottom, spacing: 0) { episodeSupplementStatus }
        .safeAreaInset(edge:.bottom) {
            let audio = workspace.catalog.audio
            if workspace.selected?.kind != "播客", let id = audio.active, id != inlinePodcastPlayerID,
               let item = workspace.articles.first(where: { $0.id == id }) {
                HStack(spacing:18) {
                    Text(item.title).lineLimit(1)
                    Spacer()
                    ShelfPlayer(workspace:workspace,article:item,mini:true).frame(width:310)
                    Button("关闭播放器",systemImage:"xmark") { audio.dismiss() }.labelStyle(.iconOnly).buttonStyle(.plain)
                }.padding(.horizontal,24).frame(height:52).background(Theme.soft)
            }
        }
        .alert("无法播放",isPresented:Binding(get:{workspace.catalog.audio.failure != nil},set:{if !$0 { workspace.catalog.audio.failure=nil }})) {
            Button("好") {}
        } message: { Text(workspace.catalog.audio.failure ?? "") }
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .tint(prefs.control)
        .sheet(item: $episodeMenu.confirmation) { request in
            VStack(alignment: .leading, spacing: 14) {
                Text(request.rewrite || request.clip ? "允许发送文章正文？" : "允许发送节目文稿？").font(.headline)
                Text(request.title).fontWeight(.medium)
                Text(request.disclosure).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { episodeMenu.confirmation = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(request.rewrite ? "发送并重写摘要" : "发送并\(request.action.title)") { episodeMenu.confirm(request, in: workspace) }
                }
            }
            .padding(20)
            .frame(width: 420, alignment: .leading)
        }
        .onChange(of: episodeMenu.running?.busy) { episodeMenu.finishIfIdle() }
        .sheet(isPresented: $showServices) { ServicePanel(workspace: workspace,initialTab:searchServices ? "统一搜索":"连接") }
        .onChange(of:showServices) { if !showServices { searchServices = false } }
        .sheet(item: Binding(get: { workspace.sharing }, set: { workspace.sharing = $0 })) { article in
            ServicePanel(workspace: workspace, sharedArticle: article)
        }
    }

    var body: some View {
        presentedContent
        .modifier(TrashQuestion(workspace: workspace))
        .sheet(isPresented: $showSearch) { searchSheet }
        .sheet(item: Binding(get: { workspace.research.capture }, set: { workspace.research.capture = $0 })) {
            InvestmentCaptureSheet(workspace: workspace, capture: $0)
        }
        .sheet(isPresented: Binding(get: { workspace.research.creating }, set: { workspace.research.creating = $0 })) {
            InvestmentInfoForm(store: workspace.research, entry: nil) { workspace.open(project: $0) }
        }
        .sheet(isPresented: Binding(get: { workspace.research.listing }, set: { workspace.research.listing = $0 })) {
            InvestmentListSheet(store: workspace.research) { workspace.open(project: $0) }
        }
        .sheet(isPresented: Binding(get: { workspace.research.intaking }, set: { workspace.research.intaking = $0 })) {
            InvestmentIntakeSheet(store: workspace.research, project: nil)
        }
        .task(id: [workspace.local?.generation] + workspace.services.map(\.connectionSession)) { await workspace.research.load() }
        .sheet(isPresented: $showCapture) { captureSheet }
        .onDisappear { workspace.catalog.audio.close() }
        .modifier(VaultGuard(session: workspace.vault))
        .task(id:ObjectIdentifier(workspace)) {
            guard let jobs = workspace.jobs else { return }
            defer { jobs.task?.cancel() }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(3600)) } catch { return }
                if let library = workspace.local, BackgroundRefresh.target(.standard) == library.location,
                   BackgroundRefresh.job.status == .enabled {
                    if !jobs.busy, let fresh = try? await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library) { workspace.reload(fresh) }
                    continue
                }
                if !jobs.busy {jobs.run(jobs.scheduledFeeds(),workspace:workspace,scheduled:true)}
            }
        }
        .sheet(isPresented: Binding(
            get: { workspace.previewTitle != nil },
            set: { if !$0 { workspace.previewTitle = nil } }
        )) {
            if let title = workspace.previewTitle { preview(title) }
        }
        .background {
            if offersAssistantShortcut {
                WorkspaceKeyEquivalents(
                    assistantAction: openAssistant
                ).frame(width: 1, height: 1).accessibilityHidden(true)
            }
            ForEach(Array(Space.allCases.enumerated()), id: \.element) { index, space in
                Button(space.rawValue) {
                    if workspace.libraryScope == "播客" { workspace.catalog.directory = false }
                    editingLayout = false
                    if space == .library { workspace.libraryScope = "全部"; workspace.resetFilters() }
                    if space == .profile || space == .library { clearManagement() }
                    workspace.go(space)
                }.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .hidden().accessibilityHidden(true)
            }
        }
        .focusedSceneValue(\.openConfiguration, canOpenConfiguration ? ConfigurationAction(workspace:ObjectIdentifier(workspace), perform:openConfiguration) : nil)
        .onAppear {
            if ReaderPreferences.preview && !CommandLine.arguments.contains("--sample-shelves") && workspace.selected == nil {
                workspace.open(workspace.evidence)
                editingLayout = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .personalResearch)) { note in
            guard let folder = note.object as? URL, workspace.local?.location.folder == folder else { return }
            Task { await workspace.research.reloadLocal() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .personalWrote)) { note in
            guard let folder = note.object as? URL, workspace.local?.location.folder == folder else { return }
            workspace.journal?.reread()
            workspace.restoreReading()
            workspace.rescanWhenIdle()
        }
        .onChange(of: workspace.route) { _, route in
            if route.articleID == nil || route.inspector != nil { editingLayout = false }
            if route.space != .profile {
                configurationReturn = nil
                clearManagement()
            }
        }
        .onChange(of: editingLayout) { _, editing in
            if !editing { profileTrial = false }
        }
        .onExitCommand {
            if workspace.libraryScope == "播客", workspace.catalog.directory { workspace.catalog.directory = false }
            else if editingLayout { finishLayout() }
            else if workspace.focus { workspace.focus = false }
            else if let inspector = workspace.route.inspector { workspace.toggleInspector(inspector) }
            else { goBack() }
        }
    }

    @ViewBuilder private var episodeSupplementStatus: some View {
        if episodeMenu.running != nil || episodeMenu.result != nil {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 10) {
                    if let jobs = episodeMenu.running {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(episodeMenu.progressLabel)
                        if !jobs.importProgress.isEmpty {
                            Text(jobs.importProgress).foregroundStyle(.secondary)
                        }
                    } else if let result = episodeMenu.result {
                        Text(result)
                        Spacer()
                        Button("关闭任务提示", systemImage: "xmark") { episodeMenu.result = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
            }
            .background(Theme.paper)
        }
    }

    @ViewBuilder private var refreshActions: some View {
        Button("刷新订阅…") { workspace.jobs?.presentedFeeds=[]; workspace.jobs?.wantsRefresh=true; workspace.tools("订阅") }
        Button("重新扫描本机文件") { session?.refresh() }
    }

    private func toolbar(sidebarVisible: Bool, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            if !sidebarVisible {
                Color.clear.frame(width: 68, height: 1).accessibilityHidden(true)
            }
            let canReturn = configurationReturn != nil || workspace.canGoBack || workspace.focus || !managementPath.isEmpty || !profilePath.isEmpty || openVaultItem != nil
            if !canReturn || workspace.selected == nil {
                if width >= 960 {
                    toolbarButton(sidebarVisible ? "隐藏侧栏" : "显示侧栏", symbol: "sidebar.left") { showSidebar.toggle() }
                } else {
                    Menu {
                        ForEach(Space.allCases, id: \.self) { space in
                            Button(space.rawValue, systemImage: space.symbol) {
                                // 「书架」 is the shelf itself, also when a meetings or podcasts page is open.
                                if space == .library { clearManagement(); workspace.resetFilters(); workspace.libraryScope = "全部" }
                                workspace.go(space)
                            }
                            // The pages with rows of their own in the sidebar, which this menu stands in for.
                            if space == .library {
                                ForEach(Article.sidebarShelves, id: \.self) { scope in
                                    Button(scope, systemImage: scope == "会议" ? "calendar" : "mic") {
                                        clearManagement(); workspace.resetFilters(); workspace.libraryScope = scope; workspace.go(.library)
                                    }
                                }
                            }
                        }
                        if workspace.research.available { Button("研究项目", systemImage: "folder") { workspace.open(project: ProjectsPage.route, fresh: true) } }
                        if workspace.isLocal { Button("浏览来源", systemImage: "square.stack") { workspace.open(project: SourcesPage.route, fresh: true) } }
                        if let vault = workspace.vault, vault.box != nil {
                            Button("保险箱", systemImage: vault.unlocked ? "lock.open" : "lock") { workspace.open(project: VaultPanel.route, fresh: true) }
                        }
                    } label: {
                        ToolbarIcon(symbol: "sidebar.left").frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("导航")
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            if canReturn {
                toolbarButton("返回", symbol: "chevron.left") {
                    editingLayout = false
                    goBack()
                }
                .keyboardShortcut("[", modifiers: .command)
            }
            if workspace.selected != nil {
                // From a meeting or a podcast this leads back to its own page, not to the shelf.
                let own = workspace.route.space == .library
                    ? Article.sidebarShelves.first { $0 == workspace.libraryScope && $0 == workspace.selected?.kind } : nil
                Button {
                    workspace.resetFilters()
                    workspace.libraryScope = own ?? "全部"
                    workspace.go(.library)
                } label: {
                    HStack(spacing: 8) {
                        ToolbarIcon(symbol: "books.vertical")
                        if let article = workspace.selected, article.kind == "播客" {
                            HStack(spacing: 8) {
                                Text("播客").fontWeight(.medium).fixedSize()
                                Text("/").foregroundStyle(Theme.muted).accessibilityHidden(true)
                                Text(article.source).lineLimit(1).truncationMode(.middle)
                            }.font(.system(size: 13))
                        } else {
                            Text(own ?? (workspace.category ? "书架" : workspace.local?.location.folder.lastPathComponent ?? "全部资料"))
                                .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        }
                    }.padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
                }.help("打开" + (own ?? "统一书架"))
            }
            Spacer()
            if let article = workspace.selected {
                if workspace.isLocal && workspace.bilingualArticleID == article.id && workspace.episodeLanguageID != article.id {
                    let language = Binding(get: { workspace.readingLanguage }, set: { workspace.readingLanguage = $0 })
                    ViewThatFits(in: .horizontal) {
                        ReadingLanguageControl(language: language)
                        Picker("阅读语言", selection: language) {
                            Text("中文").tag("zh")
                            Text("原文").tag("en")
                            Text("对照").tag("both")
                        }.secondaryPicker().pickerStyle(.menu).labelsHidden().menuIndicator(.visible).fixedSize()
                    }.buttonStyle(.automatic).layoutPriority(1).help("切换中文、原文或对照")
                }
                if let library = workspace.local, article.kind != "简报", !workspace.focus {
                    ReaderRelationButton(workspace: workspace, library: library, articleID: article.id, index: relationIndex)
                }
                if workspace.isLocal { MaterialButton(workspace:workspace,article:article) }
                Button {
                    if editingLayout { finishLayout() }
                    else {
                        workspace.route.inspector = nil
                        workspace.focus = false
                        editingLayout = true
                    }
                } label: {
                    Text("Aa").frame(width: 36, height: 36)
                        .foregroundStyle(editingLayout ? prefs.accent : Theme.ink)
                        .background(editingLayout ? Theme.soft : .clear, in: .rect(cornerRadius: 8))
                }
                .accessibilityLabel("阅读版式")
                .help("阅读版式")
                toolbarButton(workspace.stars.contains(article.id) ? "取消星标" : "加星标",
                              symbol: workspace.stars.contains(article.id) ? "star.fill" : "star") {
                    workspace.toggleFlag(article,star:true)
                }
                readerMenu(article)
                Button(action: openAssistant) {
                    HStack(spacing: 8) {
                        SparkMark().fill(prefs.signal).frame(width: 18, height: 18).accessibilityHidden(true)
                        Text(displayName)
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .foregroundStyle(prefs.accent)
                .help("打开\(displayName)（⌘J）")
                if workspace.isLocal {
                    toolbarButton("目录和笔记", symbol: "sidebar.right") {
                        let covered = workspace.focus || workspace.route.inspector != nil
                        if covered { workspace.showColumn(true, prefs) }
                        workspace.columnRequest = .init(open: covered)
                    }
                    .publicSceneIdentifier("reader.column", label: "目录和笔记")
                } else {
                    toolbarButton("我的笔记", symbol: "note.text") { workspace.toggleInspector(.notes) }
                }
            } else {
                pageTools(width - (sidebarVisible ? 212 : 0))
            }
        }
        .font(.system(size: 14))
        .buttonStyle(.plain)
        .padding(.horizontal, 22)
        .frame(height: 59)
        .background(Theme.paper)
        .background {
            if workspace.selected != nil {
                Button("搜索", action: { showSearch = true }).keyboardShortcut("k").hidden()
            }
        }
    }

    /// The search field, collecting, settings and the right column of a page.
    @ViewBuilder private func pageTools(_ width: CGFloat) -> some View {
        if workspace.jobs?.busy == true { Button("更新中…") { workspace.tools("订阅") }.foregroundStyle(prefs.accent) }
        if !workspace.selection.isEmpty, workspace.route.space != .review {
            Button { workspace.askAboutSelection() } label: {
                Text("本次复盘 \(workspace.selection.count)").foregroundStyle(prefs.accent).padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
            }
        }
        if hasPageSearch { searchField.frame(width: min(280, width * 0.34)) }
        Menu {
            if workspace.isLocal {
                ForEach(LibraryTools.panes, id: \.self) { pane in Button(pane + "…") { workspace.tools(pane) } }
            } else { Button("链接…") { showCapture = true } }
        } label: { ToolbarIcon(symbol: "plus").frame(width: 36, height: 36).contentShape(Rectangle()) }
        .menuStyle(.button).menuIndicator(.hidden).fixedSize().accessibilityLabel("收录").help("收录")
        Menu {
            if workspace.isLocal {
                Button("订阅与任务") { workspace.tools("订阅") }
                refreshActions
                Divider()
            }
            Button("资料来源…") { profilePanel = .sources }
            if workspace.isLocal { Button("资料与服务…") { profilePanel = .connection } }
            Button("外观设置…") { profilePanel = .appearance }
            if let session { Button("打开资料库…") { session.choose() } }
        } label: { ToolbarIcon(symbol: "ellipsis").frame(width: 36, height: 36).contentShape(Rectangle()) }
        .menuStyle(.button).menuIndicator(.hidden).fixedSize().accessibilityLabel("设置与任务").help("设置与任务")
        if hasPageColumn, width >= PageShape.minimum {
            let isOpen = prefs.layout.column != false
            toolbarButton(isOpen ? "收起右栏" : "显示右栏", symbol: "右栏") { prefs.layout.column = !isOpen }
                .accessibilityIdentifier("page.column")
        }
    }

    /// On the shelf the words narrow the open list. Elsewhere the results take the place of the page.
    private var searchesShelf: Bool { workspace.route.space == .library && workspace.route.project == nil && managementPath.isEmpty }
    /// The vault has a search of its own, and its words must not reach the library.
    private var hasPageSearch: Bool { workspace.selected == nil && workspace.route.project != VaultPanel.route }

    private var searchesSources: Bool { workspace.route.project == SourcesPage.route && managementPath.isEmpty }

    private var hasPageColumn: Bool {
        guard workspace.search.isEmpty || searchesShelf else { return false }
        if workspace.route.space == .library, managementPath.isEmpty, let project = workspace.route.project {
            return ![VaultPanel.route, InvestmentPortfolioPage.route].contains(project)
        }
        return workspace.route.space == .today || workspace.route.space == .review ||
            searchesShelf && !workspace.showsGroups && workspace.shelfServiceLocation == .local && !(workspace.isLocal && workspace.libraryScope == "与我共享")
    }

    private var searchField: some View {
        let words = searchesShelf ? $workspace.shelfQuery : searchesSources ? $workspace.sourceQuery : $workspace.search
        let prompt = searchesShelf ? ShelfPage.prompt(workspace.libraryScope) : searchesSources ? "搜索来源" : "搜索资料"
        return HStack(spacing: 7) {
            ToolbarIcon(symbol: "magnifyingglass").foregroundStyle(Theme.muted)
            TextField(prompt, text: words, prompt: Text(prompt).foregroundColor(Theme.muted))
                .textFieldStyle(.plain).focused($searching)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(prompt)
                .accessibilityIdentifier("library.search")
                .accessibilityHint("按 Command K 搜索，按 Escape 清除或离开搜索")
                .onExitCommand {
                    if words.wrappedValue.isEmpty { searching = false } else { words.wrappedValue = "" }
                }
            if !words.wrappedValue.isEmpty {
                Button("清空搜索", systemImage: "xmark.circle.fill") {
                    words.wrappedValue = ""
                    searching = true
                }.labelStyle(.iconOnly).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 11).frame(height: 34)
        .background(Theme.soft, in: Capsule())
        .overlay { Capsule().stroke(searching ? prefs.signal : .clear, lineWidth: 1.5) }
        .background { Button("搜索资料") { workspace.shelfSearchRequest += 1 }.keyboardShortcut("k").hidden().accessibilityHidden(true) }
        .onChange(of: workspace.shelfSearchRequest) { searching = true }
    }

    private func readerMenu(_ article: Article) -> some View {
        Menu {
            if workspace.isLocal {
                Button(workspace.later.contains(article.id) ? "移出稍后再读" : "稍后再读",
                       systemImage: workspace.later.contains(article.id) ? "bookmark.fill" : "bookmark") {
                    workspace.toggleFlag(article, star: false)
                }
                Button("编辑", systemImage: "square.and.pencil") { workspace.tools("编辑") }
            }
            if workspace.canShare(article) {
                Button("分享…", systemImage: "square.and.arrow.up") { workspace.share(article) }
            }
            if let address = article.meta.episodeURL, LocalTasks.valid(address) {
                Button("原网页", systemImage: "safari") { openURL(address) }
                    .disabled(!ReaderPreferences.allowsBrowser)
            }
            Button(workspace.focus ? "退出专注" : "专注阅读", systemImage: "viewfinder") {
                workspace.route.inspector = nil
                editingLayout = false
                workspace.focus.toggle()
            }
            if article.kind == "播客" || !episodeMenu.actions(for: article, in: workspace).isEmpty, workspace.isLocal {
                Divider()
                if article.kind == "播客" {
                    Button("节目资料", systemImage: "info.circle") { workspace.episodeInfoRequest = UUID() }
                }
                episodeMenu.buttons(for: article, in: workspace)
            }
            if workspace.canTrash(article) {
                Divider()
                TrashArticleButton(ws: workspace, x: article)
            }
        } label: {
            ToolbarIcon(symbol: "ellipsis")
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        // A borderless menu shrinks to its icon and ignores the frame above.
        .menuStyle(.button).buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .tint(nil)
        .accessibilityLabel("更多")
        .publicSceneIdentifier("reader.more", label: "更多")
        .help("更多")
    }

    private func toolbarButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ToolbarIcon(symbol: symbol)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .help(title)
    }

    private func openAssistant() {
        workspace.activateReviewAssistant()
    }

    private var captureSheet: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("收录").font(.title2.bold())
            Text("把网址加入本窗口的示例书架。").foregroundStyle(Theme.muted)
            TextField("https://", text: $captureURL).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showCapture = false }.keyboardShortcut(.cancelAction)
                Button("存为链接") {
                    if workspace.captureLink(captureURL) {
                        captureURL = ""
                        showCapture = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Workspace.webURL(captureURL) == nil)
            }
        }
        .padding(24).frame(width: 425)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 43).accessibilityHidden(true)
            HStack(spacing: 9) {
                SparkMark()
                    .fill(prefs.signal)
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)
                Text("Spark")
                    .font(.custom("Georgia-Bold", fixedSize: 23))
                    .tracking(-0.6)
            }
            .frame(height: 31)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 9)
            .padding(.top, 11)
            .padding(.bottom, 25)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    primary(.today)
                    primary(.library)
                    ForEach(Article.sidebarShelves, id: \.self) { collection($0, symbol: $0) }
                    primary(.review)

                    sidebarHeading("收藏")
                    collection("星标", symbol: "star")
                    collection("稍后再读", symbol: "bookmark")
                    navigation("读书笔记", systemImage: "note.text", selected: showsNotes) { workspace.show(.page(.notes), fresh: true) }
                    if !workspace.isLocal || !workspace.services.isEmpty { collection("与我共享", symbol: "与我共享") }
                    if workspace.isLocal { collection("最近阅读", symbol: "最近阅读") }
                    if !workspace.isLocal { collection("主题", symbol: "number") }
                    navigation("报告", systemImage: "doc.text", selected: showsReports) { workspace.show(.page(.reports), fresh: true) }
                    if let vault = workspace.vault, vault.box != nil {
                        navigation("保险箱", systemImage: vault.unlocked ? "保险箱已打开" : "保险箱",
                                   selected: workspace.route.project == VaultPanel.route,
                                   spoken: vault.unlocked ? "已解锁" : "已锁定") {
                            workspace.open(project: VaultPanel.route, fresh: true)
                        }
                    }

                    if workspace.research.available || !workspace.research.entries.isEmpty || !workspace.research.unreadable.isEmpty {
                        sidebarHeading("研究")
                        let alerts = workspace.research.active.reduce(0) { $0 + $1.project.openSignals.count }
                        let project = workspace.route.project
                        navigation("研究项目", systemImage: "研究项目", selected: project == ProjectsPage.route || project != nil && !Self.pages.contains(project),
                                   status: alerts == 0 ? nil : "\(alerts) 条提醒") {
                            workspace.open(project: ProjectsPage.route, fresh: true)
                        }
                        navigation("组合与复盘", systemImage: "chart.pie", selected: project == InvestmentPortfolioPage.route) {
                            workspace.open(project: InvestmentPortfolioPage.route, fresh: true)
                        }
                    }

                    if workspace.isLocal {
                        sidebarHeading("来源")
                        navigation("浏览来源", systemImage: "来源", selected: workspace.route.project == SourcesPage.route ||
                                   workspace.scopedFolder != nil && workspace.route.space == .library && workspace.route.project == nil) {
                            workspace.open(project: SourcesPage.route, fresh: true)
                        }
                    } else { sidebarHeading("固定来源") }
                    ForEach(workspace.isLocal ? [] : [Article.samples[2], workspace.evidence, Article.podcast]) { article in
                        Button {
                            workspace.resetFilters()
                            workspace.libraryScope = article.source
                            workspace.go(.library)
                            workspace.open(article)
                        } label: {
                            Text(article.source)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 37, alignment: .leading)
                                .padding(.horizontal, 10)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.never)
            navigation("我的", systemImage: Space.profile.symbol, selected: workspace.route.space == .profile) {
                clearManagement()
                workspace.go(.profile)
            }
            .padding(.bottom, 18)
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .background(Theme.sidebar)
    }

    /// Pages of the library that are opened like a project.
    private static let pages: Set<String?> = [ProjectsPage.route, InvestmentPortfolioPage.route, SourcesPage.route, VaultPanel.route]

    private func sidebarHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted)
            .padding(.top, 16).padding(.leading, 10).padding(.bottom, 5)
            .accessibilityAddTraits(.isHeader)
    }

    private func primary(_ space: Space) -> some View {
        navigation(space.rawValue, systemImage: space.symbol,
                   selected: workspace.route.space == space && workspace.route.project == nil &&
                       (space != .library || Article.categories.contains(workspace.libraryScope) &&
                           !Article.sidebarShelves.contains(workspace.libraryScope)) &&
                       (space != .review || !showsNotes && !showsReports),
                   status: space == .review ? reviewStatus : nil) {
            if space == .library { workspace.resetFilters(); workspace.libraryScope = "全部" }
            workspace.go(space)
        }
    }

    private func collection(_ scope: String, title: String? = nil, symbol: String) -> some View {
        navigation(title ?? scope, systemImage: symbol,
                   selected: workspace.route.space == .library && workspace.route.project == nil && workspace.libraryScope == scope) {
            workspace.resetFilters()
            workspace.libraryScope = scope
            workspace.go(.library)
        }
    }

    private var showsNotes: Bool { workspace.route.space == .review && workspace.reviewPlace == .page(.notes) }
    private var showsReports: Bool { workspace.route.space == .review && workspace.reviewPlace == .page(.reports) }

    private var reviewStatus: String? {
        guard let review = workspace.jobs?.review else { return nil }
        return review.pending ? "正在处理" : (review.unseen ? "有新结果" : nil)
    }

    /// `spoken` is a state that the icon already shows. It is only read out and shown as a hint.
    private func navigation(_ title: String, systemImage: String, selected: Bool, status: String? = nil,
                            spoken: String? = nil,
                            action: @escaping () -> Void) -> some View {
        Button {
            clearManagement()
            action()
        } label: {
            HStack(spacing: 11) {
                ToolbarIcon(symbol: systemImage).frame(width: 18).foregroundStyle(selected || prefs.green ? prefs.signal : Theme.ink)
                Text(title).lineLimit(1).truncationMode(.middle).foregroundStyle(selected ? prefs.accent : Theme.ink)
                if let status {
                    Spacer(minLength: 0)
                    Text(status).font(.system(size: 11)).foregroundStyle(prefs.accent).lineLimit(1).fixedSize()
                }
            }
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .padding(.horizontal, 10)
                .background(selected ? Theme.selection : Color.clear, in: .rect(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(status ?? spoken ?? "")
        .help(spoken ?? "")
        .accessibilityIdentifier("navigation."+title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var page: some View {
        switch workspace.route.space {
        case .library:
            if let route = managementPath.last {
                management(route).id(route.isPublic ? .subscriptions : route)
            } else if workspace.route.project == InvestmentPortfolioPage.route {
                InvestmentPortfolioPage(workspace: workspace)
            } else if workspace.route.project == VaultPanel.route, let vault = workspace.vault {
                VaultPanel(library: workspace.local?.location.folder, session: vault)
                    .id(ObjectIdentifier(workspace))
            } else if workspace.route.project == ProjectsPage.route {
                ProjectsPage(workspace: workspace)
            } else if workspace.route.project == SourcesPage.route {
                SourcesPage(workspace: workspace)
            } else if let project = workspace.route.project {
                InvestmentPage(workspace: workspace, id: project).id(project)
            } else {
                ShelfView(workspace: workspace, position: $listPosition, spots: shelfSpots, discover: navigateManagement)
            }
        case .today:
            TodayView(workspace: workspace)
        case .review:
            ReviewDesk(workspace: workspace, relationIndex: relationIndex)
        case .profile:
            if let route = managementPath.last {
                management(route).id(route.isPublic ? .subscriptions : route)
            } else {
                ProfilePage(workspace: workspace, session: session, assistantName: displayName,
                            path: $profilePath, tab: $workspace.profileTab, navigate: navigateManagement) { profilePanel = $0 }
            }
        }
    }

    private func clearManagement() {
        profilePath.removeAll()
        managementPath.removeAll()
    }

    private func openConfiguration() {
        guard canOpenConfiguration, NSApp.keyWindow?.isSheet != true,
              NSApp.keyWindow?.attachedSheet == nil else { return }
        if (workspace.route.space != .profile || workspace.route.articleID != nil), configurationReturn == nil {
            configurationReturn = ConfigurationReturn(workspace)
        }
        clearManagement()
        editingLayout = false
        workspace.focus = false
        workspace.location = nil
        workspace.route = Destination(space: .profile)
    }

    private func navigateManagement(_ route: ManagementRoute) {
        if workspace.route.space == .library, !route.isPublic {
            workspace.go(.profile)
            managementPath = [route]
        } else if route.isPublic, managementPath.last?.isPublic == true {
            managementPath[managementPath.count - 1] = route
        } else if let index = managementPath.firstIndex(of: route) {
            managementPath = Array(managementPath.prefix(index + 1))
        } else {
            managementPath.append(route)
        }
    }

    @ViewBuilder private func management(_ route: ManagementRoute) -> some View {
        let present: (ProfilePanel) -> Void = { profilePanel = $0 }
        let back: () -> Void = { if !managementPath.isEmpty { managementPath.removeLast() } }
        let previous: String = switch managementPath.dropLast().last {
        case .jobs: "任务中心"
        case .sync: "连接与同步"
        case .team: "Spark Team"
        case .subscriptions: "公共订阅"
        case .square: "广场"
        case nil: workspace.route.space != .library ? "我的"
            : Article.sidebarShelves.first { $0 == workspace.libraryScope } ?? "书架"
        }
        switch route {
        case .jobs:
            ManagementJobs(workspace: workspace, present: present, back: back, backTitle: previous)
        case .sync:
            ManagementSync(workspace: workspace, navigate: navigateManagement, present: present, back: back, backTitle: previous)
        case .subscriptions, .square:
            ManagementSubscriptions(workspace: workspace, route: route, backTitle: previous,
                                    navigate: navigateManagement, back: back)
        case .team(let id):
            if let link = workspace.services.first(where: { $0.id == id && $0.info.service == "team" }) {
                ManagementTeam(workspace: workspace, link: link, navigate: navigateManagement, present: present, back: back, backTitle: previous)
                    .id(link.connectionSession)
            } else {
                Button("连接已断开，返回我的", action: back)
            }
        }
    }

    /// The vault, while one of its articles is open.
    private var openVaultItem: VaultSession? {
        guard workspace.route.project == VaultPanel.route, let vault = workspace.vault, vault.item != nil else { return nil }
        return vault
    }

    private func goBack() {
        if let openVaultItem {
            openVaultItem.close()
            return
        }
        if workspace.selected == nil, !managementPath.isEmpty {
            managementPath.removeLast()
        } else if workspace.route.space == .profile, workspace.selected == nil, !profilePath.isEmpty {
            profilePath.removeLast()
        } else if workspace.route.space == .profile, workspace.route.articleID == nil,
                  let previous = configurationReturn {
            configurationReturn = nil
            previous.restore(in: workspace)
        } else {
            workspace.back()
        }
    }

    private func profilePanelDidDismiss() {
        if chooseLibraryAfterDismissal {
            chooseLibraryAfterDismissal = false
            session?.choose()
            return
        }
        if let pendingProfilePanel {
            self.pendingProfilePanel = nil
            profilePanel = pendingProfilePanel
            return
        }

        guard previewAppearanceAfterDismissal else { return }
        previewAppearanceAfterDismissal = false
        if workspace.selected != nil {
            editingLayout = true
            return
        }
        guard let article = workspace.isLocal ? workspace.articles.first : workspace.evidence else { return }
        workspace.open(article)
        profileTrial = true
        editingLayout = true
    }

    @ViewBuilder private func profilePresentation(_ panel: ProfilePanel, hostSize: CGSize) -> some View {
        switch panel {
        case .appearance:
            ProfileAppearancePanel(canPreview: !workspace.articles.isEmpty) {
                previewAppearanceAfterDismissal = true
                profilePanel = nil
            }
        case .sources:
            profileSourcesPresentation
        case .connection, .teamConnection, .search, .tasks:
            ServicePanel(workspace: workspace, initialTab: panel.serviceTab,
                         initialConnectionMethod: panel.connectionMethod)
        case .devices(let id):
            if let link = workspace.services.first(where: { $0.id == id }),
               ProfileIdentity(link: link).canManageDevices {
                ProfileDevicePanel(link: link).id(link.connectionSession)
            }
        case .models:
            ProfileModelPanel(jobs: workspace.jobs, assistantName: $assistantName, hostSize: hostSize)
        case .privacy:
            if let library = workspace.local { PrivacySection(workspace: workspace, library: library) }
        case .publicSubscriptions:
            PublicSubscriptionViews(workspace: workspace)
                .frame(width: min(940, max(480, hostSize.width - 96)))
        case .personal:
            PersonalPanel(share: .shared, current: workspace.local?.location)
        case .captionRelay(let id):
            CaptionRelayPanel(links: workspace.services.filter(\.info.canUseRelays), account: id)
        case .closing(let id):
            if let link = workspace.services.first(where: { $0.id == id && $0.info.service == "cloud" }) {
                if link.info.canManageAccount {
                    CloudAccountPanel(link: link).id(link.connectionSession)
                } else {
                    ProfileClosingPanel(account: ProfileIdentity(link: link), local: workspace.local)
                }
            }
        }
    }

    private var profileSourcesPresentation: some View {
        ProfileSourcesPanel(workspace: workspace,
                            chooseLibrary: session == nil ? nil : chooseProfileLibrary,
                            openLibrary: browseProfileLibrary,
                            openService: browseProfileService,
                            manage: manageProfileConnections)
    }

    private func chooseProfileLibrary() {
        chooseLibraryAfterDismissal = true
        profilePanel = nil
    }

    private func browseProfileLibrary() {
        profilePanel = nil
        workspace.resetFilters()
        workspace.libraryScope = "全部"
        workspace.go(.library)
    }

    private func browseProfileService(_ service: ServiceLink) {
        profilePanel = nil
        workspace.go(.profile)
        clearManagement()
        if service.info.service == "team" {
            navigateManagement(.team(service.id))
        } else {
            profilePath = [.cloudDesk(service.id)]
        }
    }

    private func manageProfileConnections() {
        pendingProfilePanel = .connection
        profilePanel = nil
    }

    private func inspectorPanel(_ inspector: Inspector, article: Article) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(inspector == .assistant ? displayName : inspector.rawValue).font(.headline)
                    Spacer()
                    Button("关闭面板", systemImage: "xmark") { workspace.toggleInspector(inspector) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.cancelAction)
                }
                Text(article.title).font(.subheadline).foregroundStyle(Theme.muted)
                if inspector == .assistant {
                    AssistantBox(workspace: workspace, displayName: displayName) { question, article in
                        workspace.askInReview(question, about: article)
                    }
                } else if workspace.isLocal {
                    if workspace.readerNotes.isEmpty { Text("这篇资料还没有笔记。").foregroundStyle(Theme.muted) }
                    ForEach(workspace.readerNotes) { note in
                        Divider()
                        Button {
                            workspace.readerJump = ReaderJump(target: note.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(note.label).font(.caption).foregroundStyle(prefs.accent)
                                QuoteWords(blocks: QuoteMarkup.folded(QuoteMarkup.blocks(note.quote), characters: 120).blocks, size: 13.5)
                                if !note.comment.isEmpty { CommentBox(text: note.comment, size: 12.5) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain).help("定位原文")
                    }
                } else if article.id == workspace.evidence.id {
                    Text("别把单位成本和总投入混在一起。").textSelection(.enabled)
                    Button("定位批注原文") { workspace.route.paragraph = 1; workspace.location = 1 }
                } else {
                    Text("这篇示例资料还没有笔记。").foregroundStyle(Theme.muted)
                }
            }
            .padding(18)
        }
        .background(Theme.sidebar)
    }

    private var searchSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("搜索资料").font(.title2.bold())
                if workspace.isLocal {
                    Button("统一搜索…") { searchServices = true; showSearch = false; showServices = true }.buttonStyle(.link)
                }
                Spacer()
                Button("关闭") { showSearch = false }.keyboardShortcut(.cancelAction)
            }
            TextField("标题、来源或关键词", text: $sheetWords)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LibraryResults(workspace: workspace, query: sheetWords) { matches in
                    LazyVStack(alignment: .leading) {
                        if matches.isEmpty { Text("没有匹配的资料。").foregroundStyle(Theme.muted) }
                        ForEach(matches) { article in
                            ArticleRow(article: article) { showSearch = false; workspace.open(article) }
                        }
                    }
                }
            }
        }
        .padding(24).frame(width: 520, height: 390)
    }

    private func preview(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2.bold())
            Text("示例预览 · 近 7 天 · \(workspace.previewMaterials.count) 篇资料").foregroundStyle(Theme.muted)
            Text("评估算力成本，要同时看单次推理的能耗和需求增长。")
            Divider()
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(workspace.previewMaterials) { item in Text(item.title).font(.headline) }
                }
            }.frame(maxHeight: 180)
            HStack {
                Spacer()
                Button("取消") { workspace.previewTitle = nil }.keyboardShortcut(.cancelAction)
                Button("保存到书架") { workspace.saveReport(title) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(26).frame(width: 460)
    }
}

@MainActor
struct ConfigurationReturn {
    private let route: Destination
    private let location: Int?
    private let focus: Bool

    init(_ workspace: Workspace) {
        route = workspace.route
        location = workspace.location
        focus = workspace.focus
    }

    func restore(in workspace: Workspace) {
        if let articleID = route.articleID, !workspace.articles.contains(where: { $0.id == articleID }) {
            workspace.route = Destination(space: route.space)
            workspace.location = nil
            workspace.focus = false
        } else {
            workspace.route = route
            workspace.location = location
            workspace.focus = focus
        }
    }
}

private struct WorkspaceKeyEquivalents: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let assistantAction: @MainActor () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.assistant = isEnabled ? assistantAction : nil
    }

    final class KeyView: NSView {
        var assistant: (@MainActor () -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard let window, window.attachedSheet == nil,
                  event.type == .keyDown,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else {
                return super.performKeyEquivalent(with: event)
            }
            guard event.charactersIgnoringModifiers?.lowercased() == "j", let assistant else {
                return super.performKeyEquivalent(with: event)
            }
            if !event.isARepeat { assistant() }
            return true
        }
    }
}

private struct ReadingLanguageControl: View {
    @Binding var language: String
    private let options = [("zh", "中文"), ("en", "原文"), ("both", "对照")]

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.0) { code, title in
                let selected = language == code
                Button { language = code } label: {
                    Text(title)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.ink : Theme.muted)
                        .frame(minWidth: code == "both" ? 78 : 54, minHeight: 24)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Theme.languageSelection)
                                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.ink.opacity(0.06)))
                                    .shadow(color: .black.opacity(0.025), radius: 1, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(2)
        .background(Theme.ink.opacity(0.032), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("阅读语言")
    }
}
