import Foundation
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
        /// The model is no longer the one that was confirmed. The rest waits for the device.
        var isHeld = false

        var progress: BatchTask.Progress {
            let values = states.values
            return .init(request: submit.request, waiting: values.count { $0 == .waiting }, done: values.count { $0 == .done },
                         failed: values.count { $0 == .failed }, note: note, isHeld: isHeld)
        }
    }

    enum Problem: Error, Equatable { case invalid, changed, otherLibrary, full }

    var tasks = [Task]()

    mutating func accept(_ submit: BatchTask.Submit, from device: String, library: String) throws -> BatchTask.Progress {
        guard submit.isValid else { throw Problem.invalid }
        if let known = tasks.first(where: { $0.device == device && $0.submit.request == submit.request }) {
            guard known.submit == submit else { throw Problem.changed }
            return known.progress
        }
        guard submit.conditions.library == library else { throw Problem.otherLibrary }
        while tasks.count >= 100, let old = tasks.firstIndex(where: { $0.progress.isOver }) { tasks.remove(at: old) }
        guard tasks.count < 100 else { throw Problem.full }
        let task = Task(device: device, submit: submit, states: Dictionary(uniqueKeysWithValues: submit.items.map { ($0.id, .waiting) }))
        tasks.append(task)
        return task.progress
    }

    func progress(_ requests: [String], of device: String) -> [BatchTask.Progress] {
        tasks.filter { $0.device == device && requests.contains($0.submit.request) }.map(\.progress)
    }

    /// The next article that is to be done for this library, oldest batch first.
    func next(library: String) -> (device: String, submit: BatchTask.Submit, item: BatchTask.Item)? {
        for task in tasks where !task.isHeld && task.submit.conditions.library == library {
            if let item = task.submit.items.first(where: { task.states[$0.id] == .waiting }) { return (task.device, task.submit, item) }
        }
        return nil
    }

    mutating func finish(_ item: String, of request: String, device: String, _ state: State, note: String? = nil) {
        guard let index = tasks.firstIndex(where: { $0.device == device && $0.submit.request == request }) else { return }
        tasks[index].states[item] = state
        if let note, tasks[index].note == nil { tasks[index].note = note }
    }

    mutating func hold(_ request: String, device: String, _ note: String) {
        guard let index = tasks.firstIndex(where: { $0.device == device && $0.submit.request == request }) else { return }
        (tasks[index].isHeld, tasks[index].note) = (true, note)
    }

    /// A device that was removed has nothing done for it any more.
    mutating func keep(devices: Set<String>) { tasks.removeAll { !devices.contains($0.device) } }
}

/// Carries the ledger out, one article after the other.
@MainActor final class PersonalBatches {
    enum Outcome: Equatable {
        case done
        case failed(String)
        /// Something else is writing, or the source asks for a pause. The same article is tried again.
        case later(String)
    }

    typealias Conditions = @MainActor (LibraryLocation) -> BatchTask.Conditions
    typealias Perform = @MainActor (BatchTask.Item, BatchTask.Action, LibraryLocation) async -> Outcome

    private static let file = "batches.json"
    private let store: PersonalStore
    private let conditions: Conditions
    private let perform: Perform
    private let wrote: @MainActor (LibraryLocation) -> Void
    private let pause: Duration
    private(set) var ledger: BatchLedger
    private var running: Swift.Task<Void, Never>?
    private var location: LibraryLocation?

    init(_ store: PersonalStore, conditions: @escaping Conditions, perform: @escaping Perform,
         wrote: @escaping @MainActor (LibraryLocation) -> Void = { _ in }, pause: Duration = .seconds(60)) throws {
        self.store = store
        (self.conditions, self.perform, self.wrote, self.pause) = (conditions, perform, wrote, pause)
        ledger = try store.read(BatchLedger.self, Self.file) ?? BatchLedger()
    }

    func now(_ location: LibraryLocation) -> BatchTask.Conditions { conditions(location) }

    func submit(_ submit: BatchTask.Submit, from device: String, to location: LibraryLocation) throws -> BatchTask.Progress {
        var next = ledger
        // A batch that arrives again is answered, whatever has changed since.
        let isKnown = next.tasks.contains { $0.device == device && $0.submit.request == submit.request }
        if !isKnown, submit.conditions != conditions(location) { throw BatchLedger.Problem.changed }
        let progress = try next.accept(submit, from: device, library: conditions(location).library)
        // Written before the answer. What could not be written was not taken.
        try store.write(next, Self.file)
        ledger = next
        start(location)
        return progress
    }

    func progress(_ requests: [String], of device: String) -> [BatchTask.Progress] { ledger.progress(requests, of: device) }

    func keep(devices: Set<String>) { change { $0.keep(devices: devices) } }

    func start(_ location: LibraryLocation) {
        guard running == nil || self.location != location else { return }
        running?.cancel()
        self.location = location
        running = Swift.Task { [weak self] in
            await self?.run(location)
            if !Swift.Task.isCancelled { self?.running = nil }
        }
    }

    func stop() {
        running?.cancel()
        running = nil
    }

    func settled() async { await running?.value }

    private func run(_ location: LibraryLocation) async {
        while !Swift.Task.isCancelled, let next = ledger.next(library: conditions(location).library) {
            if next.submit.action == .process, conditions(location) != next.submit.conditions {
                change { $0.hold(next.submit.request, device: next.device, "Mac 上的整理模型变了，请在手机上重新确认。") }
                continue
            }
            let outcome = await perform(next.item, next.submit.action, location)
            // One that was cut short is not a result.
            guard !Swift.Task.isCancelled else { return }
            switch outcome {
            case .done: change { $0.finish(next.item.id, of: next.submit.request, device: next.device, .done) }
            case .failed(let note): change { $0.finish(next.item.id, of: next.submit.request, device: next.device, .failed, note: note) }
            case .later:
                guard (try? await Swift.Task.sleep(for: pause)) != nil else { return }
                continue
            }
            wrote(location)
        }
    }

    private func change(_ change: (inout BatchLedger) -> Void) {
        change(&ledger)
        // After a restart an article that is not noted here is looked for in the library before any model is asked again.
        try? store.write(ledger, Self.file)
    }
}
