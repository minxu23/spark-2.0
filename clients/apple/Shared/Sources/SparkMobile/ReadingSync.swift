import Foundation
import Observation
import SparkCore

/// Brings what a person did on this phone to the service, and what they did elsewhere to this phone.
///
/// Every article is settled by itself: read what the service has, join both sides, then send only what is missing.
/// A side that did not change since they last agreed gives way. Where both changed, both are kept.
@MainActor @Observable public final class ReadingSync {
    /// Why something is still waiting, when it is more than a missing network.
    public private(set) var problem: String?
    public private(set) var isWorking = false

    @ObservationIgnored weak var connection: Connection?
    @ObservationIgnored private let store: ReadingStore
    @ObservationIgnored private var timers = [ShelfItem.Key: Task<Void, Never>]()
    @ObservationIgnored private var running = Set<ShelfItem.Key>()
    @ObservationIgnored private var again = Set<ShelfItem.Key>()
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var countsChanged = false
    @ObservationIgnored private var stopped = false
    /// Seconds from a change to its sending, and from a failure to the next try.
    @ObservationIgnored var pauses = (change: 1.5, place: 4.0, retry: 60.0)

    init(store: ReadingStore) { self.store = store }

    /// Whether this service and this person can sync at all.
    public var isPossible: Bool { connection.map { $0.canWrite && $0.info.continuity?.supportsPersonal == true } ?? false }
    public var isOn: Bool { !stopped && isPossible && store.syncs == true }
    /// Notes were written while Spark said that they stay on this phone, so the person decides.
    public var asks: Bool { isPossible && store.syncs == nil && store.problem == nil && store.noted > 0 }
    /// Articles with something that the service has yet to hear of.
    public var waiting: Int { store.all.values.filter(\.waits).count }

    func start() {
        store.changed = { [weak self] in self?.touched($0) }
        if isPossible, store.syncs == nil, store.problem == nil, store.noted == 0 { store.setSyncs(true) }
        Task { await drain() }
    }

    func stop() {
        stopped = true
        timers.values.forEach { $0.cancel() }
        retry?.cancel()
        (timers, retry) = ([:], nil)
    }

    public func turn(_ on: Bool) {
        store.setSyncs(on)
        problem = nil
        if on { Task { await drain() } }
    }

    private func touched(_ key: ShelfItem.Key) {
        guard isOn else { return }
        timers[key]?.cancel()
        timers[key] = Task { [weak self, pauses] in
            guard (try? await Task.sleep(for: .seconds(pauses.change))) != nil else { return }
            self?.timers[key] = nil
            await self?.settle(key)
        }
    }

    /// Everything that waits, such as after a time without a network.
    public func drain() async {
        for key in store.all.filter({ $0.value.waits }).keys.sorted(by: { $0.name < $1.name }) {
            guard isOn, !Task.isCancelled else { return }
            await settle(key)
            // Without a network the others would only wait as well.
            if retry != nil { return }
        }
    }

    /// `leaving` also files the places of the other drafts and of the PDFs.
    func settle(_ key: ShelfItem.Key, on page: ReaderPage? = nil, leaving: Bool = false) async {
        guard isOn else { return }
        guard running.insert(key).inserted else {
            again.insert(key)
            return
        }
        isWorking = true
        defer {
            running.remove(key)
            isWorking = !running.isEmpty
            if running.isEmpty, countsChanged, let connection, !connection.ended {
                countsChanged = false
                if connection.hasLists, connection.facets.value != nil { Task { await connection.facets.load() } }
            }
        }
        repeat {
            again.remove(key)
            await round(key, page, leaving: leaving)
        } while again.contains(key) && isOn && retry == nil
    }

    private func round(_ key: ShelfItem.Key, _ shown: ReaderPage?, leaving: Bool) async {
        guard let connection else { return }
        var page = shown ?? connection.pages[key]
        if page == nil {
            // Nobody looks at this one, so it does not join the open pages.
            guard let item = await connection.item(key) else { return later(after: nil) }
            page = ReaderPage(item: item, connection: connection)
        }
        guard let page else { return }
        for attempt in 0..<3 {
            if page.document == nil || attempt > 0 { await page.read() }
            guard isOn, let document = page.document else { return later(after: nil) }
            do {
                let state = try await connection.client.personal(kind: key.kind, id: key.id)
                guard isOn else { return }
                guard page.document?.rev == document.rev, await page.join(state) else { continue }
                try await send(page, document, version: state.version, leaving: leaving)
                problem = nil
                retry?.cancel()
                retry = nil
                return
            } catch ReadingProblem.refused(409, _) {
                // The article or another device moved on. Read both again.
                continue
            } catch {
                await failed(error, page, connection)
                return
            }
        }
        later(after: nil)
    }

    private func send(_ page: ReaderPage, _ document: ReaderDocument, version: Int, leaving: Bool) async throws {
        guard let connection else { return }
        let key = page.item.key
        var version = version
        let patch = page.choices(leaving: leaving)
        if !patch.isEmpty {
            page.trying(patch)
            version = try await connection.writer.patch(patch, kind: key.kind, id: key.id, rev: document.rev, version: version)
            guard !connection.ended else { return }
            if patch.read != nil || patch.starred != nil || patch.later != nil { countsChanged = true }
            page.arrived(patch, version)
        }
        guard connection.info.continuity?.supportsExactMarks == true else { return }
        var steps = await page.steps(), size = 100
        while !steps.isEmpty {
            guard isOn, page.document?.rev == document.rev else { return }
            let part = Array(steps.prefix(size)), patch = ReaderPage.patch(part)
            page.trying(part)
            do {
                version = try await connection.writer.patch(patch, kind: key.kind, id: key.id, rev: document.rev, version: version)
            } catch ReadingProblem.refused(400, _) {
                // One of them does not fit, and the service takes all or none.
                if part.count > 1 {
                    size = 1
                } else {
                    page.refuse(part)
                    steps.removeFirst()
                }
                continue
            } catch ReadingProblem.refused(413, _) {
                page.refuse(steps)
                problem = "一篇最多同步 500 条划线，多出的只留在这台设备上。"
                return
            }
            guard !connection.ended else { return }
            countsChanged = true
            page.arrived(part, version)
            steps.removeFirst(part.count)
        }
    }

    func failed(_ error: Error, _ page: ReaderPage, _ connection: Connection) async {
        guard !connection.ended, !(error is CancellationError) else { return }
        switch error as? ReadingProblem {
        case .refused(404, "not_found"): await page.failed(error, connection)
        case let reading? where reading.endsSession: await connection.session?.check(error, from: connection)
        case .unreachable, .lost, .refused(429, _): later(after: nil)
        case .refused(500..., _): later(after: nil)
        default: later(after: "有些笔记或进度还没有同步。" + MobileSession.message(error))
        }
    }

    private func later(after problem: String?) {
        guard !stopped else { return }
        if let problem { self.problem = problem }
        guard retry == nil, waiting > 0 else { return }
        retry = Task { [weak self, pauses] in
            guard (try? await Task.sleep(for: .seconds(pauses.retry))) != nil else { return }
            self?.retry = nil
            await self?.drain()
        }
    }

    /// Back in front, where the network may have returned.
    public func resume() async {
        retry?.cancel()
        retry = nil
        await drain()
    }

    /// Before the app is put away.
    public func leave() async {
        guard let connection else { return }
        for page in connection.pages.values where page.document != nil && page.isOpen { await page.leave() }
        await drain()
    }
}
