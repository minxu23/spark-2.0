import Foundation

/// How a run of the queue reaches the network. Tests give their own.
struct CollectIO {
    var prepareRSS: @Sendable (FeedParser.Entry, Subscription, String) async throws -> RSSPodcast = { try await RSSPodcast.prepare($0, feed: $1, model: $2) }
    var timedSubtitles: @Sendable (URL) async throws -> CaptionTimeline = { try await OfflineCapture.timedSubtitles($0) }
    var video: @Sendable (URL) async throws -> OfflineCapture.Asset = { try await OfflineCapture.video($0) }
    var read: @Sendable (Subscription, LocalLibrary) async throws -> [FeedParser.Entry] = { try await FeedSource.entries($0, library: $1) }
    var podcastPrompt: (@Sendable (String, String) async throws -> String)?
}

extension LibraryJobs {
    /// The paid model a plan would ask, or none.
    func paidModel(_ plan: SubscriptionPlan) -> ModelConnection? {
        let asks = plan.mode != .link && plan.feeds.contains { feed in
            feed.usesEpisodeModel && feed.isYouTube && (plan.rows[feed.id] ?? []).contains { plan.selected.contains($0.choice(feed)) }
        }
        return asks && plan.target.provider != .local ? plan.target : nil
    }

    /// What the question before sending shows, and what the run keeps.
    func asked(_ plan: SubscriptionPlan) -> [(Subscription, FeedResult)] {
        plan.feeds.flatMap { feed in
            (plan.rows[feed.id] ?? []).filter { plan.selected.contains($0.choice(feed)) && $0.selectable && $0.ignored != true }.map { (feed, $0) }
        }
    }

    /// From episodes that were done the same way before. Nil until two of them say how long one takes.
    func estimate(_ mode: EpisodeMode, episodes: Int) -> TimeInterval? {
        let times = board.runs.filter { $0.mode == mode.rawValue }.flatMap(\.items).filter { $0.state == .done }.compactMap(\.seconds)
        return times.count < 2 ? nil : times.reduce(0, +) / Double(times.count) * Double(episodes)
    }

    /// Confirmed by the person. It starts now, or when what runs before it is done.
    @discardableResult func enqueue(_ plan: SubscriptionPlan, workspace: Workspace) -> Bool {
        // Not `accepts`: confirming while another task runs is how a batch gets into the queue.
        guard let location = workspace.local?.location, service.permits(location), workspace.jobs === self else { return false }
        // Another run may have moved other rows on meanwhile. What counts is that the choice is still what was shown.
        guard plan.target == episodeTarget, plan.feeds.allSatisfy({ feed in subscriptions.contains { $0.sameChoice(as: feed) } }) else {
            importSummary = "结果已变化，请重新确认。"; return false
        }
        let board = board
        // An episode that already waits in another batch is not asked for twice.
        let waiting = Set(board.queue.flatMap { entry in
            (board.runs.first { $0.id == entry.id }?.items ?? []).filter { $0.state == .waiting || $0.state == .running }.map(\.id)
        })
        let chosen = asked(plan).filter { feed, row in
            !waiting.contains(row.id) && results[feed.id]?.contains { $0.id == row.id && $0.selectable } == true
        }
        guard !chosen.isEmpty else { importSummary = "选中的节目已经在队列里。"; return false }
        let feeds = plan.feeds.filter { feed in chosen.contains { $0.0.id == feed.id } }
        let cloud = paidModel(plan), paying = Self.paying(chosen)
        let entry = QueuedBatch(id: UUID().uuidString, mode: plan.mode.rawValue, sources: feeds.map(\.id),
                                rows: Dictionary(uniqueKeysWithValues: feeds.map { feed in (feed.id.uuidString, chosen.filter { $0.0.id == feed.id }.map(\.1)) }),
                                provider: cloud?.provider.rawValue, model: cloud?.model, base: cloud?.base)
        board.add(entry, title: Self.runTitle(plan.mode, feeds),
                  ceiling: paying > 0 ? cloud.map { CallBudget.notice(episodes: paying, target: $0) } : nil,
                  items: chosen.map { ($0.1.id, $0.1.title) })
        leftChosen.formUnion(chosen.map { $0.1.choice($0.0) })
        queueWorkspace = workspace
        if busy || chain { importSummary = "已加入队列。" }
        pump()
        return true
    }

