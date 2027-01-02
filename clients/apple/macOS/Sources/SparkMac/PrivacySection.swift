import ServiceManagement
import SwiftUI

@MainActor
struct PrivacySection: View {
    let workspace: Workspace
    let library: LocalLibrary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkLibrarySession) private var session
    @Environment(ReaderPreferences.self) private var prefs
    @AppStorage(BackgroundRefresh.key) private var backgroundGrant: Data?
    @State private var pages: [Page] = [.privacy]
    @State private var services = false
    @State private var tasks = false
    @State private var models = false
    @State private var rebuild: Task<Void, Never>?
    @State private var pictureWork: Task<Void, Never>?
    @State private var confirmRebuild = false
    @State private var indexMessage = ""

    private enum Page: String {
        case privacy = "隐私与数据", storage = "存储与缓存", backup = "备份与恢复"
        case cleanup = "数据清理", export = "导出资料", models = "模型与费用", permissions = "连接与服务权限"

        var id: String {
            switch self {
            case .privacy: "privacy"
            case .storage: "storage"
            case .backup: "backup"
            case .cleanup: "cleanup"
            case .export: "export"
            case .models: "models"
            case .permissions: "permissions"
            }
        }
    }

    private var page: Page { pages.last ?? .privacy }
    private var currentLibrary: LocalLibrary { workspace.local ?? library }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if pages.count > 1 {
                        Button("‹ " + pages[pages.count - 2].rawValue) { pages.removeLast() }
                            .buttonStyle(.link).keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("privacy.back")
                    }
                    Spacer()
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("privacy.close")
                        .modifier(PrivacyCloseShortcut(enabled: pages.count == 1))
                }
                Text(page.rawValue).font(.system(size: 30, weight: .bold))
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("privacy.title")
            }
            .padding(.horizontal, 26).padding(.vertical, 18)
            Divider()
            Form {
                switch page {
                case .privacy: overview
                case .storage: storage
                case .backup:
                    PrivacyBackupPanel(workspace: workspace, location: currentLibrary.location)
                        .id(currentLibrary.location.storageID)
                case .cleanup:
                    PictureBackfillSection(workspace: workspace, location: currentLibrary.location, work: $pictureWork).id(currentLibrary.location.storageID)
                    CleanupPanel(workspace: workspace, location: currentLibrary.location).id(currentLibrary.location.storageID)
                case .export:
                    LibraryExportPanel(location: currentLibrary.location).id(currentLibrary.location.storageID)
                case .models:
                    if let jobs = workspace.jobs {
                        localServices(jobs)
                        Section { Button("打开模型设置…") { models = true } }
                    }
                    sending
                case .permissions:
                    connectedServices
                    Section { Button("打开资料与服务…") { services = true } }
                    sending
                }
            }
            .id(page)
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 580, height: 480)
        .background(Theme.paper)
        .foregroundStyle(Theme.ink).tint(prefs.control)
        .sheet(isPresented: $services) { ServicePanel(workspace: workspace) }
        .sheet(isPresented: $models) {
            if let jobs = workspace.jobs { PrivacyModelSettings(jobs: jobs) }
        }
        .sheet(isPresented: $tasks) {
            if let jobs = workspace.jobs {
                LibraryTools(workspace: workspace, library: currentLibrary, jobs: jobs, tab: "订阅")
            }
        }
        .onDisappear { rebuild?.cancel(); pictureWork?.cancel() }
        .onChange(of: page) {
            pictureWork?.cancel()
            if page != .storage {
                confirmRebuild = false
                rebuild?.cancel()
            }
        }
        .onChange(of: currentLibrary.location) {
            confirmRebuild = false
            rebuild?.cancel()
            indexMessage = ""
        }
    }

    private var overview: some View {
        Group {
            Section("存储位置") {
                navigation(.storage, "books.vertical", currentLibrary.location.folder.lastPathComponent)
                navigation(.backup, "clock.arrow.circlepath", "创建本机副本，或校验备份后恢复到新文件夹")
                navigation(.cleanup, "photo.stack", "取回缺图；找出没有文章在用的图片和重复图片")
                Button {
                    dismiss()
                    workspace.open(project: VaultPanel.route)
                } label: {
                    row("lock", "保险箱", "输入 1.0 的密码后只读查看。排除在索引、备份和导出之外")
                }
                .buttonStyle(.plain).accessibilityLabel("保险箱").accessibilityIdentifier("privacy.open.vault")
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("废纸篓")
                        Text("排除在索引、备份和导出之外。应用内尚无恢复入口。").foregroundStyle(Theme.muted)
                    }
                } icon: { Image(systemName: "trash").foregroundStyle(prefs.signal) }
                navigation(.export, "doc", "查看 Markdown ZIP 的范围与保存位置")
            }
            Section("服务权限") {
                navigation(.models, "sparkles", "查看处理位置、发送范围及潜在费用")
                navigation(.permissions, "person.crop.circle",
                           workspace.services.isEmpty ? "尚未连接服务" : "已连接 \(workspace.services.count) 个服务")
            }
        }
    }

    private var storage: some View {
        Group {
            originals
            Section("本机搜索索引") {
                Text("重建会重新读取原件并更新当前窗口的全文搜索。文件和阅读记录会保留。")
                if confirmRebuild {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("确认重建当前资料库的搜索索引？").font(.headline)
                        HStack {
                            Button("取消") { confirmRebuild = false }
                                .accessibilityIdentifier("storage.cancel-rebuild")
                            Button("确认重建") {
                                confirmRebuild = false
                                rebuildIndex()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canRebuild)
                            .accessibilityIdentifier("storage.confirm-rebuild")
                        }
                    }
                } else {
                    Button("重新建立本机搜索索引…") { confirmRebuild = true }
                        .disabled(!canRebuild)
                        .accessibilityIdentifier("storage.rebuild")
                }
                if let rebuild {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在重建…")
                        Spacer()
                        Button("取消重建") { rebuild.cancel() }
                    }
                }
                if !indexMessage.isEmpty { Text(indexMessage).textSelection(.enabled) }
            }
            Section("资料库操作") {
                if let session {
                    Button("打开其他文件夹…") {
                        dismiss()
                        session.choose()
                    }
                    .disabled(session.busy)
                }
                navigation(.backup, "clock.arrow.circlepath", "复制本库原件与阅读记录，恢复到新文件夹")
                navigation(.export, "doc", "预览并导出 Markdown ZIP")
            }
            Section("存储范围") {
                Text(currentLibrary.prefix == "Spark/"
                     ? "原件与附件来自 Spark 和同级 output。其他同级目录排除在扫描范围外。"
                     : "原件与附件保存在所选文件夹内。")
                Text("划线、批注和阅读进度保存在本机偏好设置。保险箱、废纸篓及其他受保护目录排除在资料索引之外。")
                Text("搜索索引只在打开资料库后留在内存里，不写入磁盘。")
            }
            Section("连接与任务") {
                navigation(.permissions, "externaldrive.connected.to.line.below", "管理资料来源、连接与同步")
                if workspace.jobs != nil { Button("订阅与任务…") { tasks = true } }
            }
        }
    }

    private func navigation(_ destination: Page, _ icon: String, _ detail: String) -> some View {
        Button {
            pages.append(destination)
        } label: {
            row(icon, destination.rawValue, detail)
        }.buttonStyle(.plain)
            .accessibilityLabel(destination.rawValue)
            .accessibilityHint(detail)
            .accessibilityIdentifier("privacy.open." + destination.id)
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(prefs.signal).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(verbatim: detail).font(.callout).foregroundStyle(Theme.muted)
                    .lineLimit(2).truncationMode(.middle)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
        }.padding(.vertical, 6).contentShape(Rectangle())
    }

    private var canRebuild: Bool {
        rebuild == nil && workspace.isLocal && session?.busy != true && workspace.jobs?.hasServiceWork == false
    }

    private func rebuildIndex() {
        guard rebuild == nil, session?.busy != true, let original = workspace.local,
              let jobs = workspace.jobs, jobs.accepts(original.location) else {
            indexMessage = "请确认资料库在线且任务已停止，再重试。"
            return
        }
        indexMessage = ""
        rebuild = Task {
            defer { rebuild = nil }
            do {
                let fresh = try await Self.buildSearchIndex(for: original.location)
                try Task.checkCancellation()
                guard workspace.local?.generation == original.generation, session?.busy != true,
                      jobs.accepts(original.location), fresh.skipped <= original.skipped else {
                    throw LibraryIssue.changed
                }
                workspace.reload(fresh)
                indexMessage = "全文索引已重建 · \(fresh.articles.count) 篇资料"
            } catch is CancellationError {
                indexMessage = "已取消，保留原索引。"
            } catch {
                indexMessage = "重建未完成，保留原索引。请检查资料库后重试。\n" + error.localizedDescription
            }
        }
    }

    nonisolated static func buildSearchIndex(for location: LibraryLocation) async throws -> LocalLibrary {
        let preview = try await LocalLibrary.scan(location)
        let fresh = try await LocalLibrary.load(preview)
        guard fresh.records.count == preview.files.count else { throw LibraryIssue.noReadableFiles }
        guard try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        return fresh
    }

    private var originals: some View {
        Section("个人笔记库") {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: currentLibrary.location.folder.lastPathComponent).font(.headline)
                Text(verbatim: currentLibrary.location.folder.path)
                    .font(.caption).foregroundStyle(Theme.muted)
                    .textSelection(.enabled)
                Text("\(currentLibrary.articles.count) 篇资料 · \(currentLibrary.assets.count) 个支持的附件")
                    .font(.callout)
            }
        }
    }

    private func localServices(_ jobs: LibraryJobs) -> some View {
        let background = PrivacyBackgroundStatus(
            location: library.location, grant: backgroundGrant, registration: BackgroundRefresh.job.status
        )
        return Section("本机服务与模型") {
            LabeledContent("后台刷新", value: background.rawValue)
            let automatic = jobs.subscriptions.filter(\.automatic).count
            Text("运行范围限于本库。已开启自动更新的订阅有 \(automatic) 个，按计划访问来源，无需逐次确认。")
            LabeledContent("本机简报", value: jobs.daily ? "已开启" : "未开启")
            LabeledContent("本机周报", value: jobs.weekly ? "已开启" : "未开启")
            LabeledContent("自动转写", value: jobs.autoTranscribe ? "已开启 · 本机音视频文件" : "未开启")
            LabeledContent("复盘规划", value: jobs.target(.planner).description)
            LabeledContent("复盘问答", value: jobs.target(.answer).description)
            LabeledContent("深度研究与报告", value: jobs.target(.report).description)
            LabeledContent("日常摘要", value: jobs.target(.summary).description)
            LabeledContent("高质量摘要", value: jobs.target(.quality).description)
            LabeledContent("播客与会议整理", value: jobs.episodeTarget.description)
            LabeledContent("翻译", value: jobs.target(.translation).description)
            Text("Ollama 请求发往本机。云端模型配置只显示处理位置，实际访问和费用由服务商决定。")
        }
    }

    private var connectedServices: some View {
        Section("已连接的服务") {
            if workspace.services.isEmpty {
                Text("当前窗口没有连接 Spark Team 或 Spark Cloud。")
            } else {
                Text("权限和额度按连接时服务返回的信息显示。每次访问由服务端核验。")
                    .foregroundStyle(.secondary)
                ForEach(workspace.services) { link in
                    let access = PrivacyServiceAccess(info: link.info)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: link.label).font(.headline)
                        Text(access.identity)
                        Text(access.documents)
                        if let sharing = access.sharing { Text(sharing) }
                        if let management = access.management { Text(management) }
                        Text(access.episodes)
                    }
                }
            }
        }
    }

    private var sending: some View {
        Section("何时发送数据") {
            Text("云端问答需选择 1 至 8 篇资料并点「发送并问答」。会发送问题、标题、正文和批注节选，接续时还会带上当前分支最近六轮对话节选。")
            Text("用云端模型收录或重试整理播客时，须点「发送并整理」才会分批发送所选节目的字幕或转写正文。模型变更后须重新确认。云端连接测试也需确认，仅发送固定测试短句。这些模型请求可能计费。")
            Text("会议的「大会总结…」用报告模型。选用云端模型时，点「发送并生成」才会发送所选议题的标题和小结节选。")
            Text("节目页的「生成节目总结」「生成专题汇总」用报告模型。点「发送并生成」才会发送节目名、单集标题、小结与要点节选，更新时连同现有总结。")
            Text("服务中的「发送副本…」须预览并确认目标，发送标题与正文，副本初始为私有。共享本人远端资料须确认接收范围，已有附件也随之开放。编辑远端正文时，「保存到原空间」会直接写回并撤销原共享。")
            Text("连接服务时验证凭据并读取服务能力。普通书架搜索在本机进行。「统一搜索」点搜索即向所有已连接空间发送查询词。")
            Text("远端任务点「预览」即发送视频编号和转写选项，再由「提交」启动任务。预览和提交均无需上传本机音视频。")
        }
    }
}

