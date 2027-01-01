import SparkCore
import SparkMobile
import SwiftUI

struct MineView: View {
    let connection: Connection
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @Environment(Inbox.self) private var inbox
    @Environment(Vault.self) private var vault
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(CatalogState.self) private var catalog
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @State private var path = [AccountRoute]()
    @State private var adding = false

    private enum AccountRoute: String {
        case subscriptions, jobs, inbox, drafts, tasks, following, tracking, mac, service, sync
        case progress, device, vault, settings, style, assistant, costs, about
    }

    private var service: Connection? { connection.isLocal ? session.connection : connection }
    private var draftOwners: [Connection] {
        if let service, service !== connection { return [connection, service] }
        return [connection]
    }
    private var draftCount: Int { draftOwners.reduce(0) { $0 + $1.drafts.drafts.count } }
    private var facets: ShelfFacets? { connection.facets.problem == nil ? connection.facets.value : nil }
    private var subscriptions: Subscriptions? { connection.isLocal ? session.subscriptions : nil }
    private var episodes: Episodes? { connection.isLocal ? session.episodes : nil }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                SparkPageHeader(connection.isLocal ? t("本机资料库", "On this device") : connection.service.title) {
                    Button { path.append(.settings) } label: {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 18))
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("全部设置", "All settings"))
                    .accessibilityIdentifier("spark.mine.settings")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        stats
                        notices
                        content
                        following
                        devices
                        records
                        preferences
                        AccountGroup {
                            link(.about, t("关于 Spark", "About Spark"), "info.circle", value: t("版本与许可", "Version & licenses"))
                        }.padding(.top, 12)
                    }
                    .padding(.horizontal, margin)
                    .padding(.top, 12)
                    .padding(.bottom, 30)
                }
                .accessibilityIdentifier("spark.mine")
                .refreshable { if connection.hasFilters { await connection.facets.load() } }
            }
            .sparkHomeColumn(.mine)
            .background(Color.tone(.paper))
            .navigationDestination(for: AccountRoute.self) { route in
                destination(route)
                    .pageBar()
                    .toolbarBackground(Color.tone(.paper), for: .navigationBar)
            }
        }
        .environment(\.inMineStack, true)
        .tint(Color.tone(.accent))
        .task(id: connection.id) {
            if connection.hasFilters, connection.facets.value == nil { await connection.facets.load() }
        }
        .sheet(isPresented: $adding) { AddServiceView().environment(session) }
    }

    private var stats: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { totalStat; starStat }
                    HStack(spacing: 0) { laterStat; noteStat }
                }
            } else {
                HStack(spacing: 0) {
                    totalStat
                    starStat.overlay(alignment: .leading) { statDivider }
                    laterStat.overlay(alignment: .leading) { statDivider }
                    noteStat.overlay(alignment: .leading) { statDivider }
                }
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .top) { Rule() }
        .overlay(alignment: .bottom) { Rule() }
    }

    private var statDivider: some View {
        Color.tone(.rule).frame(width: 1, height: 26).allowsHitTesting(false).accessibilityHidden(true)
    }

    private var totalStat: some View {
        stat(t("资料", "Materials"), count: facets?.total, id: "all") { showShelf(.all) }
    }

    private var starStat: some View {
        stat(t("星标", "Starred"), count: facets?.lists.map { connection.count(.starred, service: $0.starred) },
             id: "starred", color: .sparkPair(0xA54A00, 0xFFDA10), enabled: connection.hasLists) { showShelf(.starred) }
    }

    private var laterStat: some View {
        stat(t("稍后再读", "Read later"), count: facets?.lists.map { connection.count(.later, service: $0.later) },
             id: "later", color: .tone(.accent), enabled: connection.hasLists) { showShelf(.later) }
    }

    private var noteStat: some View {
        stat(t("笔记", "Notes"), count: facets?.lists.map { connection.count(.notes, service: $0.notes) } ?? connection.store.noted,
             id: "notes", color: .sparkGreen) {
            if connection.hasLists { showShelf(.notes) } else { path.append(.progress) }
        }
    }

    private func stat(_ title: String, count: Int?, id: String, color: Color = .tone(.ink),
                      enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AccountStat(title: title, count: count, color: color)
                .frame(maxWidth: .infinity, minHeight: 55)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier("spark.mine.stat." + id)
    }

    @ViewBuilder private var notices: some View {
        if let notice = session.notice {
            AccountNotice(text: notice) {
                Button(t("知道了", "Dismiss"), action: session.clearNotice).buttonStyle(RoomyButton())
            }
        }
        if let service, service.expiresSoon() {
            AccountNotice(text: t("设备授权将在 \(AccountServiceView.expiry(service)) 到期。", "Device access expires on \(AccountServiceView.expiry(service)).")) {
                Button(t("重新配对", "Pair again")) { adding = true }.buttonStyle(RoomyButton())
            }
        }
    }

    private var content: some View {
        AccountGroup(t("内容", "Content")) {
            if let subscriptions {
                link(.subscriptions, t("订阅管理", "Subscriptions"), "dot.radiowaves.left.and.right",
                     value: t("\(subscriptions.feeds.count.formatted()) 个来源", "\(subscriptions.feeds.count.formatted()) sources"),
                     color: .sparkAmber)
            }
            if let episodes {
                link(.jobs, t("整理任务", "Processing jobs"), "list.bullet.rectangle",
                     value: episodes.open.isEmpty ? t("无进行中", "None active") : t("\(episodes.open.count.formatted()) 项进行中", "\(episodes.open.count.formatted()) active"),
                     color: .sparkGreen)
            }
            link(.inbox, t("待提交", "Outbox"), "tray.and.arrow.up", value: inbox.waiting == 0 ? t("无", "None") : inbox.waiting.formatted(),
                 color: .tone(form == .duo ? .signal : .muted))
            if let service, service.hasTasks {
                link(.tasks, t("任务中心", "Service tasks"), "list.clipboard", value: service.service.title)
            }
            if draftCount > 0 {
                link(.drafts, t("没保存的修改", "Unsaved edits"), "square.and.pencil", value: draftCount.formatted())
            }
        }
    }

    @ViewBuilder private var following: some View {
        if connection.isLocal || connection.hasBrief || connection.hasLists {
            AccountGroup(t("关注与跟踪", "Following")) {
                link(.following, t("我的关注", "My follows"), "star.fill", color: .sparkStar)
                if let subscriptions {
                    link(.tracking, t("跟踪设置", "Tracking settings"), "clock",
                         value: subscriptions.isAutomatic ? t("打开时检查", "Check on open") : t("手动", "Manual"))
                }
            }
        }
    }

    private var devices: some View {
        AccountGroup(t("设备与服务", "Devices and services")) {
            if let mac = session.mac {
                link(.mac, t("我的 Mac", "My Mac"), "desktopcomputer", value: macStatus(mac),
                     color: .tone(form == .duo ? .signal : .muted))
            }
            link(.service, service == nil ? t("连接 Team 或 Cloud", "Connect Team or Cloud") : t("已连接服务", "Connected service"),
                 "cloud", value: service?.service.title)
            if service != nil {
                let sync = session.librarySync
                link(.sync, t("资料库同步", "Library sync"), "arrow.triangle.2.circlepath",
                     value: sync?.isPossible == true ? (sync?.isOn == true ? t("开启", "On") : t("关闭", "Off")) : t("不可用", "Unavailable"))
            }
        }
    }

    private func macStatus(_ mac: MacSync) -> String {
        if let progress = mac.progress { return "\(progress.done.formatted()) / \(progress.all.formatted())" }
        if mac.problem != nil || mac.isAsked { return t("需要处理", "Needs attention") }
        if mac.isWaiting || mac.isWorking { return t("正在同步", "Syncing") }
        if mac.isAway { return t("离线", "Offline") }
        return mac.isPaired ? t("已连接", "Connected") : t("未配对", "Unpaired")
    }

    private var records: some View {
        AccountGroup(t("资料管理", "Library management")) {
            link(.progress, t("笔记与进度", "Notes and progress"), "note.text",
                 value: t("\(connection.store.noted.formatted()) 篇有笔记", "\(connection.store.noted.formatted()) with notes"))
            if session.hasLibrary {
                link(.device, t("本机数据", "On-device data"), "internaldrive",
                     value: connection.isLocal ? facets.map { t("\($0.total.formatted()) 篇", "\($0.total.formatted()) items") } : nil)
            }
            if let cloud = connection.cloudWords {
                Button { showShelf(.cloud) } label: {
                    AccountRow(label: t("云端与下载", "Cloud and downloads"), icon: "cloud.and.arrow.down", value: cloud, chevron: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("spark.mine.cloud")
            }
            link(.vault, t("保险箱", "Vault"), vault.isOpen ? "lock.open" : "lock",
                 value: vault.count == nil ? nil : vault.isOpen ? t("已解锁", "Unlocked") : t("已锁定", "Locked"))
        }
    }

    private var preferences: some View {
        AccountGroup(t("设置", "Settings")) {
            preferenceLinks
        }
    }

    @ViewBuilder private var preferenceLinks: some View {
        link(.style, t("阅读与外观", "Reading and appearance"), "sun.max",
             value: scheme == .dark ? t("深色", "Dark") : t("浅色", "Light"))
        if let episodes {
            link(.assistant, t("助手与模型", "Assistant and model"), "sparkles",
                 value: episodes.assistant.choice.map { ModelChoice.short($0.model) } ?? t("未设置", "Not set"))
        }
        link(.costs, t("联网与花费", "Network and costs"), "slider.horizontal.3")
    }

    private func link(_ route: AccountRoute, _ label: String, _ icon: String, value: String? = nil,
                      color: Color = .tone(.muted)) -> some View {
        NavigationLink(value: route) {
            AccountRow(label: label, icon: form == .duo ? nil : icon, value: value, color: color, chevron: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("spark.mine." + route.rawValue)
    }

    // Resolve each destination independently so the view builder does not infer one large conditional type.
    private func destination(_ route: AccountRoute) -> AnyView {
        switch route {
        case .subscriptions:
            guard let subscriptions else { return AnyView(EmptyView()) }
            return AnyView(SubscriptionsView(subscriptions: subscriptions, leave: { path.removeAll() }))
        case .jobs:
            guard let episodes else { return AnyView(EmptyView()) }
            return AnyView(JobsView(episodes: episodes))
        case .inbox:
            let target = service ?? connection
            return AnyView(InboxView(connection: target).id(target.id))
        case .drafts:
            return AnyView(AccountDraftsView(owners: draftOwners))
        case .tasks:
            guard let service, service.hasTasks else { return AnyView(EmptyView()) }
            return AnyView(TasksView(connection: service).id(service.id))
        case .following:
            return AnyView(AccountPage(t("我的关注", "My follows")) {
                FollowingPanel(connection: connection)
            })
        case .tracking:
            guard let subscriptions else { return AnyView(EmptyView()) }
            return AnyView(AccountTrackingView(subscriptions: subscriptions, manage: { path.append(.subscriptions) }))
        case .mac:
            if let mac = session.mac, mac.isPaired { return AnyView(MacView(mac: mac)) }
            return AnyView(AccountMacView(mac: session.mac, pair: { adding = true }))
        case .service:
            return AnyView(AccountServiceView(pair: { adding = true }))
        case .sync:
            return AnyView(LibrarySyncView())
        case .progress:
            if connection.hasLists {
                return AnyView(AccountProgressView(connection: connection, showList: { list in showShelf(list) }))
            }
            return AnyView(AccountProgressView(connection: connection, showList: nil))
        case .device:
            return AnyView(AccountDeviceView(connection: connection))
        case .vault:
            return AnyView(VaultPage().sparkDetailColumn(.plainRows))
        case .settings:
            return AnyView(AllSettingsView(connection: connection))
        case .style:
            return AnyView(StyleView(sample: true))
        case .assistant:
            guard let episodes else { return AnyView(EmptyView()) }
            return AnyView(AssistantView(assistant: episodes.assistant))
        case .costs:
            return AnyView(SpendingPage().formPage(appearance.palette).sparkDetailColumn(.form).centred())
        case .about:
            return AnyView(AccountAboutView())
        }
    }

    private func showShelf(_ list: ShelfFilter.Collected) {
        let filter = ShelfFilter(list: list)
        if place.tab == .mine, !path.isEmpty { path.removeAll() }
        if chrome.panelOpen, chrome.form != .pad { chrome.closePanel() }
        catalog.source = nil
        catalog.original = nil
        place.keptSteps = nil
        place.steps = GatheredSteps()
        place.searching = false
        place.search = list == .cloud ? "" : connection.list(filter).query
        place.open(filter)
    }
}

private struct AccountStat: View {
    let title: String
    let count: Int?
    let color: Color
    @ScaledMetric(relativeTo: .title3) private var numberSize: CGFloat = 22
    @ScaledMetric(relativeTo: .footnote) private var labelSize: CGFloat = 13

    var body: some View {
        VStack(spacing: 3) {
            Text(count?.formatted() ?? "—")
                .font(.system(size: numberSize, weight: .medium)).monospacedDigit()
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.65)
            Text(title).font(.system(size: labelSize))
                .foregroundStyle(Color.tone(.muted)).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(count?.formatted() ?? "—")
    }
}

// The full settings form keeps the existing service, device and data controls together.
private struct AllSettingsView: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @Environment(Inbox.self) private var inbox
    @State private var adding = false
    @State private var size: (count: Int, bytes: Int)?
    @State private var editor: DocumentEditor?

    var body: some View {
        CardForm {
            if connection.isLocal { library } else { alone }
        }
        .labeledContentStyle(QuietContent()).fontWeight(.medium)
        .formPage(appearance.palette)
        .modifier(PageMargins())
        .sparkDetailColumn()
        .frame(maxWidth: BlueTopMeasure.widest)
        .frame(maxWidth: .infinity)
        .background(Color.tone(.paper))
        .smallTitle("全部设置")
        .subPage()
        .task(id: connection.facets.value?.total) { if connection.isLocal { size = await session.librarySize() } }
        .sheet(isPresented: $adding) { AddServiceView().environment(session) }
        .sheet(item: $editor) { EditorView(editor: $0) }
        .onChange(of: session.connection?.id) { editor = nil }
    }

    /// The service that was connected, whether or not its library is the one shown.
    private var service: Connection? { connection.isLocal ? session.connection : connection }

    /// The library of this phone, with what a connected service adds to it.
    @ViewBuilder private var library: some View {
        Section {
            if let subscriptions = session.subscriptions {
                CardLink { SubscriptionsView(subscriptions: subscriptions).subPage() } label: {
                    LabeledContent("订阅", value: subscriptions.feeds.isEmpty ? "无" : "\(subscriptions.feeds.count)个")
                }
            }
            if let episodes = session.episodes {
                CardLink { JobsView(episodes: episodes).subPage() } label: {
                    LabeledContent("整理任务", value: episodes.open.isEmpty ? "无" : "\(episodes.open.count)个")
                }
            }
            waiting
            if let service, service.hasTasks { tasks(service) }
        } header: {
            VStack(alignment: .leading, spacing: 22) {
                Text(simplified: state).font(.meta).foregroundStyle(Color.tone(.muted)).modifier(HeadLine())
                CardHead("内容")
            }
        }
        .listRowBackground(Color.tone(.soft))
        drafts
        if let sync = session.librarySync, sync.isPossible, let title = service?.service.title { LibrarySyncSection(sync: sync, service: title) }
        if let mac = session.mac { MacSection(mac: mac) { adding = true } }
        NotesSection(connection: connection)
        Section {
            if let service {
                CardLink { ServicePage().subPage() } label: {
                    LabeledContent(service.service.title, value: "已连接")
                }
            } else {
                // The welcome page says the same, but nobody who is in the library comes there.
                if session.restoring {
                    HStack(spacing: 10) { ProgressView(); Text("正在连接上次的服务…") }.foregroundStyle(Color.tone(.muted))
                } else if let problem = session.restoreProblem {
                    Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4)
                    Button("重新连接", action: session.restore)
                    GiveUpButton()
                } else if session.isExpired {
                    Text("上次的服务授权已到期。重新配对后可以接着用，也可以放弃它，只用本机资料库。").foregroundStyle(Color.tone(.muted))
                    GiveUpButton()
                }
                Button("连接 Team 或 Cloud") { adding = true }
            }
        } header: {
            CardHead("服务")
        }
        .listRowBackground(Color.tone(.soft))
        preferences
    }

    @ViewBuilder private var preferences: some View {
        Section {
            CardLink("阅读与外观") { StyleView(sample: true).subPage() }
            CardLink("联网与花费") { SpendingPage().sparkDetailColumn(.form).subPage() }
            if let episodes = session.episodes {
                CardLink { AssistantView(assistant: episodes.assistant).subPage() } label: {
                    // The name stays on one line and gives way, never the row's own words.
                    HStack(spacing: 8) {
                        Text("助手与模型").fixedSize()
                        Spacer(minLength: 0)
                        Text(episodes.assistant.choice.map { ModelChoice.short($0.model) } ?? "未选择")
                            .lineLimit(1).truncationMode(.middle).lettered(.status).foregroundStyle(Color.tone(.muted))
                    }
                }
            }
        } header: {
            CardHead("设置")
        }
        .listRowBackground(Color.tone(.soft))
        about
    }

    /// How much is here, and whether it is kept with a service.
    private var state: String {
        var words = ["本机资料库"]
        if let size { words += ["\(size.count)篇", Int64(size.bytes).formatted(.byteCount(style: .file))] }
        if let service {
            words.append(session.isOffline ? "离线" : session.librarySync?.isOn == true ? "已与 \(service.service.title) 同步" : "未与 \(service.service.title) 同步")
        }
        return words.joined(separator: "，")
    }

    /// A service without the library of this phone.
    @ViewBuilder private var alone: some View {
        ServiceFacts(connection: connection)
        Section { waiting }.listRowBackground(Color.tone(.soft))
        drafts
        if connection.hasTasks { Section { tasks(connection) }.listRowBackground(Color.tone(.soft)) }
        keptAlone
        if session.hasLibrary {
            Section { Button("回到本机资料库", action: session.showLibrary) }.listRowBackground(Color.tone(.soft))
        }
        about
    }

    @ViewBuilder private var keptAlone: some View {
        Section { CardLink("阅读与外观") { StyleView(sample: true).subPage() } }.listRowBackground(Color.tone(.soft))
        NotesSection(connection: connection)
        ServiceSettings(connection: connection)
    }

    private var waiting: some View {
        CardLink { InboxView(connection: service ?? connection).subPage() } label: {
            LabeledContent("待提交", value: inbox.waiting == 0 ? "无" : "\(inbox.waiting)条")
        }
    }

    private func tasks(_ service: Connection) -> some View {
        CardLink("任务中心") { TasksView(connection: service).subPage() }
    }

    @ViewBuilder private var drafts: some View {
        let owners = [connection, service].compactMap { $0 }.reduce(into: [Connection]()) { all, one in if !all.contains(where: { $0 === one }) { all.append(one) } }
        if owners.contains(where: { !$0.drafts.drafts.isEmpty }) {
            Section {
                ForEach(owners, id: \.id) { owner in
                    ForEach(owner.drafts.drafts) { draft in Button(draft.title) { editor = owner.editor(draft.id) } }
                }
            } header: {
                CardHead("没保存的修改")
            }
            .listRowBackground(Color.tone(.soft))
        }
    }

    private var about: some View {
        Section {
            if let expiry = Installation.expiry {
                LabeledContent("版本有效期至", value: expiry.momentWords)
            }
            LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            CardLink("开源许可") { LicensesView().subPage() }
        } header: {
            CardHead("关于")
        } footer: {
            FormWords((Installation.expiry == nil ? "" : "到期前接上 Mac 重新安装，直接覆盖，不要先删除 App。")
                      + (connection.isLocal ? session.librarySync?.isOn == true ? "资料库存在这台设备上，也会随设备备份。没有同步到服务的资料，删除 App 会一起删掉。"
                         : "资料库存在这台设备上，会随设备备份。删除 App 会一起删掉。以前同步到服务的，仍在服务上。" : ""))
        }
        .listRowBackground(Color.tone(.soft))
    }
}

private struct PageMargins: ViewModifier {
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form

    func body(content: Content) -> some View {
        content.contentMargins(.horizontal, form == .duo ? margin : BlueTopMeasure.margin, for: .scrollContent)
    }
}

/// The parts of a form as the prototype draws them: cards with corners of 16, rows of 50, 22 between the parts.
/// The list of the system gives its cards corners of its own, so these are drawn here. Before iOS 18 it stays that list.
private struct CardForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 18, *) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(sections: content) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            section.header
                            if !section.content.isEmpty {
                                VStack(spacing: 0) {
                                    ForEach(section.content) { row in
                                        if row.id != section.content.first?.id { Color.tone(.rule).frame(height: 1).padding(.horizontal, 14) }
                                        row.padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).padding(.horizontal, 14)
                                    }
                                }
                                .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            section.footer.font(.footnote).padding(.horizontal, 14)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 22)
            }
            .buttonStyle(CardButton())
            .labeledContentStyle(CardContent())
            .environment(\.isInCards, true)
        } else {
            // The rows of the list keep the room they had before the cards.
            Form { Group { content }.listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14)) }
                .environment(\.defaultMinListRowHeight, 50)
        }
    }
}

