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
    @ObservationIgnored private var running = [ShelfItem.Key: Task<Outcome, Never>]()
    @ObservationIgnored private var again = Set<ShelfItem.Key>()
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var drains = 0
    /// Many articles change at once and go to the service one after the other.
    @ObservationIgnored private var isGathering = false
    @ObservationIgnored private var gathered: Task<Void, Never>?
    /// The service did not answer the last time, has no room, or failed for one article after the other.
    @ObservationIgnored private(set) var cutOff = false
    /// The service answers, but not about these. They wait for the next try, and the others go on.
    @ObservationIgnored private var tired = Set<ShelfItem.Key>()
    /// The same from earlier tries, and in which order. The one that failed last comes last, so that a few of them do not keep the others waiting for ever.
    @ObservationIgnored private(set) var troubled = [ShelfItem.Key: Int]()
    @ObservationIgnored private var failures = 0
    /// The words of another device wait until the person has finished writing in these.
    @ObservationIgnored private var postponed = Set<ShelfItem.Key>()
    /// Those that failed that way without one in between that worked.
    @ObservationIgnored private var misses = Set<ShelfItem.Key>()
    /// After so many different articles in a row nobody asks for the rest now.
    static let mostMisses = 3
    /// Gone, or refused for a reason that asking again does not change. They wait until the app comes back to the front.
    @ObservationIgnored private var skipped = Set<ShelfItem.Key>()
    @ObservationIgnored private var leaving = Set<ShelfItem.Key>()
    @ObservationIgnored private var countsChanged = false
    @ObservationIgnored private var stopped = false
    /// Seconds from a change to its sending, and from a failure to the next try.
    @ObservationIgnored var pauses = (change: 1.5, place: 4.0, retry: 60.0, watch: 30.0)

    init(store: ReadingStore) { self.store = store }

    /// What became of one article.
    struct Outcome: Sendable, Equatable {
        enum End: Sendable, Equatable {
            /// Both sides are alike.
            case done
            /// The person is writing where the words of another device would go.
            case postponed
            /// Nil when asking again right away would not help.
            case failed(ReadingProblem?)
            /// The service is out of reach or has no room, which concerns all of them.
            case down(ReadingProblem)
        }
        var end: End
        /// What the service has is here now, whether or not it took what is from here.
        var isRead = false
        static let nothing = Outcome(end: .failed(nil))
    }

    /// Whether this service and this person can sync at all.
    public var isPossible: Bool { connection.map { $0.canWrite && $0.info.continuity?.supportsPersonal == true } ?? false }
    public var isOn: Bool { !stopped && isPossible && store.syncs == true }
    /// Notes were written while Spark said that they stay on this phone, so the person decides.
    public var asks: Bool { isPossible && store.syncs == nil && store.problem == nil && (store.noted > 0 || waiting > 0) }
    /// Articles with something that the service has yet to hear of.
    public var waiting: Int { store.all.values.filter(\.waits).count }

    func start() {
        store.changed = { [weak self] in self?.touched($0) }
        if isPossible, store.syncs == nil, store.problem == nil, store.noted == 0, waiting == 0 { store.setSyncs(true) }
        Task {
            await connection?.checkOffline()
            await drain()
            if connection?.unconfirmed == true { later(after: nil) }
        }
    }

    func stop() {
        stopped = true
        timers.values.forEach { $0.cancel() }
        retry?.cancel()
        gathered?.cancel()
        (timers, retry, gathered) = ([:], nil, nil)
    }

    public func turn(_ on: Bool) {
        store.setSyncs(on)
        problem = nil
        if on { Task { await drain() } }
    }

    private func touched(_ key: ShelfItem.Key) {
        guard isOn, !isGathering else { return }
        timers[key]?.cancel()
        timers[key] = Task { [weak self, pauses] in
            guard (try? await Task.sleep(for: .seconds(pauses.change))) != nil else { return }
            self?.timers[key] = nil
            await self?.settle(key)
        }
    }

    /// Sends what `change` does to many articles one by one. Hundreds of timers would ask for all of them at the same moment.
    func gather(_ change: () -> Void) {
        isGathering = true
        change()
        isGathering = false
        guard isOn else { return }
        gathered?.cancel()
        gathered = Task { [weak self, pauses] in
            guard (try? await Task.sleep(for: .seconds(pauses.change))) != nil else { return }
            // From here on nobody stops it, because the next round would only find the same articles again.
            Task { await self?.drain() }
        }
    }

    /// Everything that waits, such as after a time without a network.
    public func drain() async { await drain(waits: false) }

    private func drain(waits: Bool) async {
        drains += 1
        defer {
            drains -= 1
            rest()
        }
        for key in store.all.filter({ $0.value.waits && !skipped.contains($0.key) }).keys.sorted(by: { comesFirst($0, $1) }) {
            guard isOn, !Task.isCancelled else { return }
            guard !tired.contains(key) else { continue }
            await settle(key, waits: waits)
            // The others would only fail as well.
            if cutOff { return }
        }
        await sendPlaces()
    }

    private func comesFirst(_ one: ShelfItem.Key, _ other: ShelfItem.Key) -> Bool { (troubled[one] ?? 0, one.name) < (troubled[other] ?? 0, other.name) }

    /// Where the person read on without a network. A device that read later wins, as it does when the article is opened.
    private func sendPlaces() async {
        let left = store.all.filter { $0.value.unsent == true && !skipped.contains($0.key) && !tired.contains($0.key) }.sorted { ($0.value.moved ?? .distantPast) > ($1.value.moved ?? .distantPast) }
        for (key, _) in left.prefix(10) {
            guard isOn, !Task.isCancelled, !cutOff, let connection else { return }
            if let page = connection.pages[key], page.isOpen {
                await page.report()
                continue
            }
            let page = ReaderPage(item: connection.listed(ShelfItem(kind: key.kind, id: key.id, title: "", rev: 0, updated: 0)), connection: connection)
            await page.read()
            if page.document != nil {
                // An edit may have left no place to speak of.
                if page.place == nil { store.change(key, shows: false) { $0.unsent = nil } }
                await page.report()
                await settle(key, on: page, leaving: true)
            } else {
                await unreadable(page, key)
            }
        }
    }

    /// `leaving` also files the places of the other drafts and of the PDFs. Whoever goes on with what the service has `waits`.
    @discardableResult func settle(_ key: ShelfItem.Key, on page: ReaderPage? = nil, leaving: Bool = false, waits: Bool = false) async -> Outcome {
        guard isOn else { return .nothing }
        if leaving { self.leaving.insert(key) }
        if let task = running[key] {
            again.insert(key)
            // The app may sleep as soon as this returns.
            return leaving || waits ? await task.value : .nothing
        }
        isWorking = true
        // A task of its own, because the one that asked ends with its screen, and what was written there still has to go.
        let task = Task {
            defer {
                running[key] = nil
                rest()
            }
            var outcome: Outcome
            repeat {
                again.remove(key)
                outcome = await round(key, page, leaving: self.leaving.remove(key) != nil)
            } while (outcome.end == .done && again.contains(key) || outcome.end == .postponed && self.leaving.contains(key)) && isOn
            return outcome
        }
        running[key] = task
        return await task.value
    }

    /// The person has finished writing in this one.
    func wrote(_ key: ShelfItem.Key) {
        if postponed.remove(key) != nil { Task { await settle(key) } }
    }

    /// Shows what another device changes in an article while it stays on the screen. Ends with the task that called it.
    public func watch(_ page: ReaderPage) async {
        while (try? await Task.sleep(for: .seconds(pauses.watch))) != nil { await glance(page) }
    }

    /// Reads only the notes and choices. A new text would move the lines under the reader, so it waits until the article is opened again.
    func glance(_ page: ReaderPage) async {
        let key = page.item.key
        // Words on the way go through `settle`, which reads the other side as well. Nobody wants a text to change under the cursor.
        guard isOn, !skipped.contains(key), !page.isWriting, timers[key] == nil, running[key] == nil,
              let connection, let document = page.document, page.offlineSince == nil else { return }
        let version = page.record.version, restored = page.record.restored, erasures = store.erasures
        do {
            let state = try await connection.client.personal(kind: key.kind, id: key.id)
            // `settle` may have come and gone meanwhile. Then this answer is older than what is known, and would bring back what the person changed.
            guard page.record.version == version, page.record.restored == restored, store.erasures == erasures, state.version != version || state.restored != restored,
                  isOn, !Task.isCancelled, !page.isWriting, timers[key] == nil, running[key] == nil,
                  page.document?.rev == document.rev, state.rev ?? document.rev == document.rev, await page.join(state) else { return }
            if page.record.waits { await settle(key, on: page) }
        } catch {
            guard !Task.isCancelled else { return }
            switch error as? ReadingProblem {
            // Nothing waits, so the next look is early enough.
            case .unreachable, .lost, .refused(429, _), .refused(500..., _): return
            default: await failed(error, page, connection)
            }
        }
    }

    /// Counts again once nothing is under way, and not after each of many articles.
    private func rest() {
        isWorking = !running.isEmpty || drains > 0
        guard !isWorking, countsChanged, let connection, !connection.ended else { return }
        countsChanged = false
        if connection.hasLists, connection.facets.value != nil { Task { await connection.facets.load() } }
    }

    private func round(_ key: ShelfItem.Key, _ shown: ReaderPage?, leaving: Bool) async -> Outcome {
        guard let connection else { return .nothing }
        var isRead = false
        var page = shown ?? connection.pages[key]
        if page == nil {
            // Nobody looks at this one, so it does not join the open pages.
            page = ReaderPage(item: connection.listed(ShelfItem(kind: key.kind, id: key.id, title: "", rev: 0, updated: 0)), connection: connection)
        }
        guard let page else { return .nothing }
        for attempt in 0..<3 {
            if page.document == nil || attempt > 0 { await page.read() }
            guard isOn else { return .nothing }
            guard let document = page.document else {
                return Outcome(end: await unreadable(page, key))
            }
            do {
                let state = try await connection.client.personal(kind: key.kind, id: key.id)
                guard isOn else { return .nothing }
                // The places of the marks belong to the present text, not to the one that is open here.
                guard page.document?.rev == document.rev, state.rev ?? document.rev == document.rev, !page.isBusy(with: state) || leaving else {
                    guard page.document?.rev == document.rev, state.rev ?? document.rev == document.rev else { continue }
                    postponed.insert(key)
                    return Outcome(end: .postponed)
                }
                guard await page.join(state) else { continue }
                isRead = true
                if skipped.subtracting([key]).isEmpty { problem = nil }
                try await send(page, document, version: state.version, leaving: leaving)
                (cutOff, misses) = (false, [])
                skipped.remove(key)
                tired.remove(key)
                troubled[key] = nil
                if !connection.unconfirmed, !store.all.contains(where: { $0.value.isPending && ($0.key != key || $0.value.unsent == true) }) {
                    retry?.cancel()
                    retry = nil
                }
                return Outcome(end: .done, isRead: true)
            } catch ReadingProblem.refused(409, _) {
                // The article or another device moved on. Read both again.
                continue
            } catch {
                return Outcome(end: await failed(error, page, connection), isRead: isRead)
            }
        }
        later(after: nil)
        return Outcome(end: .failed(nil), isRead: isRead)
    }

    @discardableResult private func unreadable(_ page: ReaderPage, _ key: ShelfItem.Key) async -> Outcome.End {
        switch page.failure {
        case let failure? where Self.passes(failure): return await missed(key, failure)
        // Somebody else is reading it right now.
        case nil: later(after: nil)
        default: skipped.insert(key)
        }
        return .failed(nil)
    }

    /// Whether another try of this article makes sense without a person doing something.
    func isWorthTrying(_ key: ShelfItem.Key) -> Bool { !skipped.contains(key) }

    /// Whether the same may work later.
    private static func passes(_ problem: ReadingProblem) -> Bool {
        switch problem {
        case .unreachable, .lost, .refused(429, _), .refused(500..., _): true
        default: false
        }
    }

    /// Finds out whether the service fails for this article alone.
    private func missed(_ key: ShelfItem.Key, _ problem: ReadingProblem) async -> Outcome.End {
        let isAlone = switch problem {
        // A full disk fails for all of them.
        case .unreachable, .refused(429, _), .refused(507, _): false
        default: (try? await connection?.client.status()) != nil
        }
        guard !stopped else { return .failed(nil) }
        if isAlone {
            misses.insert(key)
            tired.insert(key)
            failures += 1
            troubled[key] = failures
        }
        cutOff = !isAlone || misses.count >= Self.mostMisses
        later(after: nil)
        return isAlone ? .failed(problem) : .down(problem)
    }

    private func send(_ page: ReaderPage, _ document: ReaderDocument, version: Int, leaving: Bool) async throws {
        guard let connection else { return }
        let key = page.item.key, erasures = store.erasures
        var version = version
        let patch = page.choices(leaving: leaving)
        if !patch.isEmpty {
            page.trying(patch)
            version = try await connection.writer.patch(patch, kind: key.kind, id: key.id, rev: document.rev, version: version)
            guard !connection.ended, store.erasures == erasures else { return }
            if patch.read != nil || patch.starred != nil || patch.later != nil { countsChanged = true }
            page.arrived(patch, version)
        }
        guard connection.info.continuity?.supportsExactMarks == true else { return }
        var steps = await page.steps(), size = 100
        guard store.erasures == erasures else { return }
        while !steps.isEmpty {
            guard isOn, page.document?.rev == document.rev else { return }
            // Taken away since these were prepared, and never sent.
            let left = Set(page.record.highlights.map(\.id))
            steps.removeAll { if case .mark(let id, _, _) = $0 { !left.contains(id) } else { false } }
            guard !steps.isEmpty else { break }
            // What was taken away goes first and by itself, because it makes room for the rest.
            let isRemoval = steps[0].isRemoval
            let part = Array(steps.prefix(size).prefix { $0.isRemoval == isRemoval }), patch = ReaderPage.patch(part)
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
            } catch ReadingProblem.refused(413, let reason) where reason != "storage_limit" {
                // A full account is no fault of these marks. They stay pending, and `failed` says why.
                guard part.count == 1 else {
                    size = max(1, part.count / 2)
                    continue
                }
                page.refuse(part)
                steps.removeFirst()
                // No other new one fits either. Words for those that are there may.
                if case .mark = part[0] {
                    page.refuse(steps.filter { if case .mark = $0 { true } else { false } })
                    steps.removeAll { if case .mark = $0 { true } else { false } }
                }
                problem = "一篇最多同步 500 条划线，多出的只留在这台设备上。"
                continue
            }
            guard !connection.ended, store.erasures == erasures else { return }
            countsChanged = true
            page.arrived(part, version)
            steps.removeFirst(part.count)
        }
    }

    @discardableResult func failed(_ error: Error, _ page: ReaderPage, _ connection: Connection) async -> Outcome.End {
        guard !connection.ended, !(error is CancellationError) else { return .failed(nil) }
        switch error as? ReadingProblem {
        case .refused(404, "not_found"):
            skipped.insert(page.item.key)
            await page.failed(error, connection)
        case let reading? where reading.endsSession: await connection.session?.check(error, from: connection)
        case let reading? where Self.passes(reading): return await missed(page.item.key, reading)
        default:
            skipped.insert(page.item.key)
            later(after: "有些笔记或进度还没有同步。" + MobileSession.message(error))
        }
        return .failed(nil)
    }

    private func later(after problem: String?) {
        guard !stopped else { return }
        if let problem { self.problem = problem }
        guard retry == nil, connection?.unconfirmed == true || store.all.contains(where: { $0.value.isPending && !skipped.contains($0.key) }) else { return }
        retry = Task { [weak self, pauses] in
            guard (try? await Task.sleep(for: .seconds(pauses.retry))) != nil else { return }
            self?.retry = nil
            self?.tryAgain()
            if let connection = self?.connection, connection.unconfirmed {
                await connection.session?.recheck()
                // A confirmed connection has gone on with the rest already.
                if connection.unconfirmed { self?.later(after: nil) }
                return
            }
            await self?.connection?.checkOffline()
            await self?.drain()
        }
    }

    /// What failed before says nothing about now.
    func tryAgain() { (cutOff, misses, tired) = (false, [], []) }

    /// Back in front, where the network may have returned.
    public func resume() async {
        retry?.cancel()
        (retry, skipped) = (nil, [])
        tryAgain()
        await connection?.checkOffline()
        await drain()
    }

    /// Before the app is put away.
    public func leave() async {
        guard let connection else { return }
        for page in connection.pages.values where page.document != nil && page.isOpen { await page.leave() }
        await drain(waits: true)
    }
}
