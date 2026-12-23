import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var publicSnapshotIdentifiers = false
}

extension View {
    func publicSceneIdentifier(_ id: String?, label: String) -> some View {
        modifier(PublicSceneIdentifier(id: id, label: label))
    }
}

private struct PublicSceneIdentifier: ViewModifier {
    let id: String?
    let label: String
    @Environment(\.publicSnapshotIdentifiers) private var exposesLayout

    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
                .background {
                    if exposesLayout {
                        PublicSceneAnchor(id: id, label: label).accessibilityHidden(true)
                    }
                }
        } else {
            content
        }
    }
}

// Some SwiftUI scroll documents omit virtual AX nodes in an in-process hosting window.
// In that harness, attach a passive AppKit identifier to the laid-out view.
private struct PublicSceneAnchor: NSViewRepresentable {
    let id: String
    let label: String
    @Environment(\.isEnabled) private var isEnabled

    func makeNSView(context: Context) -> PublicSceneAnchorView { PublicSceneAnchorView() }

    func updateNSView(_ view: PublicSceneAnchorView, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier(id)
        view.label = label
        view.isEnabled = isEnabled
    }
}

final class PublicSceneAnchorView: NSView {
    var label = ""
    var isEnabled = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum PublicSubscriptionCatalog {
    struct Source: Identifiable, Equatable {
        let id: UUID
        let title: String
        let kind: String
        let automatic: Bool

        var updateMode: String { automatic ? "自动更新" : "手动刷新" }
    }

    struct Clip: Identifiable, Equatable {
        let id: String
        let title: String
        let collected: Date?

        var dateLabel: String {
            collected?.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))) ?? ""
        }
    }

    static func sources(_ subscriptions: [Subscription], query: String, kind: String) -> [Source] {
        subscriptions
            .filter { (kind == "全部" || $0.kind == kind) && matches(query, fields: [$0.title, $0.kind]) }
            .map { Source(id: $0.id, title: $0.title, kind: $0.kind, automatic: $0.automatic) }
    }

    static func clips(in library: LocalLibrary, query: String) -> [Clip] {
        let shelf = library.prefix.split(separator: "/").map(String.init) + ["剪藏"]
        return library.articles.compactMap { article in
            // Use an existing index entry only. The source URL and path are
            // evidence of a web clip, not of public visibility or publishing rights.
            guard article.kind == "剪藏", article.id.hasPrefix("local:"),
                  article.place == "本机", article.ownership == "仅自己",
                  let origin = article.meta.episodeURL, LocalTasks.valid(origin),
                  article.documents.count == 1, let document = article.documents.first else { return nil }
            let parts = document.path.split(separator: "/").map(String.init)
            guard parts.count == shelf.count + 1, parts.starts(with: shelf),
                  parts.last.map({ !LocalLibrary.excluded($0) }) == true,
                  matches(query, fields: [article.title]) else { return nil }
            return Clip(id: article.id, title: article.title, collected: article.meta.collected)
        }
    }

    static func exampleArticle(_ id: String, inExampleLibrary: Bool) -> Article? {
        guard inExampleLibrary, ["reason", "paper", "clip"].contains(id) else { return nil }
        return Article.shelf.first { $0.id == id }
    }

    static func matches(_ query: String, fields: [String]) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

struct PublicSubscriptionViews: View {
    let workspace: Workspace
    var management: ManagementSubscriptions? = nil
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var tab = "公共订阅"
    @State private var sourceQuery = ""
    @State private var sourceKind = "全部"
    @State private var clipQuery = ""
    @State private var detail: Detail?
    @State private var exampleSelection: Set<String> = ["DeepMind Blog"]
    @State private var showingClipCandidates = false
    @State private var selectedService: UUID?

