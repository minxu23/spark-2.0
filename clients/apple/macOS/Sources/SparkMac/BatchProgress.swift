import Foundation
import Darwin
import SparkIngestion
import SwiftUI

/// What one task has done, episode by episode. Kept by the app, never in the library folder.
struct BatchRun: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case queued, running, paused, stopped, interrupted, done }
    struct Step: Codable, Equatable, Sendable {
        var name: String
        var began: Date
        var ended: Date?
    }
    struct Item: Codable, Identifiable, Equatable, Sendable {
        enum State: String, Codable, Sendable { case waiting, running, done, failed, skipped }
        let id: String
        var title: String
        var state: State = .waiting
        var steps = [Step]()
        var reason: String?
        /// Why it failed, in a few words that several episodes can share.
        var kind: String?
        var began, ended: Date?
        var requests = 0
        /// Nil when a model without a known price was asked.
        var cost: Decimal? = 0
        var seconds: TimeInterval? { began.flatMap { began in ended.map { $0.timeIntervalSince(began) } } }
    }

    let id: String
    var title: String
    /// 「本机」 or the name of the device that asked.
    var origin: String
    var began = Date()
    var ended: Date?
    var state = State.running
    /// What was said before anything was sent.
    var ceiling: String?
    var items: [Item]
    var pauseAsked: Bool?
    var canPause: Bool?
    /// What was asked to be collected, so that a failed one can be asked again the same way.
    var mode: String?
    /// Why it did not go to its end.
    var note: String?
    /// Waits for a while before it goes on.
    var resting: Bool?
    /// The process that does the work. A run whose process is gone was cut short.
    var process: Int32

    var done: Int { items.count { $0.state == .done } }
    var skipped: Int { items.count { $0.state == .skipped } }
    var failed: Int { items.count { $0.state == .failed } }
    var left: Int { items.count { $0.state == .waiting || $0.state == .running } }
    var current: Item? { items.last { $0.state == .running } }
    var requests: Int { items.reduce(0) { $0 + $1.requests } }
    var cost: Decimal? { items.contains { $0.cost == nil } ? nil : items.reduce(0) { $0 + ($1.cost ?? 0) } }

    /// From the ones that were really done. Nil until two of them say how long one takes.
    var remaining: TimeInterval? {
        let times = items.filter { $0.state == .done }.compactMap(\.seconds)
        return times.count < 2 ? nil : times.reduce(0, +) / Double(times.count) * Double(left)
    }
}

/// What a run of this Mac still has to do, as it was confirmed. Nothing in it is a secret.
struct QueuedBatch: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var mode: String
    var sources: [UUID]
    var rows: [String: [FeedResult]]
    /// The paid model that was confirmed, and for an own endpoint its address. Nil when none was.
    var provider, model: String?
    var base: String?
    /// False once it was stopped: then it goes on only when the person says so.
    var waiting = true
    /// Only the process that heard the confirmation starts it by itself.
    var process: Int32 = ProcessInfo.processInfo.processIdentifier
}

extension BatchRun {
    static func kind(of error: Error) -> String {
        if error is NoCaptionTracks { return "没有字幕" }
        if error is URLError { return "网络" }
        guard let failure = error as? LibraryWriter.Failure else { return "其他" }
        if failure.errorDescription == CallBudget.exhausted { return "到了确认的次数" }
        if failure.pauseYouTube { return "YouTube 限制访问" }
        return switch failure.sourceIssue {
        case .access, .limited: "YouTube 限制访问"
        case .pending, .incomplete, .unavailable: "字幕还不能用"
        case nil: "其他"
        }
    }
}

/// Counts what the requests of one episode cost.
final class CostMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var sum: Decimal? = 0
    var read: (requests: Int, cost: Decimal?) { lock.withLock { (count, sum) } }
    func add(_ cost: Decimal?) {
        lock.withLock {
            count += 1
            sum = cost.flatMap { cost in sum.map { $0 + cost } }
        }
    }
}

