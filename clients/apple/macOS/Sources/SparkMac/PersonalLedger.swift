import CryptoKit
import Foundation
import SparkCore
import SparkMobile

/// What this Mac remembers about every article that it hands out. The files of the library have no revisions,
/// so changes are found by comparing them with this record.
///
/// Losing it does no harm: everything is compared again by what it is, and nothing counts as deleted because it is unknown.
struct PersonalLedger: Codable, Equatable, Sendable {
    struct Document: Codable, Equatable, Sendable {
        let path, digest: String
        var inode: UInt64
    }

    struct Row: Codable, Equatable, Sendable {
        /// The name on the phone, and what it was made of. Neither ever changes.
        let id, key: String
        var sparkID: String?
        var documents: [Document]
        /// Everything that the article is made of, apart from its files.
        var source = ""
        /// Size and date of the files that it names. A dash for one that is not there.
        var assets = [String: String]()
        /// The marks and choices that this Spark keeps beside the files.
        var own = ""
        var rules = 0
        var text = ""
        var state = MacShare.State()
        /// What the article looked like on a phone, and the token of the text that this was made of. Tablets take larger files.
        var small, large: Prepared?
        /// Since when the file has been missing.
        var missing: Int?
        var isGone: Bool?
        /// When a cable brought it to the phone. Until the first look at the article, which tells whether it changed since.
        var brought: Int?
    }

    struct Prepared: Codable, Equatable, Sendable {
        var content, files, text: String
    }

    /// Another number when articles are made in another way, so that everything is looked at again.
    static let rules = 4
    /// A file that is being replaced or moved is missing for a moment. So long it has to be gone.
    static let patience = 600
    /// So many at once are rather a disk or a folder that is not there.
    static let most = 20

    var version = 1
    var library = UUID().uuidString
    var rows = [Row]()
    /// So many articles are gone at once that the person is asked first.
    var held: [String]?
    /// Answers to devices, so that a request that arrives twice is carried out once. The newest last.
    var answers: [Answer]?
    /// Names of devices for articles that the library had already under another one.
    var aliases: [String: String]?
    /// When devices threw articles away lately, and until when the person allowed more of it.
    var trashed: [Int]?
    var asked: Int?
    var allowed: Int?

    struct Answer: Codable, Equatable, Sendable {
        let request: String
        var outcome: MacShare.Outcome?
        var missed: [String]?
        /// The digest of the file that was about to be written. An answer without a result was cut short by a sudden end.
        var wrote: String?
        /// The article that the library had already, and whether it holds at least as much.
        var same: String?
        var covers: Bool?
    }

    func answer(to request: String) -> Answer? { answers?.last { $0.request == request } }

    mutating func keep(_ answer: Answer) { answers = Array(((answers ?? []).filter { $0.request != answer.request } + [answer]).suffix(1000)) }

    /// Whether a device may throw away one more. Many within an hour are asked about first.
    mutating func mayTrash(of all: Int, now: Int) -> Bool {
        let lately = (trashed ?? []).filter { $0 > now - 3600 }
        trashed = lately
        if lately.count >= Self.most, lately.count * 10 >= all, (allowed ?? 0) < now {
            asked = (asked ?? 0) + 1
            return false
        }
        trashed?.append(now)
        return true
    }

    /// An article as it lies in the folder now.
    struct Source {
        let id: String
        let sparkID: String?
        let documents: [Document]
    }

