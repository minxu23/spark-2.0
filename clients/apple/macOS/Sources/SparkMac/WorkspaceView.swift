import SwiftUI

struct WorkspaceView: View {
    @Environment(ReaderPreferences.self) private var prefs
    @State private var workspace: Workspace

    let session: LibrarySession?
    init(workspace: Workspace = Workspace(), editingLayout: Bool = false, session: LibrarySession? = nil) {
        self.session = session
        _editingLayout = State(initialValue: editingLayout)
        _workspace = State(initialValue: workspace)
    }

    @AppStorage("demo.assistantName") private var assistantName = "Spark"
    @State private var showSources = false
    @State private var sourceQuery = ""
    @State private var showSidebar = true
    @State private var showSearch = false
    @State private var places = false
    @State private var showServices = false
    @State private var searchServices = false
    @State private var listPosition: String?
    @State private var showCapture = false
    @State private var captureURL = ""
    @State private var editingLayout = false
    @State private var textWidth: CGFloat = 666
    @State private var relatedHint = ""
    @State private var profileTrial = false

    private func finishLayout() {
        editingLayout = false
        if profileTrial { workspace.go(.profile) }
        profileTrial = false
    }

    private var displayName: String {
        let trimmed = assistantName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Spark" : trimmed
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let formatting = editingLayout && workspace.selected != nil
            let sidebarVisible = showSidebar && !workspace.focus && !formatting && width >= 960
            let split = prefs.layout.split && workspace.route.inspector == nil && !workspace.focus
                && width - (formatting ? 325 : sidebarVisible ? 212 : 0) >= 666
            HStack(spacing: 0) {
                if sidebarVisible {
                    sidebar.frame(width: width < 1171 && workspace.category ? 175:211)
                    Rectangle().fill(Theme.rule).frame(width: 1)
                }
                VStack(spacing: 0) {
                    toolbar(sidebarVisible: sidebarVisible, width: width)
                    Rectangle().fill(Theme.rule).frame(height: 1)
                    HStack(spacing: 0) {
                        if let article = workspace.selected {
                            if split {
                                LibraryList(workspace: workspace, position: $listPosition, compact: true)
                                    .frame(width: 254)
                                Divider()
                            }
                            if let library = workspace.local {
                                LibraryReader(workspace: workspace, article: article, library: library, textWidth: $textWidth)
                                    .id(library.generation.uuidString + article.id)
                            } else {
                                ReaderView(workspace: workspace, article: article, assistantName: displayName, allowRelated: !split && !workspace.focus && workspace.route.inspector == nil, textWidth: $textWidth, relatedHint: $relatedHint)
                                    .id(article.id)
                            }
                            if formatting {
                                Divider()
                                ReadingPanel(textWidth: textWidth, relatedHint: split && prefs.layout.related ? "分栏时隐藏推荐" : relatedHint, brief: article.id == "brief", done: finishLayout).frame(width: 324)
                            } else if let inspector = workspace.route.inspector {
                                Divider()
                                inspectorPanel(inspector, article: article).frame(width: width >= 960 ? 284 : 240)
                            }
                        } else {
                            page(wide: width >= 1050, compactReview: width <= 1000)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        }
        .ignoresSafeArea(.container, edges: .top)
        .safeAreaInset(edge:.bottom) {
            let audio = workspace.catalog.audio
            if let id = audio.active, let item = workspace.articles.first(where:{$0.id==id}),
               workspace.selected != nil || workspace.libraryScope != "播客" || workspace.route.space != .library || workspace.catalog.view.filtered || workspace.catalog.view.mode != "首页" || !workspace.shelfQuery.isEmpty {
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
        .sheet(isPresented: $showServices) { ServicePanel(workspace: workspace,initialTab:searchServices ? "统一搜索":"连接") }
        .onChange(of:showServices) { if !showServices { searchServices = false } }
        .sheet(isPresented: $showSearch) { searchSheet }
        .sheet(isPresented: $showCapture) { captureSheet }
        .sheet(isPresented:Binding(get:{ workspace.showTools },set:{ workspace.showTools = $0 })) {
            if let jobs = workspace.jobs, let library = workspace.local {
                LibraryTools(workspace:workspace,library:library,jobs:jobs,tab:workspace.toolTab)
            }
        }
        .onDisappear { workspace.catalog.audio.close() }
        .task(id:ObjectIdentifier(workspace)) {
            guard let jobs = workspace.jobs else { return }
            defer { jobs.task?.cancel() }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(3600)) } catch { return }
                if let library = workspace.local, BackgroundRefresh.target(.standard) == library.location,
                   BackgroundRefresh.service.status == .enabled {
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
            ForEach(Array(Space.allCases.enumerated()), id: \.element) { index, space in
                Button(space.rawValue) {
                    editingLayout = false
                    if space == .library { workspace.libraryScope = "全部"; workspace.resetFilters() }
                    workspace.go(space)
                }.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .hidden().accessibilityHidden(true)
            }
        }
        .onAppear {
            if ReaderPreferences.preview && !CommandLine.arguments.contains("--sample-shelves") && workspace.selected == nil {
                workspace.open(workspace.evidence)
                editingLayout = true
            }
        }
        .onChange(of: workspace.route) { _, route in
            if route.articleID == nil || route.inspector != nil { editingLayout = false }
        }
        .onChange(of: editingLayout) { _, editing in
            if !editing { profileTrial = false }
        }
        .onExitCommand {
            if editingLayout { finishLayout() }
            else if workspace.focus { workspace.focus = false }
            else if let inspector = workspace.route.inspector { workspace.toggleInspector(inspector) }
            else { workspace.back() }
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
            if workspace.canGoBack || workspace.focus {
                toolbarButton("返回", symbol: "chevron.left") {
                    editingLayout = false
                    workspace.back()
                }
                    .keyboardShortcut("[", modifiers: .command)
            } else if width >= 960 {
                toolbarButton(sidebarVisible ? "隐藏侧栏" : "显示侧栏", symbol: "sidebar.left") {
                    showSidebar.toggle()
                }
            } else {
                Menu {
                    ForEach(Space.allCases, id: \.self) { space in
                        Button(space.rawValue, systemImage: space.symbol) { workspace.go(space) }
                    }
                } label: {
                    ToolbarIcon(symbol: "sidebar.left").frame(width: 36, height: 36)
                }
                .accessibilityLabel("导航")
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            Button {
                workspace.resetFilters()
                workspace.libraryScope = "全部"
                workspace.go(.library)
            } label: {
                HStack(spacing: 8) {
                    ToolbarIcon(symbol: "books.vertical")
                    Text(workspace.category ? "书架" : workspace.local?.location.folder.lastPathComponent ?? "全部资料").font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                }.padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
            }.help("打开统一书架")
            Spacer()
            if let article = workspace.selected {
                if workspace.isLocal && workspace.bilingualArticleID == article.id {
                    let language = Binding(get: { workspace.readingLanguage }, set: { workspace.readingLanguage = $0 })
                    ViewThatFits(in: .horizontal) {
                        ReadingLanguageControl(language: language)
                        Picker("阅读语言", selection: language) {
                            Text("中文").tag("zh")
                            Text("英文").tag("en")
                            Text("中英对照").tag("both")
                        }.pickerStyle(.menu).labelsHidden().menuIndicator(.visible).tint(Theme.ink).fixedSize()
                    }.buttonStyle(.automatic).layoutPriority(1).help("切换中文、英文或中英对照")
                }
                if !workspace.isLocal && article.id != "brief" && !workspace.focus && !prefs.layout.split && workspace.route.inspector == nil {
                    Button("相关阅读", systemImage: "rectangle.split.3x1") { prefs.layout.related.toggle() }
                        .labelStyle(.iconOnly).foregroundStyle(prefs.layout.related ? prefs.signal : Theme.muted)
                        .frame(width: 36, height: 36).help("相关阅读")
                }
                toolbarButton(workspace.focus ? "退出专注" : "专注", symbol: "viewfinder") {
                    workspace.route.inspector = nil
                    editingLayout = false
                    workspace.focus.toggle()
                }
                toolbarButton(workspace.stars.contains(article.id) ? "取消星标" : "加星标",
                              symbol: workspace.stars.contains(article.id) ? "star.fill" : "star") {
                    workspace.toggleFlag(article,star:true)
                }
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
                toolbarButton("我的笔记", symbol: "note.text") { workspace.toggleInspector(.notes) }
                if workspace.isLocal { MaterialButton(workspace:workspace,article:article) }
                if workspace.isLocal {
                    Button("编辑") { workspace.tools("编辑") }
                    Button(displayName) { workspace.selection.insert(article.id); workspace.go(.review) }.keyboardShortcut("j")
                }
                if !workspace.isLocal {
                    Button {
                        openAssistant()
                    } label: {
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
                    .keyboardShortcut("j")
                    .help("打开\(displayName)（⌘J）")
                } else {
                    let saved = workspace.later.contains(article.id)
                    toolbarButton(saved ? "移出稍后再读" : "稍后再读", symbol: saved ? "bookmark.fill" : "bookmark") {
                        workspace.toggleFlag(article,star:false)
                    }
                }
            } else {
                if workspace.category && workspace.route.space == .library {
                    Button { workspace.go(.review) } label: {
                        HStack(spacing:9) {
                            SparkMark().fill(prefs.signal).frame(width:18,height:18)
                            Text("本次复盘　\(workspace.selection.count)").foregroundStyle(prefs.accent)
                        }
                    }.padding(.trailing,17)
                    Menu {
                        Button("外观设置") { workspace.go(.profile) }
                        if workspace.isLocal {
                            Button("订阅与任务") { workspace.tools("订阅") }
                            Button("资料与服务…") { showServices = true }
                            Button("收录") { workspace.tools("收录") }
                            refreshActions
                        }
                        if let session { Button("打开资料库…") { session.choose() } }
                    } label: { ToolbarIcon(symbol:"slider.horizontal.3").frame(width:36,height:36) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("设置与任务")
                    Button("搜索资料") { workspace.shelfSearchRequest += 1 }.keyboardShortcut("k").frame(width:0).clipped().opacity(0)
                } else {
                Button { places.toggle() } label: {
                    HStack(spacing: 10) {
                        Circle().fill(prefs.signal).frame(width: 7, height: 7)
                        Text(workspace.isLocal ? "本机资料库" : "3 个位置").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }.padding(.horizontal, 10).frame(height: 36).contentShape(Rectangle())
                }
                .help("资料库位置")
                .popover(isPresented: $places) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(workspace.isLocal ? "本机资料库" : "示例资料位置").font(.headline)
                        if workspace.isLocal {
                            Button("资料与服务…") { places = false; showServices = true }.buttonStyle(.link)
                        }
                        ForEach(workspace.isLocal ? [] : Article.places, id: \.self) { place in
                            Button(place) {
                                places = false
                                workspace.resetFilters()
                                workspace.place = place
                                workspace.libraryScope = "全部"
                                workspace.go(.library)
                            }
                        }
                        if let session {
                            Divider()
                            LibraryActions(session: session).buttonStyle(.link)
                        }
                    }.padding(18).frame(width: 290)
                    .onChange(of: session?.busy) { _, busy in if busy == true { places = false } }
                }
                toolbarButton("搜索资料", symbol: "magnifyingglass") {
                    if workspace.route.space == .library { workspace.shelfSearchRequest += 1 }
                    else { showSearch = true }
                }
                    .keyboardShortcut("k")
                if workspace.isLocal {
                    Button(workspace.jobs?.busy == true ? "更新中…" : "订阅与任务") { workspace.tools("订阅") }
                    toolbarButton("收录", symbol:"plus") { workspace.tools("收录") }
                    Menu {
                        refreshActions
                    } label:{ToolbarIcon(symbol:"arrow.clockwise").frame(width:36,height:36)}
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("刷新").help("刷新订阅或重新扫描本机文件")
                } else { toolbarButton("收录", symbol: "plus") { showCapture = true } }
                }
            }
        }
        .font(.system(size: 14))
        .buttonStyle(.plain)
        .padding(.horizontal, 22)
        .frame(height: 59)
        .background(Theme.paper)
        .background {
            if workspace.selected == nil {
                Button("打开助手", action: openAssistant).keyboardShortcut("j").hidden()
            } else {
                Button("搜索", action: { showSearch = true }).keyboardShortcut("k").hidden()
            }
        }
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
        if workspace.selected != nil { workspace.toggleInspector(.assistant) }
        else { workspace.go(.review) }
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
                VStack(alignment: .leading, spacing: 3) {
                    ForEach([Space.today, .library, .review], id: \.self) { space in
                        navigation(space.rawValue, systemImage: space.symbol,
                                   selected: workspace.route.space == space &&
                                       (space != .library || Article.categories.contains(workspace.libraryScope) && workspace.libraryScope != "报告")) {
                            if space == .library { workspace.resetFilters(); workspace.libraryScope = "全部" }
                            workspace.go(space)
                        }
                    }

                    sidebarHeading("个人收藏")
                    collection("稍后再读", symbol: "bookmark")
                    collection("星标", symbol: "star")
                    collection("我的笔记", symbol: "note.text")
                    if workspace.isLocal { collection("最近阅读", symbol: "clock") }
                    if !workspace.isLocal { collection("主题", symbol: "number") }
                    collection("报告", symbol: "doc.text")

                    if workspace.isLocal {
                        sidebarHeading("资料来源")
                        navigation(workspace.scopedFolder ?? "浏览来源", systemImage: "folder", selected: workspace.scopedFolder != nil && workspace.route.space == .library) {
                            sourceQuery = ""
                            showSources = true
                        }
                        .popover(isPresented: $showSources, arrowEdge: .trailing) {
                            let folders = Set(workspace.articles.map(\.source)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                            let matches = folders.filter { sourceQuery.isEmpty || $0.localizedCaseInsensitiveContains(sourceQuery) }
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("搜索 \(folders.count) 个来源", text: $sourceQuery)
                                if matches.isEmpty { Text("没有匹配的来源").foregroundStyle(.secondary) }
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 2) {
                                        ForEach(matches, id: \.self) { name in
                                            Button {
                                                showSources = false
                                                workspace.resetFilters()
                                                workspace.libraryScope = "folder:" + name
                                                workspace.go(.library)
                                            } label: {
                                                HStack {
                                                    Text(name).lineLimit(1).truncationMode(.middle)
                                                    Spacer()
                                                    if workspace.scopedFolder == name { Image(systemName: "checkmark") }
                                                }.padding(6).contentShape(Rectangle())
                                            }.buttonStyle(.plain).help(name)
                                        }
                                    }
                                }
                            }.padding(14).frame(width: 310, height: 365)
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
                workspace.go(.profile)
            }
            .padding(.bottom, 18)
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .background(Theme.sidebar)
    }

    private func sidebarHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted)
            .padding(.top, 25).padding(.leading, 10).padding(.bottom, 9)
            .accessibilityAddTraits(.isHeader)
    }

    private func collection(_ title: String, symbol: String) -> some View {
        navigation(title, systemImage: symbol,
                   selected: workspace.route.space == .library && workspace.libraryScope == title) {
            workspace.resetFilters()
            workspace.libraryScope = title
            workspace.go(.library)
        }
    }

    private func navigation(_ title: String, systemImage: String, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                ToolbarIcon(symbol: systemImage).foregroundStyle(selected ? prefs.signal : Theme.ink)
                Text(title).lineLimit(1).truncationMode(.middle).foregroundStyle(selected && prefs.green ? prefs.accent : Theme.ink)
            }
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 37, alignment: .leading)
                .padding(.horizontal, 10)
                .background(selected ? Theme.soft : Color.clear, in: .rect(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("navigation."+title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func page(wide: Bool, compactReview: Bool) -> some View {
        switch workspace.route.space {
        case .library:
            LibraryList(workspace: workspace, position: $listPosition, compact: false)
        case .today:
            TodayView(workspace: workspace, wide: wide)
        case .review:
            if workspace.isLocal, let jobs=workspace.jobs {
                ResearchDesk(workspace:workspace,jobs:jobs,name:displayName,compact:compactReview)
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("复盘").font(.system(size: 34, weight: .bold)).accessibilityAddTraits(.isHeader)
                    if workspace.continuing, let original = workspace.articles.first(where: { $0.id == "hypothesis" }) {
                        Button("接续 12 月 8 日的复盘 · " + original.title) { workspace.open(original) }
                            .buttonStyle(.link)
                        Text("原判断 · " + original.sections.joined()).foregroundStyle(Theme.muted)
                    } else if !workspace.isLocal && !workspace.selection.isEmpty {
                        Text("本次复盘 · 已选 \(workspace.selection.count) 篇").font(.headline)
                        ForEach(workspace.selectedMaterials) { article in
                            HStack {
                                Button(article.title) { workspace.open(article) }.buttonStyle(.plain)
                                Spacer()
                                MaterialButton(workspace: workspace, article: article)
                            }
                        }
                        Button("从书架选择") { workspace.go(.library) }.buttonStyle(.link)
                    }
                        AssistantBox(workspace: workspace, displayName: displayName)
                        HStack(spacing: 10) {
                            ForEach(["阅读复盘", "剪藏复盘", "来龙去脉", "观点检验"], id: \.self) { title in
                                Button(title) { workspace.previewTitle = title }.controlSize(.large)
                            }
                        }
                    if workspace.articles.contains(where: { $0.kind == "报告" }) {
                        Divider()
                        Text("最近的复盘").font(.title3.bold())
                    }
                    ForEach(workspace.articles.filter { $0.kind == "报告" }) { article in
                        ArticleRow(article: article) { workspace.open(article) }
                    }
                }
                .padding(32).frame(maxWidth: 850, alignment: .leading).frame(maxWidth: .infinity)
            }
            }
        case .profile:
            @Bindable var settings = prefs
            Form {
                Section("阅读与外观") {
                    Button("阅读版式 · 实时预览") {
                        guard let article = workspace.isLocal ? workspace.articles.first : workspace.evidence else { return }
                        workspace.open(article)
                        profileTrial = true
                        editingLayout = true
                    }
                    .disabled(workspace.articles.isEmpty)
                    Picker("主题色", selection: $settings.green) {
                        Text("强调蓝").tag(false)
                        Text("松绿").tag(true)
                    }.pickerStyle(.segmented).frame(maxWidth: 250)
                }
                Section("阅读助手") {
                    TextField("助手名称", text: $assistantName)
                }
                if let jobs=workspace.jobs {
                    ModelPanel(jobs:jobs)
                    Section("内容更新") {
                        Toggle("生成每日简报",isOn:Binding(get:{jobs.daily},set:{jobs.daily=$0}))
                        Toggle("生成每周复盘",isOn:Binding(get:{jobs.weekly},set:{jobs.weekly=$0}))
                        Text("摘录本机资料。手动刷新可生成每日简报。定时任务在当日 20 点后生成简报，在周末最后一天 20 点后生成周报。每期保留首份，不覆盖编辑。").font(.caption)
                        Button("订阅与任务"){workspace.tools("订阅")}
                    }
                }
                if let library=workspace.local {BackupPanel(library:library)}
                Section("当前资料") {
                    if !workspace.isLocal { Text("内置示例库。报告、星标和阅读位置在当前窗口内保留。") }
                    if let session { LibraryActions(session: session) }
                    if workspace.isLocal { ReadingImport(workspace: workspace) }
                }
            }
            .formStyle(.grouped)
        }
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
                }
                Text(article.title).font(.subheadline).foregroundStyle(Theme.muted)
                if inspector == .assistant {
                    AssistantBox(workspace: workspace, displayName: displayName)
                } else if workspace.isLocal {
                    if workspace.readerNotes.isEmpty { Text("这篇资料还没有笔记。").foregroundStyle(Theme.muted) }
                    ForEach(workspace.readerNotes) { note in
                        Divider()
                        Button {
                            workspace.readerJump = ReaderJump(target: note.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(note.label).font(.caption).foregroundStyle(prefs.accent)
                                Text(note.quote).lineLimit(5)
                                if !note.comment.isEmpty { Text(note.comment).foregroundStyle(Theme.muted) }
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
            TextField("标题、来源或关键词", text: $workspace.search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LibraryResults(workspace: workspace, query: workspace.search) { matches in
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

private struct ReadingLanguageControl: View {
    @Binding var language: String
    private let options = [("zh", "中文"), ("en", "英文"), ("both", "中英对照")]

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
