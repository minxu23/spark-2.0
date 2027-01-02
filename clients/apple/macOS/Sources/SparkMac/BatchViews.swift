import SwiftUI

extension BatchRun {
    var stateName: String {
        switch state {
        case .running: resting == true ? "稍后再试" : pauseAsked == true ? "这期做完后暂停" : "进行中"
        case .paused: "已暂停"
        case .stopped: "已停止"
        case .interrupted: "上次中断了"
        case .done: "做完了"
        }
    }

    static func span(_ seconds: TimeInterval) -> String {
        let seconds = Int(seconds.rounded())
        return seconds < 60 ? "\(seconds) 秒" : seconds < 3600 ? "\(seconds / 60) 分 \(seconds % 60) 秒" : "\(seconds / 3600) 小时 \(seconds % 3600 / 60) 分"
    }

    static func money(_ cost: Decimal?) -> String {
        guard var value = cost else { return "—" }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, value > 0 && value < 0.01 ? 4 : 2, .up)
        return "$\(rounded)"
    }

    /// Said in one line at the foot of the window.
    var line: String {
        var parts = [title, "\(done)/\(items.count)"]
        if state == .running, let now = current { parts.append(now.title + "　" + (now.steps.last?.name ?? "开始")) }
        else { parts.append(stateName) }
        if failed > 0 { parts.append("失败 \(failed)") }
        if state == .running, resting != true { parts.append(remaining.map { "约还要 " + Self.span($0) } ?? "剩余时间估算中") }
        if requests > 0 { parts.append(Self.money(cost)) }
        return parts.joined(separator: " · ")
    }
}

/// Stays at the foot of the window while a task works, and afterwards until it is put away.
struct TaskBar: View {
    let board: RunBoard
    var jobs: LibraryJobs?
    var workspace: Workspace?
    @State private var isOpen = false

    var body: some View {
        // Also what a process without a window does shows up.
        TimelineView(.periodic(from: .now, by: 2)) { time in
            VStack(spacing: 0) {
                if let run = board.shown {
                    Divider()
                    HStack(spacing: 12) {
                        if run.state == .running { ProgressView(value: Double(run.items.count - run.left), total: Double(max(run.items.count, 1))).frame(width: 90) }
                        Text(run.line).lineLimit(1).truncationMode(.middle).monospacedDigit()
                        Spacer(minLength: 8)
                        Button("查看任务") { isOpen = true }
                        if run.state != .running {
                            Button { board.putAway(run.id) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).help("收起")
                        }
                    }
                    .font(.system(size: 12.5)).padding(.horizontal, 20).padding(.vertical, 7).background(Theme.sidebar)
                }
            }
            .onChange(of: time.date) { _, _ in board.refresh() }
        }
        .sheet(isPresented: $isOpen) { TaskPage(board: board, jobs: jobs, workspace: workspace) }
    }
}

