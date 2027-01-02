import SparkCore
import SwiftUI

/// The switch of Spark Personal, the code for a phone, and the devices that may read.
struct PersonalPanel: View {
    let share: PersonalShare
    /// The library that is open in this window.
    let current: LibraryLocation?
    @State private var removing: PersonalDevices.Device?
    @State private var deleting = false
    @State private var confirmAndroid = false

    static func summary(_ share: PersonalShare) -> String {
        switch share.phase {
        case .off: "未开启"
        case .failed: "没有在运行"
        case .starting, .on: share.active.isEmpty ? "已开启，还没有设备" : "已开启，\(share.active.count) 台设备"
        }
    }

    var body: some View {
        ProfilePanelFrame(title: "同步到手机和平板", id: "profile.personal.title") {
            Text("通过同一局域网或数据线，与手机和平板双向同步文章、划线和笔记。资料不经过云端。iPhone 和 iPad 插线后自动连接，Galaxy Z Fold 7 请在下方手动连接。")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Toggle("同步到手机和平板", isOn: Binding(get: { share.isOn }, set: { on in
                if on { if let location = current ?? share.folder { share.turnOn(location) } } else { share.turnOff() }
            }))
            .toggleStyle(.switch).disabled(!share.isOn && share.folder == nil && current == nil)
            .accessibilityIdentifier("profile.personal.switch")
            if case .failed(let reason) = share.phase { warning(reason) }
            if let problem = share.problem { warning(problem) }
            if share.isOn {
                library
                if share.tally.held > 0 { deletions }
                if share.tally.asked > 0 { trashing }
                if let request = share.request { card(request) }
                if share.phase == .on { android; far; pairing }
                if !share.active.isEmpty { devices }
                if let batches = share.batches, batches.ledger.tasks.contains(where: { !$0.isOver }) { queue(batches) }
                Text("Spark 开着才会同步，关掉窗口不影响。Mac 睡眠时手机连不上，醒来后会自己接着做。保险箱里的内容不会同步。订阅默认不同步，要同步时在手机的「我的 Mac」里打开。")
                    .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 520).fixedSize(horizontal: false, vertical: true)
        .task {
            while !Task.isCancelled {
                share.tidy()
                share.lookFar()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .confirmationDialog("移除「\(removing?.label ?? "")」？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            if let device = removing { Button("移除", role: .destructive) { share.remove(device) } }
        } message: { Text("它立即不能再从这台 Mac 取资料。已经同步过去的文章仍留在那台设备上。") }
        .confirmationDialog("手机和平板上也删除这 \(share.tally.held) 篇？", isPresented: $deleting) {
            Button("也删除", role: .destructive) { share.confirmDeletions() }
        } message: { Text("它们会移到手机和平板的废纸篓，可以恢复。") }
    }

    /// What the devices handed over and is not finished, each with a way to stop it.
    private func queue(_ batches: PersonalBatches) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("设备交来的批量任务").font(.headline)
            if batches.youtubeRests > .now, let location = share.folder {
                HStack(alignment: .firstTextBaseline) {
                    Text("YouTube 暂时拒绝访问，视频任务已暂停，\(batches.youtubeRests.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))) 再试。其他任务照常。")
                        .font(.callout).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("现在重试") { batches.retryYouTube(location) }
                }
            }
            ForEach(batches.ledger.tasks.filter { !$0.isOver }, id: \.submit.request) { task in
                let progress = task.progress, device = share.active.first { $0.id == task.device }?.label ?? "已移除的设备"
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(device) · \(task.submit.items.count) 项 · \(task.submit.action == .process ? "收录并整理" : "收录")")
                        Text("完成 \(progress.done)，未完成 \(progress.failed)，还剩 \(progress.waiting)" + (task.isHeld ? "，已暂停" : ""))
                            .font(.callout).foregroundStyle(Theme.muted)
                        if let note = task.note { Text(note).font(.callout).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer()
                    Button("停止") { batches.cancel([task.submit.request]) }
                }
            }
        }
        .accessibilityIdentifier("profile.personal.batches")
    }

    private func warning(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("profile.personal.problem")
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("资料库：" + (share.folder?.folder.lastPathComponent ?? "")).lineLimit(1)
            if share.isLooking { Text("正在查看资料库有哪些变化…").font(.callout).foregroundStyle(Theme.muted) }
            else if share.tally.articles > 0 { Text("可以同步 \(share.tally.articles) 篇").font(.callout).foregroundStyle(Theme.muted) }
            if let current, let folder = share.folder, current != folder {
                Text("现在打开的是另一个资料库「\(current.folder.lastPathComponent)」，它不会同步。").font(.callout).foregroundStyle(Theme.muted)
                Button("改为同步现在打开的资料库") { share.turnOn(current) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
    }

    private var deletions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("有 \(share.tally.held) 篇的文件一下子都不见了。手机和平板上还没有动，先请你确认。").fixedSize(horizontal: false, vertical: true)
            Button("手机和平板上也删除…") { deleting = true }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
    }

    private var trashing: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("手机或平板一下子删了很多文章。Mac 上已经先停下，没有再动。").fixedSize(horizontal: false, vertical: true)
            Button("继续移到 Mac 的废纸篓", action: share.allowTrash)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
    }

    private func card(_ request: PersonalDevices.Request) -> some View {
        PairRequestCard(request: .init(id: request.id, label: request.label, digits: request.digits, expires: request.expires), busy: false) { action in
            switch action {
            case .allow: share.answer(request, allow: true)
            default: share.answer(request, allow: false)
            }
        }
    }

    private var android: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Android 数据线").font(.headline)
                Spacer()
                if share.androidState.running {
                    Button("断开数据线同步", action: share.disconnectAndroid)
                } else {
                    Button("连接 Fold 7…") { confirmAndroid = true }
                        .accessibilityIdentifier("profile.personal.android")
                        .confirmationDialog("切换到 USB 配件模式？", isPresented: $confirmAndroid) {
                            Button("连接", action: share.connectAndroid)
                        } message: {
                            Text("请确认只连接了已解锁的 Fold 7。Mac 无法区分部分三星机型。切换会中断文件传输，拔插可恢复。首次连接仍需扫码配对。")
                        }
                }
            }
            Group {
                switch share.androidState {
                case .off: Text("用数据线连接 Fold 7，在手机上打开支持 USB 的 Spark。")
                case .looking: Text("正在查找手机…")
                case .waiting: Text("正在切换 USB 模式，请在手机上允许连接。")
                case .ready: Text("USB 接口已就绪。请在手机上允许 Spark 访问配件，首次使用请添加手机。")
                case .active: Text("已收到手机连接。同步结果请查看下方设备列表。")
                case .failed(let reason): Text(reason)
                }
            }.font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var far: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("不在同一个网络时也能连接（测试）", isOn: Binding(get: { share.allowsFar }, set: share.allowFar))
                .toggleStyle(.switch).accessibilityIdentifier("profile.personal.far")
            Text(!share.allowsFar ? "需要在这台 Mac 和手机上都装好 Tailscale，并登录同一个账号。目前支持 iPhone 和 iPad。"
                 : share.farHost == nil ? "没有找到 Tailscale。请打开它并连上。"
                 : "已找到 Tailscale。手机先在同一个网络里同步一次，之后在外面也能连到这台 Mac。")
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var pairing: some View {
        if let link = share.link {
            PairingCard(link: link, expires: share.linkExpires, close: share.closeCode)
        } else if share.request == nil {
            Button("添加手机或平板…", action: share.pair).accessibilityIdentifier("profile.personal.pair")
        }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("设备").font(.headline)
            ForEach(share.active) { device in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.label).lineLimit(1)
                        Text(device.synced.map { "上次同步 " + Self.when($0) } ?? "还没有同步完").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("移除…") { removing = device }
                }
            }
        }
    }

    private static func when(_ seconds: Int) -> String { Date(timeIntervalSince1970: Double(seconds)).syncWords }
}
