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
        let client = MacClient(route: saved.route, token: saved.token, send: send)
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
            guard all.contains(where: { other in
                other.id != id && !other.archived && other.origin == PhoneCopy.origin
                    && (old.link != nil && other.link == old.link && old.audio == nil || video != nil && (other.video ?? other.link.flatMap(InboxItem.video)) == video
                        || old.audio != nil && other.title == old.title && other.source == old.source)
            }) else { continue }
            try await library.setArchived(id, true)
            next.replaced?.remove(id)
        }
        if next != batches { try keep(next) }
    }

    /// The person saw the present conditions of the Mac and agreed once more.
    public func confirmBatch(_ id: String, seeing conditions: BatchTask.Conditions) throws {
        guard let peer, loadBatches() else { return }
        var next = batches
        next.outbox.confirm(id, peer: peer, conditions: conditions, as: UUID().uuidString)
        try keep(next)
    }

    public func removeBatch(_ id: String) throws {
        guard loadBatches() else { throw LocalLibrary.Problem.disk }
        var next = batches
        next.outbox.remove(id)
        try keep(next)
    }

    /// One part of a round: what waits goes, and what went is asked about.
    func handOver(_ client: MacClient) async throws {
        guard let peer, loadBatches(), batches.outbox.entries.contains(where: { $0.destination == .mac && ($0.state == .queued || $0.state == .sent) }) else { return }
        do {
            let now: BatchTask.Conditions = try await client.call(MacShare.Operation.taskConditions.rawValue)
            var next = batches
            (next.seen, next.seenFrom, next.problem) = (now, peer, nil)
            let due = next.outbox.due(destination: .mac, peer: peer, conditions: now)
            try keep(next)
            for submit in due {
                do {
                    let progress: BatchTask.Progress = try await client.call(MacShare.Operation.taskSubmit.rawValue, try MacSync.payload(submit))
                    next = batches
                    next.outbox.sent(submit.request)
                    next.outbox.take([progress])
                } catch ReadingProblem.refused(400, _) {
                    next = batches
                    next.outbox.refused(submit.request, "Mac 没有接这批任务。请移除后重新选。")
                } catch ReadingProblem.refused(409, _) {
                    next = batches
                    next.outbox.refused(submit.request, "Mac 上的模型或资料库变了，请核对后重新交。")
                }
                try keep(next)
            }
            let open = batches.outbox.open(destination: .mac, peer: peer)
            guard !open.isEmpty else { return }
            let status: BatchTask.Status = try await client.call(MacShare.Operation.taskStatus.rawValue, try MacSync.payload(BatchTask.Ask(requests: open)))
            next = batches
            next.outbox.take(status.tasks, asked: open)
            try keep(next)
        } catch where Self.isTooOld(error) {
            batches.problem = Self.tooOld
        } catch ReadingProblem.refused(503, "tasks_unavailable") {
            batches.problem = "Mac 现在不能接任务，稍后会再试。"
        } catch ReadingProblem.refused(503, "tasks_full") {
            batches.problem = "Mac 上排队的任务太多，稍后会再试。"
        }
    }
}