/// The whole width of its row can be tapped.
private struct CardButton: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: 42, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(configuration.role == .destructive ? Color.red : .tone(enabled ? .accent : .muted))
        .opacity(enabled ? 1 : 0.6)
    }
}

private struct CardContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 11) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            configuration.content.lettered(.status).foregroundStyle(Color.tone(.muted)).multilineTextAlignment(.trailing)
        }
    }
}

/// A row that leads to another page.
struct CardLink<Destination: View, Label: View>: View {
    @ViewBuilder var destination: () -> Destination
    @ViewBuilder var label: () -> Label
    @Environment(\.isInCards) private var isInCards

    var body: some View {
        if isInCards {
            NavigationLink(destination: { destination().pageBar() }) {
                HStack(spacing: 11) {
                    label().frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
                }
                .frame(minHeight: 42).contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(destination: { destination().pageBar() }, label: label)
        }
    }
}

extension CardLink where Label == Text {
    init(_ title: String, @ViewBuilder destination: @escaping () -> Destination) {
        self.init(destination: destination) { Text(title) }
    }
}

/// The words above a card.
struct CardHead: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View { FormWords(text).lettered(.formHead).fontWeight(.semibold).modifier(HeadLine()) }
}

/// The list of the system sets its titles further in than its cards.
private struct HeadLine: ViewModifier {
    @Environment(\.isInCards) private var isInCards

