import Foundation
import Observation
import SparkCore

/// Keeps the library of this phone and the person's own articles on the service alike.
///
/// Every article remembers what both sides had when they last agreed. A side that did not change since gives way.
/// Where both changed, both texts are kept. Nothing leaves this phone before the person agreed once for this account.
@MainActor @Observable public final class LibrarySync {
    /// What both sides had in common.
    struct Pair: Codable, Sendable, Equatable {
        let remote: String
        /// The revisions on the service and on this phone.
        var rev, local: Int
        /// The title and the text, and the attachments, that both had.
        var digest, fileDigest: String
        var title: String
        var archived = false
        /// Other people can read it on the service. Changing it there would end that.
        var shared = false
        /// Deleted here for good. It comes back only if it changes on the service.
        var gone = false
        /// The service was set back to a backup since, so its number no longer says which text it has.
        var unsure = false
        var state: Personal?
        /// What the list of the service said about the reading state.
        var listed: Listed?
        /// The notes there were read since this phone sent any, for a service whose list does not tell when they change.
        var asked: Bool?
        /// Its tags were read. An earlier Spark knew nothing of them.
        var tagged: Bool?
        /// Of a page that the service wrote about a programme, a meeting or a theme.
        var summary: About?
        /// The service put it away, and this phone keeps it because the person has put something into it.
        var kept: String?

        mutating func forgetNotes() { (state, listed, asked, tagged) = (nil, nil, nil, nil) }
    }

    struct About: Codable, Sendable, Equatable {
        let kind, category, source: String

        /// The service names the summary of a programme by the programme, and that of a meeting by the meeting.
        /// What the service itself says of a document, which it also does of one in its trash.
        init(_ digest: DocumentContent.Digest) { (kind, category, source) = (digest.kind, digest.category, digest.source) }

        init?(_ row: ShelfItem) {
            guard row.overview == true else { return nil }
            (category, source) = (row.category ?? "", row.source ?? "")
            kind = row.title == source ? "show" : row.title == "大会总结：" + source ? "meeting" : "topic"
        }
    }

    /// What a person did with an article, in a form that both sides can be compared in.
    struct Personal: Codable, Sendable, Equatable {
        var read = false, starred = false, later = false
        var reflection = ""
        /// The notes of the highlights, by their names.
        var notes = [String: String]()
        var moved: Date?
        /// Sorted. Nil when there are none, as in the files of earlier versions.
        var tags: [String]?
    }

    struct Listed: Codable, Sendable, Equatable {
        var read = false, starred = false, later = false, notes = 0
    }

    private struct Contents: Codable {
        var version = 1
        let identity: ReadingStore.Identity
        var on: Bool?
        var pairs = [String: Pair]()
        /// Reports may quote other people, so they stay on the service.
        var reports = Set<String>()
        var last: Date?
        /// Changes when the service was set back to a backup. Empty when that never happened.
        var restored: String?
        /// The service that all this was agreed with, as in `ReadingStore`.
        var place: String?
        /// The last erasure of the notes in the library and of those of the service on this phone.
        var erasures: [String]?
    }

    private struct Outgoing: Codable {
        let remote, digest, fileDigest, title: String
        let local: Int
        /// It arrived, and only the record of it is not written yet. That stays out of the file: after a sudden end the record is missing.
        var isKnown = false

        private enum CodingKeys: CodingKey { case remote, digest, fileDigest, title, local }
    }

    /// An article that waits for the person.
    public struct Held: Sendable, Equatable, Identifiable {
        public enum Reason: Sendable, Equatable {
            /// The service would stop sharing it.
            case shared
            /// It was deleted here, and would leave the service and everyone who reads it there.
            case sharedAndDeleted
            case refused(String)
            /// Both sides wrote a note, and together they are longer than one note may be.
            case notes
        }

        public let id, title: String
        public let reason: Reason
        /// The revision here, or for a shared one the revision on the service that the person sees.
        let rev: Int
    }

    public private(set) var isOn = false
    public private(set) var isWorking = false
    public private(set) var problem: String?
    public private(set) var held = [Held]()
    /// How many articles of this round are done, while there is more than a handful.
    public private(set) var progress: (done: Int, all: Int)?
    public private(set) var last: Date?
    private var isAnswered = false

    /// The latest articles of the service that come to this phone.
    public static let limit = 1000
    /// The most pages of the list that are read for them, which also has what other people wrote and reports.
    private static let pages = 500

    @ObservationIgnored weak var connection: Connection?
    @ObservationIgnored private let library: LocalLibrary
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var contents: Contents
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var unsaved = 0
    /// Texts on their way to the service. After a lost reply, or when Spark was ended, they tell that a text there came from here.
    @ObservationIgnored private var outgoing = [String: Outgoing]()
    @ObservationIgnored private var again = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// The person agreed to end the sharing of these, as it was at that revision of the service.
    @ObservationIgnored private var allowed = [String: Int]()
    /// What waits after reading from the service, after sending and after joining the notes.
    @ObservationIgnored private var unread = [Held]()
    @ObservationIgnored private var unsent = [Held]()
    @ObservationIgnored private var unjoined = [Held]()
    /// The account or the service has no room left. Nothing more is stored there in this round.
    @ObservationIgnored private var full: ReadingProblem?
    /// The service answers, but fails for these, in this order. The one that failed last comes last in the next round, so that a few of them
    /// do not keep the others waiting for ever.
    @ObservationIgnored private var troubled = [String: Int]()
    @ObservationIgnored private var failures = 0
    /// The service failed for some articles of this round.
    @ObservationIgnored private var isFlawed = false
    /// How many failed that way in this step without one in between that worked.
    @ObservationIgnored private var misses = 0
    /// Summaries that the service replaced and whose successor is not on this phone yet.
    @ObservationIgnored private var waiting = Set<String>()
    /// The person's own list of the service, read anew once for the removals in hand.
    @ObservationIgnored private var listedAnew: [ShelfItem]?
    /// What the person reads until that one.
    @ObservationIgnored private var delay: String?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Somebody asked for the list while a round was running.
    @ObservationIgnored private var wantsWhole = false
    /// The list of the service has to be read again, whatever is sent before.
    @ObservationIgnored private var owesWhole = false
    /// The person was writing in one of these, so their notes were not joined.
    @ObservationIgnored private var written = Set<String>()
    /// Articles of this round that were only read to find out whether they have notes.
    @ObservationIgnored private var questions = 0
    private static let mostQuestions = 50
    /// Rounds that the service ended with an error, one after the other.
    @ObservationIgnored private var faults = 0
    /// One article did not get through, although the service answers. Each round in a row with such a one, or a flawed one, waits longer for the next.
    @ObservationIgnored private var isSlow = false
    @ObservationIgnored private var slow = 0
    /// These wait for the next round.
    @ObservationIgnored private var tired = Set<String>()
    @ObservationIgnored private var rows = [String: ShelfItem]()
    /// The service that is connected now, and whether this phone was connected with it before this version of Spark.
    @ObservationIgnored private let present: (place: String, isKnown: Bool)
    /// Seconds from a change to its sending, the least time between two full comparisons, and the wait for a service that does not answer.
    @ObservationIgnored var pauses = (change: 5.0, whole: 60.0, retry: 60.0)

    init(library: LocalLibrary, connection: Connection) {
        (self.library, self.connection) = (library, connection)
        file = library.root.appending(path: "Sync").appending(path: connection.identity.file)
        contents = Contents(identity: connection.identity)
        present = (connection.route.place, connection.isKnown)
        load()
    }

    /// Whether this service can do it for this person.
    public var isPossible: Bool { connection.map { $0.canWrite && $0.hasLists && $0.info.library?.labels == true } ?? false }
    /// Asked once for each account.
    public var asks: Bool { isPossible && loaded && !isAnswered }

    // MARK: What is remembered

    /// Never writes over a file it could not read: the phone may still be locked, or a newer Spark wrote it.
    @discardableResult private func load() -> Bool {
        guard !loaded else { return true }
        do {
            let known = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
            guard known.version == 1, known.identity == contents.identity else { return false }
            contents = known
        } catch CocoaError.fileReadNoSuchFile {
        } catch { return false }
        if contents.place != present.place {
            // Another service that calls itself the same gets nothing without a new question, and cannot take anything away.
            if contents.place != nil || !present.isKnown {
                (contents.on, contents.last, contents.restored) = (contents.on == false ? false : nil, nil, nil)
                forgetAgreement()
            }
            contents.place = present.place
            if !contents.pairs.isEmpty || contents.on != nil {
                do { try JSONEncoder().encode(contents).write(to: file, options: LocalLibrary.options) } catch { return false }
            }
        }
        outgoing = (try? JSONDecoder().decode([String: Outgoing].self, from: Data(contentsOf: way))) ?? [:]
        if let kept = try? JSONDecoder().decode(Download.self, from: Data(contentsOf: queue)) {
            if kept.place == present.place { download = kept } else { try? FileManager.default.removeItem(at: queue) }
        }
        (loaded, isOn, isAnswered, last) = (true, contents.on == true, contents.on != nil, contents.last)
        return true
    }

    private func note(_ id: String, _ change: (inout Pair) -> Void) {
        guard var pair = contents.pairs[id] else { return }
        change(&pair)
        contents.pairs[id] = pair
    }

    private var way: URL { file.appendingPathExtension("sending") }