/// The runs of one library on this Mac, the newest first.
@MainActor @Observable final class RunBoard {
    static let most = 20
    private static var boards = [String: RunBoard]()

    /// One board for one library, whichever part of Spark asks.
    static func of(_ defaults: UserDefaults?, _ key: String) -> RunBoard {
        let name = (defaults.map { String(describing: ObjectIdentifier($0)) } ?? "-") + key
        if let board = boards[name] { return board }
        let board = RunBoard(defaults, key)
        boards[name] = board
        return board
    }

    private(set) var runs = [BatchRun]()
    /// In the order they are done.
    private(set) var queue = [QueuedBatch]()
    /// What can be done to a batch of a device.
    @ObservationIgnored var devices: (pause: (String) -> Void, resume: (String) -> Void, retry: (String) -> Void)?
    /// Finished ones that the person has put away.
    private(set) var seen = Set<String>()
    /// What counts the requests of an episode in hand, and what it had before this attempt.
    @ObservationIgnored private var meters = [String: (meter: CostMeter, requests: Int, cost: Decimal?)]()
    private let defaults: UserDefaults?
    private let key: String
    private let process = ProcessInfo.processInfo.processIdentifier

    init(_ defaults: UserDefaults?, _ key: String) {
        (self.defaults, self.key) = (defaults, key + ".runs")
        seen = Set(defaults?.stringArray(forKey: self.key + ".seen") ?? [])
        queue = defaults?.data(forKey: self.key + ".queue").flatMap { try? JSONDecoder().decode([Kept<QueuedBatch>].self, from: $0) }?.compactMap(\.value) ?? []
        refresh()
    }

    /// Reads what another process wrote. What was running in a process that is gone is not running.
    func refresh() {
        var list = stored()
        // Nothing of this process is taken from the store: what it holds in memory is newer.
        for run in runs where run.process == process {
            var mine = run
            if let other = list.first(where: { $0.id == run.id }) { mine.pauseAsked = other.pauseAsked ?? mine.pauseAsked }
            list.removeAll { $0.id == run.id }
            list.append(mine)
        }
        for i in list.indices where (list[i].state == .running || list[i].state == .queued) && list[i].process != process && kill(list[i].process, 0) != 0 && errno == ESRCH {
            list[i].state = .interrupted
            for j in list[i].items.indices where list[i].items[j].state == .running {
                list[i].items[j].state = .waiting
                list[i].items[j].steps = []
            }
        }
        list.sort { $0.began > $1.began }
        if list != runs { runs = list }
    }