struct TaskPage: View {
    let board: RunBoard
    var jobs: LibraryJobs?
    var workspace: Workspace?
    @Environment(\.dismiss) private var dismiss
    @State private var confirming: Retry?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("任务").font(.system(size: 20, weight: .semibold))
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            TimelineView(.periodic(from: .now, by: 1)) { time in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if board.runs.isEmpty { Text("还没有做过任务。").foregroundStyle(Theme.muted) }
                        ForEach(board.runs) { run in section(run, now: time.date) }
                        // Checks for news and older notes have only their line.
                        if let log = jobs?.log, !log.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("最近记录").font(.system(size: 14.5, weight: .semibold))
                                ForEach(Array(log.prefix(12).enumerated()), id: \.offset) { Text($0.element).font(.system(size: 12.5)).foregroundStyle(Theme.muted) }
                            }
                        }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 620, idealWidth: 760, minHeight: 420, idealHeight: 620)
        .background(Theme.paper)
        .confirmationDialog("重试这一期？", isPresented: .init(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { retry in
            Button("发送并重试") { retry.perform() }
        } message: { retry in
            if let target = retry.paid { Text(CallBudget.notice(episodes: 1, target: target) + "。文字会发给 " + target.model + "。") }
        }
    }

    private func section(_ run: BatchRun, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(run.title).font(.system(size: 14.5, weight: .semibold))
                Text(run.origin + " · " + run.began.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: "zh_CN"))) + " · " + run.stateName).font(.system(size: 12)).foregroundStyle(Theme.muted)
                Spacer()
                if run.state == .running, run.canPause == true, run.left > 1 {
                    Button("做完这期后暂停") { board.pause(run.id) }.disabled(run.pauseAsked == true)
                }
                if run.state == .running, run.origin == "本机", let jobs, jobs.busy {
                    Button("停止", role: .destructive) { jobs.task?.cancel() }
                }
            }
            Text(totals(run)).font(.system(size: 12.5)).monospacedDigit()
            if let note = run.note { Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted).textSelection(.enabled) }
            if run.state != .running, run.failed > 0, run.origin == "本机", !run.items.contains(where: { again($0, run) != nil }) {
                Text("重试：到订阅的往期清单里重新勾选。").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            if let ceiling = run.ceiling { Text("确认时：" + ceiling).font(.system(size: 12)).foregroundStyle(Theme.muted) }
            if run.state != .running, run.left > 0, run.origin == "本机" {
                Text("还有 \(run.left) 期没做，在订阅的往期清单里仍可勾选。").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            ForEach(run.items) { item in
                Divider()
                HStack(alignment: .top, spacing: 12) {
                    Text(item.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.state == .waiting && run.state != .running ? "没做" : status(item, now: now)).foregroundStyle(item.state == .failed ? Color.red : item.state == .running ? Theme.ink : Theme.muted)
                        if let reason = item.reason { Text(reason).foregroundStyle(item.state == .failed ? Color.red : Theme.muted).textSelection(.enabled) }
                    }.frame(width: 260, alignment: .leading)
                    Text(item.seconds.map(BatchRun.span) ?? (item.state == .running ? item.began.map { BatchRun.span(now.timeIntervalSince($0)) } ?? "" : ""))
                        .frame(width: 80, alignment: .trailing)
                    Text(item.requests > 0 ? BatchRun.money(item.cost) : "").frame(width: 60, alignment: .trailing)
                    Group {
                        if let retry = again(item, run) {
                            // A model that charges is asked only after the person has seen what it may cost.
                            Button("重试") { if retry.paid == nil { retry.perform() } else { confirming = retry } }
                        }
                    }.frame(width: 50, alignment: .trailing)
                }.font(.system(size: 12.5)).monospacedDigit()
                .help(item.steps.map { step in step.name + "　" + BatchRun.span((step.ended ?? now).timeIntervalSince(step.began)) }.joined(separator: "\n"))
            }
        }
    }

    private func totals(_ run: BatchRun) -> String {
        var parts = ["做完 \(run.done) / \(run.items.count)"]
        if run.skipped > 0 { parts.append("跳过 \(run.skipped)") }
        if run.failed > 0 { parts.append("失败 \(run.failed)") }
        if run.state == .running, run.resting != true { parts.append(run.remaining.map { "约还要 " + BatchRun.span($0) } ?? "剩余时间估算中") }
        parts.append(run.requests > 0 ? "已花 \(BatchRun.money(run.cost))（\(run.requests) 次请求）" : "没有模型请求")
        return parts.joined(separator: " · ")
    }

    private func status(_ item: BatchRun.Item, now: Date) -> String {
        switch item.state {
        case .waiting: "排队"
        case .running: item.steps.last?.name ?? "开始"
        case .done: "完成"
        case .failed: "失败"
        case .skipped: "跳过"
        }
    }

    private func again(_ item: BatchRun.Item, _ run: BatchRun) -> Retry? {
        guard item.state == .failed, run.state != .running, run.origin == "本机", let jobs, let workspace else { return nil }
        return jobs.retry(item.id, mode: run.mode.flatMap(EpisodeMode.init), workspace: workspace)
    }
}

/// One failed episode, asked again the way it was asked before.
struct Retry: Identifiable {
    let id: String
    /// Nil when nothing goes to a model that charges.
    let paid: ModelConnection?
    let perform: @MainActor () -> Void
}

extension LibraryJobs {
    /// Asked again at the moment of sending: another task may have started while the question was open.
    private var free: Bool {
        if busy { log.insert("另一项任务正在进行，这次没有重试。", at: 0) }
        return !busy
    }

    func retry(_ item: String, mode: EpisodeMode?, workspace: Workspace) -> Retry? {
        guard !busy else { return nil }
        for feed in subscriptions where presentedFeeds.contains(feed.id) {
            guard let row = results[feed.id]?.first(where: { $0.id == item }) else { continue }
            let target = target(feed.usesEpisodeModel ? .episode : .summary)
            if row.needsSummary == true {
                let paid = target.provider == .local ? nil : target
                return Retry(id: item, paid: paid) { if self.free { self.retrySummary(row, workspace: workspace, approval: paid) } }
            }
            guard row.selectable, let mode else { return nil }
            let paid = mode != .link && feed.usesEpisodeModel && feed.isYouTube && episodeTarget.provider != .local ? episodeTarget : nil
            return Retry(id: item, paid: paid) { if self.free { self.collect([item], mode: mode, workspace: workspace, approval: paid) } }
        }
        return nil
    }
}