    /// Written down before it goes, in a small file of its own.
    private func sending(_ id: String, _ remote: String, _ whole: LocalLibrary.Whole, _ rev: Int) throws {
        outgoing[id] = Outgoing(remote: remote, digest: whole.digest, fileDigest: whole.fileDigest, title: whole.title, local: rev)
        do {
            try FileManager.default.createDirectory(at: way.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(outgoing).write(to: way, options: LocalLibrary.options)
        } catch { throw LocalLibrary.Problem.disk }
    }

    /// What was not written is found again by comparing the texts, so not every article needs a writing.
    private func save(always: Bool = false) throws {
        unsaved += 1
        guard always || unsaved >= 20 else { return }
        // Notes that this file knows and their own file does not would count as taken away.
        for store in [connection?.session?.local?.store, connection?.store].compactMap({ $0 }) {
            store.flush()
            guard store.problem == nil else { throw LocalLibrary.Problem.disk }
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(contents).write(to: file, options: LocalLibrary.options)
        } catch { throw LocalLibrary.Problem.disk }
        unsaved = 0
        if outgoing.values.contains(where: \.isKnown) {
            outgoing = outgoing.filter { !$0.value.isKnown }
            if outgoing.isEmpty { try? FileManager.default.removeItem(at: way) } else { try? JSONEncoder().encode(outgoing).write(to: way, options: LocalLibrary.options) }
        }
    }

    // MARK: When

    public func turn(_ on: Bool) {
        guard load() else { return problem = "同步记录暂时读不出来。解锁手机后再试。" }
        contents.on = on
        (isOn, isAnswered, problem) = (on, true, nil)
        do { try save(always: true) } catch {
            problem = MobileSession.message(error)
            // The notes could not be written, so nothing that was compared since goes into the file. The answer of the person does.
            do {
                var stored = (try? JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))) ?? Contents(identity: contents.identity)
                (stored.on, stored.place) = (on, contents.place)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(stored).write(to: file, options: LocalLibrary.options)
            } catch {
                problem = on ? MobileSession.message(LocalLibrary.Problem.disk) : "已经停止同步，但这个选择没有存进这台设备，下次打开 Spark 可能又会同步。请先腾出空间，再关一次。"
            }
        }
        if on { Task { await run(whole: true) } } else { stopWaiting(); (unread, unsent, unjoined, held) = ([], [], [], []) }
    }

    /// Back in front, or newly connected.
    public func resume() async {
        load()
        (triesDone, downloadProblem) = (0, nil)
        pump()
        guard isOn, last.map({ Date().timeIntervalSince($0) > pauses.whole }) ?? true else { return soon() }
        await run(whole: true)
    }

    /// Something changed on this phone.
    func soon() {
        guard isOn, !stopped else { return }
        timer?.cancel()
        timer = Task { [weak self, pauses] in
            guard (try? await Task.sleep(for: .seconds(pauses.change))) != nil else { return }
            // Once it began it goes on, although the next change starts another wait.
            Task { await self?.run(whole: false) }
        }
    }

    /// The person has finished writing in this article.
    func wrote(_ item: ShelfItem) {
        if written.remove(item.id) != nil { soon() }
    }

    func stop() {
        stopped = true
        stopWaiting()
        nextTry?.cancel()
        try? keepDownload()
        if unsaved > 0 { try? save(always: true) }
    }

    /// The notes of one side were erased. That is no wish to erase them on the other one.
    func forgetStates() {
        guard load() else { return }
        for id in contents.pairs.keys { note(id) { $0.forgetNotes() } }
        try? save(always: true)
    }

    /// Ends the sharing of this article on the service, so that the text of this phone can go there.
    public func allow(_ shared: Held) async {
        allowed[shared.id] = shared.rev
        await run(whole: false)
    }

    private func mayEnd(_ id: String, _ pair: Pair) -> Bool { !pair.shared || allowed[id] == pair.rev }

    /// What the lists need to know of an article that both sides have.
    struct Link: Sendable {
        let remote: String
        /// The revisions there and here when both last agreed.
        let rev, own: Int
        /// Changes find their way by themselves.
        let settles: Bool
    }

    /// By the names of this phone.
    func links() -> [String: Link] {
        let held = Set(held.map(\.id))
        // After a restore of the service its numbers say nothing about the text.
        return contents.pairs.reduce(into: [:]) { $0[$1.key] = Link(remote: $1.value.remote, rev: $1.value.unsure ? .max : $1.value.rev, own: $1.value.local, settles: isOn && !held.contains($1.key)) }
    }

    /// Older articles that the person opened. They come to this phone too, although they are not among the latest.
    @ObservationIgnored private var wished = [String: ShelfItem]()

    func want(_ row: ShelfItem) {
        guard isPossible, isOn, !stopped, !contents.reports.contains(row.id), !contents.pairs.values.contains(where: { $0.remote == row.id }) else { return }
        wished[row.id] = row
        Task { await run(whole: false) }
    }

    private func takeWished() async throws {
        let now = wished
        guard let client = connection?.client else { return }
        var changed = false
        misses = 0
        for (remote, row) in now {
            rows[remote] = row
            wished[remote] = nil
            do { changed = try await take(remote) || changed } catch ReadingProblem.refused(let status, _) where [400, 403, 404, 409].contains(status) {
                _ = try await client.status()
            } catch let error where Self.isAboutOne(error) {
                _ = try await client.status()
            } catch {
                // It waits with the rest until the service answers again.
                wished[remote] = row
                if try await endsStep(after: error, of: remote) { break }
            }
            try check()
        }
        if changed { await connection?.session?.local?.refreshLists() }
    }

    private func check() throws {
        guard isOn || isTaking, !stopped, let connection, !connection.ended, !connection.unconfirmed else { throw CancellationError() }
    }

    private func stopWaiting() {
        timer?.cancel()
        retry?.cancel()
        retry = nil
    }

    public func run(whole: Bool) async { await run(whole: whole, isRetry: false) }

    private func run(whole: Bool, isRetry: Bool) async {
        guard isPossible, isOn, !stopped, connection?.unconfirmed == false else { return }
        // Remembered until the list was read, whatever ends this round.
        if whole { owesWhole = true }
        guard !isWorking, !isTaking else {
            (again, wantsWhole) = (true, wantsWhole || whole)
            return
        }
        isWorking = true
        defer {
            (isWorking, progress) = (false, nil)
            pump()
        }
        var whole = whole || last == nil
        (full, isSlow, isFlawed, tired, questions) = (isRetry && full?.isFullDisk == true ? full : nil, false, false, [], 0)
        var isFetched = false
        // What still moves after that many passes waits for the next round.
        var passes = 5
        repeat {
            (again, wantsWhole) = (false, false)
            passes -= 1
            do {
                if try await noticeRestore() { whole = true }
                if whole {
                    owesWhole = true
                    try await fetch()
                    isFetched = true
                }
                try await takeWished()
                try await send()
                try await joinStates()
                // The first articles are here, so from now on a restore shows.
                if contents.restored == nil { _ = try await noticeRestore() }
                showHeld()
                if whole { (contents.last, last) = (Date(), Date()) }
                try save(always: true)
                if !again || passes == 0 {
                    if isSlow || isFlawed {
                        slow += 1
                        delay = isFlawed ? "服务处理有些文章时出错，别的已经同步，过一会儿再试这些。" : "网络太慢，有文章没有传完，过一会儿再试。"
                    } else if isFetched || !owesWhole { (slow, faults, owesWhole, delay) = (0, 0, false, nil) }
                    // A round that only sends says nothing about what did not arrive here, and does not end the wait for that.
                    if slow > 0 || owesWhole {
                        waitForService(times: min(60, 1 << min(slow, 6)), isNew: isFetched)
                    } else {
                        retry?.cancel()
                        retry = nil
                        if questions >= Self.mostQuestions { waitForService(times: 1, isNew: true) }
                    }
                }
                problem = full.map(MobileSession.message) ?? delay
            } catch {
                showHeld()
                if unsaved > 0 { try? save(always: true) }
                await connection?.session?.local?.refreshLists()
                guard !(error is CancellationError), let connection, !connection.ended else { return }
                switch error as? ReadingProblem {
                case .unreachable, .lost:
                    problem = "连不上服务，连上后接着同步。"
                    waitForService(times: 1, isNew: true)
                case .refused(429, _), .refused(500..., _):
                    problem = MobileSession.message(error)
                    // A full disk does not get better by sending pictures again and again. The next change tries it anyway.
                    if (error as? ReadingProblem)?.isFullDisk == true { full = error as? ReadingProblem; break }
                    waitForService(times: min(60, 1 << min(faults, 6)), isNew: true)
                    faults += 1
                default: problem = MobileSession.message(error)
                }
                await connection.session?.check(error, from: connection)
                return
            }
            // Who asked for the list meanwhile gets it, unless this round has read it.
            whole = wantsWhole && !isFetched
        } while again && passes > 0 && isOn && !stopped
    }

    /// Skips an article that did not get through. True after three in a row for which the service failed: then nobody asks for the rest of
    /// this step now, and what comes next in the round still has its chance.
    private func endsStep(after error: Error, of remote: String) async throws -> Bool {
        guard let problem = error as? ReadingProblem else { throw error }
        switch problem {
        case .lost: isSlow = true
        case .refused(409, _): isFlawed = true
        case .refused(500..., _) where !problem.isFullDisk:
            isFlawed = true
            failures += 1
            troubled[remote] = failures
            misses += 1
        default: throw problem
        }
        // It answers nothing at all when more than this article is wrong.
        _ = try await connection?.client.status()
        try check()
        return misses >= ReadingSync.mostMisses
    }

    private func worked(_ remote: String) { (misses, troubled[remote]) = (0, nil) }

    private func inOrder<T>(_ all: [T], _ remote: (T) -> String) -> [T] {
        all.filter { troubled[remote($0)] == nil } + all.filter { troubled[remote($0)] != nil }.sorted { troubled[remote($0)]! < troubled[remote($1)]! }
    }

    /// A change of the person starts a round of its own and leaves this wait alone. `isNew` starts it from the beginning.
    private func waitForService(times: Int, isNew: Bool) {
        guard !stopped, isNew || retry == nil else { return }
        retry?.cancel()
        retry = Task { [weak self, pauses] in
            guard (try? await Task.sleep(for: .seconds(pauses.retry * Double(times)))) != nil else { return }
            self?.retry = nil
            Task { await self?.run(whole: self?.owesWhole == true, isRetry: true) }
        }
    }

    private func showHeld() {
        var seen = Set<String>()
        let all = (unread + unsent + unjoined).filter { seen.insert($0.id).inserted }
        if held != all { held = all }
    }

    /// After a restore the same number may stand for another text, and notes that are missing were not taken away.
    private func noticeRestore() async throws -> Bool {
        misses = 0
        guard let connection, connection.info.continuity?.personal == true, !contents.pairs.isEmpty else { return false }
        let client = connection.client, versions = try await client.versions(contents.pairs.values.map(\.remote))
        try check()
        // Numbers only grow, except when an older copy takes the place of the service.
        let isOlder = contents.pairs.values.contains { pair in !pair.unsure && versions[pair.remote].map { $0 < pair.rev } == true }
        var now: String?, failure: ReadingProblem?
        // Any article tells it. While none does, the numbers may stand for other texts, and nothing is sent.
        for id in inOrder(versions.keys.sorted(), { $0 }).prefix(20) {
            do { now = try await client.personal(kind: .doc, id: id).restored ?? ""; break } catch ReadingProblem.refused(404, _) {} catch {
                failure = error as? ReadingProblem
                if try await endsStep(after: error, of: id) { break }
            }
        }
        if now == nil, !isOlder, let failure { throw failure }
        try check()
        let known = contents.restored
        if let now { contents.restored = now }
        guard isOlder || known != nil && now != nil && known != now else { return false }
        forgetAgreement()
        try save(always: true)
        return true
    }

    /// An article here is live, and the service has it in the trash with an older number: it lay there when the backup was made, and was taken out later.
    private func takeOut(_ id: String, _ rev: Int) async throws -> Bool {
        try check()
        guard let pair = contents.pairs[id], !pair.archived, rev < pair.rev else { return false }
        // What went into the trash here, or was deleted, has nothing to come back for.
        guard let entry = try await library.entry(id), !entry.archived else { return false }
        try check()
        if !pair.unsure { forgetAgreement() }
        try await connection?.writer.setArchived(false, id: pair.remote, rev: rev)
        try check()
        note(id) { $0.rev = rev + 1 }
        again = true
        return true
    }

    /// The service has nothing of this article any more. The text of this phone goes there again, also when it was refused before.
    private func drop(_ id: String) {
        contents.pairs[id] = nil
        unsent.removeAll { $0.id == id }
    }

    private func forgetAgreement() { for id in contents.pairs.keys { note(id) { $0.forgetNotes(); $0.unsure = true } } }

    // MARK: From the service

    private func fetch() async throws {
        guard let connection else { return }
        unread = []
        let client = connection.client, member = connection.info.member, asked = Date()
        var found = [ShelfItem](), after = "", cursors = Set<String>()
        // A list that never ends, such as one that changes while it is read, must not keep the round going.
        for _ in 0..<Self.pages where found.count < Self.limit {
            let page = try await client.shelf(after: after, filter: ShelfFilter(owned: .mine))
            try check()
            found += page.items.filter { $0.kind == .doc && $0.owner == member && $0.category != "报告" }
            guard let next = page.next, cursors.insert(next).inserted else { break }
            after = next
        }
        connection.remember(found, asked: asked)
        rows = Dictionary(found.map { ($0.id, $0) }) { first, _ in first }

        let versions = try await client.versions(contents.pairs.values.map(\.remote))
        try check()
        for id in contents.pairs.keys {
            note(id) { pair in
                if let row = rows[pair.remote] { pair.summary = About(row) }
                // Taken out of the trash there again.
                if versions[pair.remote] != nil { pair.kept = nil }
            }
        }
        waiting = []
        for (id, pair) in contents.pairs {
            if let reason = pair.kept, let entry = try await library.entry(id), !entry.archived { keep(id, entry.title, reason) }
        }
        try await followRemovals(versions, client, member)
        // A sharing may end by its date, which leaves the number as it is.
        for id in contents.pairs.keys { note(id) { pair in if let row = rows[pair.remote], row.rev == pair.rev, let shared = row.shared { pair.shared = shared } } }

        let locals = Dictionary(contents.pairs.map { ($0.value.remote, $0.key) }) { first, _ in first }
        var wanted = [String]()
        for pair in contents.pairs.values {
            guard let rev = versions[pair.remote] else { continue }
            if pair.unsure || rev != pair.rev || pair.archived && !pair.gone { wanted.append(pair.remote) }
        }
        // The latest come first, because the first round may take a while.
        var seen = Set(wanted)
        wanted += found.map(\.id).filter { locals[$0] == nil && !contents.reports.contains($0) && seen.insert($0).inserted }
        wanted = inOrder(wanted) { $0 }
        misses = 0
        var changed = false
        for (place, remote) in wanted.enumerated() {
            // A round may take long, and what the person asked for comes first.
            await serve()
            try check()
            progress = wanted.count > 5 ? (place, wanted.count) : nil
            do {
                changed = try await take(remote) || changed
                worked(remote)
            } catch ReadingProblem.refused(let status, _) where [400, 403, 404, 409].contains(status) {
                // Gone or changed since the list was made. The next round knows more.
                _ = try await client.status()
            } catch let error where Self.isAboutOne(error) {
                // One article that is damaged must not stop the others, unless the service answers nothing properly.
                _ = try await client.status()
                hold(remote, "这一篇的内容不完整，没有取到这台设备。请在电脑上打开它，重新保存一次。")
            } catch { if try await endsStep(after: error, of: remote) { break } }
            try check()
            try save()
            if place % 50 == 49, changed { await connection.session?.local?.refreshLists() }
        }
        // A summary that a new one replaced was kept until the new one arrived.
        if !waiting.isEmpty { try await followRemovals(versions, client, member, only: waiting) }
        progress = nil
        if changed { await connection.session?.local?.refreshLists() }
    }

    private static func isAboutOne(_ error: Error) -> Bool {
        switch error {
        case ReadingProblem.unreadable, ReadingProblem.refused(500, "attachment_corrupt"), LocalLibrary.Problem.missing: true
        default: false
        }
    }

    private func hold(_ remote: String, _ reason: String) {
        let known = contents.pairs.first { $0.value.remote == remote }
        unread.append(Held(id: known?.key ?? remote, title: rows[remote]?.title ?? known?.value.title ?? "", reason: .refused(reason), rev: 0))
    }

    /// Articles that the service no longer lists lie in its trash, or it was set back to an older copy.
    private func followRemovals(_ versions: [String: Int], _ client: ReadingClient, _ member: String, only: Set<String>? = nil) async throws {
        let missing = contents.pairs.filter {
            versions[$0.value.remote] == nil && !$0.value.archived && !$0.value.gone && $0.value.kept == nil && only?.contains($0.key) != false
        }
        guard !missing.isEmpty else { return }
        let trash = Dictionary(try await client.archived(by: member).map { ($0.id, $0) }) { first, _ in first }
        try check()
        misses = 0
        listedAnew = nil
        for (id, pair) in inOrder(missing.sorted { $0.key < $1.key }, { $0.value.remote }) {
            do {
                guard let there = trash[pair.remote] else {
                    // It may have been taken out of the trash since the first question.
                    do { _ = try await client.content(pair.remote) } catch ReadingProblem.refused(404, _) { drop(id) }
                    continue
                }
                if try await !takeOut(id, there.rev) { try await bury(id, there.rev, there.digest) }
                worked(pair.remote)
            } catch LocalLibrary.Problem.missing {
                hold(pair.remote, Self.incomplete)
            } catch let error where Self.isAboutOne(error) {
                _ = try await client.status()
            } catch { if try await endsStep(after: error, of: pair.remote) { break } }
        }
        // Without this a sudden end would take what follows the service into the trash for a wish of the person.
        try save(always: true)
        await connection?.session?.local?.refreshLists()
    }

    private static let incomplete = "这一篇在这台设备上的文件不完整，没有同步。请重新收录一次。"

    /// A text that came from another account does not go on to this one, even when both once had the same article.
    private func isOurs(_ entry: LocalLibrary.Entry) -> Bool {
        // What is new on this phone goes to the person's own Mac once there is one.
        if entry.origin == nil, contents.pairs[entry.id] == nil, connection?.session?.mac?.isPaired == true { return false }
        return entry.origin == nil || entry.origin == connection?.identity.file
    }

    /// Whether the service has this article.
    func holds(_ id: String) -> Bool { contents.pairs[id] != nil }

    /// Whether the service lists a successor of this summary that has not arrived here. It is asked again, because
    /// the new one may have been written after the list of this round was made. The service writes the new one and
    /// puts the old one away in one step, so one list that is read after the trash answers for all.
    private func awaitsSuccessor(_ pair: Pair, _ about: About) async throws -> Bool {
        guard let connection, about.kind != "topic" else { return false }
        if listedAnew == nil {
            var found = [ShelfItem](), after = "", cursors = Set<String>()
            for _ in 0..<Self.pages {
                let page = try await connection.client.shelf(after: after, filter: ShelfFilter(owned: .mine))
                try check()
                found += page.items.filter { $0.kind == .doc && $0.owner == connection.info.member && $0.overview == true }
                guard let next = page.next, cursors.insert(next).inserted else { break }
                after = next
            }
            listedAnew = found
        }
        for row in listedAnew ?? [] where row.id != pair.remote && About(row) == about {
            guard let id = contents.pairs.first(where: { $0.value.remote == row.id })?.key,
                  let entry = try await library.entry(id), !entry.archived else { return true }
        }
        return false
    }

    /// Whether another article of this phone points to this one. One that cannot be read says nothing.
    private func isLinked(_ id: String, _ title: String, _ remote: String) async throws -> Bool {
        let names = ["[[" + title + "]]", "[[" + title + "|", "[[" + title + "#"] + [id, remote].filter { $0.count >= 16 }
        for other in try await library.all() where other.id != id && !other.archived {
            if other.sources?.contains(id) == true { return true }
            if let body = try? await library.whole(other.id)?.body, names.contains(where: body.contains) { return true }
        }
        return false
    }

    /// What the person has put into a summary. Nil where there is nothing; asked as the last thing before it goes.
    private func holding(_ id: String, _ pair: Pair, _ here: ReadingStore, _ whole: LocalLibrary.Whole?) -> String? {
        var records = [here.record(.init(kind: .doc, id: id))]
        // What was marked while it was read from the service, and has not gone there yet.
        if let there = connection?.store { records.append(there.record(.init(kind: .doc, id: pair.remote))) }
        if let state = pair.state, state.starred || state.later || !state.reflection.isEmpty || !state.notes.isEmpty || state.tags?.isEmpty == false {
            return "你在上面做过标记"
        }
        if records.contains(where: { !$0.highlights.isEmpty || !$0.reflection.isEmpty || $0.starred?.value == true || $0.later?.value == true || !$0.tags.isEmpty }) {
            return "上面有划线、批注、星标、稍后读、读后感或标签"
        }
        if let whole, whole.digest != pair.digest { return "你改过正文" }
        return nil
    }

    private func keep(_ id: String, _ title: String, _ reason: String) {
        unread.append(Held(id: id, title: title, reason: .refused("服务上已经换掉或移走了这份总结。因为" + reason + "，它留在这台设备上，要不要删请你决定。"), rev: 0))
    }

    /// Follows the service into the trash. False when a summary has to wait: for its successor, or until the marks
    /// on it can be read.
    @discardableResult private func bury(_ id: String, _ rev: Int, _ digest: DocumentContent.Digest? = nil) async throws -> Bool {
        if let digest { note(id) { $0.summary = About(digest) } }
        if let pair = contents.pairs[id], let about = pair.summary, let entry = try await library.entry(id), !entry.archived {
            if try await awaitsSuccessor(pair, about) {
                waiting.insert(id)
                return false
            }
            let linked = try await isLinked(id, entry.title, pair.remote), whole = try await library.whole(id)
            try check()
            // An unreadable record looks like one without marks.
            guard let local = connection?.session?.local, local.store.problem == nil else {
                waiting.insert(id)
                return false
            }
            if let reason = linked ? "别的条目链接着它" : holding(id, pair, local.store, whole) {
                note(id) { $0.kept = reason }
                keep(id, entry.title, reason)
                return true
            }
        }
        if let pair = contents.pairs[id], let entry = try await library.entry(id), !entry.archived, isOurs(entry) {
            let own = try await library.whole(id)
            try await library.bury(id, since: pair.digest, copy: Self.copied(entry.title))
            connection?.session?.local?.forget(.init(kind: .doc, id: id))
            note(id) { ($0.local, $0.title) = (entry.rev, entry.title) }
            // What was written here is in the copy. The one in the trash is still that text, and gives way when the article comes back.
            if let own { note(id) { ($0.digest, $0.fileDigest) = (own.digest, own.fileDigest) } }
            again = true
        }
        note(id) { ($0.archived, $0.rev, $0.shared) = (true, rev, false) }
        return true
    }

    /// What the service sent, read away from the screen.
    private struct Unpacked: Sendable {
        let digest, fileDigest: String
        let link: String?
        let files: [LocalLibrary.File]
    }

    private nonisolated static func unpack(_ content: DocumentContent, _ body: String) async throws -> Unpacked {
        let files = try (content.attachments ?? []).map { file in
            guard let data = Data(base64Encoded: file.data), SparkTransport.fingerprint(data) == file.sha256 else { throw ReadingProblem.unreadable }
            return LocalLibrary.File(name: file.name, data: data)
        }
        return Unpacked(digest: LocalLibrary.digest(content.title, body), fileDigest: fileDigest(content),
                        link: LocalLibrary.link(in: body), files: files)
    }

    private nonisolated static func fileDigest(_ content: DocumentContent) -> String { LocalLibrary.digest(of: (content.attachments ?? []).map { ($0.name, $0.sha256) }) }

    private static func copied(_ title: String) -> String { String(title.prefix(280)) + "（手机上的改动）" }

    /// Compares one article of the service with this phone. True when something changed here.
    @discardableResult private func take(_ remote: String) async throws -> Bool {
        guard let connection else { return false }
        var wasArchived: Bool?
        let content = try await connection.client.content(remote)
        try check()
        guard content.owner == connection.info.member, !content.archived, let body = content.body else { return false }
        if connection.info.reports?.isSupported == true, !contents.pairs.values.contains(where: { $0.remote == remote }) {
            do {
                _ = try await connection.client.report(remote)
                contents.reports.insert(remote)
                return false
            } catch ReadingProblem.refused(404, _) {}
            try check()
        }
        let there = try await Self.unpack(content, body), row = rows[remote]
        try check()
        // The service was set back in the middle of this round.
        if contents.pairs.values.contains(where: { $0.remote == remote && !$0.unsure && content.rev < $0.rev }) { forgetAgreement() }
        let known = contents.pairs.first { $0.value.remote == remote }
        let new = LocalLibrary.Brought(title: content.title, body: body, category: row?.category ?? "", source: row?.source ?? "", updated: row?.updated,
                                       link: there.link, files: there.files, origin: connection.identity.file)
        func agree(_ id: String, _ local: Int) {
            var pair = contents.pairs[id] ?? Pair(remote: remote, rev: content.rev, local: local, digest: there.digest, fileDigest: there.fileDigest, title: content.title)
            (pair.rev, pair.local, pair.shared, pair.archived, pair.gone, pair.unsure) = (content.rev, local, content.shared == true, false, false, false)
            (pair.digest, pair.title, pair.fileDigest) = (there.digest, content.title, there.fileDigest)
            if let row { pair.summary = About(row) }
            pair.kept = nil
            contents.pairs[id] = pair
            // Both sides know each other again, so a later text there that happens to be the same did not come from here.
            outgoing[id]?.isKnown = true
        }
        func bring(_ id: String, over rev: Int?, copy title: String? = nil) async throws -> Bool {
            let isMissing = rev == nil
            if isMissing, try await library.isBroken(id) {
                hold(remote, "这台设备上的这一篇读不出来，两边都没有动。请更新 Spark 后再试。")
                return false
            }
            // Changed here a moment ago. The next round compares again.
            guard let rev = try await library.bring(new, as: id, over: rev, copy: title, if: wasArchived) else { again = true; return false }
            // The notes here went away together with the article. Nobody took them off the text.
            if isMissing { note(id) { $0.forgetNotes() } }
            agree(id, rev)
            await show(id, content.title, rev)
            return true
        }

        let free = LocalLibrary.isName(remote) ? remote : UUID().uuidString.lowercased()
        var id = known?.key ?? outgoing.first { $0.value.remote == remote }?.key
        if id == nil, try await library.entry(remote) != nil { id = remote }
        if id == nil, let link = there.link { id = try await library.linked(link, except: Set(contents.pairs.keys), of: connection.identity.file) }
        /// The number is lower than the one that this phone knew before the service was set back.
        let isFromBackup = known.map { $0.value.unsure && content.rev < $0.value.rev } == true
        func agreeOnOld(_ id: String, _ local: Int) {
            let isGone = contents.pairs[id]?.gone == true
            agree(id, local)
            note(id) { $0.gone = isGone }
        }
        /// This phone sent exactly this and heard no answer.
        func isOwn(_ sent: Outgoing) -> Bool { !sent.isKnown && sent.remote == remote && sent.digest == there.digest && sent.fileDigest == there.fileDigest }
        guard let id, let entry = try await library.entry(id), let own = try await library.whole(id) else {
            if let id, let sent = outgoing[id], isOwn(sent), try await library.deleted(id) != nil {
                // Deleted here since. The deletion goes there next.
                agree(id, sent.local)
                again = true
                return false
            }
            if let known, !known.value.archived, known.value.digest == there.digest, known.value.fileDigest == there.fileDigest,
               try await library.deleted(known.key) != nil {
                // Deleted here, and only its number moved on there. The deletion still has to go there.
                note(known.key) { ($0.rev, $0.shared, $0.unsure) = (content.rev, content.shared == true, false) }
                return false
            }
            // The backup has an older text of what was deleted here since. That text counts as known, so it goes into the trash there.
            if let known, isFromBackup, try await library.deleted(known.key) != nil {
                agreeOnOld(known.key, known.value.local)
                return false
            }
            // Deleted here for good, and the same as before.
            if let known, known.value.gone || known.value.archived, known.value.digest == there.digest, known.value.rev >= content.rev {
                // It lives there again only because of a backup, so that alone does not bring it back later either.
                note(known.key) { ($0.rev, $0.shared, $0.archived, $0.unsure) = (content.rev, content.shared == true, false, false) }
                return false
            }
            return try await bring(id ?? free, over: nil)
        }
        wasArchived = entry.archived
        let isSame = own.digest == there.digest && own.fileDigest == there.fileDigest
        if !isSame, let sent = outgoing[id], isOwn(sent) {
            // What was written here since goes there next.
            agree(id, sent.local)
            again = true
            return false
        }
        // The text there is the one that both had, and at most its number moved on, such as by sharing it or by a backup. What changed here goes there afterwards.
        let isOnlyHere = known.map { $0.value.digest == there.digest && $0.value.fileDigest == there.fileDigest } == true
        if isSame || isOnlyHere {
            // Taken out of the trash on the service. An article that was put into the trash here still has to go there.
            let isRestored = known?.value.archived == true && entry.archived && !isFromBackup
            if isRestored { try await library.setArchived(id, false) }
            agree(id, isSame ? entry.rev : known?.value.local ?? entry.rev)
            return isRestored
        }
        if isFromBackup, entry.archived {
            // What is here never went there, and that is not forgotten when it is taken out of the trash.
            agreeOnOld(id, 0)
            again = true
            return false
        }
        if let known {
            if !known.value.unsure, entry.rev == known.value.local, entry.title == known.value.title || own.digest == known.value.digest { return try await bring(id, over: entry.rev) }
        } else if entry.feed != nil, entry.writer == nil, entry.request.isEmpty {
            return try await bring(id, over: entry.rev)
        } else if id != remote {
            // The same page was collected on both sides, and somebody worked on it.
            return try await bring(free, over: nil)
        }
        // Both changed. The text of the service takes the place that both know, and the one of this phone stands beside it.
        let isKept = known.map { $0.value.unsure || own.digest != $0.value.digest || own.fileDigest != $0.value.fileDigest } ?? true
        return try await bring(id, over: entry.rev, copy: isKept ? Self.copied(entry.title) : nil)
    }

    private func show(_ id: String, _ title: String, _ rev: Int) async {
        guard let local = connection?.session?.local else { return }
        let key = ShelfItem.Key(kind: .doc, id: id)
        local.rename(key, title, rev)
        await local.pages[key]?.open()
    }

    // MARK: What the person chose to download

    /// Articles and episodes on their way to this phone. It lies in a file, so that it goes on after Spark was ended.
    public struct Download: Codable, Sendable, Equatable {
        fileprivate let place: String
        /// Still to come, as the list of the service had them.
        fileprivate(set) var left = [ShelfItem]()
        /// How many it was in all.
        public fileprivate(set) var all = 0
        /// The names on the service and on this phone of those that came.
        fileprivate var came = Set<String>()
        /// Those that the service does not give, or that are damaged.
        public fileprivate(set) var failed = [String]()

        public var done: Int { all - left.count - failed.count }
        public var isOver: Bool { left.isEmpty }
        fileprivate func has(_ item: ShelfItem) -> Bool { came.contains(item.there.key.name) || failed.contains(item.there.key.name) }
    }

    public private(set) var download: Download?
    /// Why it stands still.
    public private(set) var downloadProblem: String?
    @ObservationIgnored private var isTaking = false
    @ObservationIgnored private var nextTry: Task<Void, Never>?
    @ObservationIgnored private var triesDone = 0
    /// How often each of them did not get through.
    @ObservationIgnored private var tries = [String: Int]()
    private var queue: URL { file.appendingPathExtension("downloads") }

    /// Episodes of the service that lie here as articles. They have no counterpart that could be written there, so they never go back.
    nonisolated static let episodes = "episode"
    nonisolated static func name(ofEpisode id: String) -> String { "episode-" + id }

    /// Whether the person can bring this to the phone. Reports and what others share stay on the service.
    public nonisolated static func canTake(_ item: ShelfItem) -> Bool { item.away == .own }

    /// Without any audio. What is here already, or on its way, is left out.
    public func take(_ items: [ShelfItem]) {
        guard isPossible, load() else { return downloadProblem = "同步记录暂时读不出来。解锁手机后再试。" }
        var new = download.flatMap { $0.isOver ? nil : $0 } ?? Download(place: present.place)
        var seen = Set(new.left.map(\.key))
        let items = items.filter(Self.canTake).map(\.there).filter { seen.insert($0.key).inserted }
        guard !items.isEmpty else { return }
        let names = Set(items.map(\.key.name)), failed = new.failed.count
        new.failed.removeAll(where: names.contains)
        new.all -= failed - new.failed.count
        new.left += items
        new.all += items.count
        (download, downloadProblem, tries, triesDone) = (new, nil, [:], 0)
        do { try keepDownload() } catch { return stand(still: MobileSession.message(error)) }
        pump()
    }

    /// What came stays.
    public func cancelDownload() {
        nextTry?.cancel()
        (download, downloadProblem) = (nil, nil)
        try? keepDownload()
    }

    /// Puts away what it says after its end.
    public func closeDownload() { if download?.isOver == true { cancelDownload() } }

    public func retryDownload() {
        (triesDone, downloadProblem) = (0, nil)
        pump()
    }

    /// How far these rows are. Nil when none of them is on its way.
    public func progress(of items: [ShelfItem]) -> (done: Int, all: Int)? {
        guard let download, !download.isOver else { return nil }
        let waiting = Set(download.left.map(\.key)), left = items.count { waiting.contains($0.there.key) }
        guard left > 0 else { return nil }
        let done = items.count { !waiting.contains($0.there.key) && download.has($0) }
        return (done, done + left)
    }

    private func keepDownload() throws {
        guard let download, !download.isOver else {
            try? FileManager.default.removeItem(at: queue)
            return
        }
        do {
            try FileManager.default.createDirectory(at: queue.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(download).write(to: queue, options: LocalLibrary.options)
        } catch { throw LocalLibrary.Problem.disk }
    }

    private var canServe: Bool { download?.isOver == false && downloadProblem == nil && !stopped && isPossible && connection?.ended == false && connection?.unconfirmed == false }

    /// Goes on with the download, unless a round is running, which does that itself.
    private func pump() {
        guard canServe, !isWorking, !isTaking else { return }
        isTaking = true
        Task {
            await serve(untilAsked: true)
            isTaking = false
            // Somebody wanted to compare both sides meanwhile. That goes on with the download as well.
            let whole = wantsWhole
            if isOn, again { await run(whole: whole) } else { again = false; pump() }
        }
    }

    private func serve(untilAsked: Bool = false) async {
        guard canServe else { return }
        var fresh = 0
        while canServe, let next = download?.left.first {
            do {
                let id = next.kind == .job ? try await takeEpisode(next) : try await takeArticle(next)
                try check()
                settle(next, as: id)
                if id != nil { fresh += 1 }
                triesDone = 0
            } catch is CancellationError {
                // The service left, or comparing was switched off during a round. Then it goes on by itself after that round.
                break
            } catch { await miss(next, error) }
            // What was not written is found again by comparing, so not every one needs a writing.
            if fresh >= 20 {
                do { try keepDownload(); try save(always: true) } catch { stand(still: MobileSession.message(error)) }
                await connection?.session?.local?.refreshLists()
                fresh = 0
            }
            if untilAsked, isOn, again { break }
        }
        if !stopped { do { try keepDownload(); try save(always: true) } catch { stand(still: MobileSession.message(error)) } }
        await connection?.session?.local?.refreshLists()
    }

    /// Nil stands for one that does not come.
    private func settle(_ item: ShelfItem, as id: String?) {
        // The person may have ended it meanwhile.
        guard let place = download?.left.firstIndex(where: { $0.key == item.key }) else { return }
        download?.left.remove(at: place)
        guard let id else { return download!.failed.append(item.key.name) }
        download?.came.formUnion([item.key.name, ShelfItem.Key(kind: .doc, id: id).name])
    }

    private func stand(still words: String) { if download?.isOver == false { downloadProblem = words } }

    private func miss(_ item: ShelfItem, _ error: Error) async {
        guard let connection, !connection.ended, !stopped else { return }
        func wait(_ words: String) {
            stand(still: words)
            nextTry?.cancel()
            nextTry = Task { [weak self, pauses, triesDone] in
                guard (try? await Task.sleep(for: .seconds(pauses.retry * Double(min(60, 1 << min(triesDone, 6)))))) != nil, let self, downloadProblem != nil else { return }
                downloadProblem = nil
                pump()
            }
            triesDone += 1
        }
        if Self.isAboutOne(error) { return settle(item, as: nil) }
        guard let problem = error as? ReadingProblem else { return stand(still: MobileSession.message(error)) }
        switch problem {
        case .unreachable: return wait("连不上服务，连上后接着下载。")
        case .refused(400..<429, _), .refused(500..., _), .lost:
            // It concerns this one alone only while the service answers otherwise.
            do { _ = try await connection.client.status() } catch {
                await connection.session?.check(error, from: connection)
                return wait("连不上服务，连上后接着下载。")
            }
            tries[item.key.name, default: 0] += 1
            if case .refused(400..<429, _) = problem { return settle(item, as: nil) }
            if tries[item.key.name]! >= 3 { return settle(item, as: nil) }
            // The others go first.
            if let place = download?.left.firstIndex(where: { $0.key == item.key }), let item = download?.left.remove(at: place) { download?.left.append(item) }
            if tries[item.key.name]! > 1 { wait("服务暂时没有答复，过一会儿接着下载。") }
        case .refused(429, _): wait("服务正忙，过一会儿接着下载。")
        default:
            wait(MobileSession.message(error))
            await connection.session?.check(error, from: connection)
        }
    }

    /// The name on this phone of an article that both sides have.
    private func here(_ remote: String) async throws -> String? {
        guard let id = contents.pairs.first(where: { $0.value.remote == remote })?.key, try await library.entry(id)?.archived == false else { return nil }
        return id
    }

    /// By the same rules as every other article that both sides have. Nil when the service does not give it.
    private func takeArticle(_ row: ShelfItem) async throws -> String? {
        if let id = try await here(row.id) { return id }
        // One that was changed here at the same moment is compared again.
        for _ in 0..<2 {
            rows[row.id] = row
            _ = try await take(row.id)
            if let id = try await here(row.id) { return id }
            if contents.reports.contains(row.id) { return nil }
        }
        return nil
    }

    private func takeEpisode(_ row: ShelfItem) async throws -> String? {
        let id = Self.name(ofEpisode: row.id)
        guard let connection, LocalLibrary.isName(id), try await !library.isBroken(id) else { return nil }
        let episode = try await connection.client.reader(kind: .job, id: row.id)
        try check()
        let link = episode.video.map { "https://www.youtube.com/watch?v=" + $0 } ?? episode.page.flatMap { page in ["https://", "http://"].contains(where: page.hasPrefix) ? page : nil }
        let (body, digest) = await Self.written(episode, link)
        guard episode.owner == nil || episode.owner == connection.info.member, !body.isEmpty else { return nil }
        let old = try await library.entry(id), own = try await library.whole(id)
        let new = LocalLibrary.Brought(title: episode.title, body: body, category: row.category.flatMap { $0.isEmpty ? nil : $0 } ?? "播客", source: row.source ?? "",
                                       updated: episode.updated, link: link, files: [], origin: Self.episodes,
                                       track: row.track.flatMap { $0.isEmpty ? nil : $0 }, number: row.number,
                                       seconds: [episode.seconds, row.seconds].compactMap { $0 }.first { $0 > 0 },
                                       published: episode.published ?? row.published)
        try check()
        if let old, !old.archived, own?.digest == digest {
            try await library.supplementEpisode(id, over: old.rev, origin: Self.episodes, published: new.published, seconds: new.seconds)
            return id
        }
        // Only the first text is surely the one of the service. What was written here since stays beside the new one.
        guard let rev = try await library.bring(new, as: id, over: old?.rev, copy: old.flatMap { $0.rev > 1 && !$0.archived ? Self.copied($0.title) : nil }, if: old?.archived) else { return nil }
        await show(id, episode.title, rev)
        return id
    }

    /// An episode as the phone writes its own.
    private nonisolated static func written(_ episode: ReaderDocument, _ link: String?) async -> (body: String, digest: String) {
        let parts = [("小结", episode.summary), ("整理稿", episode.body)].map { ($0, $1.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.1.isEmpty }
        guard !parts.isEmpty else { return ("", "") }
        let body = ((link.map { ["原网页：" + $0] } ?? []) + parts.map { "## \($0.0)\n\n" + EpisodePrompt.contained($0.1) }).joined(separator: "\n\n")
        return (body, LocalLibrary.digest(episode.title, body))
    }

    // MARK: To the service

    /// Everything that a person collected or worked on. What a subscription brought and nobody touched stays on this phone.
    private func isWanted(_ entry: LocalLibrary.Entry, _ state: LocalLibrary.State?) -> Bool {
        guard !entry.archived else { return false }
        if case .waiting = entry.page { return false }
        return entry.feed == nil || entry.writer != nil || !entry.request.isEmpty || state.map { $0.starred || $0.later || $0.notes > 0 || !$0.tags.isEmpty } == true
    }

    private func send() async throws {
        guard let connection else { return }
        let states = connection.session?.local?.store.states ?? [:], entries = try await library.all()
        var waiting = [Held]()
        let earlier = unsent
        var visited = Set<String>(), isDone = false, isStopped = false
        // After an error the rest still waits as before.
        defer { unsent = waiting + (isDone ? [] : earlier.filter { !visited.contains($0.id) }) }
        // A refused text is not sent again before it changes.
        let refused = earlier.filter { if case .refused = $0.reason { true } else { false } }
        // The words of another account stand in it now, such as in an answer that was made of them.
        for entry in entries where !isOurs(entry) && !entry.archived && contents.pairs[entry.id] != nil {
            visited.insert(entry.id)
            waiting.append(Held(id: entry.id, title: entry.title, reason: .refused("里面有另一个账号的内容，不再同步到这里。"), rev: entry.rev))
        }
        misses = 0
        for entry in inOrder(entries, { contents.pairs[$0.id]?.remote ?? $0.id }) where isOurs(entry) && (contents.pairs[entry.id] != nil || isWanted(entry, states[entry.id])) {
            guard !tired.contains(entry.id) else { continue }
            visited.insert(entry.id)
            func wait(_ reason: String) { waiting.append(Held(id: entry.id, title: entry.title, reason: .refused(reason), rev: entry.rev)) }
            if let old = refused.first(where: { $0.id == entry.id && $0.rev == entry.rev }), !entry.archived { waiting.append(old); continue }
            do {
                let before = contents.pairs[entry.id]
                defer { if contents.pairs[entry.id] != before { worked(contents.pairs[entry.id]?.remote ?? entry.id) } }
                if let pair = before {
                    if try await !update(entry, pair) { waiting.append(Held(id: entry.id, title: entry.title, reason: entry.archived ? .sharedAndDeleted : .shared, rev: contents.pairs[entry.id]?.rev ?? pair.rev)) }
                } else if full == nil, let reason = try await create(entry) {
                    wait(reason)
                }
            } catch let error as ReadingProblem where error == .refused(status: 413, reason: "storage_limit") || error.isFullDisk {
                full = error
            } catch LocalLibrary.Problem.missing {
                wait(Self.incomplete)
            } catch let error where Self.isAboutOne(error) {
                _ = try await connection.client.status()
                wait("服务上的这一篇内容不完整，没有同步。请在电脑上打开它，重新保存一次。")
            } catch ReadingProblem.refused(let status, _) where [400, 403, 404, 413].contains(status) {
                // One article that is refused must not stop the others, unless this device may do nothing at all.
                outgoing[entry.id]?.isKnown = true
                _ = try await connection.client.status()
                wait(status == 413 ? "正文或附件太大，服务没有收下。请删掉一些内容，改动后会再试。" : "服务没有收下这一篇。改动后会再试。")
            } catch {
                // It may have been stored, which the next round finds out.
                tired.insert(entry.id)
                if try await endsStep(after: error, of: contents.pairs[entry.id]?.remote ?? entry.id) { isStopped = true; break }
            }
            try check()
        }
        let present = Set(entries.map(\.id))
        misses = 0
        for id in inOrder(contents.pairs.keys.sorted(), { contents.pairs[$0]?.remote ?? $0 }) where !present.contains(id) && !tired.contains(id) {
            guard var pair = contents.pairs[id], !pair.gone, try await library.entry(id) == nil else { continue }
            guard let title = try await library.deleted(id) else {
                // Nobody deleted it. One that cannot be read stays as it is, and one that is lost comes from the service again.
                if try await !library.isBroken(id) { drop(id) }
                continue
            }
            if pair.unsure, !pair.archived {
                // After a backup came back, its number may stand for another text.
                do { try await compare(id) } catch let error where Self.isAboutOne(error) { _ = try await connection.client.status() } catch {
                    if try await endsStep(after: error, of: pair.remote) { isStopped = true; break }
                }
                guard let now = contents.pairs[id], !now.unsure, !now.gone, try await library.entry(id) == nil else { continue }
                pair = now
            }
            if !pair.archived {
                guard mayEnd(id, pair) else { visited.insert(id); waiting.append(Held(id: id, title: title, reason: .sharedAndDeleted, rev: pair.rev)); continue }
                do {
                    try await archive(id, pair)
                    worked(pair.remote)
                } catch {
                    if try await endsStep(after: error, of: pair.remote) { isStopped = true; break }
                    continue
                }
            }
            // Its notes went away with it, which says nothing about those on the service.
            note(id) { if $0.archived { $0.gone = true; $0.forgetNotes() } }
            try save()
            try check()
        }
        isDone = !isStopped
    }

    /// An earlier text went out and nobody knows whether it arrived. That has to be found out before the next one takes its place in the memory,
    /// or the service would seem to have a text of somebody else.
    private func hasOlder(_ whole: LocalLibrary.Whole, of id: String) -> Bool {
        outgoing[id].map { !$0.isKnown && ($0.digest != whole.digest || $0.fileDigest != whole.fileDigest) } == true
    }

    /// The reason when the service does not take it.
    private func create(_ entry: LocalLibrary.Entry) async throws -> String? {
        guard let connection, let whole = try await library.whole(entry.id) else { return nil }
        try check()
        // Its own name there, or another one when a second member of the workspace stored it before.
        var remote = outgoing[entry.id]?.remote ?? entry.id
        if hasOlder(whole, of: entry.id) {
            do { try await take(remote) } catch ReadingProblem.refused(404, _) {}
            if contents.pairs[entry.id] != nil { again = true; return nil }
        }
        while true {
            // Syncing may have been turned off while the first name was on its way.
            try check()
            do {
                try sending(entry.id, remote, whole, entry.rev)
                try await connection.writer.create(id: remote, request: UUID().uuidString, title: whole.title, body: whole.body, label: (entry.category, Self.label(entry.source)),
                                                   attachments: whole.files.map { .init(name: $0.name, data: $0.data) })
                contents.pairs[entry.id] = Pair(remote: remote, rev: 1, local: entry.rev, digest: whole.digest, fileDigest: whole.fileDigest, title: whole.title)
                outgoing[entry.id]?.isKnown = true
            } catch ReadingProblem.refused(403, "not_owner") where remote == entry.id {
                remote = LocalLibrary.name(of: entry.id + connection.identity.file)
                continue
            } catch ReadingProblem.refused(409, _) {
                // It is there already, such as after a lost reply or on a phone that was set up again.
                try await take(remote)
                if contents.pairs[entry.id] == nil { return remote == entry.id ? try await find(entry, whole) : "服务没有收下这一篇。请把内容另存为一篇新的随手记。" }
            } catch ReadingProblem.lost {
                do { try await take(remote) } catch ReadingProblem.refused(404, _) { throw ReadingProblem.lost }
            }
            break
        }
        try save()
        return nil
    }

    /// The service has this article, but not among those that come to this phone.
    private func find(_ entry: LocalLibrary.Entry, _ whole: LocalLibrary.Whole) async throws -> String? {
        guard let connection, !contents.reports.contains(entry.id) else { return "服务上的这一篇是报告，没有覆盖。请把这里的内容另存为一篇新的随手记。" }
        let content = try await connection.client.content(entry.id)
        try check()
        guard content.archived, content.owner == connection.info.member else { return "服务没有收下这一篇。请把内容另存为一篇新的随手记。" }
        // It lies in the trash there. Nothing here says that it was ever the same, so a text of its own stays outside.
        let digest = LocalLibrary.digest(content.title, content.body ?? "")
        contents.pairs[entry.id] = Pair(remote: entry.id, rev: content.rev, local: entry.rev, digest: digest, fileDigest: Self.fileDigest(content), title: entry.title)
        listedAnew = nil
        try await bury(entry.id, content.rev, content.digest)
        try save()
        return nil
    }

    /// The service takes no control characters in a name.
    private static func label(_ source: String) -> String {
        String(source.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ").prefix(200))
    }

    /// False when the article is shared and the person has to decide.
    private func update(_ entry: LocalLibrary.Entry, _ pair: Pair) async throws -> Bool {
        guard let connection else { return true }
        let id = entry.id
        guard pair.kept == nil, !waiting.contains(id) else { return true }
        guard entry.rev != pair.local || entry.title != pair.title || entry.archived != pair.archived else { return true }
        guard let whole = try await library.whole(id) else { return true }
        if pair.unsure, !pair.archived {
            try await compare(id)
            return true
        }
        let isNew = whole.digest != pair.digest
        if !isNew { note(id) { ($0.local, $0.title) = (entry.rev, entry.title) } }
        guard isNew && !entry.archived || entry.archived != pair.archived else { return true }
        var pair = pair
        if !mayEnd(id, pair), rows[pair.remote] == nil {
            // The list does not reach this far, and a sharing that ended by its date leaves no other sign.
            let content = try await connection.client.content(pair.remote)
            if content.rev == pair.rev { pair.shared = content.shared == true }
            note(id) { $0.shared = pair.shared }
        }
        guard mayEnd(id, pair) else { return false }
        try check()
        if entry.archived {
            try await archive(id, pair)
            return true
        }
        do {
            var rev = pair.rev
            if pair.archived {
                // It may have been changed there before it went into the trash.
                let content: DocumentContent
                do { content = try await connection.client.content(pair.remote) } catch ReadingProblem.refused(404, _) {
                    // The backup that the service was set back to does not have it, so it goes there anew.
                    drop(id)
                    again = true
                    return true
                }
                try check()
                try await connection.writer.setArchived(false, id: pair.remote, rev: rev)
                rev += 1
                let isSame = LocalLibrary.digest(content.title, content.body ?? "") == pair.digest && Self.fileDigest(content) == pair.fileDigest
                // The number of a text that this phone does not have yet is not remembered, or the next change here would go over it when `take` fails.
                note(id) { ($0.archived, $0.gone, $0.rev, $0.shared) = (false, false, isSame ? rev : pair.rev, false) }
                if !isSame {
                    try await take(pair.remote)
                    try save()
                    return true
                }
                note(id) { $0.unsure = false }
            }
            if isNew {
                guard full == nil else { return true }
                if hasOlder(whole, of: id) {
                    try await take(pair.remote)
                    outgoing[id]?.isKnown = true
                    again = true
                    try save()
                    return true
                }
                try check()
                try sending(id, pair.remote, whole, entry.rev)
                rev = try await connection.writer.save(id: pair.remote, base: rev, request: UUID().uuidString, title: whole.title, body: whole.body,
                                                             // Pictures of a page may have come after the article went there.
                                                             attachments: whole.fileDigest == pair.fileDigest ? nil : whole.files.map { .init(name: $0.name, data: $0.data) })
                note(id) { ($0.rev, $0.local, $0.digest, $0.fileDigest, $0.title, $0.shared) = (rev, entry.rev, whole.digest, whole.fileDigest, whole.title, false) }
                outgoing[id]?.isKnown = true
            }
            allowed[id] = nil
            let key = ShelfItem.Key(kind: .doc, id: pair.remote)
            connection.rename(key, whole.title, rev)
            await connection.pages[key]?.open()
        } catch ReadingProblem.refused(409, _) {
            try await compare(id)
        } catch ReadingProblem.lost {
            try await compare(id)
            // Too long for this network. Sending all of it again at once would end the same way.
            if let now = contents.pairs[id], !now.archived, now.digest != whole.digest { (isSlow, tired) = (true, tired.union([id])) }
        }
        try save()
        return true
    }

    private func archive(_ id: String, _ pair: Pair) async throws {
        guard let connection else { return }
        try check()
        do {
            try await connection.writer.setArchived(true, id: pair.remote, rev: pair.rev)
            note(id) { ($0.archived, $0.rev, $0.shared) = (true, pair.rev + 1, false) }
            allowed[id] = nil
            connection.forget(.init(kind: .doc, id: pair.remote))
        } catch ReadingProblem.refused(409, _) {
            try await compare(id)
        } catch ReadingProblem.refused(404, _) {
            note(id) { $0.archived = true }
        } catch ReadingProblem.lost {
            // Otherwise an article that is taken out again here would follow the trash of the service.
            try await compare(id)
            if contents.pairs[id]?.archived == false { (isSlow, tired) = (true, tired.union([id])) }
        }
        try save()
    }

    /// The service has another number than this phone thought. Sharing it and moving it to the trash change the number as well.
    private func compare(_ id: String) async throws {
        guard let connection, let pair = contents.pairs[id] else { return }
        let content = try await connection.client.content(pair.remote)
        try check()
        if content.archived {
            // It went into the trash there. When this phone was taking it out, only the number was old.
            if pair.archived { note(id) { $0.rev = content.rev } }
            else if try await !takeOut(id, content.rev) {
                listedAnew = nil
                if try await !bury(id, content.rev, content.digest) { return }
            }
        } else if !pair.unsure, LocalLibrary.digest(content.title, content.body ?? "") == pair.digest, Self.fileDigest(content) == pair.fileDigest {
            note(id) { ($0.rev, $0.shared, $0.archived) = (content.rev, content.shared == true, false) }
        } else {
            try await take(pair.remote)
        }
        again = true
    }

    // MARK: Choices and notes

    private func joinStates() async throws {
        guard let connection, connection.sync.isOn, let local = connection.session?.local, local.store.problem == nil else { return }
        let entries = Dictionary(uniqueKeysWithValues: try await library.all().map { ($0.id, $0) }), here = local.store, there = connection.store
        unjoined = []
        let erasures = [here.erasure ?? "", there.erasure ?? ""]
        if contents.erasures ?? ["", ""] != erasures {
            // The notes of one side were erased, perhaps long ago. That is no wish to erase them on the other one.
            for id in contents.pairs.keys { note(id) { $0.forgetNotes() } }
            contents.erasures = erasures
            try save(always: true)
        }
        let sync = connection.sync
        sync.tryAgain()
        // The latest come first, and those for which the service failed last.
        let order = contents.pairs.map { id, pair in
            (id: id, rank: (sync.troubled[.init(kind: .doc, id: pair.remote)] ?? 0, -(rows[pair.remote]?.updated ?? 0), id))
        }.sorted { $0.rank < $1.rank }
        articles: for (index, id) in order.map(\.id).enumerated() {
            // Thousands without a change must not hold up the screen.
            if index > 0, index.isMultiple(of: 200) { await Task.yield(); try check() }
            // Highlights only fit the same text.
            guard let pair = contents.pairs[id], !pair.archived, !pair.gone, pair.kept == nil, let entry = entries[id], !entry.archived, isOurs(entry), entry.rev == pair.local else { continue }
            let own = ShelfItem.Key(kind: .doc, id: id), far = ShelfItem.Key(kind: .doc, id: pair.remote), row = rows[pair.remote]
            let base = pair.state ?? Personal(), listed = row.map { Listed(read: $0.read == true, starred: $0.starred == true, later: $0.later == true, notes: $0.notes ?? 0) }
            let account = connection.identity.file, foreign = here.record(own).foreign(to: account)
            let mine = here.record(own).personal(nil).without(foreign), record = there.record(far)
            let isChangedHere = mine != base.without(foreign), isListed = listed != nil && listed != pair.listed ?? Listed()
            let isChangedThere = record != ReadingRecord() && record.personal(row, base).without(foreign) != base.without(foreign)
            if !isChangedHere, !isChangedThere, !isListed {
                guard let row else { continue }
                if let number = row.personal, number == 0 || pair.tagged == true {
                    guard number > (pair.state == nil ? 0 : record.version ?? 0) else { continue }
                } else {
                    // The counts of a service without that number leave out the thoughts about the whole article and the tags, so each one is read once.
                    guard pair.asked != true || pair.tagged != true, questions < Self.mostQuestions else { continue }
                    questions += 1
                }
            }
            /// Whether the others make sense after this one.
            func goesOn(_ end: ReadingSync.Outcome.End) throws -> Bool {
                try check()
                guard sync.isOn else { return false }
                switch end {
                case .done: return true
                case .postponed: written.insert(far.id)
                // Nothing goes there now. What the service has still comes here.
                case .down(let problem) where problem.isFullDisk: full = problem
                case .down(let problem): throw problem
                case .failed:
                    if sync.isWorthTrying(far) { isFlawed = true }
                    return !sync.cutOff
                }
                return true
            }
            let first = await sync.settle(far, waits: true), isLast = try !goesOn(first.end)
            guard first.isRead else { if isLast { break } else { continue } }
            // Only a reading of this article tells what the service has.
            guard there.record(far).version != nil else { continue }
            // Deleted for good meanwhile, its notes are gone here too. That must not reach those of the service.
            guard let still = try await library.entry(id), !still.archived, still.rev == entry.rev else { again = true; continue }
            try check()
            guard let now = contents.pairs[id], now.local == entry.rev, !now.archived else { continue }
            let isWriting = (here: local.pages[own]?.isWriting == true, there: connection.pages[far]?.isWriting == true), state: Personal
            switch Self.join(here, own, there, far, row, now.state, account, isWriting) {
            case .joined(let both): state = both
            case .postponed:
                written.formUnion([own.id, far.id])
                if isLast { break articles } else { continue }
            case .tooLong:
                unjoined.append(Held(id: id, title: entry.title, reason: .notes, rev: entry.rev))
                note(id) { ($0.asked, $0.tagged) = (true, true) }
                if isLast { break articles } else { continue }
            }
            note(id) { pair in
                (pair.state, pair.asked, pair.tagged) = (state, true, true)
                if let listed { pair.listed = listed }
            }
            try save()
            if isLast { break }
            guard first.end == .done, there.record(far).waits else { continue }
            let goesOnAfter = try goesOn(await sync.settle(far, waits: true).end)
            // The list was made before this went there, so it does not show when another device takes it away again.
            if !there.record(far).waits { note(id) { $0.asked = nil } }
            try save()
            if !goesOnAfter { break }
        }
        await local.refreshLists()
    }

    enum Joining {
        /// What both have now.
        case joined(Personal)
        /// Nothing changed, because a note would be too long, or because the person is writing where words would change.
        case tooLong, postponed
    }

    /// Joins the two records.
    static func join(_ here: ReadingStore, _ own: ShelfItem.Key, _ there: ReadingStore, _ far: ShelfItem.Key, _ row: ShelfItem?, _ base: Personal?, _ account: String, _ isWriting: (here: Bool, there: Bool) = (false, false)) -> Joining {
        let one = here.record(own), other = there.record(far)
        // What came from another account stays as it is on both sides.
        let foreign = one.foreign(to: account), mine = one.personal(nil).without(foreign), theirs = other.personal(row, base).without(foreign), known = base, base = base?.without(foreign)
        var result = Personal()
        /// A choice that changed on one side counts. Without a common state, one that was made counts.
        func flag(_ path: KeyPath<Personal, Bool>) -> Bool {
            guard let base else { return mine[keyPath: path] || theirs[keyPath: path] }
            return mine[keyPath: path] != base[keyPath: path] ? mine[keyPath: path] : theirs[keyPath: path]
        }
        (result.read, result.starred, result.later) = (flag(\.read), flag(\.starred), flag(\.later))
        guard let reflection = words(mine.reflection, theirs.reflection, base?.reflection ?? "", ReaderPage.reflectionLimit) else { return .tooLong }
        result.reflection = reflection

        var highlights = [String: Highlight]()
        for highlight in other.highlights + one.highlights where highlight.seal.length > 0 && !foreign.notes.contains(highlight.key) { highlights[highlight.key] = highlight }
        /// The notes whose place in the text is unknown.
        func lost(_ record: ReadingRecord) -> [String: String] {
            Dictionary(record.highlights.filter { $0.seal.length == 0 && !foreign.notes.contains($0.key) }.map { ($0.key, $0.note) }) { first, _ in first }
        }
        // Both had it, and one side took it away since.
        let gone = Set(lost(one).merging(lost(other)) { first, _ in first }.filter { name, note in
            base?.notes[name] == note && !(one.highlights.contains { $0.key == name } && other.highlights.contains { $0.key == name })
        }.keys)
        for name in highlights.keys {
            let known = base?.notes[name]
            switch (mine.notes[name], theirs.notes[name]) {
            case (let a?, let b?):
                guard let note = words(a, b, known ?? "", Highlight.noteLimit) else { return .tooLong }
                result.notes[name] = note
            // It is there, and only its place in the text is unknown.
            case (let a?, nil) where lost(other)[name] != nil:
                guard let note = words(a, lost(other)[name]!, known ?? "", Highlight.noteLimit) else { return .tooLong }
                result.notes[name] = note
            case (nil, let b?) where lost(one)[name] != nil:
                guard let note = words(lost(one)[name]!, b, known ?? "", Highlight.noteLimit) else { return .tooLong }
                result.notes[name] = note
            // Taken away on the other side, unless its note changed on this one.
            case (let a?, nil) where known != a: result.notes[name] = a
            case (nil, let b?) where known != b: result.notes[name] = b
            default: break
            }
        }
        let tags = ArticleTags.joined(mine.tags ?? [], theirs.tags ?? [], base: Set(base?.tags ?? []))
        result.tags = tags.isEmpty ? nil : tags.sorted()
        func changesWords(_ record: ReadingRecord) -> Bool {
            !foreign.reflection && record.reflection != result.reflection
                || record.highlights.contains { ($0.seal.length > 0 || gone.contains($0.key)) && !foreign.notes.contains($0.key) && result.notes[$0.key] != $0.note }
        }
        if isWriting.here && changesWords(one) || isWriting.there && changesWords(other) { return .postponed }
        result.moved = [mine.moved, theirs.moved].compactMap { $0 }.max()

        func write(_ store: ReadingStore, _ key: ShelfItem.Key, _ now: Personal, _ source: ReadingRecord, origin: String?) {
            // The store compares a choice with what was there. The list may be older, or not have this article at all.
            let item = ShelfItem(kind: .doc, id: key.id, title: "", rev: 0, updated: 0, read: now.read, starred: now.starred, later: now.later)
            for (flag, value, old) in [(ReadingFlag.read, result.read, now.read), (.starred, result.starred, now.starred), (.later, result.later, now.later)] where value != old {
                store.set(flag, value, of: item)
            }
            store.change(key) { record in
                if !foreign.reflection, record.reflection != result.reflection {
                    (record.reflection, record.reflectionOrigin) = (result.reflection, result.reflection.isEmpty ? nil : origin)
                }
                // In the order that this side has.
                let own = Set(record.tags.filter { !foreign.tags.contains($0) }), wanted = Set(tags)
                if own != wanted {
                    let all = record.tags.filter { wanted.contains($0) || foreign.tags.contains($0) } + tags.filter { !own.contains($0) }
                    record.edit(tags: { $0.set(all, origin: origin) })
                }
                for old in record.highlights where (old.seal.length > 0 || gone.contains(old.key)) && !foreign.notes.contains(old.key) && result.notes[old.key] == nil {
                    let notes = [old.agreed, old.sent].compactMap { $0 }
                    if !notes.isEmpty { record.removed = (record.removed ?? [:]).merging([old.key: notes]) { $1 } }
                    record.highlights.removeAll { $0.id == old.id }
                }
                for (name, note) in result.notes.sorted(by: { $0.key < $1.key }) {
                    if let index = record.highlights.firstIndex(where: { $0.key == name }) {
                        if record.highlights[index].note != note {
                            (record.highlights[index].note, record.highlights[index].updated, record.highlights[index].origin) = (note, Date(), origin)
                        }
                    } else if var new = highlights[name] {
                        (new.note, new.agreed, new.sent, new.origin) = (note, nil, nil, origin)
                        record.highlights.append(new)
                        record.removed?[name] = nil
                        if record.removed?.isEmpty == true { record.removed = nil }
                    }
                }
                // Whoever read later knows where the reading goes on.
                if let moved = source.moved, moved > record.moved ?? .distantPast {
                    record.moved = moved
                    if !source.places.isEmpty { (record.places, record.section, record.unsent) = (source.places, source.section, true) }
                }
            }
        }
        write(here, own, mine, other, origin: account)
        write(there, far, theirs, one, origin: nil)
        // With tags of another account an article may have no room for all of them. Those that found none were never here, so nobody took them away.
        let kept = Set(here.record(own).tags), agreed = tags.filter(kept.contains)
        result.tags = agreed.isEmpty ? nil : agreed.sorted()
        // What stayed out of this was still agreed once.
        for name in foreign.notes { result.notes[name] = known?.notes[name] }
        if foreign.reflection { result.reflection = known?.reflection ?? "" }
        let apart = (known?.tags ?? []).filter(foreign.tags.contains)
        if !apart.isEmpty { result.tags = Set(agreed + apart).sorted() }
        return .joined(result)
    }

    /// Where both wrote, both are kept, those of the service first.
    private static func words(_ mine: String, _ theirs: String, _ base: String, _ limit: Int) -> String? {
        if mine == theirs || theirs == base { return mine }
        if mine == base || theirs.contains(mine) { return theirs }
        if mine.contains(theirs) { return mine }
        let both = theirs + "\n\n" + mine
        return both.unicodeScalars.count <= limit ? both : nil
    }
}

private struct Foreign {
    var reflection = false
    var notes = Set<String>()
    var tags = Set<String>()
}

private extension LibrarySync.Personal {
    func without(_ foreign: Foreign) -> Self {
        var new = self
        if foreign.reflection { new.reflection = "" }
        for name in foreign.notes { new.notes[name] = nil }
        if let tags = tags?.filter({ !foreign.tags.contains($0) }) { new.tags = tags.isEmpty ? nil : tags }
        return new
    }
}

private extension ReadingRecord {
    /// The words that came from an account other than this one.
    func foreign(to account: String) -> Foreign {
        .init(reflection: !reflection.isEmpty && reflectionOrigin.map { $0 != account } == true,
              notes: Set(highlights.filter { $0.origin.map { $0 != account } == true }.map(\.key)),
              tags: Set((tagged?.sources ?? [:]).filter { $0.value != account }.keys))
    }

    /// `row` is what the service listed, for choices that this phone knows nothing about. Without it nothing says that they changed.
    func personal(_ row: ShelfItem?, _ base: LibrarySync.Personal? = nil) -> LibrarySync.Personal {
        .init(read: read?.value ?? row?.read ?? base?.read ?? false, starred: starred?.value ?? row?.starred ?? base?.starred ?? false,
              later: later?.value ?? row?.later ?? base?.later ?? false, reflection: reflection,
              notes: Dictionary(highlights.filter { $0.seal.length > 0 }.map { ($0.key, $0.note) }) { first, _ in first }, moved: moved, tags: tags.isEmpty ? nil : tags.sorted())
    }
}