    /// A connected directory is real, even when no local library is open.
    private var isExample: Bool { !workspace.isLocal && directoryServices.isEmpty }
    private var hasPublicationService: Bool { workspace.services.contains { $0.info.canPublish } }
    private var directoryServices: [ServiceLink] { workspace.services.filter { $0.info.canUsePublicSources } }
    /// The Cloud whose directory and square are shown. Nil keeps the offline and older-service page.
    private var directoryService: ServiceLink? {
        directoryServices.first { $0.connectionSession == selectedService } ?? directoryServices.first
    }
    private var subscriptions: [Subscription] { workspace.jobs?.subscriptions ?? [] }
    private var selectedTab: String {
        guard let management else { return tab }
        return management.route == .square ? "广场" : "公共订阅"
    }

    private enum Detail: Hashable, Identifiable {
        case source(UUID), clip(String), sampleArticle(String), scenario(Scenario)
        case nickname, published, plaza, recommend
        var id: Self { self }
    }

    private enum Scenario: String, Hashable {
        case connect = "连接公共订阅"
        case disconnect = "断开公共服务"
        case suggest = "建议订阅"
        case recommendation = "推荐剪藏"
        case annotation = "公开一条批注"
        case highlights = "公共文章划线"

        var id: String {
            switch self {
            case .connect: "connect"
            case .disconnect: "disconnect"
            case .suggest: "suggest"
            case .recommendation: "recommendation"
            case .annotation: "share"
            case .highlights: "highlights"
            }
        }

        var action: String {
            switch self {
            case .connect: "连接并选择来源"
            case .disconnect: "断开并保留文件"
            case .suggest: "提交建议"
            case .recommendation: "确认推荐"
            case .annotation: "确认公开"
            case .highlights: "允许整篇替换"
            }
        }

        var scope: String {
            switch self {
            case .connect: "关注的公共正文和图片下载到选定资料库。私人订阅、会议、论文和复盘留在原处。"
            case .disconnect: "已下载的正文与本机笔记保留。停止公共更新与划线发送。已公开内容需单独撤回。"
            case .suggest: "提交前核对用户选定的来源名称和可公开访问的订阅地址。"
            case .recommendation: "仅预览明确勾选的正文与图片，并核对署名和受众。私人备注与其他稿件不在范围内。"
            case .annotation: "公开范围只涉及本人明确选择的一条批注及其出处。受众为公共服务读者，显示公开昵称。"
            case .highlights: "整篇替换可能覆盖其他设备上的云端划线。范围包括划线原文与定位上下文。停止发送后，已上传内容需另行管理。"
            }
        }
    }

    var body: some View {
        Group {
            if let management {
                ManagementLayout(selectedTab, detail: isExample ? "内置示例 · 离线"
                                 : (hasPublicationService ? "已连接发布服务" : "公共服务不可用"),
                                 backTitle: management.backTitle, back: management.back, backID: "public.close") {
                    tabs
                        .background(alignment: .topLeading) {
                            Color.clear.frame(width: 1, height: 1)
                                .publicSceneIdentifier("public.page.title", label: selectedTab)
                                .accessibilityHidden(true)
                                .allowsHitTesting(false)
                        }
                        .padding(.bottom, 24)
                    managementContent
                } rail: {
                    publicIdentity(management)
                }
            } else {
                legacyPanel
            }
        }
        .tint(prefs.control)
        .sheet(item: $detail) { detailSheet($0) }
        .onChange(of: workspace.local?.generation) { detail = nil }
        .onChange(of: workspace.local?.location) {
            sourceQuery = ""
            sourceKind = "全部"
            clipQuery = ""
            showingClipCandidates = false
        }
    }

    private var tabs: some View {
        SectionTabs(categories: ["公共订阅", "广场"],
                    choice: Binding(get: { selectedTab }, set: selectTab),
                    publicSceneIDs: ["公共订阅": "public.tab.subscriptions", "广场": "public.tab.square"])
    }

    private func selectTab(_ selection: String) {
        guard selection != selectedTab else { return }
        if let management {
            management.navigate(selection == "广场" ? .square : .subscriptions)
        } else {
            tab = selection
        }
    }

