import Foundation
import SparkCore

/// What this device keeps about the batches for its Mac. It stays when the pairing goes, so that nothing is lost.
public struct MacBatches: Codable, Sendable, Equatable {
    public var outbox = BatchOutbox()
    /// What the Mac said last, and which Mac that was. A batch can be confirmed while the Mac is away.
    var seen: BatchTask.Conditions?
    var seenFrom: String?
    /// Articles of this device that a subscription brought and that were handed over. The Mac fetches them anew.
    var replaced: Set<String>?
    /// What the Mac said it has done, by the ids of the items.
    var finished: Set<String>?
    /// Why nothing goes at present.
    public var problem: String?
}

extension MacSync {
    private var batchFile: URL { folder.appending(path: "batches.json") }

    /// A file that cannot be read, as on a locked phone, is never written over.
    @discardableResult func loadBatches() -> Bool {
        guard !isBatchListLoaded else { return true }
        do {
            batches = try JSONDecoder().decode(MacBatches.self, from: Data(contentsOf: batchFile))
        } catch CocoaError.fileReadNoSuchFile {} catch { return false }
        isBatchListLoaded = true
        return true
    }

    private func keep(_ next: MacBatches) throws {
        guard isBatchListLoaded else { throw LocalLibrary.Problem.disk }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: batchFile, options: LocalLibrary.options)
        batches = next
    }

    /// The pairing, as far as a batch is bound to it.
    private var peer: String? { device.load().map(Self.peer) }

    /// This very pairing: pairing again, also with the same Mac, asks the person again.
    private static func peer(_ saved: SavedDevice) -> String {
        (saved.route.certificate ?? "") + ":" + SparkTransport.fingerprint(Data(saved.token.utf8)).prefix(16)
    }

    /// Where a batch would be done, to be shown before the person agrees. `isCurrent` is false when the Mac did not answer
    /// and this is what it said last. Nil when it never said, or it is not the Mac that said it.
    public func batchConditions() async -> (conditions: BatchTask.Conditions, isCurrent: Bool)? {
        guard isPaired, let saved = device.load(), loadBatches() else { return nil }
        let client = MacClient(route: saved.route, token: saved.token, far: far, farFirst: isByFar, send: send)
        await client.take(cable: cable?.address)
        do {
            let now: BatchTask.Conditions = try await client.call(MacShare.Operation.taskConditions.rawValue)
            var next = batches
            (next.seen, next.seenFrom, next.problem) = (now, Self.peer(saved), nil)
            try? keep(next)
            return (now, true)
        } catch {
            if Self.isTooOld(error) { batches.problem = Self.tooOld }
            return batches.seenFrom == Self.peer(saved) ? batches.seen.map { ($0, false) } : nil
        }
    }

    private static let tooOld = "Mac 上的 Spark 版本较旧，还不能接任务。更新后会自动交过去。"

    private static func isTooOld(_ error: any Error) -> Bool {
        if case ReadingProblem.refused(404, "unknown_operation") = error { true } else { false }
    }

    /// Keeps the batch on this device first. It goes when the Mac is reached.
    /// Without conditions, which is the case when the Mac never said them, it waits for a confirmation.
    public func handToMac(_ items: [BatchTask.Item], _ action: BatchTask.Action, seeing conditions: BatchTask.Conditions?,
                          of articles: [String] = [], at date: Date = .now) throws {
        guard isPaired, let peer, loadBatches() else { throw LocalLibrary.Problem.disk }
        var next = batches
        var items = items, seenIDs = Set<String>()
        items.removeAll { !$0.isValid || !seenIDs.insert($0.id).inserted }
        for start in stride(from: 0, to: items.count, by: BatchTask.most) {
            let submit = BatchTask.Submit(request: UUID().uuidString, action: action,
                                          conditions: conditions ?? .init(library: "", episodeModel: "", articleModel: ""),
                                          items: Array(items[start..<min(start + BatchTask.most, items.count)]))
            next.outbox.add(submit, to: .mac, peer: peer, at: date)
            if conditions == nil { next.outbox.refused(submit.request, "还没有看过 Mac 用哪个模型，连上后请确认一次。") }
        }
        if !articles.isEmpty { next.replaced = (next.replaced ?? []).union(articles) }
        try keep(next)
    }

    /// What a subscription brought and nobody touched is never sent to the Mac. Once the Mac's own copy of it is here,
    /// the one of this device goes to the trash, so that it does not stand twice.
    func supersede() async throws {
        guard let replaced = batches.replaced, !replaced.isEmpty, let states = session?.local?.store.states else { return }
        let all = try await library.all()
        let atServices = await library.heldByServices()
        var next = batches
        for id in replaced {
            // One with marks or a summary goes to the Mac like any other.
            guard let old = all.first(where: { $0.id == id }), !old.archived, !Self.isTouched(old, states[id]), contents.pairs[id] == nil else {
                next.replaced?.remove(id)
                continue
            }
            // One that a service has, or may have, is left: the trash would follow it there.
            guard session?.librarySync?.holds(id) != true, let atServices, !atServices.held.contains(id), !atServices.sending.contains(id) else { continue }
            let video = old.video ?? old.link.flatMap(InboxItem.video)
            // Only what the Mac said it has done is looked at.
            guard let item = await session?.batchItems(of: [id]).items.first?.id, next.finished?.contains(item) == true else { continue }
            guard all.contains(where: { other in
                other.id != id && !other.archived && other.origin == PhoneCopy.origin
                    && (old.audio == nil && old.link != nil && other.link == old.link || video != nil && (other.video ?? other.link.flatMap(InboxItem.video)) == video
                        || old.audio != nil && video == nil
                            && Self.isSameSound(.init(audio: old.audio, title: old.title, source: old.source, published: old.published),
                                                .init(audio: other.audio, title: other.title, source: other.source, published: other.published)))
            }) else { continue }
            try await library.setArchived(id, true)
            next.replaced?.remove(id)
        }
        if next != batches { try keep(next) }
    }

    struct Sound { let audio: String?, title, source: String, published: Int? }

    /// Sound has no page of its own: the same file, or, where the copy names none, the same name of the same show on the same day.
    nonisolated static func isSameSound(_ old: Sound, _ other: Sound) -> Bool {
        if let audio = other.audio, !audio.isEmpty { return audio == old.audio }
        guard let day = old.published, let its = other.published else { return false }
        return other.title == old.title && other.source == old.source && day / 86400 == its / 86400
    }

    /// The person saw the present conditions of the Mac and agreed once more.
    public func confirmBatch(_ id: String, seeing conditions: BatchTask.Conditions) throws {
        guard let peer, loadBatches() else { return }
        var next = batches
        next.outbox.confirm(id, peer: peer, conditions: conditions, as: UUID().uuidString)
        try keep(next)
    }

    /// One that the Mac may have is stopped there first. Removed once more, it only leaves this device.
    public func removeBatch(_ id: String) throws {
        guard loadBatches() else { throw LocalLibrary.Problem.disk }
        var next = batches
        guard let entry = next.outbox.entries.first(where: { $0.id == id }) else { return }
        if entry.state == .done || entry.stopping == true || !isPaired {
            next.outbox.remove(id)
        } else {
            next.outbox.stop(id)
        }
        try keep(next)
    }

    /// Asks the Mac once more for what it did not get done.
    public func retryBatch(_ id: String) throws {
        guard loadBatches() else { throw LocalLibrary.Problem.disk }
        var next = batches
        next.outbox.retry(id)
        try keep(next)
    }

    /// One part of a round: what is to stop is told, what waits goes, and what went is asked about.
    func handOver(_ client: MacClient) async throws {
        guard let peer, loadBatches() else { return }
        var next = batches
        next.outbox.lose(destination: .mac, peer: peer)
        if next != batches { try keep(next) }
        let outbox = batches.outbox
        guard !outbox.toStop().isEmpty || outbox.entries.contains(where: { $0.destination == .mac && ($0.state == .queued || $0.state == .sent || $0.retrying == true) }) else { return }
        do {
            let stop = outbox.toStop()
            if !stop.isEmpty {
                let _: BatchTask.Status = try await client.call(MacShare.Operation.taskCancel.rawValue, try MacSync.payload(BatchTask.Ask(requests: stop)))
                next = batches
                next.outbox.stopped(stop)
                try keep(next)
            }
            let retry = batches.outbox.toRetry(destination: .mac, peer: peer)
            if !retry.isEmpty {
                let status: BatchTask.Status = try await client.call(MacShare.Operation.taskRetry.rawValue, try MacSync.payload(BatchTask.Ask(requests: retry)))
                try took(status.tasks, asked: retry)
            }
            let now: BatchTask.Conditions = try await client.call(MacShare.Operation.taskConditions.rawValue)
            next = batches
            (next.seen, next.seenFrom, next.problem) = (now, peer, nil)
            let due = next.outbox.due(destination: .mac, peer: peer, conditions: now)
            try keep(next)
            for submit in due {
                // Stopped or removed while an earlier one was on its way.
                guard batches.outbox.entries.contains(where: { $0.id == submit.request && $0.state == .queued && $0.stopping != true }) else { continue }
                do {
                    let progress: BatchTask.Progress = try await client.call(MacShare.Operation.taskSubmit.rawValue, try MacSync.payload(submit))
                    next = batches
                    next.outbox.sent(submit.request)
                    try keep(next)
                    try took([progress])
                } catch ReadingProblem.refused(400, _) {
                    next = batches
                    next.outbox.refused(submit.request, "Mac 没有接这批任务。请移除后重新选。")
                    try keep(next)
                } catch ReadingProblem.refused(409, _) {
                    next = batches
                    next.outbox.refused(submit.request, "Mac 上的模型或资料库变了，请核对后重新交。")
                    try keep(next)
                }
            }
            let open = batches.outbox.open(destination: .mac, peer: peer)
            guard !open.isEmpty else { return }
            let status: BatchTask.Status = try await client.call(MacShare.Operation.taskStatus.rawValue, try MacSync.payload(BatchTask.Ask(requests: open)))
            try took(status.tasks, asked: open)
        } catch where Self.isTooOld(error) {
            // A Mac that knows no batches has none to stop.
            var next = batches
            next.outbox.stopped(next.outbox.toStop())
            next.problem = Self.tooOld
            try keep(next)
        } catch ReadingProblem.refused(503, "tasks_unavailable") {
            batches.problem = "Mac 现在不能接任务，稍后会再试。"
        } catch ReadingProblem.refused(503, "tasks_full") {
            batches.problem = "Mac 上排队的任务太多，稍后会再试。"
        }
    }

    private func took(_ progress: [BatchTask.Progress], asked: [String] = []) throws {
        var next = batches
        next.outbox.take(progress, asked: asked)
        let done = progress.flatMap { $0.finished ?? [] }
        if next.replaced?.isEmpty == false, !done.isEmpty { next.finished = (next.finished ?? []).union(done) }
        try keep(next)
    }
}