    func body(content: Content) -> some View { content.padding(.leading, isInCards ? 0 : -14) }
}

extension EnvironmentValues {
    var isInCards: Bool {
        get { self[InCards.self] }
        set { self[InCards.self] = newValue }
    }
}

private struct InCards: EnvironmentKey {
    static let defaultValue = false
}

/// The highlights, notes and places of one connection on this device.
private struct NotesSection: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @State private var erasing = false
    /// Made on request, because it asks the service for the titles.
    @State private var export: String?

    var body: some View {
        Section {
            if let problem = connection.store.problem ?? connection.sync.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4) }
            if connection.sync.isPossible {
                Toggle("在我的设备之间同步", isOn: Binding(get: { connection.sync.isOn }, set: connection.sync.turn)).toggleStyle(.palette)
                if connection.sync.isOn, connection.sync.waiting > 0 {
                    LabeledContent("还没有同步", value: "\(connection.sync.waiting)篇")
                }
            }
            LabeledContent("有笔记的文章", value: "\(connection.store.noted)篇")
            if let export {
                // Ready to share: the icon says so. A share link takes no style from the card, so it is given the whole row here.
                ShareLink(item: export, preview: SharePreview("Spark 笔记")) {
                    Label("导出笔记", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 42, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(Color.tone(.accent))
            } else {
                Button("导出笔记") { Task { export = await connection.exportNotes() } }.disabled(connection.store.noted == 0)
            }
            Button("删除这台设备上的笔记和进度", role: .destructive) { erasing = true }
                .disabled(connection.store.isEmpty && connection.store.problem == nil)
                .confirmationDialog("删除这台设备上的笔记和进度？", isPresented: $erasing, titleVisibility: .visible) {
                    Button(connection.store.problem == nil ? "删除\(connection.store.noted)篇的笔记和全部进度" : "删除全部笔记和进度", role: .destructive) { connection.store.erase(); export = nil }
                } message: {
                    Text(simplified: connection.store.problem == nil ? connection.sync.isOn || connection.isLocal && session.librarySync?.isOn == true && session.connection?.sync.isOn == true
                         ? "只删除这台设备上的。已经同步的仍在服务上，打开文章时会再次显示。还没有同步的不能恢复。" : "删除后不能恢复。需要的话，先导出笔记。服务上的资料不受影响。"
                         : "读不出来的笔记也会删掉，不能恢复。服务上的资料不受影响。")
                }
        } header: {
            CardHead("笔记与进度")
        } footer: {
            FormWords(connection.isLocal ? session.librarySync?.isOn == true && session.connection?.sync.isOn == true
                ? "已同步的资料，划线、笔记、读后感、星标、稍后再读、已读和读到的位置也会同步，只有你自己能看到。" : "划线、笔记、星标、已读和读到的位置存在这台设备上，现在不同步。以前同步过的仍在服务上。" : connection.sync.isOn
                ? "划线、笔记、读后感、星标、已读和读到的位置会存到 \(connection.service.title)，只有你自己能看到。没有网络时先存在这台设备上，连上后再同步。"
                : "新的划线、笔记、星标、已读和读到的位置只存在这台设备上，以前同步过的仍在服务上。断开连接后仍会保留，重新连接同一个账号就能看到。")
        }
        .listRowBackground(Color.tone(.soft))
        .onChange(of: connection.store.stamp) { export = nil }
        .onDisappear { export = nil }
    }
}

