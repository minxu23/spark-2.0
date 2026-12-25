import AppKit
import SwiftUI

enum ProfileDestination: Hashable {
    case team(String)
    case cloudDesk(String)
    case account(String)

    case localLibrary, backup, contentUpdates, chapterBackfill, recent, gettingStarted, research

    var connectionID: String? {
        switch self {
        case .team(let id), .cloudDesk(let id), .account(let id): id
        case .localLibrary, .backup, .contentUpdates, .chapterBackfill, .recent, .gettingStarted, .research: nil
        }
    }

    static func overview(_ link: ServiceLink) -> Self {
        link.info.service == "team" ? .team(link.id) : .cloudDesk(link.id)
    }
}

struct ProfileSources {
    let local: LocalLibrary?
    let connections: [ServiceLink]

    @MainActor init(_ workspace: Workspace) {
        local = workspace.local
        connections = workspace.services
    }

    var toolbarLabel: String {
        if connections.isEmpty { return local == nil ? "示例资料" : "仅本机" }
        let count = connections.count + (local == nil ? 0 : 1)
        return "\(count) 个位置"
    }

    var localName: String { local?.location.folder.lastPathComponent ?? "示例资料" }
    var localSummary: String {
        guard let local else { return "内置示例库" }
        let skipped = local.skipped > 0 ? " · 跳过 \(local.skipped) 项" : ""
        return "本机 · \(local.articles.count) 篇资料" + skipped
    }
}

struct ProfileIdentity {
    let link: ServiceLink

    var host: String { link.api.endpoint.host ?? link.name }
    var identity: String { PrivacyServiceAccess(info: link.info).identity }
    var canManageDevices: Bool { PrivacyServiceAccess(info: link.info).management != nil }

    @MainActor func detail(in workspace: Workspace) -> String {
        workspace.connectionStatus(for: link).label + " · " + host + " · " + identity
    }

    @MainActor func disconnect(from workspace: Workspace) {
        workspace.services.removeAll { $0.connectionSession == link.connectionSession }
    }
}

