import AppKit
import SwiftUI

enum ProfilePanel: Hashable, Identifiable {
    case appearance, sources, connection, search, tasks, models, privacy, publicSubscriptions
    case teamConnection, devices(String), closing(String), captionRelay(String?), personal

    var id: Self { self }

    var connectionMethod: String { self == .teamConnection ? "设备配对码" : "访问令牌" }

    var serviceTab: String {
        switch self {
        case .search: "统一搜索"
        case .tasks: "远端任务"
        default: "连接"
        }
    }
}

struct ProfileAppearancePanel: View {
    @Environment(ReaderPreferences.self) private var prefs
    let canPreview: Bool
    let preview: () -> Void

    var body: some View {
        @Bindable var settings = prefs
        ProfilePanelFrame(title: "阅读与外观", id: "profile.appearance.title") {
            VStack(alignment: .leading, spacing: 16) {
                Text("主题色").font(.callout).foregroundStyle(Theme.muted)
                LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 8) {
                    ForEach(AppPalette.allCases) { themeOption($0) }
                }
                Text("应用图标").font(.callout).foregroundStyle(Theme.muted)
                LazyVGrid(columns: Array(repeating: .init(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(AppIcon.allCases) { iconOption($0) }
                }
                Text("所选图标显示在程序坞和访达中。")
                    .font(.caption).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 8) {
                    Picker("阅读纸色", selection: $settings.layout.sheet) {
                        ForEach(["跟随", "云舞白", "纯白", "暖纸", "深色"], id: \.self) { Text($0) }
                    }.secondaryPicker().accessibilityIdentifier("profile.appearance.paper")
                    Text("窗口明暗跟随 macOS。阅读纸色单独设置。").font(.caption).foregroundStyle(Theme.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Theme.sidebar, in: .rect(cornerRadius: 8))
                Button("阅读版式 · 实时预览", systemImage: "doc.plaintext", action: preview)
                    .buttonStyle(.link).disabled(!canPreview).accessibilityIdentifier("profile.appearance.preview")
            }
        }.frame(width: 450)
    }

    private func iconOption(_ icon: AppIcon) -> some View {
        let selected = prefs.icon == icon
        return Button {
            prefs.icon = icon
        } label: {
            VStack(spacing: 2) {
                if let image = AppIcon.images[icon] {
                    Image(nsImage: image).resizable().interpolation(.high).frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                }
                Text(icon.title).font(.system(size: 12)).foregroundStyle(Theme.ink)
            }.padding(.top, 6).padding(.bottom, 8).frame(maxWidth: .infinity)
                .background(selected ? Theme.soft : Theme.paper, in: .rect(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(selected ? prefs.signal : Theme.rule, lineWidth: selected ? 1.5 : 1)
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("profile.appearance.icon." + icon.rawValue)
    }

    private func themeOption(_ palette: AppPalette) -> some View {
        let selected = prefs.palette == palette
        let color = palette.signalColor
        return Button {
            prefs.palette = palette
        } label: {
            HStack(spacing: 8) {
                ThemeArtwork(palette: palette)
                    .frame(width: 48, height: 27).clipShape(.rect(cornerRadius: 5))
                Text(palette.title).foregroundStyle(Theme.ink)
            }.font(.system(size: 13, weight: .regular))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Theme.soft : Theme.paper, in: .rect(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(selected ? color : Theme.rule, lineWidth: selected ? 1.5 : 1)
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("profile.appearance." + (palette == .cloud ? "blue" : palette == .pine ? "green" : palette.rawValue))
    }
}

struct ProfileSourcesPanel: View {
    let workspace: Workspace
    var chooseLibrary: (@MainActor () -> Void)?
    let openLibrary: @MainActor () -> Void
    let openService: @MainActor (ServiceLink) -> Void
    let manage: @MainActor () -> Void

    var body: some View {
        let sources = ProfileSources(workspace)
        return ProfilePanelFrame(title: "资料来源", id: "profile.sources.title") {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ProfileRow(title: sources.local == nil ? "示例资料" : "本机",
                               subtitle: sources.local.map { _ in sources.localName + " · " + sources.localSummary },
                               symbol: "internaldrive", id: "profile.sources.local", action: openLibrary)
                    ForEach(sources.connections) { link in
                        ProfileRow(title: link.name, subtitle: ProfileIdentity(link: link).detail(in: workspace),
                                   symbol: link.info.service == "team" ? "server.rack" : "icloud",
                                   id: "profile.sources." + link.id) { openService(link) }
                    }
                    if let chooseLibrary {
                        ProfileRow(title: "打开资料库…", symbol: "folder", id: "profile.sources.openLibrary", action: chooseLibrary)
                    }
                    ProfileRow(title: "管理连接…", symbol: "network", id: "profile.sources.manage", action: manage)
                }.accessibilityElement(children: .contain)
            }.scrollIndicators(.never)
        }.frame(width: 472, height: min(460, 206 + 59 * CGFloat(sources.connections.count) + (chooseLibrary == nil ? 0 : 39)))
    }
}

struct ProfileModelPanel: View {
    let jobs: LibraryJobs?
    var assistantName: Binding<String>? = nil
    var hostSize = CGSize(width: 720, height: 680)

    var body: some View {
        ProfilePanelFrame(title: jobs == nil ? "助手名称" : "助手与模型", id: "profile.models.title") {
            if let assistantName {
                TextField("助手名称", text: assistantName).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("profile.assistantName")
            }
            if let jobs {
                Form { ModelPanel(jobs: jobs) }.formStyle(.grouped).scrollContentBackground(.hidden)
            }
        }
        .frame(width: min(jobs == nil ? 420 : 620, max(320, hostSize.width - 36)),
               height: jobs == nil ? nil : min(598, max(320, hostSize.height - 44)))
    }
}

struct ProfileClosingPanel: View {
    let account: ProfileIdentity
    let local: LocalLibrary?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ProfilePanelFrame(title: "注销前须知", id: "profile.closing.title") {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(account.link.name) · \(account.host)")
                    .font(.callout).foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 6) {
                    Text("生产账号注销暂未开放").fontWeight(.semibold)
                        .accessibilityIdentifier("profile.closing.status")
                    Text("当前没有提交入口。打开此页不会创建申请或开始等待期。")
                        .font(.callout)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(Theme.sidebar, in: .rect(cornerRadius: 8))
                Text("正式开放前，等待期限、撤销方式、期满后会清除哪些云端资料，以及能否恢复，均待服务确认。原型中的 30 天期限尚未生效。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("先查看导出范围") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本机 Markdown ZIP 包含正文、随手记和支持的附件。私人划线、批注、星标、阅读位置和云端账号数据不在此导出范围。")
                        Text("云端账号批量导出暂未开放。可在统一搜索中逐篇预览本人资料并同步到本机，再导出本机副本。")
                        if let local {
                            LibraryExportPanel(location: local.location)
                        }
                    }.font(.callout).padding(.top, 8)
                }.accessibilityIdentifier("profile.closing.exportScope")
                HStack {
                    Spacer()
                    Button("返回账号管理") { dismiss() }
                        .accessibilityIdentifier("profile.closing.return")
                }
            }
        }.frame(width: 485)
    }
}