    /// The paid model or its address is no longer what was confirmed for a batch.
    private func moved(from entry: QueuedBatch) -> Bool {
        let target = episodeTarget
        guard let model = entry.model else { return false }
        return target.model != model || target.provider.rawValue != entry.provider || entry.base.map({ $0 != target.base }) == true
    }

    /// The person asks a paused, stopped or interrupted run to go on.
    func goOn(_ run: String, workspace: Workspace) {
        guard board.queue.contains(where: { $0.id == run }) else { return }
        queueWorkspace = workspace
        board.release(run)
        pump()
    }

    /// Failed episodes asked once more, after the person has confirmed what it may cost.
    func retry(_ items: [String], of run: String, workspace: Workspace) {
        guard board.queue.contains(where: { $0.id == run }), board.runs.first(where: { $0.id == run })?.state != .running else { return }
        for item in items { board.reset(item, of: run) }
        goOn(run, workspace: workspace)
    }

    func pump() {
        guard !busy, !chain, task == nil, queueWorkspace != nil, let next = board.nextQueued else { return }
        // A translation holds the library too, and says nothing when it ends.
        if translation.running {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.pump()
            }
            return
        }
        startQueued(next)
    }

    private func startQueued(_ entry: QueuedBatch) {
        let board = board, id = entry.id
        guard let workspace = queueWorkspace, workspace.jobs === self, let library = workspace.local, accepts(library.location),
              let run = board.runs.first(where: { $0.id == id }), let mode = EpisodeMode(rawValue: entry.mode) else {
            board.hold(id, note: "资料库已经换过，请移除后重新勾选。")
            board.holdAll("前面一批没能开始，点继续再试。")
            return
        }
        let target = episodeTarget
        if moved(from: entry) {
            board.hold(id, note: "节目整理的模型或接口地址变了，请移除后重新勾选。")
            board.holdAll("前面一批没能开始，点继续再试。")
            return
        }
        readOutcomes()
        let feeds = subscriptions.filter { entry.sources.contains($0.id) }
        let left = Set(run.items.filter { $0.state == .waiting || $0.state == .running }.map(\.id))
        var summaries = [FeedResult](), choices = Set<String>()
        for feed in feeds {
            for asked in entry.rows[feed.id.uuidString] ?? [] where left.contains(asked.id) {
                guard let i = results[feed.id]?.firstIndex(where: { $0.id == asked.id }), var row = results[feed.id]?[i] else { continue }
                // Also after a crash, which may have left the saved original without its note in the list.
                if row.needsSummary != true, row.video != nil, mode != .link, !(feed.kind == "播客" && row.short == true),
                   let original = try? LibraryWriter.latest(library.location, path: row.path),
                   row.video.map({ Subscription.ownsArchive(original, video: $0) }) == true, EpisodeWriter.pendingSummary(original) {
                    row.status = .stored
                    row.episodeSparkID = MarkdownIdentity(original).id
                    (row.needsSummary, row.needsCaptions) = (true, false)
                    results[feed.id]?[i] = row
                    persist(feed)
                }
                if row.needsSummary == true { summaries.append(row) }
                else if row.selectable, row.ignored != true, row.canCollect(mode) { choices.insert(row.choice(feed)) }
                else { board.end(row.id, of: id, .skipped, reason: "资料库里已有") }
            }
        }
        let found = Set(feeds.flatMap { (results[$0.id] ?? []).map(\.id) })
        for item in left.subtracting(found) {
            board.end(item, of: id, .failed, reason: "往期清单里已经没有这一期，请检查更新后重新勾选。", kind: "清单里没有了")
        }
        let cloud = entry.model == nil ? nil : target
        let sources = Set(entry.sources), io = io
        chain = true
        board.begin(id, title: run.title, items: [])
        queueTask = Task {
            // Something the person started in the meantime goes first. This one keeps its place.
            guard !busy else {
                chain = false
                board.release(id)
                return
            }
            var stopped = false, unable: String?
            for row in summaries where !board.asksPause(id) {
                retryRun = id
                retrySummary(row, workspace: workspace, approval: self.target(.episode).provider != .local && feeds.contains { $0.usesEpisodeModel && (results[$0.id] ?? []).contains { $0.id == row.id } } ? cloud : nil,
                             podcastPrompt: io.podcastPrompt, sources: sources)
                retryRun = nil
                guard let working = task else {
                    board.end(row.id, of: id, .failed, reason: importSummary.isEmpty ? "现在不能继续整理。" : importSummary)
                    continue
                }
                await working.value
                if working.isCancelled { stopped = true; break }
            }
            let paused = board.asksPause(id)
            // Changed while the saved ones were gone on with: nothing further is asked of another model.
            if !stopped, !paused, !choices.isEmpty, moved(from: entry) { unable = "节目整理的模型或接口地址变了，请移除后重新勾选。" }
            else if !stopped, !paused, !choices.isEmpty {
                // Made now: what was just gone on with has changed rows and subscriptions.
                let now = subscriptions.filter { sources.contains($0.id) }
                let plan = SubscriptionPlan(feeds: now, rows: results.filter { sources.contains($0.key) }, selected: choices, scope: [], mode: mode,
                                            target: episodeTarget,
                                            dailyTarget: mode != .link && now.contains { $0.isYouTube && !$0.usesEpisodeModel } ? self.target(.summary) : nil)
                // Only the episodes that are left say whether the paid model is still asked.
                collect(choices, mode: mode, workspace: workspace, approval: cloud == nil ? nil : paidModel(plan), plan: plan, prepareRSS: io.prepareRSS,
                        timedSubtitles: io.timedSubtitles, video: io.video, read: io.read, sources: sources, run: id)
                if let working = task { await working.value }
                else { unable = importSummary.isEmpty ? "没有开始，请重新确认。" : importSummary }
            }
            if stopped || paused || choices.isEmpty || unable != nil {
                board.finish(id, stopped || unable != nil ? .stopped : paused ? .paused : .done, note: unable)
            }
            chain = false
            settle(id)
            pump()
        }
    }

    /// What is left of it stays for 「继续」 or a retry. After a pause or a stop the others wait as well.
    private func settle(_ id: String) {
        guard let run = board.runs.first(where: { $0.id == id }) else { return }
        if run.left == 0 && run.failed == 0 { board.drop(id) }
        else { board.hold(id) }
        if run.state == .paused || run.state == .stopped { board.holdAll("上一批暂停或停止了，点继续再开始。") }
    }
}

/// What a task that is one thing from the person's side says about how it went.
@MainActor final class Noted { var failure: String? }

extension LibraryJobs {
    /// A task on its own shows on the page of tasks like the others: what it is at, how long, what it cost.
    func tracked(_ title: String, _ item: String, @_implicitSelfCapture _ work: @escaping @MainActor (Noted) async -> Void) -> Task<Void, Never> {
        let board = board, run = board.begin(title: title, canPause: false, items: [("one", item)]), meter = CostMeter()
        board.start("one", of: run, meter: meter)
        live = (run, "one")
        if !importProgress.isEmpty { board.step(importProgress, "one", of: run) }
        // Made inside, so that the task counts its requests here.
        return ModelUsage.$meter.withValue(meter) {
            Task {
                let noted = Noted()
                await work(noted)
                live = nil
                if Task.isCancelled { board.finish(run, .stopped) }
                else {
                    board.end("one", of: run, noted.failure == nil ? .done : .failed, reason: noted.failure)
                    board.finish(run, .done)
                }
            }
        }
    }
}