struct ProfilePage: View {
    let workspace: Workspace
    let session: LibrarySession?
    let assistantName: String
    @Binding var path: [ProfileDestination]
    let navigate: (ManagementRoute) -> Void
    let present: @MainActor (ProfilePanel) -> Void
    @Environment(ReaderPreferences.self) private var prefs
    @State private var confirmingExit = false

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 800
            let sidePadding: CGFloat = wide ? 52 : geometry.size.width < 440 ? 16 : 24
            let topPadding: CGFloat = wide ? 35 : 24
            let page = path.last
            VStack(spacing: 0) {
                header(page)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, sidePadding).padding(.top, topPadding).padding(.bottom, 20)
                    .frame(maxWidth: 1220).frame(maxWidth: .infinity)
                    .accessibilityElement(children: .contain)
                ScrollView {
                    Group {
                        if let page {
                            detailPage(page, wide: wide)
                        } else {
                            columns(wide: wide) {
                                VStack(alignment: .leading, spacing: 26) {
                                    libraryAndDevices
                                    workbench
                                    preferences
                                }
                            } rail: {
                                VStack(alignment: .leading, spacing: 26) {
                                    accounts
                                    recentEntries
                                }
                            }
                        }
                    }
                    .padding(.horizontal, sidePadding)
                    .padding(.bottom, topPadding)
                    .frame(maxWidth: 1220, alignment: .leading).frame(maxWidth: .infinity)
                    .accessibilityElement(children: .contain)
                }
                .id(path)
            }
        }
        .foregroundStyle(Theme.ink).background(Theme.paper)
        .onChange(of: workspace.services.map(\.id), initial: true) { _, ids in
            if let missing = path.firstIndex(where: { destination in
                destination.connectionID.map { !ids.contains($0) } ?? false
            }) {
                path.removeSubrange(missing...)
            }
        }
    }

    @ViewBuilder private func header(_ page: ProfileDestination?) -> some View {
        if let page {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    if !path.isEmpty { path.removeLast() }
                } label: {
                    Label(backTitle, systemImage: "chevron.left")
                }
                .buttonStyle(.link).foregroundStyle(prefs.accent)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("返回" + backTitle)
                .accessibilityIdentifier("profile.back")
                title(detailTitle(page), id: "profile.detail.title")
            }
            .tint(prefs.accent)
        } else {
            title("我的", id: "profile.title")
        }
    }

    private var backTitle: String {
        guard path.count > 1 else { return "我的" }
        return detailTitle(path[path.count - 2])
    }

    private func columns<Main: View, Rail: View>(wide: Bool,
        @ViewBuilder main: () -> Main, @ViewBuilder rail: () -> Rail) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 32))
                          : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
        return layout {
            main().frame(maxWidth: .infinity, alignment: .leading)
            rail()
                .frame(width: wide ? 232 : nil, alignment: .leading)
                .frame(maxWidth: wide ? nil : .infinity, alignment: .leading)
                .padding(.leading, wide ? 22 : 0)
                .padding(.top, wide ? 0 : 20)
                .overlay(alignment: wide ? .leading : .top) {
                    if wide { Theme.rule.frame(width: 1) }
                    else { Theme.rule.frame(height: 1) }
                }
        }
    }

    private func title(_ name: String, id: String) -> some View {
        Text(name).font(.system(size: 32, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(name).accessibilityAddTraits(.isHeader).accessibilityIdentifier(id)
    }

    private var libraryAndDevices: some View {
        let sources = ProfileSources(workspace)
        return VStack(alignment: .leading, spacing: 0) {
            heading("资料与设备")
            if !sources.connections.contains(where: { $0.info.service == "team" }) {
                ProfileRow(title: "连接 Spark Team", subtitle: "使用设备配对码连接自己的设备",
                           symbol: "server.rack", id: "profile.team.connect") { present(.teamConnection) }
            }
            ProfileRow(title: "管理资料来源", subtitle: sources.toolbarLabel, symbol: "books.vertical",
                       id: "profile.sources") { present(.sources) }
            ForEach(sources.connections) { link in
                let account = ProfileIdentity(link: link)
                let isTeam = link.info.service == "team"
                let destination = isTeam ? "Spark Team" : "云端私人工作台"
                ProfileRow(title: destination, subtitle: account.detail(in: workspace),
                           symbol: isTeam ? "server.rack" : "icloud", id: "profile.service." + link.id) {
                    if isTeam { navigate(.team(link.id)) }
                    else { path.append(.overview(link)) }
                }
                if account.canManageDevices {
                    ProfileRow(title: "成员与设备", subtitle: account.host, symbol: "laptopcomputer.and.iphone",
                               id: "profile.devices." + link.id) { present(.devices(link.id)) }
                }
            }
            ProfileRow(title: sources.localName, subtitle: sources.localSummary, symbol: "internaldrive",
                       id: "profile.local") { path.append(.localLibrary) }
        }.accessibilityElement(children: .contain)
    }

    private var workbench: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("工作台")
            ProfileRow(title: "连接与同步", subtitle: "管理存储位置与资料传输", symbol: "arrow.triangle.2.circlepath",
                       id: "profile.sync") { navigate(.sync) }
            if workspace.jobs != nil {
                ProfileRow(title: "订阅管理", subtitle: "本机订阅更新、收录队列与任务记录", symbol: "tray.full",
                           id: "profile.localTasks") { workspace.tools("订阅") }
                ProfileRow(title: "内容更新", subtitle: "每日简报与每周复盘", symbol: "calendar",
                           id: "profile.contentUpdates") { path.append(.contentUpdates) }
                if workspace.isLocal {
                    ProfileRow(title: "补齐章节短标题", subtitle: "选择本机播客单集并预览待补章节",
                               symbol: "list.bullet.indent", id: "profile.chapterBackfill") {
                        path.append(.chapterBackfill)
                    }
                }
            }
            if workspace.research.available && (!workspace.research.entries.isEmpty || ownsResearchTeam) {
                ProfileRow(title: "研究项目", subtitle: "来源跟踪状态与模型授权默认值", symbol: "scope",
                           id: "profile.research") { path.append(.research) }
            }
            ProfileRow(title: "任务中心", subtitle: "选择执行位置、查看进度与成果", symbol: "checklist",
                       id: "profile.jobs") { navigate(.jobs) }
            if !workspace.services.isEmpty {
                ProfileRow(title: "远端任务…", subtitle: "查看 Team 或云端任务", symbol: "list.bullet.rectangle",
                           id: "profile.remoteTasks") { present(.tasks) }
            }
        }.accessibilityElement(children: .contain)
    }

    /// The owner may have to name a new lead even without taking part in any project.
    private var ownsResearchTeam: Bool {
        workspace.services.contains { $0.info.canResearch && $0.info.role == "owner" && $0.info.investment?.participants == true }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("偏好")
            let model = workspace.jobs.map { assistantName + " · " + $0.provider.rawValue } ?? assistantName
            ProfileRow(title: workspace.jobs == nil ? "助手名称" : "助手与模型", subtitle: model, symbol: "sparkles",
                       id: "profile.models") { present(.models) }
            ProfileRow(title: "阅读与外观", subtitle: prefs.palette.title, symbol: "circle.lefthalf.filled",
                       id: "profile.appearance") { present(.appearance) }
            if workspace.local != nil {
                ProfileRow(title: "隐私与数据…", subtitle: "本机资料、保险箱与备份范围",
                           symbol: "lock.shield", id: "privacy.open") { present(.privacy) }
            }
        }.accessibilityElement(children: .contain)
    }

    private var accounts: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("账号与服务")
            if workspace.services.isEmpty {
                Text("使用本机资料无需登录云端。")
                    .font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 10)
            }
            ProfileRow(title: workspace.services.isEmpty ? "连接 Spark Cloud…" : "管理服务连接…",
                       symbol: "network", id: "profile.connect") { present(.connection) }
            ForEach(workspace.services.filter { $0.info.service == "cloud" }) { link in
                ProfileRow(title: "云端账号", subtitle: ProfileIdentity(link: link).detail(in: workspace),
                           symbol: "person.crop.circle", id: "profile.account." + link.id) { path.append(.account(link.id)) }
            }
            if workspace.services.contains(where: \.info.canUseRelays) || CaptionRelayStore.own.settings != nil {
                ProfileRow(title: "用这台 Mac 代取字幕", subtitle: CaptionRelayStore.own.settings == nil ? "未开启" : "已开启",
                           symbol: "captions.bubble", id: "profile.captionRelay") { present(.captionRelay(nil)) }
            }
            ProfileRow(title: "公共订阅", symbol: "dot.radiowaves.left.and.right",
                       id: "profile.publicSubscriptions") { navigate(.subscriptions) }
            if !workspace.services.isEmpty {
                ProfileRow(title: "统一搜索…", symbol: "magnifyingglass", id: "profile.remoteSearch") { present(.search) }
            }
            if workspace.local != nil {
                ProfileRow(title: "备份与导出", symbol: "square.and.arrow.up", id: "profile.export") {
                    path.append(.backup)
                }
            }
        }.accessibilityElement(children: .contain)
    }

    private var recentEntries: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("常用操作")
            ProfileRow(title: "最近操作", symbol: "clock.arrow.circlepath", id: "profile.recent") {
                path.append(.recent)
            }
            ProfileRow(title: "查看首次使用", symbol: "sparkle.magnifyingglass", id: "profile.gettingStarted") {
                path.append(.gettingStarted)
            }
        }.accessibilityElement(children: .contain)
    }

    private func detailTitle(_ page: ProfileDestination) -> String {
        switch page {
        case .team: "Spark Team"
        case .cloudDesk: "云端私人工作台"
        case .account: "云端账号"
        case .localLibrary: workspace.isLocal ? "本机资料" : "示例资料"
        case .backup: "备份、恢复与导出"
        case .contentUpdates: "内容更新"
        case .chapterBackfill: "补齐章节短标题"
        case .recent: "最近操作"
        case .gettingStarted: "首次使用"
        case .research: "研究项目"
        }
    }

    @ViewBuilder private func detailPage(_ page: ProfileDestination, wide: Bool) -> some View {
        switch page {
        case .team(let id), .cloudDesk(let id), .account(let id):
            if let link = workspace.services.first(where: { $0.id == id }) {
                servicePage(page, link: link, wide: wide)
            }
        default:
            ProfileLocalDetail(page: page, workspace: workspace, session: session, present: present) { path.append($0) }
                .frame(maxWidth: 680, alignment: .leading)
        }
    }

    private func servicePage(_ page: ProfileDestination, link: ServiceLink, wide: Bool) -> some View {
        let account = ProfileIdentity(link: link)
        return columns(wide: wide) {
            switch page {
            case .team, .cloudDesk:
                overview(page, account: account)
            case .account:
                accountSettings(account)
            default:
                EmptyView()
            }
        } rail: {
            VStack(alignment: .leading, spacing: 0) {
                heading("连接与权限")
                Text(PrivacyServiceAccess(info: link.info).documents)
                    .font(.callout).foregroundStyle(Theme.muted).padding(.bottom, 8)
                ProfileRow(title: "管理服务连接…", symbol: "network", id: "profile.detail.connection") {
                    present(.connection)
                }
                if workspace.isLocal {
                    ProfileRow(title: "隐私与数据…", symbol: "lock.shield", id: "profile.detail.privacy") {
                        present(.privacy)
                    }
                }
            }
        }.id(page)
    }

    private func overview(_ page: ProfileDestination, account: ProfileIdentity) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ProfileConnectionCard(account: account, workspace: workspace).padding(.bottom, 22)
            heading("资料与服务")
            ProfileRow(title: "查找资料…", subtitle: "打开统一搜索，手动选择搜索范围", symbol: "magnifyingglass",
                       id: "profile.detail.search") { present(.search) }
            ProfileRow(title: "远端任务…", subtitle: "在任务页选择执行位置", symbol: "list.bullet.rectangle",
                       id: "profile.detail.tasks") { present(.tasks) }
            if case .cloudDesk = page {
                ProfileRow(title: "管理云端账号", subtitle: account.identity, symbol: "person.crop.circle",
                           id: "profile.detail.account") { path.append(.account(account.link.id)) }
            }
            if account.canManageDevices {
                ProfileRow(title: "成员与设备", symbol: "laptopcomputer.and.iphone", id: "profile.detail.devices") {
                    present(.devices(account.link.id))
                }
            }
        }
    }

    private func accountSettings(_ account: ProfileIdentity) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ProfileConnectionCard(account: account, workspace: workspace).padding(.bottom, 22)
            heading("账号管理")
            ProfileRow(title: "退出当前连接…", subtitle: "结束当前窗口对该空间的访问", symbol: "rectangle.portrait.and.arrow.right",
                       id: "profile.signOut") { confirmingExit = true }
            if account.link.info.canUseRelays {
                ProfileRow(title: "用这台 Mac 代取字幕…", subtitle: "YouTube 拒绝 Cloud 时，由这台 Mac 去取", symbol: "captions.bubble",
                           id: "profile.account.captionRelay") { present(.captionRelay(account.link.id)) }
            }
            ProfileRow(title: account.link.info.canManageAccount ? "导出与注销…" : "注销前须知…",
                       subtitle: account.link.info.canManageAccount ? "下载个人资料、查看或撤回申请" : "当前连接不支持自助注销", symbol: "exclamationmark.shield",
                       id: "profile.closing") { present(.closing(account.link.id)) }
        }
        .sheet(isPresented: $confirmingExit) {
            ProfilePanelFrame(title: "退出当前连接？", id: "profile.signOut.title") {
                Text("退出后，这个窗口将停止访问 \(account.host)。本机资料和远端账号仍会保留。")
                    .fixedSize(horizontal: false, vertical: true)
                let unsent = workspace.unsent(with: account.link)
                if !unsent.isEmpty {
                    Text("还没有送出的内容会丢失：" + unsent.joined(separator: "、") + "。")
                        .foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { confirmingExit = false }
                        .accessibilityIdentifier("profile.signOut.cancel")
                    Button("退出连接", role: .destructive) {
                        confirmingExit = false
                        account.disconnect(from: workspace)
                        path.removeAll()
                    }.accessibilityIdentifier("profile.signOut.confirm")
                }
            }.frame(width: 420)
        }
    }

    private func heading(_ name: String) -> some View {
        Text(name).font(.system(size: 17, weight: .medium)).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
    }
}

