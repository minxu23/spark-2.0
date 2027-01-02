import Foundation
import SparkCore
import SparkMobile

/// Reads the library that this Mac hands out, finds what changed, and makes the articles as a phone wants them.
/// It only reads the library. The reading state is asked for, because the open window owns it.
actor PersonalCatalog {
    typealias Notes = @MainActor @Sendable ([Article]) -> [String: PersonalNotes]

    /// Puts a file into the trash of the Mac.
    typealias Discard = @Sendable (URL) throws -> Void
    static let trash: Discard = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    enum Problem: Error { case unknown }

    struct Tally: Equatable, Sendable {
        var articles = 0, held = 0, asked = 0
    }

    let location: LibraryLocation
    let store: PersonalStore
    /// Copies of what is on its way to a device, and pictures from the web. All of it can be made again.
    let caches: URL
    let load: Subscriptions.Load
    private let notes: Notes
    let discard: Discard
    let now: @Sendable () -> Date
    var ledger: PersonalLedger?
    var library: LocalLibrary?
    private var files = ""
    /// The articles that can be handed out, by the names that a phone gives them, the newest first.
    var living = [(id: String, row: Int, article: Int)]()
    var places = [String: Int]()
    var checked: Date?
    private var checking: Task<Void, Error>?

    static let freshness: TimeInterval = 45
    static let room: Int64 = 2 * 1024 * 1024 * 1024

    init(_ location: LibraryLocation, store: PersonalStore, caches: URL, load: @escaping Subscriptions.Load = Subscriptions.network,
         now: @escaping @Sendable () -> Date = { Date() }, discard: @escaping Discard = trash, notes: @escaping Notes) {
        (self.location, self.store, self.caches, self.now, self.notes) = (location, store, caches, now, notes)
        self.discard = discard
        self.load = Self.keeping(PhoneExport.photos(load), in: caches.appendingPathComponent("Web"))
    }

    var name: String { Self.name(location) }
    static func name(_ location: LibraryLocation) -> String {
        "library-" + SparkTransport.fingerprint(Data(location.readingStorageID.utf8)).prefix(32) + ".json"
    }
    /// An export for a phone that was made before there was this service. Whoever installs Spark lays it there.
    static let brought = "phone-ledger.json"

    /// Where the research projects of the shared library are. Nil before the first look.
    var research: InvestmentFiles? { library.map { InvestmentFiles($0.location, prefix: $0.prefix) } }

    var tally: Tally { Tally(articles: living.count, held: ledger?.held?.count ?? 0, asked: ledger?.asked ?? 0) }
    var isReady: Bool { library != nil }

    /// Looks for changes, unless that was just done. Several devices that ask at once wait for the same look.
    func refresh(always: Bool = false) async throws {
        if let checking { return try await checking.value }
        if !always, library != nil, let checked, now().timeIntervalSince(checked) < Self.freshness { return }
        let task = Task { try await look() }
        checking = task
        defer { checking = nil }
        try await task.value
        checked = now()
    }

    /// Gives the memory back when no device asked for some time.
    func rest() {
        guard checking == nil else { return }
        (library, living, places, files) = (nil, [], [:], "")
    }

    func confirmDeletions() throws {
        guard ledger?.held != nil else { return }
        ledger?.confirm()
        try store.write(ledger, name)
    }

    private func look() async throws {
        var ledger: PersonalLedger
        if let known = self.ledger { ledger = known } else if let read = try store.read(PersonalLedger.self, name) { ledger = read } else {
            ledger = PersonalLedger()
            if let brought = try store.read([PhoneExport.Row].self, Self.brought) { ledger.seed(brought) }
        }
        let preview = try await LocalLibrary.scan(location)
        let files = Self.stamp(preview)
        let library: LocalLibrary
        // Reading all texts again is left out when no file changed.
        if let known = self.library, files == self.files { library = known } else { library = try await LocalLibrary.load(preview, replacing: self.library, indexing: false, zeros: true) }
        let notes = await notes(library.articles)
        let seconds = Int(now().timeIntervalSince1970)
        // Apart from this actor, which goes on answering for files meanwhile.
        let old = ledger
        let (new, living) = try await Task.detached(priority: .utility) { try Self.compare(old, library, notes, now: seconds) }.value
        if new != self.ledger { try store.write(new, name) }
        (self.ledger, self.library, self.files, self.living) = (new, library, files, living)
        places = Dictionary(uniqueKeysWithValues: living.enumerated().map { ($1.id, $0) })
        trim()
    }

    private static func stamp(_ preview: LibraryPreview) -> String {
        let lines = preview.files.map { "\($0.relative)\t\($0.date.timeIntervalSince1970)\t\($0.inode)\t\($0.size)" } + preview.assets.map { "\($0.key)\t\($0.value)" }.sorted()
        return SparkTransport.fingerprint(Data(lines.joined(separator: "\n").utf8))
    }

    private static func compare(_ old: PersonalLedger, _ library: LocalLibrary, _ notes: [String: PersonalNotes], now: Int) throws -> (PersonalLedger, [(id: String, row: Int, article: Int)]) {
        var ledger = old
        // In the order of their ids, so that of two files with the same number the same one keeps it every time.
        let order = library.articles.indices.sorted { library.articles[$0].id < library.articles[$1].id }
        var sources = [PersonalLedger.Source](), seen = Set<String>(), numbers = [String: Int]()
        for index in order {
            let article = library.articles[index]
            let documents = article.documents.compactMap { document in
                library.records[document.path].map { PersonalLedger.Document(path: document.path, digest: $0.digest.map { String(format: "%02x", $0) }.joined(), inode: $0.inode) }
            }
            guard !documents.isEmpty, seen.insert(article.id).inserted else { continue }
            numbers[article.id] = index
            sources.append(.init(id: article.id, sparkID: article.sparkID.flatMap { $0.isEmpty ? nil : $0 }, documents: documents))
        }
        let matched = ledger.match(sources)
        var living = [(id: String, row: Int, article: Int)]()
        let jobs = sources.compactMap { source in
            matched[source.id].flatMap { place in numbers[source.id].map { (source: source, place: place, index: $0) } }
        }
        // The first look at a large library takes long, so every core helps. No two of them have the same row.
        var rows = jobs.map { ledger.rows[$0.place] }
        rows.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            DispatchQueue.concurrentPerform(iterations: jobs.count) { number in
                let job = jobs[number]
                autoreleasepool { look(&buffer[number], job.source, library.articles[job.index], library, notes[job.source.id]) }
            }
        }
        for (job, row) in zip(jobs, rows) {
            ledger.rows[job.place] = row
            living.append((row.id, job.place, job.index))
        }
        // Without its folder everything would seem to be deleted.
        if (try? LibraryLocation(library.location.folder)) == library.location {
            ledger.bury(but: Set(matched.values), now: now) { path in
                var info = stat()
                return lstat(library.location.folder.appendingPathComponent(path).path, &info) == 0 || errno != ENOENT
            }
        }
        let dates = library.articles.map { $0.modified ?? .distantPast }
        living.sort { (dates[$0.article], $0.id) > (dates[$1.article], $1.id) }
        return (ledger, living)
    }

    /// Makes the article only when something about it changed.
    private static func look(_ row: inout PersonalLedger.Row, _ source: PersonalLedger.Source, _ article: Article, _ library: LocalLibrary, _ notes: PersonalNotes?) {
        let stamp = PersonalLook.source(article, source.documents), folder = library.location.folder
        // The state of a file that the open library does not know yet stays as it was.
        let own = notes?.digest ?? (row.own.isEmpty ? PersonalNotes().digest : row.own)
        let isSame = row.source == stamp && row.own == own && row.rules == PersonalLedger.rules && row.assets.allSatisfy { PersonalLook.stamp($0.key, in: folder) == $0.value }
        (row.documents, row.sparkID) = (source.documents, source.sparkID)
        guard !isSame else { return }
        let look = PersonalLook(article, in: library, notes: notes ?? PersonalNotes()), first = row.state.first
        if let brought = row.brought {
            let dates = source.documents.map { Int(library.records[$0.path]?.date.timeIntervalSince1970 ?? .infinity) }
                + look.assets.values.compactMap { $0.split(separator: "|").last.flatMap { Int($0) } }
            if dates.allSatisfy({ $0 <= brought }) {
                row.small?.text = look.text
                row.state.first = look.inline.isEmpty ? nil : .init(look.inline)
            }
            row.brought = nil
        }
        let isKnown = notes != nil || row.text.isEmpty
        (row.source, row.assets, row.rules, row.text) = (stamp, look.assets, PersonalLedger.rules, look.text)
        guard isKnown else { row.own = ""; return }
        let begun = row.state.first ?? first
        (row.own, row.state) = (own, look.state)
        row.state.first = begun
    }

    // MARK: Answers

    func list(large: Bool, since: String, name: String) throws -> MacShare.Library {
        guard let ledger, library != nil else { throw Problem.unknown }
        let rows = living.map { one in
            let row = ledger.rows[one.row], made = large ? row.large : row.small
            // What a cable brought is the same on every device that has it.
            let known = (made ?? row.small).map { MacShare.Known(content: $0.content, files: $0.files, isCurrent: $0.text == row.text) }
            return MacShare.Row(id: row.id, text: row.text, state: row.state.token, known: known)
        }
        let gone = ledger.rows.filter { $0.isGone == true }.map(\.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let stamp = SparkTransport.fingerprint(try encoder.encode(MacShare.Library(library: ledger.library, name: "", stamp: large ? "large" : "", items: rows.map {
            // Handing an article out changes what is known of it and nothing else.
            var row = $0
            row.known = nil
            return row
        }, gone: gone)))
        var list = MacShare.Library(library: ledger.library, name: name, stamp: stamp,
                                    items: stamp == since ? nil : rows, gone: stamp == since ? nil : gone)
        list.supportsReading = true
        list.dropped = RemovedPictures.own(in: location.folder)
        return list
    }

    func states(_ ids: [String]) throws -> MacShare.States {
        guard let ledger else { throw Problem.unknown }
        return .init(items: ids.reduce(into: [:]) { result, id in
            guard let place = places[id] else { return }
            let state = ledger.rows[living[place].row].state
            result[id] = .init(token: state.token, state: state)
        })
    }

    func article(_ id: String, large: Bool) async throws -> MacShare.Article {
        guard let place = places[id], let library, let row = ledger?.rows[living[place].row] else { throw Problem.unknown }
        let article = library.articles[living[place].article], load = load, folder = caches.appendingPathComponent("Files")
        let made = try await Task.detached(priority: .userInitiated) {
            var report = PhoneExport.Report(), left = [PhoneExport.Row.Left]()
            let copy = PhoneExport.article(article, in: library, limit: large ? MacShare.largestThere : MacShare.largest, &report, &left)
            let whole = await copy.illustrated(load: load).article
            let answer = MacShare.Article(whole, id: id, text: row.text, left: left.compactMap { left in left.size.map { .init(name: left.name, size: $0) } })
            let manager = FileManager.default
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for (file, data) in zip(answer.files, whole.files) {
                let target = folder.appendingPathComponent(file.digest)
                // A new date keeps it from being cleared away while a device still loads it.
                if (try? manager.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)) == nil { try data.data.write(to: target, options: .atomic) }
            }
            return answer
        }.value
        // The library may have been read again meanwhile.
        if let place = places[id], ledger?.rows[living[place].row].text == row.text {
            let known = PersonalLedger.Prepared(content: made.known.content, files: made.known.files, text: row.text)
            if large { ledger?.rows[living[place].row].large = known } else { ledger?.rows[living[place].row].small = known }
        }
        return made
    }

    /// Only of files that were handed out with an article.
    func part(of digest: String, from offset: Int) throws -> Data {
        guard digest.wholeMatch(of: /[0-9a-f]{64}/) != nil, offset >= 0,
              let handle = try? FileHandle(forReadingFrom: caches.appendingPathComponent("Files").appendingPathComponent(digest)) else { throw Problem.unknown }
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: MacShare.part), !data.isEmpty else { throw Problem.unknown }
        return data
    }

    /// What was made for a device is written down, so that the next device does not ask for what it has.
    func keep() { if let ledger { try? store.write(ledger, name) } }

    // MARK: Copies

    private func trim() {
        let manager = FileManager.default, keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        var all = [(url: URL, date: Date, size: Int64)]()
        for folder in ["Files", "Web"] {
            for url in (try? manager.contentsOfDirectory(at: caches.appendingPathComponent(folder), includingPropertiesForKeys: Array(keys))) ?? [] {
                guard let info = try? url.resourceValues(forKeys: keys) else { continue }
                all.append((url, info.contentModificationDate ?? .distantPast, Int64(info.fileSize ?? 0)))
            }
        }
        var size = all.reduce(0) { $0 + $1.size }
        for one in all.sorted(by: { $0.date < $1.date }) where size > Self.room {
            // A device may be loading it.
            guard one.date.timeIntervalSinceNow < -3600 else { break }
            try? manager.removeItem(at: one.url)
            size -= one.size
        }
    }

    private struct Page: Codable { let address, lasting: URL; let data: Data }

    /// A picture that was loaded once is there for every device, also after it left the web.
    private static func keeping(_ load: @escaping Subscriptions.Load, in folder: URL) -> Subscriptions.Load {
        { request in
            guard let address = request.url?.absoluteString else { return try await load(request) }
            let place = folder.appendingPathComponent(SparkTransport.fingerprint(Data(address.utf8)))
            if let page = (try? Data(contentsOf: place)).flatMap({ try? PropertyListDecoder().decode(Page.self, from: $0) }) { return .init(page.data, page.address, lasting: page.lasting) }
            let answer = try await load(request)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? encoder.encode(Page(address: answer.address, lasting: answer.lasting, data: answer.data)).write(to: place, options: .atomic)
            return answer
        }
    }
}
