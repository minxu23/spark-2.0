import SwiftUI

extension BatchRun {
    var stateName: String {
        switch state {
        case .queued: "排队中"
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
                        Text(run.line + (board.queue.filter { $0.waiting && $0.id != run.id }.isEmpty ? "" : " · 后面还有 \(board.queue.filter { $0.waiting && $0.id != run.id }.count) 批"))
                            .lineLimit(1).truncationMode(.middle).monospacedDigit()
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
                        if !board.queue.isEmpty { queued }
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
        .confirmationDialog(confirming?.title ?? "", isPresented: .init(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible, presenting: confirming) { retry in
            Button("确认发送") { retry.perform() }
        } message: { retry in Text(retry.words ?? "") }
    }

    /// A model that charges is asked only after the person has seen what it may cost.
    private func act(_ retry: Retry) { if retry.words == nil { retry.perform() } else { confirming = retry } }

    private var queued: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("队列").font(.system(size: 14.5, weight: .semibold))
            ForEach(Array(board.queue.enumerated()), id: \.element.id) { place, entry in
                if let run = board.runs.first(where: { $0.id == entry.id }) {
                    Divider()
                    HStack(spacing: 12) {
                        Text(run.title + " · \(run.items.count) 期").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(run.state == .running ? "进行中 \(run.done)/\(run.items.count)" : entry.waiting && run.state == .queued ? "排第 \(board.queue.prefix(place + 1).filter(\.waiting).count)" : run.failed > 0 && run.left == 0 ? "失败 \(run.failed)" : run.stateName)
                            .foregroundStyle(run.failed > 0 && run.left == 0 ? Color.red : Theme.muted)
                        if run.state != .running {
                            if let retry = goOn(run) { Button("继续") { act(retry) } }
                            if place > 0 { Button("提前") { board.move(entry.id, by: -1) } }
                            Button("移除") { board.remove(entry.id) }
                        }
                    }.font(.system(size: 12.5)).monospacedDigit()
                }
            }
        }
    }

    /// Goes on inside what was confirmed before.
    private func goOn(_ run: BatchRun) -> Retry? {
        guard run.state != .running, run.state != .queued, run.left > 0 else { return nil }
        if run.origin == "手机" {
            guard run.state == .paused, let devices = board.devices else { return nil }
            return Retry(id: run.id, paid: nil) { devices.resume(run.id) }
        }
        guard let jobs, let workspace, let entry = board.queue.first(where: { $0.id == run.id }) else { return nil }
        var retry = Retry(id: run.id, paid: nil) { jobs.goOn(run.id, workspace: workspace) }
        if let model = entry.model {
            let calls = run.items.filter { $0.state == .waiting }.reduce(0) { $0 + max(CallBudget.perEpisode - board.spent($1.id, of: run.id), 0) }
            retry.title = "继续这一批？"
            retry.words = "还没做完 \(run.left) 期。只在已确认的上限内继续：最多再发 \(calls) 次请求，文字发给 \(model)。"
        }
        return retry
    }