private struct PrivacyCloseShortcut: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.keyboardShortcut(.cancelAction) }
        else { content }
    }
}

private struct PrivacyModelSettings: View {
    let jobs: LibraryJobs
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("模型设置").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("返回") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding([.horizontal, .top], 20)
            Form { ModelPanel(jobs: jobs) }
                .formStyle(.grouped).scrollContentBackground(.hidden)
        }.frame(width: 550, height: 430).background(Theme.paper)
    }
}

enum PrivacyBackgroundStatus: String {
    case notGranted = "未授予本库"
    case enabled = "已启用"
    case needsApproval = "已选本库 · 等待 macOS 批准"
    case unavailable = "已选本库 · 后台项目不可用"

    init(location: LibraryLocation, grant: Data?, registration: @autoclosure () -> SMAppService.Status) {
        guard let grant else { self = .notGranted; return }
        let decoder = JSONDecoder()
        let current = try? decoder.decode(BackgroundRefresh.Authorization.self, from: grant)
        let target = current.flatMap { $0.generation == nil ? nil : $0.location }
            ?? (try? decoder.decode(LibraryLocation.self, from: grant))
        guard target == location else { self = .notGranted; return }
        switch registration() {
        case .enabled: self = .enabled
        case .requiresApproval: self = .needsApproval
        default: self = .unavailable
        }
    }
}

