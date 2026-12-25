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
    }

    /// What a person did with an article, in a form that both sides can be compared in.
    struct Personal: Codable, Sendable, Equatable {
        var read = false, starred = false, later = false
        var reflection = ""
        /// The notes of the highlights, by their names.
        var notes = [String: String]()
        var moved: Date?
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
    /// The account has no room left. Nothing more is stored there in this round.
    @ObservationIgnored private var isFull = false
    /// One article did not get through, although the service answers. Each time in a row the next try waits longer.
    @ObservationIgnored private var isSlow = false
    @ObservationIgnored private var slow = 0
    /// These wait for the next round.
    @ObservationIgnored private var tired = Set<String>()
    @ObservationIgnored private var rows = [String: ShelfItem]()
    /// The service that is connected now, and whether this phone was connected with it before this version of Spark.
    @ObservationIgnored private let present: (place: String, isKnown: Bool)
    /// Seconds from a change to its sending, the least time between two full comparisons, and the wait for a service that does not answer.
    @ObservationIgnored var pauses = (change: 5.0, whole: 600.0, retry: 60.0)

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
        do { try save(always: true) } catch { problem = MobileSession.message(error) }
        if on { Task { await run(whole: true) } } else { timer?.cancel(); (unread, unsent, unjoined, held) = ([], [], [], []) }
    }

    /// Back in front, or newly connected.
    public func resume() async {
        load()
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

    func stop() {
        stopped = true
        timer?.cancel()
        if unsaved > 0 { try? save(always: true) }
    }

    /// The notes of one side were erased. That is no wish to erase them on the other one.
    func forgetStates() {
        guard load() else { return }
        for id in contents.pairs.keys { note(id) { ($0.state, $0.listed) = (nil, nil) } }
        try? save(always: true)
    }

    /// Ends the sharing of this article on the service, so that the text of this phone can go there.
    public func allow(_ shared: Held) async {
        allowed[shared.id] = shared.rev
        await run(whole: false)
    }

    private func mayEnd(_ id: String, _ pair: Pair) -> Bool { !pair.shared || allowed[id] == pair.rev }

    private func check() throws {
        guard isOn, !stopped, let connection, !connection.ended, !connection.unconfirmed else { throw CancellationError() }
    }

    public func run(whole: Bool) async {
        guard isPossible, isOn, !stopped, connection?.unconfirmed == false else { return }
        guard !isWorking else { again = true; return }
        isWorking = true
        defer { (isWorking, progress) = (false, nil) }
        var whole = whole || last == nil
        (isFull, isSlow, tired) = (false, false, [])
        var isFetched = false
        // What still moves after that many passes waits for the next round.
        var passes = 5
        repeat {
            again = false
            passes -= 1
            do {
                if try await noticeRestore() { whole = true }
                if whole { try await fetch(); isFetched = true }
                try await send()
                try await joinStates()
                // The first articles are here, so from now on a restore shows.
                if contents.restored == nil { _ = try await noticeRestore() }
                showHeld()
                if whole { (contents.last, last) = (Date(), Date()) }
                problem = isFull ? MobileSession.message(ReadingProblem.refused(status: 413, reason: "storage_limit")) : nil
                try save(always: true)
                if !again || passes == 0 {
                    if isSlow { slow += 1 } else if isFetched { slow = 0 }
                    // A round that only sends says nothing about what did not arrive here, and it ended the wait for that.
                    if slow > 0 {
                        problem = "网络太慢，有文章没有传完，过一会儿再试。"
                        waitForService(true, times: min(60, 1 << min(slow, 6)))
                    }
                }
            } catch {
                showHeld()
                if unsaved > 0 { try? save(always: true) }
                await connection?.session?.local?.refreshLists()
                guard !(error is CancellationError), let connection, !connection.ended else { return }
                switch error as? ReadingProblem {
                case .unreachable, .lost:
                    problem = "连不上服务，连上后接着同步。"
                    waitForService(whole)
                default: problem = MobileSession.message(error)
                }
                await connection.session?.check(error, from: connection)
                return
            }
            whole = false
        } while again && passes > 0 && isOn && !stopped
    }

    private func waitForService(_ whole: Bool, times: Int = 1) {
        guard !stopped else { return }
        timer?.cancel()
        timer = Task { [weak self, pauses] in
            guard (try? await Task.sleep(for: .seconds(pauses.retry * Double(times)))) != nil else { return }
            Task { await self?.run(whole: whole) }
        }
    }

    private func showHeld() {
        var seen = Set<String>()
        let all = (unread + unsent + unjoined).filter { seen.insert($0.id).inserted }
        if held != all { held = all }
    }

    /// After a restore the same number may stand for another text, and notes that are missing were not taken away.
    private func noticeRestore() async throws -> Bool {
        guard let connection, connection.info.continuity?.personal == true, !contents.pairs.isEmpty else { return false }
        let live = contents.pairs.values.filter { !$0.archived && !$0.gone }.map(\.remote)
        guard let one = try await connection.client.versions(live).keys.min() else { return false }
        let now: String
        do { now = try await connection.client.personal(kind: .doc, id: one).restored ?? "" } catch ReadingProblem.refused(404, _) { return false }
        try check()
        let known = contents.restored
        contents.restored = now
        guard let known, known != now else { return false }
        forgetAgreement()
        try save(always: true)
        return true
    }

    private func forgetAgreement() { for id in contents.pairs.keys { note(id) { ($0.state, $0.listed, $0.unsure) = (nil, nil, true) } } }

    // MARK: From the service

    private func fetch() async throws {
        guard let connection else { return }
        unread = []
        let client = connection.client, member = connection.info.member, asked = Date()
        var found = [ShelfItem](), after = "", cursors = Set<String>()
        while found.count < Self.limit {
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
        try await followRemovals(versions, client, member)

        let locals = Dictionary(contents.pairs.map { ($0.value.remote, $0.key) }) { first, _ in first }
        var wanted = [String]()
        for pair in contents.pairs.values {
            guard let rev = versions[pair.remote] else { continue }
            if pair.unsure || rev != pair.rev || pair.archived && !pair.gone { wanted.append(pair.remote) }
        }
        // The latest come first, because the first round may take a while.
        var seen = Set(wanted)
        wanted += found.map(\.id).filter { locals[$0] == nil && !contents.reports.contains($0) && seen.insert($0).inserted }
        var changed = false
        for (place, remote) in wanted.enumerated() {
            progress = wanted.count > 5 ? (place, wanted.count) : nil
            do { changed = try await take(remote) || changed } catch ReadingProblem.refused(let status, _) where [400, 403, 404, 409].contains(status) {
                // Gone or changed since the list was made. The next round knows more.
                _ = try await client.status()
            } catch let error where Self.isAboutOne(error) {
                // One article that is damaged must not stop the others, unless the service answers nothing properly.
                _ = try await client.status()
                hold(remote, "这一篇的内容不完整，没有取到这台设备。请在电脑上打开它，重新保存一次。")
            } catch ReadingProblem.lost {
                // A long article on a weak network must not stop the others.
                _ = try await client.status()
                isSlow = true
            }
            try check()
            try save()
            if place % 50 == 49, changed { await connection.session?.local?.refreshLists() }
        }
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
    private func followRemovals(_ versions: [String: Int], _ client: ReadingClient, _ member: String) async throws {
        let missing = contents.pairs.filter { versions[$0.value.remote] == nil && !$0.value.archived && !$0.value.gone }
        guard !missing.isEmpty else { return }
        let trash = Dictionary(try await client.archived(by: member).map { ($0.id, $0) }) { first, _ in first }
        try check()
        for (id, pair) in missing {
            guard let there = trash[pair.remote] else {
                // The text of this phone goes there again.
                contents.pairs[id] = nil
                continue
            }
            if pair.unsure, there.rev < pair.rev {
                // It lay in the trash when the backup was made, and was taken out later.
                try await connection?.writer.setArchived(false, id: pair.remote, rev: there.rev)
                try check()
                note(id) { $0.rev = there.rev + 1 }
                again = true
                continue
            }
            do { try await bury(id, there.rev) } catch LocalLibrary.Problem.missing { hold(pair.remote, Self.incomplete) }
        }
        await connection?.session?.local?.refreshLists()
    }

    private static let incomplete = "这一篇在这台设备上的文件不完整，没有同步。请重新收录一次。"

    /// A text that came from another account does not go on to this one, even when both once had the same article.
    private func isOurs(_ entry: LocalLibrary.Entry) -> Bool { entry.origin == nil || entry.origin == connection?.identity.file }

    /// Follows the service into the trash.
    private func bury(_ id: String, _ rev: Int) async throws {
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
        let known = contents.pairs.first { $0.value.remote == remote }
        let new = LocalLibrary.Brought(title: content.title, body: body, category: row?.category ?? "", source: row?.source ?? "", updated: row?.updated,
                                       link: there.link, files: there.files, origin: connection.identity.file)
        func agree(_ id: String, _ local: Int) {
            var pair = contents.pairs[id] ?? Pair(remote: remote, rev: content.rev, local: local, digest: there.digest, fileDigest: there.fileDigest, title: content.title)
            (pair.rev, pair.local, pair.shared, pair.archived, pair.gone, pair.unsure) = (content.rev, local, content.shared == true, false, false, false)
            (pair.digest, pair.title, pair.fileDigest) = (there.digest, content.title, there.fileDigest)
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
            if isMissing { note(id) { ($0.state, $0.listed) = (nil, nil) } }
            agree(id, rev)
            await show(id, content.title, rev)
            return true
        }

        let free = LocalLibrary.isName(remote) ? remote : UUID().uuidString.lowercased()
        var id = known?.key ?? outgoing.first { $0.value.remote == remote }?.key
        if id == nil, try await library.entry(remote) != nil { id = remote }
        if id == nil, let link = there.link { id = try await library.linked(link, except: Set(contents.pairs.keys), of: connection.identity.file) }
        guard let id, let entry = try await library.entry(id), let own = try await library.whole(id) else {
            if let known, !known.value.archived, known.value.digest == there.digest, known.value.fileDigest == there.fileDigest,
               try await library.deleted(known.key) != nil {
                // Deleted here, and only its number moved on there. The deletion still has to go there.
                note(known.key) { ($0.rev, $0.shared, $0.unsure) = (content.rev, content.shared == true, false) }
                return false
            }
            // Deleted here for good, and the same as before.
            if let known, known.value.gone || known.value.archived, known.value.digest == there.digest, known.value.rev >= content.rev {
                note(known.key) { $0.unsure = false }
                return false
            }
            return try await bring(id ?? free, over: nil)
        }
        wasArchived = entry.archived
        let isSame = own.digest == there.digest && own.fileDigest == there.fileDigest
        if !isSame, let sent = outgoing[id], !sent.isKnown, sent.remote == remote, sent.digest == there.digest, sent.fileDigest == there.fileDigest {
            // This phone sent it and heard no answer. What was written here since goes there next.
            agree(id, sent.local)
            again = true
            return false
        }
        // Only its number moved on, such as by sharing it. What changed here goes there afterwards.
        let isOnlyHere = known.map { !$0.value.unsure && $0.value.digest == there.digest && $0.value.fileDigest == there.fileDigest } == true
        if isSame || isOnlyHere {
            // Taken out of the trash on the service. An article that was put into the trash here still has to go there.
            let isRestored = known?.value.archived == true && entry.archived
            if isRestored { try await library.setArchived(id, false) }
            agree(id, isSame ? entry.rev : known?.value.local ?? entry.rev)
            return isRestored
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

    // MARK: To the service

    /// Everything that a person collected or worked on. What a subscription brought and nobody touched stays on this phone.
    private func isWanted(_ entry: LocalLibrary.Entry, _ state: LocalLibrary.State?) -> Bool {
        guard !entry.archived else { return false }
        if case .waiting = entry.page { return false }
        return entry.feed == nil || entry.writer != nil || !entry.request.isEmpty || state.map { $0.starred || $0.later || $0.notes > 0 } == true
    }

    private func send() async throws {
        guard let connection else { return }
        let states = connection.session?.local?.store.states ?? [:], entries = try await library.all()
        var waiting = [Held]()
        let earlier = unsent
        var visited = Set<String>(), isDone = false
        // After an error the rest still waits as before.
        defer { unsent = waiting + (isDone ? [] : earlier.filter { !visited.contains($0.id) }) }
        // A refused text is not sent again before it changes.
        let refused = earlier.filter { if case .refused = $0.reason { true } else { false } }
        // The words of another account stand in it now, such as in an answer that was made of them.
        for entry in entries where !isOurs(entry) && !entry.archived && contents.pairs[entry.id] != nil {
            visited.insert(entry.id)
            waiting.append(Held(id: entry.id, title: entry.title, reason: .refused("里面有另一个账号的内容，不再同步到这里。"), rev: entry.rev))
        }
        for entry in entries where isOurs(entry) && (contents.pairs[entry.id] != nil || isWanted(entry, states[entry.id])) {
            guard !tired.contains(entry.id) else { continue }
            visited.insert(entry.id)
            func wait(_ reason: String) { waiting.append(Held(id: entry.id, title: entry.title, reason: .refused(reason), rev: entry.rev)) }
            if let old = refused.first(where: { $0.id == entry.id && $0.rev == entry.rev }), !entry.archived { waiting.append(old); continue }
            do {
                if let pair = contents.pairs[entry.id] {
                    if try await !update(entry, pair) { waiting.append(Held(id: entry.id, title: entry.title, reason: entry.archived ? .sharedAndDeleted : .shared, rev: contents.pairs[entry.id]?.rev ?? pair.rev)) }
                } else if !isFull, let reason = try await create(entry) {
                    wait(reason)
                }
            } catch ReadingProblem.refused(413, "storage_limit") {
                isFull = true
            } catch LocalLibrary.Problem.missing {
                wait(Self.incomplete)
            } catch ReadingProblem.lost {
                _ = try await connection.client.status()
                (isSlow, tired) = (true, tired.union([entry.id]))
            } catch let error where Self.isAboutOne(error) {
                _ = try await connection.client.status()
                wait("服务上的这一篇内容不完整，没有同步。请在电脑上打开它，重新保存一次。")
            } catch ReadingProblem.refused(let status, _) where [400, 403, 404, 413].contains(status) {
                // One article that is refused must not stop the others, unless this device may do nothing at all.
                outgoing[entry.id]?.isKnown = true
                _ = try await connection.client.status()
                wait(status == 413 ? "正文或附件太大，服务没有收下。请删掉一些内容，改动后会再试。" : "服务没有收下这一篇。改动后会再试。")
            }
            try check()
        }
        let present = Set(entries.map(\.id))
        for id in contents.pairs.keys.sorted() where !present.contains(id) {
            guard var pair = contents.pairs[id], !pair.gone, try await library.entry(id) == nil else { continue }
            guard let title = try await library.deleted(id) else {
                // Nobody deleted it. One that cannot be read stays as it is, and one that is lost comes from the service again.
                if try await !library.isBroken(id) { contents.pairs[id] = nil }
                continue
            }
            if pair.unsure, !pair.archived {
                // After a backup came back, its number may stand for another text.
                do { try await compare(id) } catch let error where Self.isAboutOne(error) { _ = try await connection.client.status() }
                guard let now = contents.pairs[id], !now.unsure, !now.gone, try await library.entry(id) == nil else { continue }
                pair = now
            }
            if !pair.archived {
                guard mayEnd(id, pair) else { visited.insert(id); waiting.append(Held(id: id, title: title, reason: .sharedAndDeleted, rev: pair.rev)); continue }
                try await archive(id, pair)
            }
            // Its notes went away with it, which says nothing about those on the service.
            note(id) { if $0.archived { ($0.gone, $0.state, $0.listed) = (true, nil, nil) } }
            try save()
            try check()
        }
        isDone = true
    }

    /// The reason when the service does not take it.
    private func create(_ entry: LocalLibrary.Entry) async throws -> String? {
        guard let connection, let whole = try await library.whole(entry.id) else { return nil }
        try check()
        // Its own name there, or another one when a second member of the workspace stored it before.
        var remote = outgoing[entry.id]?.remote ?? entry.id
        while true {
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
        try await bury(entry.id, content.rev)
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
        guard entry.rev != pair.local || entry.title != pair.title || entry.archived != pair.archived else { return true }
        guard let whole = try await library.whole(id) else { return true }
        if pair.unsure, !pair.archived {
            try await compare(id)
            return true
        }
        let isNew = whole.digest != pair.digest
        if !isNew { note(id) { ($0.local, $0.title) = (entry.rev, entry.title) } }
        guard isNew && !entry.archived || entry.archived != pair.archived else { return true }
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
                    contents.pairs[id] = nil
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
                guard !isFull else { return true }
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
            if pair.archived { note(id) { $0.rev = content.rev } } else { try await bury(id, content.rev) }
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
            for id in contents.pairs.keys { note(id) { ($0.state, $0.listed) = (nil, nil) } }
            contents.erasures = erasures
            try save(always: true)
        }
        for id in contents.pairs.keys.sorted() {
            // Highlights only fit the same text.
            guard let pair = contents.pairs[id], !pair.archived, !pair.gone, let entry = entries[id], !entry.archived, isOurs(entry), entry.rev == pair.local else { continue }
            let own = ShelfItem.Key(kind: .doc, id: id), far = ShelfItem.Key(kind: .doc, id: pair.remote), row = rows[pair.remote]
            let base = pair.state ?? Personal(), listed = row.map { Listed(read: $0.read == true, starred: $0.starred == true, later: $0.later == true, notes: $0.notes ?? 0) }
            let account = connection.identity.file, foreign = here.record(own).foreign(to: account)
            let mine = here.record(own).personal(nil).without(foreign), record = there.record(far)
            guard mine != base.without(foreign) || record != ReadingRecord() && record.personal(row, base).without(foreign) != base.without(foreign) || listed != nil && listed != pair.listed ?? Listed() else { continue }
            await connection.sync.settle(far)
            try check()
            guard !connection.sync.cutOff else { throw ReadingProblem.unreachable }
            // Only a reading of this article tells what the service has.
            guard there.record(far).version != nil else { continue }
            // Deleted for good meanwhile, its notes are gone here too. That must not reach those of the service.
            guard let still = try await library.entry(id), !still.archived, still.rev == entry.rev else { again = true; continue }
            guard let now = contents.pairs[id], now.local == entry.rev, !now.archived else { continue }
            guard let state = Self.join(here, own, there, far, row, now.state, account) else {
                unjoined.append(Held(id: id, title: entry.title, reason: .notes, rev: entry.rev))
                continue
            }
            note(id) { pair in
                pair.state = state
                if let listed { pair.listed = listed }
            }
            await connection.sync.settle(far)
            try check()
            try save()
        }
        await local.refreshLists()
    }

    /// Joins the two records and returns what both have now. Nil, and nothing changed, when a note would be too long.
    private static func join(_ here: ReadingStore, _ own: ShelfItem.Key, _ there: ReadingStore, _ far: ShelfItem.Key, _ row: ShelfItem?, _ base: Personal?, _ account: String) -> Personal? {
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
        guard let reflection = words(mine.reflection, theirs.reflection, base?.reflection ?? "", ReaderPage.reflectionLimit) else { return nil }
        result.reflection = reflection

        var highlights = [String: Highlight]()
        for highlight in other.highlights + one.highlights where highlight.seal.length > 0 && !foreign.notes.contains(highlight.key) { highlights[highlight.key] = highlight }
        for name in highlights.keys {
            let known = base?.notes[name]
            switch (mine.notes[name], theirs.notes[name]) {
            case (let a?, let b?):
                guard let note = words(a, b, known ?? "", Highlight.noteLimit) else { return nil }
                result.notes[name] = note
            // Taken away on the other side, unless its note changed on this one.
            case (let a?, nil) where known != a: result.notes[name] = a
            case (nil, let b?) where known != b: result.notes[name] = b
            default: break
            }
        }
        result.moved = [mine.moved, theirs.moved].compactMap { $0 }.max()

        func write(_ store: ReadingStore, _ key: ShelfItem.Key, _ now: Personal, _ item: ShelfItem, _ source: ReadingRecord, origin: String?) {
            for (flag, value, old) in [(ReadingFlag.read, result.read, now.read), (.starred, result.starred, now.starred), (.later, result.later, now.later)] where value != old {
                store.set(flag, value, of: item)
            }
            store.change(key) { record in
                if !foreign.reflection, record.reflection != result.reflection {
                    (record.reflection, record.reflectionOrigin) = (result.reflection, result.reflection.isEmpty ? nil : origin)
                }
                for old in record.highlights where old.seal.length > 0 && !foreign.notes.contains(old.key) && result.notes[old.key] == nil {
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
        write(here, own, mine, ShelfItem(kind: .doc, id: own.id, title: "", rev: 0, updated: 0), other, origin: account)
        write(there, far, theirs, row ?? ShelfItem(kind: .doc, id: far.id, title: "", rev: 0, updated: 0), one, origin: nil)
        // What stayed out of this was still agreed once.
        for name in foreign.notes { result.notes[name] = known?.notes[name] }
        if foreign.reflection { result.reflection = known?.reflection ?? "" }
        return result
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
}

private extension LibrarySync.Personal {
    func without(_ foreign: Foreign) -> Self {
        var new = self
        if foreign.reflection { new.reflection = "" }
        for name in foreign.notes { new.notes[name] = nil }
        return new
    }
}

private extension ReadingRecord {
    /// The words that came from an account other than this one.
    func foreign(to account: String) -> Foreign {
        .init(reflection: !reflection.isEmpty && reflectionOrigin.map { $0 != account } == true,
              notes: Set(highlights.filter { $0.origin.map { $0 != account } == true }.map(\.key)))
    }

    /// `row` is what the service listed, for choices that this phone knows nothing about. Without it nothing says that they changed.
    func personal(_ row: ShelfItem?, _ base: LibrarySync.Personal? = nil) -> LibrarySync.Personal {
        .init(read: read?.value ?? row?.read ?? base?.read ?? false, starred: starred?.value ?? row?.starred ?? base?.starred ?? false,
              later: later?.value ?? row?.later ?? base?.later ?? false, reflection: reflection,
              notes: Dictionary(highlights.filter { $0.seal.length > 0 }.map { ($0.key, $0.note) }) { first, _ in first }, moved: moved)
    }
}