struct ProfileDevicePanel: View {
    let link: ServiceLink

    var body: some View {
        ProfilePanelFrame(title: link.name, id: "profile.devices.title") {
            ServiceMembers(link: link)
        }.frame(width: 550, height: 430)
    }
}

struct ProfilePanelFrame<Content: View>: View {
    let title: String
    let id: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader).accessibilityIdentifier(id)
                Spacer()
                Button("关闭", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).tint(nil).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("profile.panel.close")
            }
            content()
        }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Theme.ink).background(Theme.paper)
    }
}

extension ServiceConnectionStatus {
    var label: String {
        switch self {
        case .configured: "已配置"
        case .verified: "已验证"
        case .offline: "离线"
        case .authorizationExpired: "授权失效"
        }
    }

    var checkMessage: String {
        switch self {
        case .configured: "已配置，尚未检查"
        case .verified: "连接已验证"
        case .offline: "当前无法连接，可重试"
        case .authorizationExpired: "授权失效，请重新连接"
        }
    }
}

struct ProfileConnectionCard: View {
    let account: ProfileIdentity
    let workspace: Workspace
    @Environment(ReaderPreferences.self) private var prefs

    private var info: ServiceConnection.Info { account.link.info }

    var body: some View {
        let checking = workspace.isCheckingConnection(account.link)
        VStack(alignment: .leading, spacing: 10) {
            Label(info.service == "team" ? "Spark Team" : "Spark Cloud",
                  systemImage: info.service == "team" ? "server.rack" : "icloud")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(prefs.accent)
            Text(account.host).font(.title2.bold()).textSelection(.enabled)
                .lineLimit(2).truncationMode(.middle)
            Text("成员 \(info.member) · \(PrivacyServiceAccess(info: info).identity)")
                .font(.subheadline).textSelection(.enabled)
            HStack {
                ProfileConnectionStatus(text: checking ? "正在检查…" : workspace.connectionStatus(for: account.link).checkMessage)
                    .frame(height: 24)
                Spacer(minLength: 8)
                ZStack {
                    Text("检查连接").foregroundStyle(prefs.accent).accessibilityHidden(true)
                    ProfileRowButton(title: "检查连接", help: nil, id: "profile.connection.check") {
                        Task { await workspace.checkConnection(account.link) }
                    }.disabled(checking)
                }.frame(width: 68, height: 26)
            }.font(.callout)
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.sidebar, in: .rect(cornerRadius: 12))
    }
}

private struct ProfileConnectionStatus: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.setAccessibilityIdentifier("profile.connection.status")
        return label
    }

    func updateNSView(_ view: NSTextField, context: Context) {
        view.stringValue = text
        view.setAccessibilityLabel(text)
    }
}
