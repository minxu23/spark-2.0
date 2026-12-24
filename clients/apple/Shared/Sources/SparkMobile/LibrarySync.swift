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
        var digest: String
        var archived = false
        /// Other people can read it on the service. Changing it there would end that.
        var shared = false
        /// Deleted here for good. It comes back only if it changes on the service.
        var gone = false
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
    }

    /// An article that waits for the person.
    public struct Held: Sendable, Equatable, Identifiable {
        public enum Reason: Sendable, Equatable {
            /// The service would stop sharing it.
            case shared
            case refused(String)
            /// Both sides wrote a note, and together they are longer than one note may be.
            case notes
        }

        public let id, title: String
        public let reason: Reason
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
    @ObservationIgnored private var again = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// The person agreed to end the sharing of these.
    @ObservationIgnored private var allowed = Set<String>()
    @ObservationIgnored private var rows = [String: ShelfItem]()
    /// Seconds from a change to its sending, and the least time between two full comparisons.
    @ObservationIgnored var pauses = (change: 5.0, whole: 600.0)

    init(library: LocalLibrary, connection: Connection) {
        (self.library, self.connection) = (library, connection)
        file = library.root.appending(path: "Sync").appending(path: connection.identity.file)
        contents = Contents(identity: connection.identity)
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
        (loaded, isOn, isAnswered, last) = (true, contents.on == true, contents.on != nil, contents.last)
        return true
    }

    private func note(_ id: String, _ change: (inout Pair) -> Void) {
        guard var pair = contents.pairs[id] else { return }
        change(&pair)
        contents.pairs[id] = pair
    }

    /// What was not written is found again by comparing the texts, so not every article needs a writing.
    private func save(always: Bool = false) throws {
        unsaved += 1
        guard always || unsaved >= 20 else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(contents).write(to: file, options: LocalLibrary.options)
        } catch { throw LocalLibrary.Problem.disk }
        unsaved = 0
    }

    // MARK: When

    public func turn(_ on: Bool) {
        guard load() else { return problem = "同步记录暂时读不出来。解锁手机后再试。" }
        contents.on = on
        (isOn, isAnswered, problem) = (on, true, nil)
        do { try save(always: true) } catch { problem = MobileSession.message(error) }
        if on { Task { await run(whole: true) } } else { timer?.cancel(); held = [] }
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
    public func allow(_ id: String) async {
        allowed.insert(id)
        await run(whole: false)
    }

    private func check() throws {
        guard isOn, !stopped, let connection, !connection.ended, !connection.unconfirmed else { throw CancellationError() }
    }

    public func run(whole: Bool) async {
        guard isPossible, isOn, !stopped, connection?.unconfirmed == false else { return }
        guard !isWorking else { again = true; return }
        isWorking = true
        defer { (isWorking, progress) = (false, nil) }
        var whole = whole || last == nil
        repeat {
            again = false
            do {
                if whole { try await fetch() }
                try await send()
                try await joinStates()
                if whole { (contents.last, last) = (Date(), Date()) }
                problem = nil
                try save(always: true)
            } catch {
                if unsaved > 0 { try? save(always: true) }
                await connection?.session?.local?.refreshLists()
                guard !(error is CancellationError), let connection, !connection.ended else { return }
                switch error as? ReadingProblem {
                case .unreachable, .lost: problem = "连不上服务，连上后接着同步。"
                default: problem = MobileSession.message(error)
                }
                await connection.session?.check(error, from: connection)
                return
            }
            whole = false
        } while again && isOn && !stopped
    }

    // MARK: From the service

    private func fetch() async throws {
        guard let connection else { return }
        let client = connection.client, member = connection.info.member, asked = Date()
        var found = [ShelfItem](), after = ""
        while found.count < Self.limit {
            let page = try await client.shelf(after: after, filter: ShelfFilter(owned: .mine))
            try check()
            found += page.items.filter { $0.kind == .doc && $0.owner == member && $0.category != "报告" }
            guard let next = page.next, next != after else { break }
            after = next
        }
        connection.remember(found, asked: asked)
        rows = Dictionary(found.map { ($0.id, $0) }) { first, _ in first }

        let versions = try await client.versions(contents.pairs.values.map(\.remote))
        try check()
        try await followRemovals(versions, client, member)

        let locals = Dictionary(contents.pairs.map { ($0.value.remote, $0.key) }) { first, _ in first }
        var wanted = [String]()
        for (id, pair) in contents.pairs {
            guard let rev = versions[pair.remote] else { continue }
            if rev != pair.rev || pair.archived && !pair.gone { wanted.append(contents.pairs[id]!.remote) }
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
            }
            try check()
            try save()
            if place % 50 == 49, changed { await connection.session?.local?.refreshLists() }
        }
        progress = nil
        if changed { await connection.session?.local?.refreshLists() }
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
            if let entry = try await library.entry(id), !entry.archived {
                // What was written here since does not go with it.
                if entry.rev != pair.local, let whole = try await library.whole(id), whole.digest != pair.digest { _ = try await library.copy(id, titled: Self.copied(entry.title)) }
                try await library.setArchived(id, true)
                connection?.session?.local?.forget(.init(kind: .doc, id: id))
                contents.pairs[id]?.local = entry.rev
            }
            note(id) { ($0.archived, $0.rev, $0.shared) = (true, there.rev, false) }
        }
        await connection?.session?.local?.refreshLists()
    }

    private static func copied(_ title: String) -> String { String(title.prefix(280)) + "（手机上的改动）" }

    /// Compares one article of the service with this phone. True when something changed here.
    @discardableResult private func take(_ remote: String) async throws -> Bool {
        guard let connection else { return false }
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
        var files = [LocalLibrary.File]()
        for file in content.attachments ?? [] {
            guard let data = Data(base64Encoded: file.data), SparkTransport.fingerprint(data) == file.sha256 else { throw ReadingProblem.unreadable }
            files.append(.init(name: file.name, data: data))
        }
        let row = rows[remote], digest = LocalLibrary.digest(content.title, body), link = LocalLibrary.link(in: body)
        let known = contents.pairs.first { $0.value.remote == remote }
        let new = LocalLibrary.Brought(title: content.title, body: body, category: row?.category ?? "", source: row?.source ?? "", updated: row?.updated,
                                       link: link, files: files, origin: connection.identity.file)
        func agree(_ id: String, _ local: Int) {
            var pair = known?.key == id ? known!.value : Pair(remote: remote, rev: content.rev, local: local, digest: digest)
            (pair.rev, pair.local, pair.digest, pair.shared, pair.archived, pair.gone) = (content.rev, local, digest, content.shared == true, false, false)
            contents.pairs[id] = pair
        }
        func bring(_ id: String, over rev: Int?) async throws -> Bool {
            // Changed here a moment ago. The next round compares again.
            guard let rev = try await library.bring(new, as: id, over: rev) else { again = true; return false }
            agree(id, rev)
            await show(id, content.title, rev)
            return true
        }

        var id = known?.key
        if id == nil, try await library.entry(remote) != nil { id = remote }
        if id == nil, let link { id = try await library.linked(link, except: Set(contents.pairs.keys)) }
        guard let id, let entry = try await library.entry(id), let own = try await library.whole(id) else {
            // Deleted here for good, and the same as before.
            if let known, known.value.gone || known.value.archived, known.value.digest == digest, known.value.rev >= content.rev { return false }
            let free = LocalLibrary.isName(remote) ? remote : UUID().uuidString.lowercased()
            return try await bring(id ?? free, over: nil)
        }
        if own.digest == digest {
            // Taken out of the trash on the service. An article that was put into the trash here still has to go there.
            let isRestored = known?.value.archived == true && entry.archived
            if isRestored { try await library.setArchived(id, false) }
            agree(id, entry.rev)
            return isRestored
        }
        if let known {
            if entry.rev == known.value.local {
                // A lower number means that the service was set back, so this phone has the later text.
                guard content.rev >= known.value.rev else {
                    agree(id, -1)
                    return false
                }
                return try await bring(id, over: entry.rev)
            }
        } else if entry.feed != nil, entry.writer == nil, entry.request.isEmpty {
            return try await bring(id, over: entry.rev)
        } else if id != remote {
            // The same page was collected on both sides, and somebody worked on it.
            return try await bring(remote, over: nil)
        }
        // Both changed. The text of the service takes the place that both know, and the one of this phone stands beside it.
        if !entry.archived { _ = try await library.copy(id, titled: Self.copied(entry.title)) }
        return try await bring(id, over: entry.rev)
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
        guard !entry.archived, entry.origin == nil || entry.origin == connection?.identity.file else { return false }
        if case .waiting = entry.page { return false }
        return entry.feed == nil || entry.writer != nil || !entry.request.isEmpty || state.map { $0.starred || $0.later || $0.notes > 0 } == true
    }

    private func send() async throws {
        guard let connection else { return }
        let states = connection.session?.local?.store.states ?? [:], entries = try await library.all()
        var waiting = [Held]()
        // A refused text is not sent again before it changes.
        let refused = held.filter { if case .refused = $0.reason { true } else { false } }
        for entry in entries where contents.pairs[entry.id] != nil || isWanted(entry, states[entry.id]) {
            if let old = refused.first(where: { $0.id == entry.id && $0.rev == entry.rev }) { waiting.append(old); continue }
            do {
                if let pair = contents.pairs[entry.id] {
                    if try await !update(entry, pair) { waiting.append(Held(id: entry.id, title: entry.title, reason: .shared, rev: entry.rev)) }
                } else {
                    try await create(entry)
                }
            } catch ReadingProblem.refused(let status, _) where [400, 403, 404, 413].contains(status) {
                // One article that is refused must not stop the others, unless this device may do nothing at all.
                _ = try await connection.client.status()
                waiting.append(Held(id: entry.id, title: entry.title, reason: .refused(status == 413 ? "正文或附件太大，服务没有收下。" : "服务没有收下这一篇。"), rev: entry.rev))
            }
            try check()
        }
        let present = Set(entries.map(\.id))
        for (id, pair) in contents.pairs where !present.contains(id) && !pair.gone {
            if !pair.archived { try await archive(id, pair) }
            contents.pairs[id]?.gone = true
            try save()
            try check()
        }
        if held != waiting { held = waiting }
    }

    private func create(_ entry: LocalLibrary.Entry) async throws {
        guard let connection, let whole = try await library.whole(entry.id) else { return }
        do {
            try await connection.writer.create(id: entry.id, request: UUID().uuidString, title: whole.title, body: whole.body, label: (entry.category, Self.label(entry.source)),
                                               attachments: whole.files.map { .init(name: $0.name, data: $0.data) })
            contents.pairs[entry.id] = Pair(remote: entry.id, rev: 1, local: entry.rev, digest: whole.digest)
        } catch ReadingProblem.refused(409, _) {
            // It is there already, such as after a lost reply or on a phone that was set up again.
            try await take(entry.id)
        } catch ReadingProblem.lost {
            do { try await take(entry.id) } catch ReadingProblem.refused(404, _) { throw ReadingProblem.lost }
        }
        try save()
    }

    /// The service takes no control characters in a name.
    private static func label(_ source: String) -> String {
        String(source.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ").prefix(200))
    }

    /// False when the article is shared and the person has to decide.
    private func update(_ entry: LocalLibrary.Entry, _ pair: Pair) async throws -> Bool {
        guard let connection else { return true }
        let isChanged = entry.rev != pair.local
        guard isChanged || entry.archived != pair.archived else { return true }
        guard let whole = try await library.whole(entry.id) else { return true }
        let isNew = whole.digest != pair.digest
        if !isNew { contents.pairs[entry.id]?.local = entry.rev }
        guard isNew || entry.archived != pair.archived else { return true }
        guard !pair.shared || allowed.contains(entry.id) else { return false }
        var pair = pair
        do {
            if entry.archived {
                if !pair.archived { try await archive(entry.id, pair) }
                return true
            }
            if pair.archived {
                try await connection.writer.setArchived(false, id: pair.remote, rev: pair.rev)
                (pair.archived, pair.rev) = (false, pair.rev + 1)
                contents.pairs[entry.id] = pair
            }
            if isNew {
                pair.rev = try await connection.writer.save(id: pair.remote, base: pair.rev, request: UUID().uuidString, title: whole.title, body: whole.body)
                (pair.local, pair.digest) = (entry.rev, whole.digest)
            }
            pair.shared = false
            contents.pairs[entry.id] = pair
            allowed.remove(entry.id)
            let key = ShelfItem.Key(kind: .doc, id: pair.remote)
            connection.rename(key, whole.title, pair.rev)
            await connection.pages[key]?.open()
        } catch ReadingProblem.refused(409, _) {
            try await compare(pair)
        } catch ReadingProblem.lost {
            try await compare(pair)
        }
        try save()
        return true
    }

    private func archive(_ id: String, _ pair: Pair) async throws {
        guard let connection else { return }
        do {
            try await connection.writer.setArchived(true, id: pair.remote, rev: pair.rev)
            note(id) { ($0.archived, $0.rev, $0.shared) = (true, pair.rev + 1, false) }
            allowed.remove(id)
            connection.forget(.init(kind: .doc, id: pair.remote))
        } catch ReadingProblem.refused(409, _) {
            try await compare(pair)
        } catch ReadingProblem.refused(404, _) {
            contents.pairs[id]?.archived = true
        }
        try save()
    }

    /// The service has another number than this phone thought. Only sharing it changes the number as well.
    private func compare(_ pair: Pair) async throws {
        guard let connection, let id = contents.pairs.first(where: { $0.value.remote == pair.remote })?.key else { return }
        let content = try await connection.client.content(pair.remote)
        try check()
        if content.archived {
            contents.pairs[id]?.rev = content.rev
            contents.pairs[id]?.archived = true
        } else if LocalLibrary.digest(content.title, content.body ?? "") == pair.digest {
            note(id) { ($0.rev, $0.shared, $0.archived) = (content.rev, content.shared == true, false) }
        } else {
            try await take(pair.remote)
            return
        }
        again = true
    }

    // MARK: Choices and notes

    private func joinStates() async throws {
        guard let connection, connection.sync.isOn, let local = connection.session?.local, local.store.problem == nil else { return }
        let entries = Dictionary(uniqueKeysWithValues: try await library.all().map { ($0.id, $0) }), here = local.store, there = connection.store
        for (id, pair) in contents.pairs where !pair.archived && !pair.gone {
            // Highlights only fit the same text.
            guard let entry = entries[id], !entry.archived, entry.rev == pair.local else { continue }
            let own = ShelfItem.Key(kind: .doc, id: id), far = ShelfItem.Key(kind: .doc, id: pair.remote), row = rows[pair.remote]
            let base = pair.state ?? Personal(), listed = row.map { Listed(read: $0.read == true, starred: $0.starred == true, later: $0.later == true, notes: $0.notes ?? 0) }
            let mine = here.record(own).personal(nil), record = there.record(far)
            guard mine != base || record != ReadingRecord() && record.personal(row) != base || listed != nil && listed != pair.listed ?? Listed() else { continue }
            await connection.sync.settle(far)
            try check()
            guard !connection.sync.cutOff else { throw ReadingProblem.unreachable }
            // Only a reading of this article tells what the service has.
            guard there.record(far).version != nil else { continue }
            guard let state = Self.join(here, own, there, far, row, pair.state) else {
                held.append(Held(id: id, title: entry.title, reason: .notes, rev: entry.rev))
                continue
            }
            contents.pairs[id]?.state = state
            if let listed { contents.pairs[id]?.listed = listed }
            await connection.sync.settle(far)
            try check()
            try save()
        }
        await local.refreshLists()
    }

    /// Joins the two records and returns what both have now. Nil, and nothing changed, when a note would be too long.
    private static func join(_ here: ReadingStore, _ own: ShelfItem.Key, _ there: ReadingStore, _ far: ShelfItem.Key, _ row: ShelfItem?, _ base: Personal?) -> Personal? {
        let one = here.record(own), other = there.record(far), mine = one.personal(nil), theirs = other.personal(row)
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
        for highlight in other.highlights + one.highlights where highlight.seal.length > 0 { highlights[highlight.key] = highlight }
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

        func write(_ store: ReadingStore, _ key: ShelfItem.Key, _ now: Personal, _ item: ShelfItem, _ source: ReadingRecord) {
            for (flag, value, old) in [(ReadingFlag.read, result.read, now.read), (.starred, result.starred, now.starred), (.later, result.later, now.later)] where value != old {
                store.set(flag, value, of: item)
            }
            store.change(key) { record in
                record.reflection = result.reflection
                for old in record.highlights where old.seal.length > 0 && result.notes[old.key] == nil {
                    let notes = [old.agreed, old.sent].compactMap { $0 }
                    if !notes.isEmpty { record.removed = (record.removed ?? [:]).merging([old.key: notes]) { $1 } }
                    record.highlights.removeAll { $0.id == old.id }
                }
                for (name, note) in result.notes.sorted(by: { $0.key < $1.key }) {
                    if let index = record.highlights.firstIndex(where: { $0.key == name }) {
                        if record.highlights[index].note != note { (record.highlights[index].note, record.highlights[index].updated) = (note, Date()) }
                    } else if var new = highlights[name] {
                        (new.note, new.agreed, new.sent) = (note, nil, nil)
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
        write(here, own, mine, ShelfItem(kind: .doc, id: own.id, title: "", rev: 0, updated: 0), other)
        write(there, far, theirs, row ?? ShelfItem(kind: .doc, id: far.id, title: "", rev: 0, updated: 0), one)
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

private extension ReadingRecord {
    /// `row` is what the service listed, for choices that this phone knows nothing about.
    func personal(_ row: ShelfItem?) -> LibrarySync.Personal {
        .init(read: read?.value ?? row?.read ?? false, starred: starred?.value ?? row?.starred ?? false, later: later?.value ?? row?.later ?? false, reflection: reflection,
              notes: Dictionary(highlights.filter { $0.seal.length > 0 }.map { ($0.key, $0.note) }) { first, _ in first }, moved: moved)
    }
}
