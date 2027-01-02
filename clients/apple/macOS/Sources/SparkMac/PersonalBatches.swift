import Foundation
import Observation
import SparkMobile

/// The batches that the person's phone or iPad handed to this Mac. Each is written down before the device hears that it
/// was taken, is carried out once however often it arrives, and goes on after Spark was ended.
struct BatchLedger: Codable, Equatable {
    enum State: String, Codable { case waiting, done, failed }

    struct Task: Codable, Equatable {
        /// The paired device that handed it over.
        var device: String
        var submit: BatchTask.Submit
        var states: [String: State]
        var note: String?
        /// The model or the library is no longer the one that was confirmed. The rest waits for the device.
        var isHeld = false
        /// Paused on this Mac. Optional, so that an older record is still read.
        var isPaused: Bool?
        /// Stopped by the person. The record stays, so that the same request does not start it again.
        var isCancelled = false
        /// How often an article met something that passes, and when it is tried again.
        var attempts = [String: Int]()
        var notBefore = [String: Date]()

        var isOver: Bool { isCancelled || !isHeld && !states.values.contains(.waiting) }

        var progress: BatchTask.Progress {
            let values = states.values
            var shown = BatchTask.Progress(request: submit.request, waiting: isCancelled ? 0 : values.count { $0 == .waiting }, done: values.count { $0 == .done },
                                           failed: values.count { $0 == .failed }, note: note, isHeld: isHeld && !isCancelled)
            shown.finished = states.compactMap { $0.value == .done ? $0.key : nil }.sorted()
            shown.isCancelled = isCancelled ? true : nil
            return shown
        }
    }

    enum Problem: Error, Equatable { case invalid, changed, otherLibrary, full }

    var tasks = [Task]()
    /// Requests that were stopped, also ones that never arrived or whose record made room.
    var cancelled = [String]()
    /// When each device was last heard from.
    var heard = [String: Date]()

    /// A model is not paid for when the device that asked has not been near for this long.
    static let unheard: TimeInterval = 24 * 3600

    mutating func accept(_ submit: BatchTask.Submit, from device: String, library: String) throws -> BatchTask.Progress {
        guard submit.isValid else { throw Problem.invalid }
        if let known = tasks.first(where: { $0.device == device && $0.submit.request == submit.request }) {
            guard known.submit == submit else { throw Problem.changed }
            return known.progress
        }
        if cancelled.contains(submit.request) {
            var stopped = BatchTask.Progress(request: submit.request, waiting: 0, done: 0, failed: 0)
            stopped.isCancelled = true
            return stopped
        }
        guard submit.conditions.library == library else { throw Problem.otherLibrary }
        while tasks.count >= 100, let old = tasks.firstIndex(where: \.isOver) { tasks.remove(at: old) }
        guard tasks.count < 100 else { throw Problem.full }
        let task = Task(device: device, submit: submit, states: Dictionary(uniqueKeysWithValues: submit.items.map { ($0.id, .waiting) }))
        tasks.append(task)
        return task.progress
    }

    func progress(_ requests: [String], of device: String) -> [BatchTask.Progress] {
        tasks.filter { $0.device == device && requests.contains($0.submit.request) }.map(\.progress)
    }

    /// The request is its own proof: a device that was paired again may stop what it asked before.
    mutating func cancel(_ requests: [String]) {
        for request in requests {
            if !cancelled.contains(request) { cancelled.append(request) }
            for index in tasks.indices where tasks[index].submit.request == request && !tasks[index].isOver {
                tasks[index].isCancelled = true
            }
        }
        if cancelled.count > 500 { cancelled.removeFirst(cancelled.count - 500) }
    }

    /// Those that were not done are asked for once more.
    mutating func retry(_ requests: [String], of device: String) {
        for index in tasks.indices where tasks[index].device == device && requests.contains(tasks[index].submit.request) && !tasks[index].isCancelled {
            for (item, state) in tasks[index].states where state == .failed { tasks[index].states[item] = .waiting }
            (tasks[index].attempts, tasks[index].notBefore, tasks[index].note) = ([:], [:], nil)
        }
    }