/// Where the service is and who this device is there.
private struct ServiceFacts: View {
    let connection: Connection

    var body: some View {
        Section {
            LabeledContent("服务", value: connection.service.title)
            LabeledContent("地址", value: connection.route.addresses.first?.host() ?? "")
            LabeledContent("工作空间", value: String(connection.info.workspace.prefix(8)))
            LabeledContent("身份", value: connection.info.parsedRole?.title ?? connection.info.role)
            LabeledContent("授权到期", value: connection.expiryDate)
        } header: {
            CardHead("已连接的服务")
        }
        .listRowBackground(Color.tone(.soft))
    }
}

/// What this device keeps of the service, and the way out.
private struct ServiceSettings: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @State private var adding = false
    @State private var leaving = false

    var body: some View {
        if connection.offline.isPossible, connection.canWrite {
            Section {
                if let problem = connection.offline.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4) }
                Toggle("离线保存我自己的文章", isOn: Binding(get: { connection.offline.isOn }, set: connection.offline.turn)).toggleStyle(.palette)
                    .disabled(!session.remembers)
                if connection.offline.isOn {
                    LabeledContent("已保存", value: "\(connection.offline.entries.count)篇，" + Int64(connection.offline.bytes).formatted(.byteCount(style: .file)))
                }
            } footer: {
                FormWords("打开后，你在这里读过的自己的文章会加密存在这台设备上，没有网络时也能读，不含图片、附件、节目和报告。别人共享给你的不会保存。关闭、断开连接，或联网后得知授权被解除时，会全部删掉。需要先打开下面的「保持连接」。")
            }
            .listRowBackground(Color.tone(.soft))
        }
        Section {
            Toggle("在这台设备上保持连接", isOn: Binding(get: { session.remembers }, set: session.setRemember))
                .toggleStyle(.palette)
        } footer: {
            FormWords("打开后，凭据存入这台设备的钥匙串，不会同步到 iCloud。" + (session.librarySync?.isOn == true ? "资料库同步打开着，你自己的文章也存在这台设备的本机资料库里，断开后仍会留下。"
                : "除了你打开离线保存的文章，手机上只存你自己文章里划线的那几句，和没保存完的修改。") + "关闭时，离线保存的文章会一起删掉。")
        }
        .listRowBackground(Color.tone(.soft))
        Section {
            Button("连接其他服务") { adding = true }
                .sheet(isPresented: $adding) { AddServiceView().environment(session) }
            Button("断开连接", role: .destructive) { leaving = true }
                .confirmationDialog("断开 \(connection.service.title)？", isPresented: $leaving, titleVisibility: .visible) {
                    Button("断开连接", role: .destructive) {
                        guard session.connection === connection else { return }
                        Task { await session.disconnect() }
                    }
                } message: {
                    Text(simplified: "服务会解除这台设备的授权。再次使用时需要重新配对，服务上的资料不受影响。"
                         + (connection.drafts.drafts.isEmpty ? "" : "这台设备上有\(connection.drafts.drafts.count)篇没保存的修改，会一起删掉。"))
                }
        } footer: {
            FormWords("只有你确认的提交、保存、移到废纸篓、任务操作、你自己的阅读记录和你打开的资料库同步，会改动服务上的资料。")
        }
        .listRowBackground(Color.tone(.soft))
    }
}