    private var legacyPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("返回我的", systemImage: "chevron.left") { dismiss() }
                .buttonStyle(.bordered).controlSize(.regular).keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("public.close")
                .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 12)
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(tab).font(.system(size: 32, weight: .bold)).accessibilityAddTraits(.isHeader)
                            .accessibilityLabel(tab)
                            .publicSceneIdentifier("public.page.title", label: tab)
                        tabs
                        if geometry.size.width >= 760 {
                            HStack(alignment: .top, spacing: 26) {
                                content.frame(maxWidth: .infinity, alignment: .leading)
                                service.frame(width: 208, alignment: .leading)
                            }
                        } else {
                            content
                            Divider()
                            service
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 28)
                    .frame(maxWidth: 1060, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: 480, idealWidth: 900, minHeight: 380, idealHeight: 620)
        .background(Theme.paper).foregroundStyle(Theme.ink)
    }

    @ViewBuilder private func detailSheet(_ selected: Detail) -> some View {
        switch selected {
        case .source(let id):
            if let source = PublicSubscriptionCatalog.sources(subscriptions, query: "", kind: "全部")
                .first(where: { $0.id == id }) {
                panel(source.title, status: source.kind) {
                    Text(source.updateMode)
                    Text("这是个人库中的订阅来源。公共目录不可用。").foregroundStyle(Theme.muted)
                }
            } else {
                unavailableItem
            }
        case .clip(let id):
            if let library = workspace.local,
               let clip = PublicSubscriptionCatalog.clips(in: library, query: "").first(where: { $0.id == id }) {
                PublicClipScopeSheet(clip: clip)
            } else {
                unavailableItem
            }
        case .sampleArticle(let id):
            if let article = PublicSubscriptionCatalog.exampleArticle(id, inExampleLibrary: isExample) {
                panel(article.title, status: "内置示例 · " + article.source) {
                    ForEach(Array(article.sections.enumerated()), id: \.offset) { entry in
                        Text(verbatim: entry.element)
                    }
                    if id == "reason" { scenarioButton(.annotation, label: "预览单条批注范围") }
                    if id == "clip" { scenarioButton(.recommendation, label: "预览推荐剪藏范围") }
                }
            } else {
                unavailableItem
            }
        case .scenario(let scenario):
            scenarioSheet(scenario)
        case .nickname:
            panel("修改昵称", status: hasPublicationService ? "按条填写" : (isExample ? "内置示例 · 青禾" : "公共身份不可用")) {
                Text(hasPublicationService
                     ? "通过「已公开内容」发布时，可以为该条批注或剪藏填写公开昵称。"
                     : "公开批注和推荐剪藏会显示公共昵称。当前离线，无法设置或修改昵称。")
            }
        case .published:
            publications("已公开内容", .mine)
        case .plaza:
            publications("公共广场", .plaza)
        case .recommend:
            publications("推荐我的剪藏", .recommend)
        }
    }

    private func publications(_ title: String, _ start: PublicationHistoryView.Start) -> some View {
        PublicationHistoryView(workspace: workspace, title: title,
                               initialService: directoryService?.connectionSession, start: start)
    }

    @ViewBuilder private func connectedContent(_ link: ServiceLink) -> some View {
        if directoryServices.count > 1 {
            Picker("来源服务", selection: Binding(get: { link.connectionSession }, set: { selectedService = $0 })) {
                ForEach(directoryServices, id: \.connectionSession) { service in
                    Text(verbatim: service.label).tag(service.connectionSession)
                }
            }
            .secondaryPicker().padding(.bottom, 16)
            .accessibilityIdentifier("public.directory.service")
        }
        if selectedTab == "公共订阅" {
            PublicDirectoryView(workspace: workspace, link: link).id(link.connectionSession)
            if workspace.isLocal { localSources.padding(.top, 24) }
        } else {
            ManagementHeading("读者推荐")
            ManagementRow("浏览公共广场", subtitle: link.info.canManagePublicSources
                          ? "查看这台 Cloud 的公开内容，下架或恢复显示" : "查看这台 Cloud 所有成员公开的批注和剪藏",
                          symbol: "person.2", status: "已连接", id: "public.open.plaza") {
                detail = .plaza
            }
            ManagementRow("推荐我的剪藏", subtitle: "从这台 Cloud 上自己的文稿生成公开副本，核对后发布",
                          symbol: "plus", id: "public.open.recommendation") {
                detail = .recommend
            }
        }
    }

    @ViewBuilder private var managementContent: some View {
        if let link = directoryService {
            connectedContent(link)
        } else if selectedTab == "公共订阅" {
            ManagementHeading("我关注的")
            if isExample {
                let source = Article.samples.first { $0.id == "reason" }?.source ?? "DeepMind Blog"
                let discovery = Article.podcast.source
                let followed = [source, discovery].filter { exampleSelection.contains($0) }
                if followed.isEmpty { empty("示例中尚未关注来源。") }
                ForEach(followed, id: \.self) { name in
                    exampleSourceRow(name, kind: name == source ? "信息" : "播客")
                    if name == source { exampleArticleRow("reason") }
                }
                ManagementHeading("发现来源").padding(.top, 20)
                ForEach([discovery, source].filter { !exampleSelection.contains($0) }, id: \.self) { name in
                    exampleSourceRow(name, kind: name == source ? "信息" : "播客")
                }
                if followed.count == 2 { empty("已关注全部示例来源。") }
            } else {
                empty("当前离线，无法查看公共关注列表。")
                ManagementHeading("发现来源").padding(.top, 20)
                empty("公共来源目录不可用。")
            }
            managementScenario(.suggest, title: "建议订阅", subtitle: "查看向管理员建议公共来源的核对范围", symbol: "plus")
            if !isExample {
                localSources.padding(.top, 24)
            }
        } else {
            ManagementHeading("读者推荐")
            if isExample {
                empty("内置示例 · 公共内容预览")
                exampleArticleRow("clip")
                exampleArticleRow("paper")
                managementScenario(.recommendation, title: "推荐我的剪藏",
                                   subtitle: "检查正文、图片与署名", symbol: "plus")
            } else {
                if hasPublicationService {
                    ManagementRow("浏览公共广场", subtitle: "打开已公开内容，切换到公共广场查看读者推荐",
                                  symbol: "person.2", status: "已连接", id: "public.open.plaza") {
                        detail = .published
                    }
                } else { empty("当前离线，无法查看公共读者推荐。") }
                ManagementRow("推荐我的剪藏", subtitle: "从本机索引选择剪藏，核对正文、图片与署名的授权范围",
                              symbol: "plus", status: showingClipCandidates ? "收起" : "离线预览",
                              id: "public.open.recommendation") {
                    showingClipCandidates.toggle()
                }
                .publicSceneIdentifier("public.open.recommendation", label: "推荐我的剪藏")
                if showingClipCandidates { localClips.padding(.vertical, 16) }
            }
            if isExample || !showingClipCandidates {
                scenarioButton(.annotation, label: isExample ? "预览单条批注范围" : "查看单条批注的公开范围")
                    .padding(.top, 12)
            }
        }
    }

    private func exampleSourceRow(_ name: String, kind: String) -> some View {
        let followed = exampleSelection.contains(name)
        return ManagementRow(name, subtitle: kind + " · " + (followed ? "移出预览" : "加入预览"),
                             symbol: kind == "播客" ? "waveform" : "sun.horizon",
                             status: followed ? "示例已关注" : "示例来源", id: "public.example.source." + name) {
            if followed { exampleSelection.remove(name) } else { exampleSelection.insert(name) }
        }
    }

    @ViewBuilder private func exampleArticleRow(_ id: String) -> some View {
        if let article = PublicSubscriptionCatalog.exampleArticle(id, inExampleLibrary: isExample) {
            ManagementRow(article.title, subtitle: article.summary, symbol: "doc.text",
                          status: article.kind, id: "public.example.article." + id) {
                detail = .sampleArticle(id)
            }
        }
    }

    private func managementScenario(_ scenario: Scenario, title: String, subtitle: String, symbol: String) -> some View {
        ManagementRow(title, subtitle: subtitle, symbol: symbol, id: "public.open." + scenario.id) {
            detail = .scenario(scenario)
        }
    }

    private func publicIdentity(_ management: ManagementSubscriptions) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ManagementHeading("我的公共身份")
            Text(hasPublicationService ? "公开昵称按条填写" : (isExample ? "青禾 · 示例昵称" : "公共身份不可用"))
                .font(.callout).foregroundStyle(Theme.muted)
            Text("关注来源不会公开私人笔记或资产记录。公开批注和剪藏需单独确认，发布后显示昵称。")
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                ManagementRow("修改昵称", symbol: "person.crop.circle", id: "public.identity.nickname") {
                    detail = .nickname
                }
                ManagementRow("连接与同步", symbol: "arrow.triangle.2.circlepath", id: "public.identity.sync") {
                    management.navigate(.sync)
                }
                ManagementRow("已公开内容", symbol: "doc.text", id: "public.identity.published") {
                    detail = .published
                }
            }
            Text(publicServiceStatus)
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                .publicSceneIdentifier("public.service.status", label: publicServiceStatusLabel)
            if directoryService == nil {
                scenarioButton(.connect, label: "查看连接范围")
                scenarioButton(.disconnect, label: "查看断开范围")
                scenarioButton(.highlights, label: "查看划线发送范围")
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let link = directoryService {
            connectedContent(link)
        } else if isExample {
            Text("内置示例 · 只演练本页的选择和范围确认。")
                .font(.callout).foregroundStyle(Theme.muted)
            if tab == "公共订阅" { exampleSources } else { exampleSquare }
        } else if tab == "公共订阅" {
            localSources
        } else {
            localClips
        }
    }

    private var localSources: some View {
        let kinds = Array(Set(subscriptions.map(\.kind))).sorted()
        let rows = PublicSubscriptionCatalog.sources(subscriptions, query: sourceQuery, kind: sourceKind)
        return VStack(alignment: .leading, spacing: 12) {
            Text("本机订阅").font(.headline)
            HStack {
                let label = "筛选来源名称或分类"
                TextField(label, text: $sourceQuery)
                    .textFieldStyle(.roundedBorder).publicSceneIdentifier("public.sources.filter", label: label)
                Picker("分类", selection: $sourceKind) {
                    ForEach(["全部"] + kinds, id: \.self) { Text(verbatim: $0).tag($0) }
                }.secondaryPicker().fixedSize()
            }
            if rows.isEmpty { empty(subscriptions.isEmpty ? "当前库还没有订阅。" : "没有匹配的订阅。") }
            ForEach(rows) { source in
                row("dot.radiowaves.left.and.right", source.title, source.kind + " · " + source.updateMode,
                    sceneID: "public.source." + source.id.uuidString) {
                    detail = .source(source.id)
                }
            }
        }
        .onChange(of: kinds) { if !kinds.contains(sourceKind) { sourceKind = "全部" } }
    }

    private var localClips: some View {
        let rows = workspace.local.map { PublicSubscriptionCatalog.clips(in: $0, query: clipQuery) } ?? []
        return VStack(alignment: .leading, spacing: 12) {
            Text("本机剪藏").font(.headline)
            Text("显示已有索引中的网页剪藏标题及收录日期。").font(.callout).foregroundStyle(Theme.muted)
            let label = "筛选剪藏标题"
            TextField(label, text: $clipQuery)
                .textFieldStyle(.roundedBorder).publicSceneIdentifier("public.clips.filter", label: label)
            if rows.isEmpty { empty(clipQuery.isEmpty ? "当前库没有可浏览的网页剪藏。" : "没有匹配的剪藏。") }
            ForEach(rows) { clip in
                row("doc.text", clip.title, clip.dateLabel, sceneID: "public.clip." + clip.id) { detail = .clip(clip.id) }
            }
            scenarioButton(.annotation, label: "查看单条批注的公开范围")
        }
    }

    private var exampleSources: some View {
        let source = Article.samples.first { $0.id == "reason" }?.source ?? "DeepMind Blog"
        let discovery = Article.podcast.source
        return VStack(alignment: .leading, spacing: 12) {
            Text("本次来源选择").font(.headline)
            if exampleSelection.isEmpty { empty("预览中尚未选来源。") }
            ForEach([source, discovery], id: \.self) { name in
                let selected = exampleSelection.contains(name)
                HStack {
                    Text(verbatim: name)
                    Spacer()
                    Button(selected ? "移出预览" : "加入预览") {
                        if selected { exampleSelection.remove(name) } else { exampleSelection.insert(name) }
                    }
                }.padding(.vertical, 8)
                Divider()
            }
            if exampleSelection.contains(source),
               let sample = PublicSubscriptionCatalog.exampleArticle("reason", inExampleLibrary: isExample) {
                row("doc.text", sample.title, sample.summary) { detail = .sampleArticle(sample.id) }
            }
            scenarioButton(.suggest, label: "预览建议订阅范围")
        }
    }

    private var exampleSquare: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("读者推荐 · 示例").font(.headline)
            ForEach(["clip", "paper"], id: \.self) { id in
                if let article = PublicSubscriptionCatalog.exampleArticle(id, inExampleLibrary: isExample) {
                    row("doc.text", article.title, article.summary) { detail = .sampleArticle(id) }
                }
            }
            scenarioButton(.recommendation, label: "预览推荐剪藏范围")
            scenarioButton(.annotation, label: "预览单条批注范围")
        }
    }

    private var service: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("公共服务").font(.headline)
            Text(publicServiceStatus)
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                .publicSceneIdentifier("public.service.status", label: publicServiceStatusLabel)
            ProfileRow(title: "已公开内容", symbol: "doc.text", id: "public.identity.published") {
                detail = .published
            }
            scenarioButton(.connect, label: "查看连接范围")
            scenarioButton(.disconnect, label: "查看断开范围")
            scenarioButton(.highlights, label: "查看划线发送范围")
        }
    }

    private var publicServiceStatus: String {
        if hasPublicationService { return "使用已连接的服务查看和管理自己的公开记录。" }
        if isExample { return "示例选择仅在当前预览生效。连接服务后可查看真实发布记录。" }
        return "连接支持公共发布的服务后可查看自己的公开记录。"
    }

    private var publicServiceStatusLabel: String {
        if hasPublicationService { return "可查看公共发布记录" }
        return isExample ? "示例无真实连接" : "尚未连接支持发布的服务"
    }

    private func row(_ icon: String, _ title: String, _ subtitle: String, sceneID: String? = nil,
                     action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: icon).frame(width: 18).foregroundStyle(prefs.signal)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: title).fontWeight(.semibold).lineLimit(2)
                        if !subtitle.isEmpty {
                            Text(verbatim: subtitle).font(.callout).foregroundStyle(Theme.muted).lineLimit(2)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 12).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .publicSceneIdentifier(sceneID, label: title)
            Divider()
        }
    }

    private func empty(_ message: String) -> some View {
        Text(message).foregroundStyle(Theme.muted).padding(.vertical, 10)
    }

    private func scenarioButton(_ scenario: Scenario, label: String) -> some View {
        Button(label) { detail = .scenario(scenario) }.buttonStyle(.link)
            .publicSceneIdentifier("public.open." + scenario.id, label: label)
    }

    private func scenarioSheet(_ scenario: Scenario) -> some View {
        panel(scenario.rawValue, status: isExample ? "内置示例 · 范围演练" : "公共服务不可用 · 操作说明") {
            Text(scenario.scope)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(scenario == .highlights ? Theme.mark : Theme.sidebar, in: .rect(cornerRadius: 8))
            if isExample {
                switch scenario {
                case .connect:
                    Button("打开示例来源列表") {
                        detail = nil
                        selectTab("公共订阅")
                    }
                        .buttonStyle(.borderedProminent)
                case .annotation:
                    if let article = PublicSubscriptionCatalog.exampleArticle("reason", inExampleLibrary: isExample),
                       let extract = article.sections.first {
                        let heading = "示例摘录 · " + article.source
                        Text(LocalizedStringKey(heading)).font(.headline)
                            .publicSceneIdentifier("public.share.example.heading", label: heading)
                        Text(verbatim: extract).publicSceneIdentifier("public.share.example", label: extract)
                    }
                case .recommendation:
                    if let article = PublicSubscriptionCatalog.exampleArticle("clip", inExampleLibrary: isExample) {
                        Text(verbatim: article.title).font(.headline)
                        ForEach(Array(article.sections.enumerated()), id: \.offset) { entry in
                            Text(verbatim: entry.element)
                        }
                        Text("示例署名：青禾 · 受众：公共服务读者 · 附件：无")
                            .foregroundStyle(Theme.muted)
                    }
                case .disconnect:
                    Text("演练期间没有已下载或已公开记录。").foregroundStyle(Theme.muted)
                case .suggest, .highlights:
                    Text("示例停在范围核对。").foregroundStyle(Theme.muted)
                }
            }
            let action = scenario.action + "（不可用）"
            Button(LocalizedStringKey(action)) {}
                .buttonStyle(.borderedProminent)
                .publicSceneIdentifier("public.unavailable." + scenario.id, label: action)
                .disabled(true)
        }
    }

    private var unavailableItem: some View {
        panel("条目不可用", status: "请返回当前列表后重选。") { EmptyView() }
    }

    private func panel<Content: View>(_ title: String, status: String, @ViewBuilder content: () -> Content) -> some View {
        PublicSubscriptionSheet(title: title, status: status, content: content())
    }
}