struct PrivacyServiceAccess {
    let info: ServiceConnection.Info

    var identity: String {
        let role = switch info.role {
        case "owner": "所有者"
        case "member": "成员"
        case "guest": "访客"
        default: "角色未知"
        }
        return role + (info.paired ? " · 配对设备" : " · 主凭据")
    }

    var documents: String {
        switch info.role {
        case "owner", "member": "可读写本人远端资料。其他成员共享的资料只读。"
        case "guest": "只读。仅可阅读指定给自己的共享资料。"
        default: "当前角色的资料权限无法确认。"
        }
    }

    var sharing: String? {
        guard ["owner", "member"].contains(info.role) else { return nil }
        if info.paired { return "配对设备只能使用既有授权，无法共享资料或管理成员与设备。" }
        switch info.service {
        case "team": return "可将本人远端资料共享给团队成员（包括后续加入者），或单独授权指定成员一小时。访客须单独授权。"
        case "cloud": return "本人远端资料仅可单独授权指定成员一小时。"
        default: return nil
        }
    }

    var management: String? {
        guard !info.paired else { return nil }
        switch info.role {
        case "owner": return "可管理成员和本人配对设备。"
        case "member": return "可管理本人配对设备。"
        default: return nil
        }
    }

    var episodes: String {
        guard ["owner", "member", "guest"].contains(info.role) else { return "远端节目任务权限无法确认。" }
        guard info.episode && info.role != "guest" else { return "当前连接无法提交远端节目任务。" }
        guard info.remaining > 0 else { return "远端节目任务额度已用完，无法提交新任务。" }
        return "可提交远端节目任务，剩余 \(info.remaining) 次。结果仅本人可见，可手动收录到本机。"
    }
}