/// The connected service, on a page of its own beside the library of this phone.
private struct ServicePage: View {
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let service = session.connection {
                ServiceFacts(connection: service)
                NotesSection(connection: service)
                ServiceSettings(connection: service)
            }
        }
        .labeledContentStyle(QuietContent()).fontWeight(.medium)
        .formPage(appearance.palette)
        .sparkDetailColumn(.form)
        .centred()
        .smallTitle(session.connection?.service.title ?? "服务")
        .onChange(of: session.connection == nil) { if session.connection == nil { dismiss() } }
    }
}

private extension Connection {
    var expiryDate: String { Date(timeIntervalSince1970: Double(expires)).dateWords }
}

private extension ServiceRole {
    var title: String {
        switch self {
        case .owner: "所有者"
        case .member: "成员"
        case .guest: "访客"
        }
    }
}

/// The formulas are drawn by KaTeX, whose license asks to be shown.
private struct LicensesView: View {
    @State private var text = ""

    var body: some View {
        ScrollView { Text(verbatim: text).font(.footnote).foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading).padding(BlueTopMeasure.margin) }
            .sparkDetailColumn(.plainRows)
            .background(Color.tone(.paper))
            .smallTitle("开源许可")
            .task {
                let all = Bundle.main.url(forResource: "LICENSES", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                text = all.range(of: "\nKaTeX").map { String(all[$0.lowerBound...].dropFirst()) } ?? all
                let fonts = Bundle.main.url(forResource: "OFL", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                if !fonts.isEmpty { text += "\n\n" + fonts }
            }
    }
}
