import SwiftUI

@MainActor
struct ManagementTeam: View {
    let workspace: Workspace
    let link: ServiceLink
    let navigate: (ManagementRoute) -> Void
    let present: (ProfilePanel) -> Void
    let back: () -> Void
    var backTitle = "我的"

    @Environment(ReaderPreferences.self) private var prefs

    private var account: ProfileIdentity { ProfileIdentity(link: link) }
    private var access: PrivacyServiceAccess { PrivacyServiceAccess(info: link.info) }
    private var isOwner: Bool { link.info.role == "owner" }
    private var canViewRemoteTasks: Bool { isOwner || link.info.role == "member" }

    var body: some View {
        ManagementLayout("Spark Team", detail: account.identity, backTitle: backTitle, back: back) {
            hostOverview.padding(.bottom, 28)
            ManagementHeading("资料与服务")
            ManagementRow("团队书架", subtitle: "按 Spark Team 位置查看可访问的资料", symbol: "books.vertical",
                          id: "profile.team.shelf") {
                workspace.resetFilters()
                workspace.libraryScope = "全部"
                workspace.shelfServiceLocation = .team
                workspace.go(.library)
            }
            if canViewRemoteTasks {
                ManagementRow("后台任务", subtitle: access.episodes, symbol: "checklist", status: "选择设备",
                              id: "profile.detail.tasks") { present(.tasks) }
            }
            HStack(spacing: 13) {
                Image(systemName: "externaldrive").foregroundStyle(Theme.muted)
                    .frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("存储与备份").font(.subheadline.weight(.semibold))
                    Text("暂无主机备份信息").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            Divider()

            ManagementHeading("访问方式").padding(.top, 28)
            if account.canManageDevices {
                ManagementRow(isOwner ? "团队成员与设备" : "配对设备", subtitle: access.management,
                              symbol: isOwner ? "person.2" : "laptopcomputer.and.iphone",
                              id: "profile.detail.devices") { present(.devices(link.id)) }
            } else {
                note(link.info.paired ? "请使用主凭据管理成员与设备。" : access.documents)
            }
        } rail: {
            VStack(alignment: .leading, spacing: 8) {
                ManagementHeading("连接与权限")
                note("项目职责不会扩大资料权限。私人批注、聊天和个人资产记录不随正文共享。")
                if let sharing = access.sharing { note(sharing) }
            }
            VStack(alignment: .leading, spacing: 8) {
                ManagementHeading("可用空间")
                note("服务未提供主机容量和剩余空间。")
            }
            VStack(alignment: .leading, spacing: 0) {
                ManagementRow("查看我的任务", symbol: "checklist", id: "profile.team.jobs") { navigate(.jobs) }
                ManagementRow("连接与同步", symbol: "arrow.triangle.2.circlepath",
                              id: "profile.team.sync") { navigate(.sync) }
                ManagementRow("统一搜索…", symbol: "magnifyingglass", id: "profile.detail.search") {
                    present(.search)
                }
                ManagementRow("管理服务连接…", symbol: "network", id: "profile.detail.connection") {
                    present(.connection)
                }
                if workspace.isLocal {
                    ManagementRow("隐私与数据…", symbol: "lock.shield", id: "profile.detail.privacy") { present(.privacy) }
                }
            }
        }
    }

    private var hostOverview: some View {
        let checking = workspace.isCheckingConnection(link)
        let status = workspace.connectionStatus(for: link)
        return HStack(spacing: 20) {
            SparkMark()
                .fill(prefs.signal)
                .frame(width: 24, height: 24)
                .frame(width: 72, height: 72)
                .background(Theme.paper, in: .rect(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.rule) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Spark Team").font(.caption).tracking(1).foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("profile.detail.title")
                Text(verbatim: account.host).font(.title2.weight(.semibold))
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Text(checking ? "正在检查…" : status.checkMessage)
                    .font(.callout)
                    .foregroundStyle(status == .verified ? prefs.accent : Theme.muted)
                    .accessibilityIdentifier("profile.connection.status")
                Button("检查连接") {
                    Task { await workspace.checkConnection(link) }
                }
                .buttonStyle(.link)
                .disabled(checking)
                .accessibilityIdentifier("profile.connection.check")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sidebar, in: .rect(cornerRadius: 14))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
}
