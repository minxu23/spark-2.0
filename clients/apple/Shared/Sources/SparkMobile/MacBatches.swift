import Foundation
import SparkCore

/// What this device keeps about the batches for its Mac. It stays when the pairing goes, so that nothing is lost.
public struct MacBatches: Codable, Sendable, Equatable {
    public var outbox = BatchOutbox()
    /// What the Mac said last, and which Mac that was. A batch can be confirmed while the Mac is away.
    var seen: BatchTask.Conditions?
    var seenFrom: String?
    /// Why nothing goes at present.
    public var problem: String?
}

extension MacSync {
    private var batchFile: URL { folder.appending(path: "batches.json") }

    func loadBatches() {
        guard let data = try? Data(contentsOf: batchFile), let kept = try? JSONDecoder().decode(MacBatches.self, from: data) else { return }
        batches = kept
    }

    private func keep(_ next: MacBatches) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: batchFile, options: LocalLibrary.options)
        batches = next
    }

    /// The pairing, as far as a batch is bound to it.
    private var peer: String? { device.load()?.route.certificate }

    /// Where a batch would be done, to be shown before the person agrees. `isCurrent` is false when the Mac did not answer
    /// and this is what it said last. Nil when it never said, or it is not the Mac that said it.
    public func batchConditions() async -> (conditions: BatchTask.Conditions, isCurrent: Bool)? {
        guard isPaired, let saved = device.load() else { return nil }
        let client = MacClient(route: saved.route, token: saved.token, send: send)
        await client.take(cable: cable?.address)
        do {
            let now: BatchTask.Conditions = try await client.call(MacShare.Operation.taskConditions.rawValue)
            var next = batches
            (next.seen, next.seenFrom, next.problem) = (now, saved.route.certificate, nil)
            try? keep(next)
            return (now, true)
        } catch {
            if Self.isTooOld(error) { batches.problem = Self.tooOld }
            return batches.seenFrom == saved.route.certificate ? batches.seen.map { ($0, false) } : nil
        }
    }

    private static let tooOld = "Mac 上的 Spark 版本较旧，还不能接任务。更新后会自动交过去。"

    private static func isTooOld(_ error: any Error) -> Bool {
        if case ReadingProblem.refused(404, "unknown_operation") = error { true } else { false }
    }

    /// Keeps the batch on this device first. It goes when the Mac is reached.
    /// Without conditions, which is the case when the Mac never said them, it waits for a confirmation.
    public func handToMac(_ items: [BatchTask.Item], _ action: BatchTask.Action, seeing conditions: BatchTask.Conditions?, at date: Date = .now) throws {
        guard isPaired, let peer else { throw LocalLibrary.Problem.disk }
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
        try keep(next)
    }

    /// The person saw the present conditions of the Mac and agreed once more.
    public func confirmBatch(_ id: String, seeing conditions: BatchTask.Conditions) throws {
        guard let peer else { return }
        var next = batches
        next.outbox.confirm(id, peer: peer, conditions: conditions, as: UUID().uuidString)
        try keep(next)
    }

    public func removeBatch(_ id: String) throws {
        var next = batches
        next.outbox.remove(id)
        try keep(next)
    }

    /// One part of a round: what waits goes, and what went is asked about.
    func handOver(_ client: MacClient) async throws {
        guard let peer, batches.outbox.entries.contains(where: { $0.destination == .mac && ($0.state == .queued || $0.state == .sent) }) else { return }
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
            next.outbox.take(status.tasks)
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