    /// What was confirmed for another library waits for the person, who hears of it when the device asks.
    mutating func hold(otherThan library: String) {
        for index in tasks.indices where !tasks[index].isOver && !tasks[index].isHeld && tasks[index].submit.conditions.library != library {
            (tasks[index].isHeld, tasks[index].note) = (true, "Mac 换了资料库，请在手机上重新确认。")
        }
    }

    private func isOpen(_ task: Task, _ library: String, _ now: Date) -> Bool {
        !task.isHeld && !task.isCancelled && task.isPaused != true && task.submit.conditions.library == library
            && (task.submit.action == .collect || now.timeIntervalSince(heard[task.device] ?? now) < Self.unheard)
    }

    /// The next article that may be done now, oldest batch first.
    func next(library: String, now: Date, videos: Bool) -> (device: String, submit: BatchTask.Submit, item: BatchTask.Item)? {
        for task in tasks where isOpen(task, library, now) {
            if let item = task.submit.items.first(where: {
                task.states[$0.id] == .waiting && (videos || $0.video == nil) && (task.notBefore[$0.id] ?? now) <= now
            }) { return (task.device, task.submit, item) }
        }
        return nil
    }

    /// When something that waits may be tried again.
    func due(library: String, now: Date) -> Date? {
        tasks.filter { isOpen($0, library, now) }.flatMap { task in task.states.filter { $0.value == .waiting }.compactMap { task.notBefore[$0.key] } }
            .filter { $0 > now }.min()
    }

    private func index(_ request: String, _ device: String) -> Int? {
        tasks.firstIndex { $0.device == device && $0.submit.request == request && !$0.isCancelled }
    }

    mutating func finish(_ item: String, of request: String, device: String, _ state: State, note: String? = nil) {
        guard let index = index(request, device) else { return }
        tasks[index].states[item] = state
        (tasks[index].attempts[item], tasks[index].notBefore[item]) = (nil, nil)
        if let note, tasks[index].note == nil { tasks[index].note = note }
    }

    /// Tried again later, each time after twice as long. After six times it is noted as not done and can be asked for anew.
    mutating func defer_(_ item: String, of request: String, device: String, _ note: String, now: Date, unit: TimeInterval) {
        guard let index = index(request, device) else { return }
        let attempt = (tasks[index].attempts[item] ?? 0) + 1
        guard attempt < 6 else { return finish(item, of: request, device: device, .failed, note: note) }
        tasks[index].attempts[item] = attempt
        tasks[index].notBefore[item] = now + min(unit * pow(2, Double(attempt - 1)), unit * 30)
    }

    mutating func hold(_ request: String, device: String, _ note: String) {
        guard let index = index(request, device) else { return }
        (tasks[index].isHeld, tasks[index].note) = (true, note)
    }

    mutating func pause(_ request: String, _ paused: Bool) {
        for index in tasks.indices where tasks[index].submit.request == request && !tasks[index].isOver {
            tasks[index].isPaused = paused ? true : nil
        }
    }

    /// A device that was removed has nothing done for it any more.
    mutating func keep(devices: Set<String>) { tasks.removeAll { !devices.contains($0.device) } }
}

/// Carries the ledger out, one article after the other.
@MainActor @Observable final class PersonalBatches {
    enum Outcome: Equatable {
        case done
        /// Kept, with a word about what was not done to it.
        case kept(String)
        case failed(String)
        /// Something that passes, such as a network or a busy model. The same article is tried again after a while.
        case again(String)
        /// Something else is writing into the library. Nothing is counted against the article.
        case busy
        /// YouTube asks for a pause. Videos wait, everything else goes on.
        case youtube
    }

    typealias Conditions = @MainActor (LibraryLocation) -> BatchTask.Conditions
    typealias Perform = @MainActor (BatchTask.Item, BatchTask.Action, LibraryLocation) async -> Outcome