    /// Which row each article belongs to, by its id. New ones get a row. A row is never used twice.
    mutating func match(_ sources: [Source]) -> [String: Int] {
        var result = [String: Int](), used = Set<Int>()
        func take(_ row: Int, _ source: Source) {
            result[source.id] = row
            used.insert(row)
        }
        var byPath = [String: Int](), byNumber = [String: [Int]](), byInode = [UInt64: [Int]](), byDigest = [String: [Int]]()
        for (index, row) in rows.enumerated() {
            for document in row.documents where byPath[document.path] == nil { byPath[document.path] = index }
            if let number = row.sparkID { byNumber[number, default: []].append(index) }
            if let first = row.documents.first {
                if first.inode != 0 { byInode[first.inode, default: []].append(index) }
                if !first.digest.isEmpty { byDigest[first.digest, default: []].append(index) }
            }
        }
        func isOther(_ row: Int, _ source: Source) -> Bool {
            guard let one = rows[row].sparkID, let other = source.sparkID else { return false }
            return one != other
        }
        for source in sources {
            guard let row = source.documents.lazy.compactMap({ byPath[$0.path] }).first(where: { !used.contains($0) && !isOther($0, source) }) else { continue }
            take(row, source)
        }
        // Renamed or moved. Only when there is no doubt.
        func follow(_ candidates: (Source) -> [Int]?) {
            for source in sources where result[source.id] == nil {
                let free = (candidates(source) ?? []).filter { !used.contains($0) && !isOther($0, source) }
                if free.count == 1 { take(free[0], source) }
            }
        }
        follow { $0.sparkID.flatMap { byNumber[$0] } }
        follow { $0.documents.first.flatMap { byInode[$0.inode] } }
        follow { $0.documents.first.flatMap { byDigest[$0.digest] } }
        var names = Set(rows.map(\.id))
        for source in sources where result[source.id] == nil {
            var key = source.sparkID.flatMap { $0.isEmpty ? nil : $0 } ?? source.id, number = 2
            if names.contains(PhoneCopy.name(key)) { key = source.id }
            while names.contains(PhoneCopy.name(key)) { (key, number) = (source.id + "#\(number)", number + 1) }
            names.insert(PhoneCopy.name(key))
            rows.append(Row(id: PhoneCopy.name(key), key: key, sparkID: source.sparkID, documents: source.documents))
            take(rows.count - 1, source)
        }
        return result
    }

    /// Finds what was deleted. `exists` is asked only for files that no article has any more.
    mutating func bury(but living: Set<Int>, now: Int, exists: (String) -> Bool) {
        var candidates = [Int]()
        for index in rows.indices {
            if living.contains(index) { (rows[index].missing, rows[index].isGone) = (nil, nil); continue }
            guard rows[index].isGone != true, !rows[index].documents.isEmpty else { continue }
            // One that is there and cannot be read is not deleted.
            guard !rows[index].documents.contains(where: { exists($0.path) }) else { rows[index].missing = nil; continue }
            let since = rows[index].missing ?? now
            rows[index].missing = since
            if now - since >= Self.patience { candidates.append(index) }
        }
        if candidates.count > Self.most, candidates.count * 10 > living.count + candidates.count {
            held = candidates.map { rows[$0].id }
            return
        }
        held = nil
        for index in candidates { rows[index].isGone = true }
    }

    /// The person said that these were really deleted.
    mutating func confirm() {
        let ids = Set(held ?? [])
        for index in rows.indices where ids.contains(rows[index].id) && rows[index].missing != nil { rows[index].isGone = true }
        held = nil
    }

    /// The same record for a library that the migration tool made of this one. The names on the phones stay, so nothing comes twice.
    /// A row finds its article by the number there. Until then it has no file, and what has none never counts as deleted.
    /// Of several rows that became one article the first named in `primary` goes on with it. The others count as deleted, so a phone
    /// puts its unchanged copies of them aside.
    func moved(_ numbers: [String: String], primary: [String: String]) -> Self {
        var result = self, taken = Set<String>()
        let order = rows.indices.sorted { one, other in
            func isPrimary(_ index: Int) -> Bool {
                rows[index].documents.contains { document in numbers[document.path].map { primary[$0] == document.path } == true }
            }
            let (a, b) = (isPrimary(one), isPrimary(other))
            return a != b ? a : one < other
        }
        for index in order {
            let number = rows[index].documents.lazy.compactMap { numbers[$0.path] }.first
            let isFirst = number.map { taken.insert($0).inserted } ?? false
            result.rows[index].sparkID = isFirst ? number : nil
            if number != nil, !isFirst { result.rows[index].isGone = true }
            result.rows[index].documents = []
            (result.rows[index].missing, result.rows[index].brought) = (nil, nil)
        }
        result.held = nil
        return result
    }

    /// What a cable brought to the phone before. Its rows get their documents when the library is read.
    mutating func seed(_ brought: [PhoneExport.Row]) {
        var names = Set(rows.map(\.id))
        for row in brought where row.id == PhoneCopy.name(row.key) && names.insert(row.id).inserted {
            rows.append(Row(id: row.id, key: row.key, documents: row.documents.map { .init(path: $0, digest: "", inode: 0) },
                            small: Prepared(content: row.content, files: row.files, text: ""), brought: row.exported))
        }
    }
}

/// The marks and choices that this Spark keeps beside the files of the library.
struct PersonalNotes: Codable, Equatable, Sendable {
    struct Mark: Codable, Equatable, Sendable { let id, quote, before, after, comment: String }
    var starred: Bool?, later: Bool?
    var marks = [Mark]()
    var reading: MacShare.Reading?

