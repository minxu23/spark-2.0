import Foundation
import Darwin
import SwiftUI

/// What one task has done, episode by episode. Kept by the app, never in the library folder.
struct BatchRun: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case running, paused, stopped, interrupted, done }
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
    /// The process that does the work. A run whose process is gone was cut short.
    var process: Int32

    var done: Int { items.count { $0.state == .done } }
    var skipped: Int { items.count { $0.state == .skipped } }
    var failed: Int { items.count { $0.state == .failed } }
    var left: Int { items.count { $0.state == .waiting || $0.state == .running } }
    var current: Item? { items.first { $0.state == .running } }
    var requests: Int { items.reduce(0) { $0 + $1.requests } }
    var cost: Decimal? { items.contains { $0.cost == nil } ? nil : items.reduce(0) { $0 + ($1.cost ?? 0) } }

    /// From the ones that were really done. Nil until two of them say how long one takes.
    var remaining: TimeInterval? {
        let times = items.filter { $0.state == .done }.compactMap(\.seconds)
        return times.count < 2 ? nil : times.reduce(0, +) / Double(times.count) * Double(left)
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
    /// Finished ones that the person has put away.
    private(set) var seen = Set<String>()
    private let defaults: UserDefaults?
    private let key: String
    private let process = ProcessInfo.processInfo.processIdentifier

    init(_ defaults: UserDefaults?, _ key: String) {
        (self.defaults, self.key) = (defaults, key + ".runs")
        seen = Set(defaults?.stringArray(forKey: self.key + ".seen") ?? [])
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
        for i in list.indices where list[i].state == .running && list[i].process != process && kill(list[i].process, 0) != 0 && errno == ESRCH {
            list[i].state = .interrupted
            for j in list[i].items.indices where list[i].items[j].state == .running {
                list[i].items[j].state = .waiting
                list[i].items[j].steps = []
            }
        }
        list.sort { $0.began > $1.began }
        if list != runs { runs = list }
    }

    private func stored() -> [BatchRun] {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode([BatchRun].self, from: $0) } ?? []
    }

    private func save() {
        runs = Array(runs.prefix(Self.most))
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
                (run.state, run.ended, run.process, run.pauseAsked) = (.running, nil, process, nil)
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

    func start(_ item: String, of run: String) {
        change(run, item) { ($0.state, $0.began, $0.ended, $0.reason, $0.steps) = (.running, Date(), nil, nil, []) }
    }

    /// The step that the episode is at now. The one before it ends here.
    func step(_ name: String, _ item: String, of run: String) {
        guard runs.first(where: { $0.id == run })?.items.first(where: { $0.id == item })?.steps.last?.name != name else { return }
        change(run, item) {
            if let last = $0.steps.indices.last { $0.steps[last].ended = Date() }
            $0.steps.append(.init(name: name, began: Date()))
        }
    }

    func end(_ item: String, of run: String, _ state: BatchRun.Item.State, reason: String? = nil, meter: CostMeter? = nil) {
        let used = meter?.read
        change(run, item) { row in
            (row.state, row.reason, row.ended) = (state, reason, Date())
            if let last = row.steps.indices.last, row.steps[last].ended == nil { row.steps[last].ended = Date() }
            guard let used else { return }
            row.requests += used.requests
            row.cost = used.cost.flatMap { cost in row.cost.map { $0 + cost } }
        }
    }

    func pause(_ run: String) {
        refresh()
        change(run) { $0.pauseAsked = true }
    }

    func asksPause(_ run: String) -> Bool {
        stored().first { $0.id == run }?.pauseAsked == true || runs.first { $0.id == run }?.pauseAsked == true
    }

    /// `rest` says what became of the ones that were never started, when the run is done.
    func finish(_ run: String, _ state: BatchRun.State) {
        change(run) {
            ($0.state, $0.ended, $0.pauseAsked) = (state, Date(), nil)
            for i in $0.items.indices where $0.items[i].state == .running || state == .done && $0.items[i].state == .waiting {
                $0.items[i].state = $0.items[i].state == .running ? .waiting : .skipped
            }
        }
    }

    func putAway(_ run: String) {
        seen.insert(run)
        defaults?.set(Array(seen.intersection(runs.map(\.id))), forKey: key + ".seen")
    }

    /// What the bar at the foot of the window tells about.
    var shown: BatchRun? {
        runs.first { $0.state == .running } ?? runs.first.flatMap { seen.contains($0.id) ? nil : $0 }
    }
}