    private static let file = "batches.json"
    @ObservationIgnored private let store: PersonalStore
    @ObservationIgnored private let conditions: Conditions
    @ObservationIgnored private let perform: Perform
    @ObservationIgnored private let wrote: @MainActor (LibraryLocation) -> Void
    @ObservationIgnored private let pause: TimeInterval
    private(set) var ledger: BatchLedger
    /// Where the Mac shows what it does for the devices.
    @ObservationIgnored var board: @MainActor (LibraryLocation) -> RunBoard? = { _ in nil }
    @ObservationIgnored private var running: Swift.Task<Void, Never>?
    @ObservationIgnored private var location: LibraryLocation?
    @ObservationIgnored private var sleeper: Swift.Task<Void, Never>?
    @ObservationIgnored private var current: (request: String, work: Swift.Task<Outcome, Never>)?
    /// When videos are tried again. Each refusal in a row rests longer, as on the phone.
    private(set) var youtubeRests = Date.distantPast
    @ObservationIgnored private var refusals = 0
    @ObservationIgnored private var usedEarly = false

    /// Another network may be let in. One try for each rest, however often the network changes.
    func networkChanged(_ location: LibraryLocation) {
        guard youtubeRests > Date(), !usedEarly else { return }
        usedEarly = true
        early = youtubeRests
        youtubeRests = .distantPast
        wake(location)
    }
    /// Where the rest stood before the try ahead of time.
    @ObservationIgnored private var early: Date?

    /// The person does not want to wait. A further refusal still rests longer.
    func retryYouTube(_ location: LibraryLocation) {
        early = nil
        youtubeRests = .distantPast
        wake(location)
    }

    init(_ store: PersonalStore, conditions: @escaping Conditions, perform: @escaping Perform,
         wrote: @escaping @MainActor (LibraryLocation) -> Void = { _ in }, pause: Duration = .seconds(60)) throws {
        self.store = store
        (self.conditions, self.perform, self.wrote) = (conditions, perform, wrote)
        self.pause = Double(pause.components.seconds) + Double(pause.components.attoseconds) / 1e18
        ledger = try store.read(BatchLedger.self, Self.file) ?? BatchLedger()
    }

    func now(_ location: LibraryLocation) -> BatchTask.Conditions { conditions(location) }

    func submit(_ submit: BatchTask.Submit, from device: String, to location: LibraryLocation) throws -> BatchTask.Progress {
        var next = ledger
        // A batch that arrives again is answered, whatever has changed since.
        let isKnown = next.tasks.contains { $0.device == device && $0.submit.request == submit.request } || next.cancelled.contains(submit.request)
        if !isKnown, submit.conditions != conditions(location) { throw BatchLedger.Problem.changed }
        let progress = try next.accept(submit, from: device, library: conditions(location).library)
        next.heard[device] = Date()
        // Written before the answer. What could not be written was not taken.
        try store.write(next, Self.file)
        ledger = next
        wake(location)
        return progress
    }

    func progress(_ requests: [String], of device: String) -> [BatchTask.Progress] { ledger.progress(requests, of: device) }

    /// The device was here, which lets what waited for it go on.
    func heard(_ device: String, _ location: LibraryLocation) {
        if Date().timeIntervalSince(ledger.heard[device] ?? .distantPast) > 600 { change { $0.heard[device] = Date() } }
        wake(location)
    }

    func cancel(_ requests: [String]) {
        change { $0.cancel(requests) }
        // The one under way is stopped too.
        if let current, requests.contains(current.request) { current.work.cancel() }
        sleeper?.cancel()
    }

    func retry(_ requests: [String], of device: String, _ location: LibraryLocation) {
        change { $0.retry(requests, of: device) }
        wake(location)
    }

    func keep(devices: Set<String>) {
        change { $0.keep(devices: devices) }
        if let current, !ledger.tasks.contains(where: { $0.submit.request == current.request }) { current.work.cancel() }
    }