    var digest: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { SparkTransport.fingerprint($0) } ?? "?"
    }

    /// Nil for an article that the open library has not read yet.
    static func all(_ articles: [Article], in journal: ReadingJournal) -> [String: Self] {
        let readings = journal.personalReadings()
        return articles.reduce(into: [:]) { result, article in
            guard let id = journal.identity(of: article) else { return }
            var notes = Self(starred: journal.flag("star", id), later: journal.flag("later", id))
            notes.reading = journal.personalReading(id, recent: readings)
            for document in article.documents where journal.annotated(document.path) {
                notes.marks += journal.marks(document.path).map { .init(id: $0.id, quote: $0.quote, before: $0.before, after: $0.after, comment: $0.comment) }
            }
            result[article.id] = notes
        }
    }
}

/// One article of the library, looked at without reading its pictures and other files.
struct PersonalLook: Sendable {
    let text: String
    let assets: [String: String]
    /// What stands in the file itself.
    let inline: MacShare.State
    let state: MacShare.State

    init(_ article: Article, in library: LocalLibrary, notes: PersonalNotes) {
        let trace = PhoneExport.Trace()
        var report = PhoneExport.Report(), left = [PhoneExport.Row.Left]()
        let copy = PhoneExport.article(article, in: library, limit: .max, trace: trace, &report, &left)
        assets = Dictionary(uniqueKeysWithValues: trace.paths.map { ($0, Self.stamp($0, in: library.location.folder)) })
        let title = MacShare.title(article.title), clean = PhoneCopy.clean(copy.body)
        var parts = [title, copy.category, copy.source, copy.summary, copy.author ?? "", copy.link ?? "", copy.track ?? "", copy.role?.rawValue ?? "",
                     "\(copy.number ?? -1) \(copy.seconds) \(copy.isSummarized) \(copy.published?.timeIntervalSince1970 ?? 0)", clean]
        parts += assets.sorted { $0.key < $1.key }.map { $0.key + "\t" + $0.value }
        parts += copy.files.filter { !$0.data.isEmpty }.map { $0.name + "\t" + SparkTransport.fingerprint($0.data) }
        text = String(SparkTransport.fingerprint(Data(parts.joined(separator: "\u{0}").utf8)).prefix(32))

        func written(_ marks: [(quote: String, note: String)]) -> [String] { marks.map { "> " + $0.quote + ($0.note.isEmpty ? "" : "\n\n" + $0.note) } }
        let (marks, lost) = MarkedText.inline(copy.body, title: title, notes: copy.notes)
        var inline = MacShare.State()
        (inline.marks, inline.tags, inline.starred, inline.later) = (marks, copy.tags, copy.starred, copy.later)
        // As the export writes them, so that what came by cable is recognised.
        inline.reflection = ([copy.reflection] + written(lost)).filter { !$0.isEmpty }.joined(separator: "\n\n")
        self.inline = inline
        var state = inline
        state.reading = notes.reading
        (state.starred, state.later) = (notes.starred ?? inline.starred, notes.later ?? inline.later)
        if !notes.marks.isEmpty {
            let page = MarkedText(clean, title: title)
            var homeless = [(quote: String, note: String)]()
            for mark in notes.marks {
                guard let place = page.find(mark.quote, before: mark.before, after: mark.after) else { homeless.append((mark.quote, mark.comment)); continue }
                state.marks.append(.init(key: MacShare.State.own + mark.id, quote: SparkText.nfc(mark.quote), nth: place.nth, count: place.count, note: mark.comment))
            }
            state.reflection = ([inline.reflection] + written(homeless)).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        self.state = state
    }

    static func stamp(_ path: String, in folder: URL) -> String {
        var info = stat()
        guard lstat(folder.appendingPathComponent(path).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return "-" }
        return "\(info.st_size)|\(info.st_mtimespec.tv_sec)"
    }

    /// Everything an article says about itself that does not lie in its own files, such as tags in a list of the library.
    static func source(_ article: Article, _ documents: [PersonalLedger.Document]) -> String {
        let meta = article.meta
        let parts = documents.flatMap { [$0.path, $0.digest] } + article.tags + article.documents.map(\.label) + [
            article.title, article.kind, article.source, article.summary, article.remark, meta.author, meta.episodeURL?.absoluteString ?? "",
            "\(article.wasStarred) \(article.wasLater) \(meta.seconds) \(meta.published?.timeIntervalSince1970 ?? 0) \(meta.collected?.timeIntervalSince1970 ?? 0)"]
        return String(SparkTransport.fingerprint(Data(parts.joined(separator: "\u{0}").utf8)).prefix(32))
    }
}
