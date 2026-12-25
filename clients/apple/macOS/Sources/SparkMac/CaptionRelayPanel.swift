import ServiceManagement
import SwiftUI

struct CaptionRelayPanel: View {
    struct Computers: Decodable, Sendable {
        struct Item: Decodable, Identifiable, Sendable {
            let id, label: String
            let created, seen: Int
        }
        let items: [Item]
        let waiting: Int
        let everybody: Bool
    }

    let links: [ServiceLink]
    let store: CaptionRelayStore
    @State private var settings: CaptionRelayStore.Settings?
    @State private var status: CaptionRelayStore.Status?
    @State private var approval = false
    @State private var former = false
    @State private var computers: Computers?
    @State private var chosen: String
    @State private var revoking: Computers.Item?
    @State private var busy = false
    @State private var feedback = ""

    /// `account` is the one whose page opened this panel.
    init(links: [ServiceLink], account: String? = nil, store: CaptionRelayStore = .own) {
        self.links = links
        self.store = store
        _chosen = State(initialValue: links.first { $0.id == account }?.id ?? links.first?.id ?? "")
    }

    /// The account that this Mac works for, or the one that the switch would use.
    private var link: ServiceLink? {
        if let settings { return links.first { CaptionRelayAgent.owns($0, settings) } }
        return links.first { $0.id == chosen } ?? links.first
    }

    var body: some View {
        ProfilePanelFrame(title: "代取字幕", id: "profile.captionRelay.title") {
            Text("YouTube 常常拒绝云服务器。打开后，这台 Mac 会替 Spark Cloud 取字幕并送回去，关掉 Spark 窗口也会继续。没有字幕、又允许转写的节目，会下载并送出原声。")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if settings == nil && links.count > 1 {
                Picker("账号", selection: $chosen) { ForEach(links) { Text($0.label).tag($0.id) } }.secondaryPicker()
            }
            Toggle("用这台 Mac 代取字幕", isOn: Binding(get: { settings != nil }, set: { on in perform { try await turn(on) } }))
                .toggleStyle(.switch).disabled(busy || (settings == nil && link == nil))
                .accessibilityIdentifier("profile.captionRelay.switch")
            if settings != nil { progress }
            if former { formerProgram }
            if let computers { list(computers) }
            if busy { ProgressView().controlSize(.small) }
            if !feedback.isEmpty {
                Text(feedback).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("profile.captionRelay.feedback")
            }
        }
        .frame(width: 490).fixedSize(horizontal: false, vertical: true)
        .task {
            while !Task.isCancelled {
                look()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .task(id: link?.connectionSession) {
            computers = nil
            while !Task.isCancelled {
                await ask()
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .confirmationDialog("撤销「\(revoking?.label ?? "")」？", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })) {
            if let item = revoking {
                Button("撤销", role: .destructive) { perform { try await revoke(item) } }
            }
        } message: { Text("它立即不能再领任务，程序会自己停下。") }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            if approval {
                Text("macOS 还没有允许 Spark 在后台运行。").foregroundStyle(Theme.gold)
                Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }
            } else {
                Text(Self.line(status)).accessibilityIdentifier("profile.captionRelay.state")
                if let problem = status?.problem, status?.isAlive == true {
                    Text(problem).font(.callout).foregroundStyle(Theme.muted)
                }
            }
            if let refused = status?.refusedAt {
                Text("YouTube 在 \(Self.when(refused)) 拒绝了这台 Mac。如果开着 VPN，请关掉，或让 youtube.com 不走 VPN。被拒绝的节目 10 分钟后会再试。")
                    .foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true)
            }
            if let title = status?.delivered, let date = status?.deliveredAt {
                Text("最近取到：\(title)，\(Self.when(date))").font(.callout).foregroundStyle(Theme.muted).lineLimit(2)
            }
            if let contact = status?.contact {
                Text("最近联系：\(Self.when(contact))").font(.callout).foregroundStyle(Theme.muted)
            }
            if let computers { Text("你有 \(computers.waiting) 期节目在等代取。").font(.callout).foregroundStyle(Theme.muted) }
            Text("Mac 睡眠时不会代取。").font(.callout).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
    }

    private var formerProgram: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("这台 Mac 上还有从「终端」安装的旧代取程序。" + (status?.delivered == nil
                ? "等这里取到第一期后再停用它。" : "这里已经能取到，可以停用旧程序，再在下面撤销它的密钥。"))
                .fixedSize(horizontal: false, vertical: true)
            Button("停用旧程序，移到废纸篓") { perform { try await FormerCaptionRelay.remove() } }
                .disabled(busy || settings == nil || status?.delivered == nil)
        }
    }

    private func list(_ computers: Computers) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !computers.items.isEmpty { Text("代取字幕的电脑").font(.headline) }
            ForEach(computers.items) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label + (item.id == settings?.id ? "（这台 Mac）" : "")).lineLimit(1)
                        Text(item.seen > 0 ? "最近联系 " + Self.when(Date(timeIntervalSince1970: Double(item.seen))) : "还没有连上")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if item.id != settings?.id { Button("撤销…") { revoking = item }.disabled(busy) }
                }
            }
            if computers.everybody {
                Text("你添加的电脑会为所有成员代取。它只看到视频编号，看不到是谁提交的。").font(.callout).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func line(_ status: CaptionRelayStore.Status?) -> String {
        guard let status else { return "正在启动…" }
        if status.phase == .revoked { return "密钥已被撤销，代取已停止。请关掉再打开。" }
        guard status.isAlive else { return "没有在运行，稍后会自动启动。" }
        return switch status.phase {
        case .preparing: "正在准备取字幕的工具，第一次要下载约 100 MB…"
        case .waiting: "已连接，等待任务"
        case .fetching: (status.audio ? "正在取音频：" : "正在取字幕：") + (status.title ?? status.video ?? "")
        case .offline: "暂时连不上 Spark Cloud，会自动重试。"
        case .tools: "取字幕的工具没有准备好，会自动重试。"
        case .revoked: ""
        }
    }

    private static func when(_ date: Date) -> String { date.formatted(.relative(presentation: .named).locale(Locale(identifier: "zh_CN"))) }

    private func look() {
        settings = store.settings
        status = settings == nil ? nil : store.status
        approval = settings != nil && CaptionRelayAgent.job.status == .requiresApproval
        former = FormerCaptionRelay.isInstalled
    }

    private func ask() async {
        guard let link else { return }
        if let answer: Computers = try? await link.api.call("relays") { computers = answer }
    }

    private func turn(_ on: Bool) async throws {
        if on {
            guard let link else { return }
            try await CaptionRelayAgent.enable(link, label: String((Host.current().localizedName ?? "Mac").prefix(60)), store: store)
        } else if try await !CaptionRelayAgent.disable(link, store: store) {
            feedback = "这台 Mac 已停止代取，但密钥还没有撤销。请连接 Spark Cloud 后，在「代取字幕的电脑」里撤销它。"
        }
    }

    private func revoke(_ item: Computers.Item) async throws {
        guard let link else { return }
        computers = try await link.api.call("relay_remove", ["id": item.id])
    }

    /// Not cancelled when the panel closes, because a key that was just made must be kept or withdrawn.
    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        feedback = ""
        Task { @MainActor in
            defer { busy = false }
            do { try await operation() } catch {
                feedback = (error as? ServiceConnection.Failure)?.reason == "relay_limit"
                    ? "最多添加 5 台电脑，请先撤销不用的。" : "没有完成。" + error.localizedDescription
            }
            look()
            await ask()
        }
    }
}