    func start(_ location: LibraryLocation) {
        guard running == nil || self.location != location else { return }
        stop()
        self.location = location
        board(location)?.devices = (
            pause: { [weak self] in self?.pause(Self.request($0), true) },
            resume: { [weak self] in self?.pause(Self.request($0), false) },
            retry: { [weak self] in self?.again(Self.request($0)) })
        change { $0.hold(otherThan: conditions(location).library) }
        // Also with nothing changed: a run that was cut short takes up what the record says, so 「继续」 is there for a paused one.
        show()
        running = Swift.Task { [weak self] in
            await self?.run(location)
            if !Swift.Task.isCancelled { self?.running = nil }
        }
    }

    private static func request(_ run: String) -> String { String(run.dropFirst("phone-".count)) }

    /// The article in hand is finished first.
    func pause(_ request: String, _ paused: Bool) {
        change { $0.pause(request, paused) }
        guard let location else { return }
        if !paused { wake(location) } else { sleeper?.cancel() }
    }

    /// Asked again on this Mac, which the person has confirmed here.
    func again(_ request: String) {
        // A batch that the phone stopped is not asked again, and keeps what it says about its failures.
        guard let location, let task = ledger.tasks.first(where: { $0.submit.request == request }), !task.isCancelled else { return }
        let board = board(location)
        for (item, state) in task.states where state == .failed { board?.reset(item, of: "phone-" + request) }
        // Asking again goes on with a paused batch, as the question before it says.
        if task.isPaused == true { pause(request, false) }
        retry([request], of: task.device, location)
    }

    private func wake(_ location: LibraryLocation) {
        sleeper?.cancel()
        start(location)
    }

    func stop() {
        // The one in hand is closed when its request has come back, so that what it paid for is counted.
        if let location, let board = board(location) {
            for run in board.runs where run.origin == "手机" && run.state == .running && run.id != inHand { board.finish(run.id, .stopped, note: "这台 Mac 停止了同步。") }
        }
        running?.cancel()
        running = nil
        sleeper?.cancel()
        current?.work.cancel()
    }

    func settled() async { await running?.value }

    private func run(_ location: LibraryLocation) async {
        while !Swift.Task.isCancelled {
            let now = Date(), library = conditions(location).library
            let found = ledger.next(library: library, now: now, videos: now >= youtubeRests)
            // A batch that is not the one taken up now only waits, whatever was done in it last.
            if let board = board(location) {
                for run in board.runs where run.origin == "手机" && run.state == .running && run.resting != true && run.id != found.map({ "phone-" + $0.submit.request }) {
                    board.rest(run.id)
                }
            }
            guard let next = found else {
                // Nothing may be done now. Sleep until something may, or until a device or the person changes something.
                let rests = now < youtubeRests && ledger.next(library: library, now: now, videos: true) != nil ? youtubeRests : nil
                guard let until = [ledger.due(library: library, now: now), rests].compactMap({ $0 }).min() else { return }
                await rest(until.timeIntervalSince(now))
                continue
            }
            if next.submit.action == .process, conditions(location) != next.submit.conditions {
                change { $0.hold(next.submit.request, device: next.device, "Mac 上的整理模型变了，请在手机上重新确认。") }
                continue
            }
            let perform = perform
            let board = board(location), run = "phone-" + next.submit.request, meter = CostMeter()
            board?.begin(run, title: "手机交来的 \(next.submit.items.count) 篇", origin: "手机", canPause: false,
                         items: next.submit.items.map { ($0.id, $0.title) })
            board?.start(next.item.id, of: run, meter: meter)
            let budget = board?.budget(next.item.id, of: run)
            let work = Swift.Task {
                await CallBudget.$current.withValue(budget) { await ModelUsage.$meter.withValue(meter) { await perform(next.item, next.submit.action, location) } }
            }
            current = (next.submit.request, work)
            let outcome = await work.value
            let (item, request, device) = (next.item.id, next.submit.request, next.device)
            // Unless another round has taken this Mac over in the meantime.
            if current?.work == work { current = nil }
            // One that was stopped or cut short is not a result.
            guard !Swift.Task.isCancelled, !work.isCancelled else {
                if let board, current?.request != request { settle(run, of: request, board) }
                if Swift.Task.isCancelled { return }
                continue
            }
            /// What the page says follows what the ledger has made of it.
            func note(_ reason: String?) {
                guard let board else { return }
                switch ledger.tasks.first(where: { $0.device == device && $0.submit.request == request })?.states[item] {
                case .done: board.end(item, of: run, .done, reason: reason)
                case .failed: board.end(item, of: run, .failed, reason: reason)
                default:
                    board.end(item, of: run, .waiting, reason: reason)
                }
                show()
                if board.runs.first(where: { $0.id == run })?.left == 0 { board.finish(run, .done) }
            }
            switch outcome {
            case .done:
                change { $0.finish(item, of: request, device: device, .done) }
                note(nil)
            case .kept(let words):
                change { $0.finish(item, of: request, device: device, .done, note: words) }
                note(words)
            case .failed(let words):
                change { $0.finish(item, of: request, device: device, .failed, note: words) }
                note(words)
            case .again(let words):
                change { $0.defer_(item, of: request, device: device, words, now: Date(), unit: pause) }
                note(words)
                continue
            case .busy:
                note("资料库正在被使用，稍后再做。")
                await rest(pause)
                continue
            case .youtube:
                note("YouTube 要求暂停，稍后再试。")
                // A try ahead of time that fails leaves the rest as it was.
                if let before = early {
                    (early, youtubeRests) = (nil, before)
                    continue
                }
                if Date().timeIntervalSince(youtubeRests) > pause * 720, youtubeRests != .distantPast { refusals = 0 }
                refusals += 1
                usedEarly = false
                // 2, 5, 15, 30 and 60 minutes, then up to four hours.
                youtubeRests = Date() + pause * [2, 5, 15, 30, 60, 120, 240][min(refusals, 7) - 1]
                continue
            }
            if case .done = outcome, next.item.video != nil { (refusals, early) = (0, nil) }
            wrote(location)
        }
    }

