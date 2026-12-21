import SwiftUI

struct ManagementSync: View {
    let workspace: Workspace
    let navigate: (ManagementRoute) -> Void
    let present: (ProfilePanel) -> Void
    let back: () -> Void
    var backTitle = "我的"

    var body: some View {
        let sources = ProfileSources(workspace)
        ManagementLayout("连接与同步", detail: sources.local == nil ? "示例资料" : "个人笔记库",
                         backTitle: backTitle, back: back) {
            ManagementHeading("存储位置")
            ManagementRow(sources.local == nil ? "示例资料" : "个人笔记库",
                          subtitle: sources.local.map {
                              $0.location.folder.pathComponents.suffix(2).filter { $0 != "/" }.joined(separator: " / ")
                          },
                          symbol: "books.vertical", status: sources.toolbarLabel, id: "management.sync.storage") {
                present(.sources)
            }
            let deviceAccounts = sources.connections.filter { ProfileIdentity(link: $0).canManageDevices }
            if deviceAccounts.isEmpty {
                ManagementRow("设备同步", subtitle: "暂无可管理的设备连接", symbol: "laptopcomputer.and.iphone",
                              id: "management.sync.devices") {
                    present(.connection)
                }
            } else {
                ForEach(deviceAccounts) { link in
                    ManagementRow("设备同步", subtitle: link.name + " · " + ProfileIdentity(link: link).host,
                                  symbol: "laptopcomputer.and.iphone", id: "management.sync.devices." + link.id) {
                        present(.devices(link.id))
                    }
                }
            }
            if !sources.connections.contains(where: { $0.info.service == "team" }) {
                ManagementRow("Spark Team", subtitle: "暂无团队连接", symbol: "sidebar.left",
                              id: "management.sync.connectTeam") {
                    present(.connection)
                }
            }
            ForEach(sources.connections) { link in
                let identity = ProfileIdentity(link: link)
                let isTeam = link.info.service == "team"
                ManagementRow(link.name, subtitle: identity.host + " · " + identity.identity,
                              symbol: isTeam ? "sidebar.left" : "icloud",
                              status: workspace.connectionStatus(for: link).label, id: "management.sync.service." + link.id) {
                    if isTeam {
                        navigate(.team(link.id))
                    } else {
                        present(.connection)
                    }
                }
            }

            if sources.local != nil && !sources.connections.isEmpty {
                ManagementRow("预览资料传输", subtitle: "搜索本机资料发送副本，或选择本人远端正文预览下载",
                              symbol: "arrow.left.arrow.right", id: "management.sync.transfer") {
                    present(.search)
                }
            }

            ManagementHeading("公共内容").padding(.top, 28)
            ManagementRow("公共服务器", subtitle: "当前版本暂无公共服务接口",
                          symbol: "sun.horizon", status: "未连接", id: "management.sync.publicServer") {
                navigate(.subscriptions)
            }
            ManagementRow("公共文章划线", subtitle: "查看划线发送与整篇替换范围",
                          symbol: "doc.text", status: "已关闭", id: "management.sync.highlights") {
                navigate(.subscriptions)
            }

            ManagementHeading("最近活动").padding(.top, 28)
            ManagementRow("查看任务与失败记录", subtitle: "按执行位置查看下载和写入结果",
                          symbol: "checklist", id: "management.sync.jobs") {
                navigate(.jobs)
            }
        } rail: {
            ManagementHeading("数据如何流动")
            Text("设备同步与公共更新分开管理。传输前核对方向和资料范围，跨设备传输不代表允许公开或交给模型处理。")
                .font(.callout).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                railButton("隐私与数据", symbol: "slider.horizontal.3", id: "management.sync.privacy") {
                    present(.privacy)
                }
                .disabled(sources.local == nil)
                railButton("管理资料来源", symbol: "rectangle.split.3x1", id: "management.sync.sources") {
                    present(.sources)
                }
            }
        }
    }

    private func railButton(_ title: String, symbol: String, id: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.callout)
                .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