struct ProfileRow: View {
    @Environment(ReaderPreferences.self) private var prefs
    let title: String
    var subtitle: String? = nil
    let symbol: String
    let id: String
    let action: @MainActor () -> Void

    var body: some View {
        ZStack {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: symbol).foregroundStyle(prefs.signal).frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 14)).foregroundStyle(Theme.ink)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .lineLimit(3).truncationMode(.tail)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)
            .frame(minHeight: subtitle == nil ? 36 : 48)
            .accessibilityHidden(true)
            ProfileRowButton(title: title, help: subtitle, id: id, action: action)
        }.fixedSize(horizontal: false, vertical: true)
        Theme.rule.frame(height: 1).accessibilityHidden(true)
    }
}

// Keep the row's real button in the AppKit accessibility tree inside ScrollView.
struct ProfileRowButton: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let help: String?
    let id: String
    let action: @MainActor () -> Void

    func makeNSView(context: Context) -> RowButton {
        let button = RowButton()
        button.title = ""
        button.isBordered = false
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.target = button
        button.action = #selector(RowButton.activate)
        return button
    }

    func updateNSView(_ view: RowButton, context: Context) {
        view.isEnabled = isEnabled
        view.setAccessibilityIdentifier(id)
        view.setAccessibilityLabel(title)
        view.setAccessibilityTitle(title)
        view.setAccessibilityHelp(help)
        view.activateRow = action
    }

    final class RowButton: NSButton {
        var activateRow: (@MainActor () -> Void)?

        @objc func activate() { activateRow?() }

        override func accessibilityPerformPress() -> Bool {
            guard isEnabled, window != nil, let action, let target else { return false }
            return sendAction(action, to: target)
        }
    }
}