    /// The failed ones of one kind, asked again together.
    private func again(_ items: [BatchRun.Item], _ run: BatchRun) -> Retry? {
        guard !items.isEmpty, run.state != .running, run.state != .queued else { return nil }
        if run.origin == "手机" {
            guard let devices = board.devices else { return nil }
            var retry = Retry(id: run.id, paid: nil) { devices.retry(run.id) }
            retry.title = "重试手机交来的 \(run.failed) 期？"
            retry.words = (run.state == .paused && run.left > 0 ? "这一批会同时继续，没做完的 \(run.left) 期也接着做。" : "")
                + "用手机确认过的模型整理。付费模型会产生费用，每期最多 \(CallBudget.perEpisode) 次请求。"
            return retry
        }
        guard let jobs, let workspace else { return nil }
        guard let entry = board.queue.first(where: { $0.id == run.id }) else {
            return items.count == 1 ? jobs.retry(items[0].id, mode: run.mode.flatMap(EpisodeMode.init), workspace: workspace) : nil
        }
        var retry = Retry(id: run.id, paid: nil) { jobs.retry(items.map(\.id), of: run.id, workspace: workspace) }
        if let model = entry.model {
            // What was not started yet goes on with them, and is counted in what is asked here.
            retry.title = "重试 \(items.count) 期？"
            retry.words = CallBudget.notice(episodes: items.count + run.left, target: jobs.episodeTarget)
                + (run.left > 0 ? "（含还没做的 \(run.left) 期）" : "") + "。文字会发给 " + model + "。"
        }
        return retry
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
                if run.state == .running, run.origin == "手机", let devices = board.devices { Button("做完这篇后暂停") { devices.pause(run.id) } }
                if let retry = goOn(run) { Button("继续") { act(retry) } }
                if run.state == .running, run.origin == "本机", let jobs, jobs.busy {
                    Button("停止", role: .destructive) { jobs.task?.cancel() }
                }
            }
            Text(totals(run)).font(.system(size: 12.5)).monospacedDigit()
            if let note = run.note { Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted).textSelection(.enabled) }
            if run.failed > 0, run.state != .running, run.state != .queued {
                let groups = Dictionary(grouping: run.items.filter { $0.state == .failed }) { $0.kind ?? "其他" }
                HStack(spacing: 8) {
                    ForEach(groups.keys.sorted(), id: \.self) { kind in
                        if run.origin == "本机", board.queue.contains(where: { $0.id == run.id }), let retry = again(groups[kind] ?? [], run) {
                            Button("重试「\(kind)」的 \(groups[kind]?.count ?? 0) 期") { act(retry) }
                        } else {
                            Text("\(kind) \(groups[kind]?.count ?? 0)").font(.system(size: 12)).foregroundStyle(Color.red)
                        }
                    }
                    if run.origin == "手机", let retry = again(run.items.filter { $0.state == .failed }, run) { Button("重试失败的 \(run.failed) 期") { act(retry) } }
                }
                if run.origin == "本机", !run.items.contains(where: { $0.state == .failed && again([$0], run) != nil }) {
                    // Only what was chosen from a list of episodes is chosen there again.
                    Text(run.mode == nil ? "要再做一次，回到发起它的地方。" : "重试：到订阅的往期清单里重新勾选。").font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            if let ceiling = run.ceiling { Text("确认时：" + ceiling).font(.system(size: 12)).foregroundStyle(Theme.muted) }
            if run.state != .running, run.state != .queued, run.left > 0, run.origin == "本机", run.mode != nil, !board.queue.contains(where: { $0.id == run.id }) {
                Text("还有 \(run.left) 期没做，在订阅的往期清单里仍可勾选。").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            ForEach(run.items) { item in
                Divider()
                HStack(alignment: .top, spacing: 12) {
                    Text(item.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.state == .waiting && run.state != .running && run.state != .queued ? "没做" : status(item, now: now)).foregroundStyle(item.state == .failed ? Color.red : item.state == .running ? Theme.ink : Theme.muted)
                        if let reason = item.reason { Text(reason).foregroundStyle(item.state == .failed ? Color.red : Theme.muted).textSelection(.enabled) }
                    }.frame(width: 260, alignment: .leading)
                    Text(item.seconds.map(BatchRun.span) ?? (item.state == .running ? item.began.map { BatchRun.span(now.timeIntervalSince($0)) } ?? "" : ""))
                        .frame(width: 80, alignment: .trailing)
                    Text(item.requests > 0 ? BatchRun.money(item.cost) : "").frame(width: 60, alignment: .trailing)
                    Group {
                        if item.state == .failed, run.origin == "本机", let retry = again([item], run) { Button("重试") { act(retry) } }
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
}

/// Something that sends work out again.
struct Retry: Identifiable {
    let id: String
    /// Nil when nothing goes to a model that charges.
    let paid: ModelConnection?
    let perform: @MainActor () -> Void
    /// Asked first when there are words.
    var title = "重试这一期？"
    var words: String?

    init(id: String, paid: ModelConnection?, perform: @escaping @MainActor () -> Void) {
        (self.id, self.paid, self.perform) = (id, paid, perform)
        words = paid.map { CallBudget.notice(episodes: 1, target: $0) + "。文字会发给 " + $0.model + "。" }
    }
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