struct PublicClipScopeConsent {
    private(set) var confirmsRights = false
    private(set) var showingScope = false

    mutating func setRights(_ confirmed: Bool) {
        confirmsRights = confirmed
        if !confirmed { showingScope = false }
    }

    mutating func preview() {
        if confirmsRights { showingScope = true }
    }
}

private struct PublicClipScopeSheet: View {
    let clip: PublicSubscriptionCatalog.Clip
    @State private var consent = PublicClipScopeConsent()

    var body: some View {
        PublicSubscriptionSheet(title: "本机剪藏", status: "公共推荐不可用", content: scopeContent)
    }

    private var scopeContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: clip.title).font(.headline)
            Toggle("我有权公开这条剪藏", isOn: Binding(
                get: { consent.confirmsRights }, set: { consent.setRights($0) }
            ))
            Button("预览分享范围") { consent.preview() }
                .disabled(!consent.confirmsRights)
                .accessibilityIdentifier("public.clip.preview")
            if consent.showingScope {
                VStack(alignment: .leading, spacing: 8) {
                    Text("受众 · 公共服务读者")
                    Text("待逐项授权 · 正文、图片和公开昵称")
                    Text("留在本机 · 私人备注、批注、划线及其余附件")
                    Text("当前只显示范围说明。未读取正文或生成待发送内容。").foregroundStyle(Theme.muted)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.sidebar, in: .rect(cornerRadius: 8))
            }
        }
    }
}

struct PublicSubscriptionSheet<Content: View>: View {
    let title: String
    let status: String
    let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(verbatim: title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("返回") { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("public.sheet.back")
            }
            Text(verbatim: status).font(.callout).foregroundStyle(Theme.muted)
                .publicSceneIdentifier("public.sheet.status", label: status)
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 14) { content }
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView { VStack(alignment: .leading, spacing: 14) { content } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(26).frame(width: 468).frame(minHeight: 180, maxHeight: 360)
        .background(Theme.paper).foregroundStyle(Theme.ink)
    }
}