    /// Read one by one: a record that cannot be read does not take the others with it.
    private struct Kept<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) { value = try? Value(from: decoder) }
    }

    private func stored() -> [BatchRun] {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode([Kept<BatchRun>].self, from: $0) }?.compactMap(\.value) ?? []
    }

    /// The runs of another process stay as that process wrote them.
    private func save() {
        var list = stored()
        for run in runs where run.process == process {
            var mine = run
            if let i = list.firstIndex(where: { $0.id == run.id }) {
                mine.pauseAsked = mine.state == .running ? list[i].pauseAsked ?? mine.pauseAsked : nil
                list[i] = mine
            } else { list.append(mine) }
        }
        // What can still be gone on with is not pushed out by newer ones.
        let queued = Set(queue.map(\.id))
        runs = list.sorted { $0.began > $1.began }.enumerated()
            .filter { $0.offset < Self.most || queued.contains($0.element.id) || $0.element.state == .running }.map(\.element)
        if let data = try? JSONEncoder().encode(runs) { defaults?.set(data, forKey: key) }
    }

    private func change(_ run: String, _ body: (inout BatchRun) -> Void) {
        guard let i = runs.firstIndex(where: { $0.id == run }) else { return }
        body(&runs[i])
        save()
    }

    private func change(_ run: String, _ item: String, _ body: (inout BatchRun.Item) -> Void) {
        change(run) { run in
            guard let i = run.items.firstIndex(where: { $0.id == item }) else { return }
            body(&run.items[i])
        }
    }

    /// A run of the same name is taken up again.
    @discardableResult func begin(_ id: String = UUID().uuidString, title: String, origin: String = "本机", ceiling: String? = nil,
                                  canPause: Bool = true, mode: String? = nil, items: [(id: String, title: String)]) -> String {
        refresh()
        if runs.contains(where: { $0.id == id }) {
            change(id) { run in
                (run.state, run.ended, run.process, run.pauseAsked, run.note, run.resting) = (.running, nil, process, nil, nil, nil)
                for item in items where !run.items.contains(where: { $0.id == item.id }) { run.items.append(.init(id: item.id, title: item.title)) }
            }
        } else {
            var seenIDs = Set<String>()
            runs.insert(BatchRun(id: id, title: title, origin: origin, ceiling: ceiling,
                                 items: items.filter { seenIDs.insert($0.id).inserted }.map { .init(id: $0.id, title: $0.title) },
                                 canPause: canPause, mode: mode, process: process), at: 0)
            save()
        }
        return id
    }

    func start(_ item: String, of run: String, meter: CostMeter? = nil) {
        change(run) { $0.resting = nil }
        change(run, item) { row in
            // An attempt that is still on its way is counted as far as it got.
            count(&row, of: run)
            if let meter { meters[run + "/" + item] = (meter, row.requests, row.cost) }
            (row.state, row.began, row.ended, row.reason, row.steps) = (.running, Date(), nil, nil, [])
        }
    }

    /// What the requests of this attempt came to so far, on top of what the episode had before it.
    private func count(_ row: inout BatchRun.Item, of run: String) {
        guard let kept = meters[run + "/" + row.id] else { return }
        let used = kept.meter.read
        row.requests = kept.requests + used.requests
        row.cost = used.cost.flatMap { cost in kept.cost.map { $0 + cost } }
    }

    /// The step that the episode is at now. The one before it ends here.
    func step(_ name: String, _ item: String, of run: String) {
        change(run, item) {
            count(&$0, of: run)
            guard $0.steps.last?.name != name else { return }
            if let last = $0.steps.indices.last { $0.steps[last].ended = Date() }
            $0.steps.append(.init(name: name, began: Date()))
        }
    }

    func end(_ item: String, of run: String, _ state: BatchRun.Item.State, reason: String? = nil, kind: String? = nil) {
        change(run, item) {
            count(&$0, of: run)
            ($0.state, $0.reason, $0.ended, $0.kind) = (state, reason, Date(), state == .failed ? kind ?? "其他" : nil)
            if let last = $0.steps.indices.last, $0.steps[last].ended == nil { $0.steps[last].ended = Date() }
        }
        meters[run + "/" + item] = nil
    }

    private func keepQueue() {
        if let data = try? JSONEncoder().encode(queue) { defaults?.set(data, forKey: key + ".queue") }
    }

    func add(_ entry: QueuedBatch, title: String, ceiling: String?, items: [(id: String, title: String)]) {
        queue.append(entry)
        keepQueue()
        begin(entry.id, title: title, ceiling: ceiling, mode: entry.mode, items: items)
        change(entry.id) { $0.state = .queued }
    }

    /// Waits for its turn again. Asked for by the person.
    func release(_ id: String) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        (queue[i].waiting, queue[i].process) = (true, process)
        keepQueue()
        change(id) { ($0.state, $0.process, $0.note, $0.pauseAsked) = (.queued, process, nil, nil) }
    }

    func hold(_ id: String, note: String? = nil) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        queue[i].waiting = false
        keepQueue()
        change(id) {
            if $0.state == .queued { $0.state = .paused }
            if let note { $0.note = note }
        }
    }

    /// After a pause or a stop nothing further starts by itself.
    func holdAll(_ note: String) {
        for entry in queue where entry.waiting && entry.process == process { hold(entry.id, note: note) }
    }

    func drop(_ id: String) {
        // Of what is all done the count is not needed any more.
        if let run = runs.first(where: { $0.id == id }), run.left == 0, run.failed == 0 {
            for item in run.items { defaults?.removeObject(forKey: spentKey(item.id, id)) }
        }
        queue.removeAll { $0.id == id }
        keepQueue()
    }

    func move(_ id: String, by step: Int) {
        guard let i = queue.firstIndex(where: { $0.id == id }), queue.indices.contains(i + step) else { return }
        queue.swapAt(i, i + step)
        keepQueue()
    }

    /// Taken from the queue for good.
    func remove(_ id: String) {
        drop(id)
        if runs.first(where: { $0.id == id })?.state != .done { finish(id, .stopped, note: "已从队列移除。") }
    }

    var nextQueued: QueuedBatch? { queue.first { $0.waiting && $0.process == process } }

    /// To be done once more.
    func reset(_ item: String, of run: String) {
        defaults?.removeObject(forKey: spentKey(item, run))
        change(run, item) { ($0.state, $0.reason, $0.kind, $0.began, $0.ended, $0.steps) = (.waiting, nil, nil, nil, nil, []) }
    }

    private func spentKey(_ item: String, _ run: String) -> String { key + ".spent." + run + "." + item }

    func spent(_ item: String, of run: String) -> Int { defaults?.integer(forKey: spentKey(item, run)) ?? 0 }

    /// What is left of the requests that were confirmed for one episode, across pauses and restarts.
    func budget(_ item: String, of run: String) -> CallBudget {
        let name = spentKey(item, run)
        nonisolated(unsafe) let store = defaults
        return CallBudget(max(CallBudget.perEpisode - spent(item, of: run), 0)) {
            store?.set((store?.integer(forKey: name) ?? 0) + 1, forKey: name)
        }
    }

    func rest(_ run: String) { change(run) { $0.resting = true } }

    func pause(_ run: String) {
        var list = stored()
        if let i = list.firstIndex(where: { $0.id == run }) {
            list[i].pauseAsked = true
            if let data = try? JSONEncoder().encode(list) { defaults?.set(data, forKey: key) }
        }
        if let i = runs.firstIndex(where: { $0.id == run }) { runs[i].pauseAsked = true }
    }

    func asksPause(_ run: String) -> Bool {
        stored().first { $0.id == run }?.pauseAsked == true || runs.first { $0.id == run }?.pauseAsked == true
    }

    /// What was never started stays waiting unless the whole run went to its end.
    func finish(_ run: String, _ state: BatchRun.State, note: String? = nil) {
        change(run) {
            ($0.state, $0.ended, $0.pauseAsked, $0.note, $0.resting) = (state, Date(), nil, note, nil)
            // What a process that is gone left behind is this one's to write.
            if $0.process != process && kill($0.process, 0) != 0 && errno == ESRCH { $0.process = process }
            for i in $0.items.indices {
                // Money that was spent on an episode that was cut short stays counted.
                count(&$0.items[i], of: run)
                if $0.items[i].state == .running { $0.items[i].state = .waiting }
                if state == .done && $0.items[i].state == .waiting { $0.items[i].state = .skipped }
            }
        }
        meters = meters.filter { !$0.key.hasPrefix(run + "/") }
    }

    func putAway(_ run: String) {
        seen.insert(run)
        defaults?.set(Array(seen.intersection(runs.map(\.id))), forKey: key + ".seen")
    }

    /// What the bar at the foot of the window tells about.
    var shown: BatchRun? {
        // One that only waits does not hide what is being done, or what has just ended.
        runs.first { $0.state == .running && $0.resting != true }
            ?? runs.first { $0.resting != true && $0.state != .queued }.flatMap { seen.contains($0.id) ? nil : $0 }
            ?? runs.first { $0.state == .running }
    }
}