    private func rest(_ seconds: TimeInterval) async {
        let sleeper = Swift.Task { _ = try? await Swift.Task.sleep(for: .seconds(max(seconds, 0.001))) }
        self.sleeper = sleeper
        await withTaskCancellationHandler { await sleeper.value } onCancel: { sleeper.cancel() }
    }

    private var inHand: String? { current.map { "phone-" + $0.request } }

    /// A batch whose request came back after it was stopped, held or forgotten.
    private func settle(_ run: String, of request: String, _ board: RunBoard) {
        let task = ledger.tasks.first { $0.submit.request == request }
        if task?.isCancelled == true { board.finish(run, .stopped, note: "手机停止了这一批。") }
        else if let task, task.isHeld { board.finish(run, .paused, note: task.note) }
        else if task?.isPaused == true, task?.isOver == false { board.finish(run, .paused, note: "在这台 Mac 上暂停了。") }
        else { board.finish(run, .stopped, note: task == nil ? "手机那边的记录已经不在。" : "这台 Mac 停止了同步。") }
    }

    /// The page of tasks follows what became of a batch, also while no article of it is in hand.
    private func show() {
        guard let location, let board = board(location) else { return }
        for run in board.runs where run.origin == "手机" && run.state != .done && run.id != inHand {
            guard let task = ledger.tasks.first(where: { "phone-" + $0.submit.request == run.id }) else {
                if run.state == .running { board.finish(run.id, .stopped, note: "手机那边的记录已经不在。") }
                continue
            }
            if task.isCancelled { if run.state != .stopped { board.finish(run.id, .stopped, note: "手机停止了这一批。") } }
            else if task.isHeld { if run.state != .paused { board.finish(run.id, .paused, note: task.note) } }
            else if task.isPaused == true && !task.isOver { if run.state != .paused { board.finish(run.id, .paused, note: "在这台 Mac 上暂停了。") } }
            else if task.isOver { board.finish(run.id, .done) }
        }
    }

    private func change(_ change: (inout BatchLedger) -> Void) {
        var next = ledger
        change(&next)
        guard next != ledger else { return }
        ledger = next
        show()
        // After a restart an article that is not noted here is looked for in the library before any model is asked again.
        try? store.write(ledger, Self.file)
    }
}
