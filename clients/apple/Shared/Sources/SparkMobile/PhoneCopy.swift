import Foundation
import SparkCore

/// Writes articles into a folder that has the form of a phone's own library. The Mac makes such a folder from its library,
/// and a cable brings it onto the phone, so nothing has to go through a service.
@MainActor public struct PhoneCopy {
    /// Stand around marked words until their place in the text is known. Private characters that no text of the library has.
    public nonisolated static let opens: Character = "\u{F5A0}", closes: Character = "\u{F5A1}"
    /// Articles with this origin never go on to a service.
    nonisolated static let origin = "mac"

    public struct Article: Sendable {
        public struct File: Sendable {
            public let name: String
            public let data: Data
            public init(name: String, data: Data) { (self.name, self.data) = (name, data) }
        }
        /// The same article always has the same one, so that it is copied once.
        public var key = ""
        public var title = "", category = "", source = "", summary = ""
        /// With `opens` and `closes` around every marked passage.
        public var body = ""
        public var files = [File]()
        /// The notes of the marks, in their order.
        public var notes = [String]()
        public var reflection = ""
        public var tags = [String]()
        public var starred = false, later = false
        public var opened: Date?
        public var updated = Date(), created = Date()
        public var published: Date?
        public var link: String?, author: String?
        /// Of a talk at a meeting: its track, and its number in the list of the meeting.
        public var track: String?, number: Int?
        /// A page about a meeting rather than a talk at it.
        public var role: MeetingRole?
        public var seconds = 0
        public var isSummarized = false
        public init() {}
    }

    public struct Tally: Sendable, Equatable {
        public var added = 0, repaired = 0, known = 0, marks = 0, unplaced = 0, feeds = 0, leftFeeds = 0
    }

    /// What the phone holds of an article as it came from here, for the Mac's own record of it.
    public struct Written: Sendable {
        public let id, content, files: String
        public var isRepaired = false
    }

    public private(set) var tally = Tally()
    private let library: LocalLibrary
    private let store: ReadingStore

    /// `root` is the folder `Local` of the phone, or a new one.
    public init(root: URL) {
        library = LocalLibrary(root)
        store = ReadingStore(folder: library.notes, identity: .init(service: "local", workspace: LocalLibrary.info.workspace, member: LocalLibrary.info.member))
        store.standsAlone = true
    }

    public nonisolated static func name(_ key: String) -> String { "mac-" + SparkTransport.fingerprint(Data(key.utf8)).prefix(40) }

    public func has(_ key: String) async throws -> Bool { try await library.entry(Self.name(key)) != nil }
    /// Counts one that is there already and stays.
    public mutating func pass() { tally.known += 1 }

    /// Where an article stands in its meeting or its show, said by the library it came from. A list of these lies beside the articles
    /// after a cable brought it, and the library takes it in when it opens. So nothing else on the phone is written from outside.
    public struct Place: Codable, Sendable, Equatable {
        /// `places.json` in the folder of the library.
        public static let file = "places.json"
        public var source: String
        public var track: String?, number: Int?, role: String?
        public init(source: String, track: String? = nil, number: Int? = nil, role: MeetingRole? = nil) {
            (self.source, self.track, self.number, self.role) = (source, track, number, role?.rawValue)
        }
    }

    /// Nil for one that is there already and was changed or thrown away there since.
    @discardableResult public mutating func add(_ article: Article, repairs: Bool = false) async throws -> Written? {
        let id = Self.name(article.key), clean = Self.clean(article.body)
        if let there = try await library.entry(id) {
            tally.known += 1
            // Untouched since it was written, so what lies there is what was written, also after an export that stopped halfway.
            guard there.rev == 1, there.origin == Self.origin, let body = try await library.whole(id)?.body else { return nil }
            // A picture that lies there may be gone from the web by now.
            if repairs, !there.archived, body != clean, PagePictures.references(in: clean).count <= PagePictures.references(in: body).count {
                let new = try await library.refill(id, body: clean, files: article.files.map { ($0.name, $0.data) })
                let marks = Self.highlights(article.body, clean: clean, title: there.title, notes: article.notes, at: article.opened ?? article.updated).placed
                guard store.change(.init(kind: .doc, id: id), { $0.highlights = Self.moved($0.highlights, to: marks) }) else { throw LocalLibrary.Problem.closed }
                tally.repaired += 1
                var written = Self.written(new, clean)
                written.isRepaired = true
                return written
            }
            return Self.written(there, body)
        }
        // Also one that the person has thrown away on the phone.
        if try await library.deleted(id) != nil {
            tally.known += 1
            return nil
        }
        let title = article.title.short(300)
        let (marks, lost) = Self.highlights(article.body, clean: clean, title: title, notes: article.notes, at: article.opened ?? article.updated)
        var entry = LocalLibrary.Entry(id: id, title: title, rev: 1, created: Int(article.created.timeIntervalSince1970), updated: Int(article.updated.timeIntervalSince1970),
                                       category: LocalLibrary.categories.contains(article.category) ? article.category : "随手记", source: String(article.source.prefix(200)),
                                       summary: article.summary.isEmpty ? LocalLibrary.excerpt(clean) : article.summary.short(160),
                                       files: article.files.map { .init(name: $0.name, digest: SparkTransport.fingerprint($0.data), size: $0.data.count) })
        (entry.link, entry.author, entry.origin) = (article.link, article.author, Self.origin)
        entry.published = article.published.map { Int($0.timeIntervalSince1970) }
        entry.seconds = article.seconds > 0 ? article.seconds : nil
        (entry.track, entry.number, entry.role) = (article.track?.short(200), article.number, article.role?.rawValue)
        entry.writer = article.isSummarized ? "Spark 1.0" : nil
        try await library.create(entry, body: clean, files: article.files.map(\.data))
        // Words that have no place on the page any more stay with the thoughts about the article.
        let reflection = ([article.reflection] + lost.map { "> " + $0.quote + ($0.note.isEmpty ? "" : "\n\n" + $0.note) }).filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard store.change(.init(kind: .doc, id: id), {
            $0.highlights = marks
            $0.reflection = reflection
            if !article.tags.isEmpty { $0.setTags(article.tags) }
            if article.starred { $0.starred = LocalFlag(value: true, was: false) }
            if article.later { $0.later = LocalFlag(value: true, was: false) }
            if let opened = article.opened { ($0.read, $0.moved, $0.stayed) = (LocalFlag(value: true, was: false), opened, opened) }
        }) else { throw LocalLibrary.Problem.closed }
        tally.added += 1
        tally.marks += marks.count
        tally.unplaced += lost.count
        return Self.written(entry, clean)
    }

    /// The marks of the phone at their places in the new text. Their notes stay, and so does every mark that was made there.
    static func moved(_ old: [Highlight], to new: [Highlight]) -> [Highlight] {
        var result = old
        for (seal, places) in Dictionary(grouping: new, by: \.seal.digest) {
            let same = old.indices.filter { old[$0].seal.digest == seal }
            // Another mark of the same words was made or taken away, so nobody can tell which is which. The words are searched for then.
            guard same.count == places.count else { continue }
            for (index, place) in zip(same, places) {
                let mark = old[index]
                var moved = Highlight(id: mark.id, section: mark.section, paragraph: place.paragraph, leaf: place.leaf, start: place.start, seal: mark.seal,
                                      quote: mark.quote, note: mark.note, created: mark.created, updated: mark.updated)
                (moved.name, moved.agreed, moved.sent, moved.doubled, moved.origin) = (mark.name, mark.agreed, mark.sent, mark.doubled, mark.origin)
                moved.occurrenceCount = mark.occurrenceCount ?? place.occurrenceCount
                result[index] = moved
            }
        }
        return result
    }

    private static func written(_ entry: LocalLibrary.Entry, _ body: String) -> Written {
        Written(id: entry.id, content: LocalLibrary.digest(entry.title, body), files: LocalLibrary.digest(of: entry.files.map { ($0.name, $0.digest) }))
    }

    /// Takes the list of Spark 1.0. The phone does not ask these sources by itself, because another place already does.
    public mutating func add(subscriptions data: Data) throws {
        guard let list = FeedSource.list(data) else { throw LocalLibrary.Problem.missing }
        let feeds = Subscriptions(library: library, load: { _ in throw URLError(.notConnectedToInternet) })
        tally.feeds = try feeds.keep(list.feeds)
        tally.leftFeeds = list.left
    }

    public func finish() throws {
        store.flush()
        if store.problem != nil { throw LocalLibrary.Problem.disk }
    }

    // MARK: Marks

    nonisolated static func highlights(_ marked: String, clean: String, title: String, notes: [String], at date: Date, in page: MarkedText? = nil) -> (placed: [Highlight], lost: [(quote: String, note: String)]) {
        guard marked.contains(opens) else { return ([], []) }
        let open = opens.unicodeScalars.first!, close = closes.unicodeScalars.first!
        // Inline export builds its own occurrence index. Only persisted imports need totals here.
        let importing = page == nil
        var totals = [String: Int]()
        let page = page ?? MarkedText(clean, title: title), passages = page.passages, texts = page.texts
        func text(_ scalars: some Collection<UnicodeScalar>) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars)
            return String(view)
        }
        // Where the marks stand when the text is read with them in it. The place counts only if the same words stand there without them.
        var places = [Int: (passage: Int, start: Int, quote: [UnicodeScalar])]()
        // Reading a paragraph is slow, so only those with a mark are read once more.
        let known = Dictionary(zip(passages.map(\.source), texts), uniquingKeysWith: { first, _ in first })
        let before = Passage.all(in: ArticleBlock.parse(marked, title: title)).map { known[$0.source] ?? MarkedText.scalars($0.source) }
        let count = marked.unicodeScalars.count { $0 == open }
        if before.count == passages.count, before.reduce(0, { $0 + $1.count { $0 == open } }) == count {
            var number = 0
            for (index, scalars) in before.enumerated() {
                var position = 0, start: Int?, quote = [UnicodeScalar]()
                for scalar in scalars {
                    if scalar == open { (start, quote) = (position, []) } else if scalar == close {
                        if let begin = start, !quote.isEmpty, begin + quote.count <= texts[index].count, Array(texts[index][begin..<(begin + quote.count)]) == quote {
                            places[number] = (index, begin, quote)
                        }
                        number += 1
                        start = nil
                    } else {
                        position += 1
                        if start != nil { quote.append(scalar) }
                    }
                }
            }
        }
        var placed = [Highlight](), lost = [(quote: String, note: String)]()
        for (number, part) in marked.split(separator: opens, omittingEmptySubsequences: false).dropFirst().enumerated() {
            let note = notes.indices.contains(number) ? notes[number] : ""
            let place: (passage: Int, start: Int, quote: [UnicodeScalar])
            if let located = places[number] {
                place = located
            } else {
                let quote = ArticleText.plain(String(part.prefix { $0 != closes }))
                let words = Array(quote.unicodeScalars), seal = PassageSeal(words)
                let found = words.isEmpty ? [] : texts.indices.flatMap { index in seal.places(in: texts[index]).map { (index, $0) } }
                guard found.count == 1 else { lost.append((quote, note)); continue }
                place = (found[0].0, found[0].1, words)
            }
            let passage = passages[place.passage]
            let seal = PassageSeal(place.quote)
            if importing, totals[seal.digest] == nil {
                totals[seal.digest] = texts.reduce(0) { $0 + seal.places(in: $1).count }
            }
            placed.append(Highlight(id: UUID(), section: .body, paragraph: passage.paragraph, leaf: passage.leaf, start: place.start,
                                    seal: seal, quote: text(place.quote), note: note, created: date, updated: date, occurrenceCount: totals[seal.digest]))
        }
        return (placed, lost)
    }
}

extension Subscriptions {
    /// Keeps a list without asking the sources, now or later by itself. The number of those that were not there yet.
    func keep(_ rows: [FeedSource.Listed]) throws -> Int {
        guard open() else { throw LocalLibrary.Problem.closed }
        // On a phone that has some already, the person has decided.
        if feeds.isEmpty { isAutomatic = false }
        var count = 0
        for row in rows where !feeds.contains(where: { $0.address == row.address || $0.feed == row.address }) {
            guard save(Feed(title: String(row.title.prefix(200)), kind: row.kind, group: row.group, address: row.address, start: 1)) else { throw LocalLibrary.Problem.disk }
            count += 1
        }
        return count
    }
}

extension PhoneCopy.Article {
    /// Stands for an attachment while the text is taken apart. No address on any network.
    private static let own = "https://attachment.invalid/"

    /// The phone draws only pictures that lie in the article and stand on a line of their own.
    public func illustrated(load: @escaping Subscriptions.Load) async -> (article: Self, stored: Int, missing: Int) {
        guard body.contains("![") else { return (self, 0, 0) }
        var new = self
        new.body = Self.settled(body)
        var stored = 0
        var pictures = PagePictures(load: load)
        pictures.skipsAds = false
        // Every round takes as many as a clip may have.
        for round in 1...8 {
            let count = PagePictures.references(in: new.body).count
            if count == 0 { break }
            var taken = await pictures.take(new.body, of: link, beside: [], isNew: true)
            for file in taken.files {
                let name = "网页-\(round)-" + file.name
                taken.text = taken.text.replacing("](<\(file.name)>)", with: "](<\(name)>)")
                new.files.append(.init(name: name, data: file.data))
            }
            (new.body, stored) = (taken.text, stored + taken.files.count)
            if PagePictures.references(in: new.body).count == count { break }
        }
        return (new, stored, PagePictures.references(in: new.body).count)
    }

    static func settled(_ body: String) -> String {
        var text = PagePictures.apart(body.replacing("](attachments/", with: "](" + own))
        for reference in PagePictures.references(in: text).reversed() where !reference.isAlone && reference.address.hasPrefix(own) {
            let picture = String(text[reference.range]), end = PagePictures.end(of: reference, in: text)
            text.insert(contentsOf: "\n\(reference.quote)\n\(reference.quote)\(picture)", at: end)
            text.removeSubrange(reference.range)
        }
        return text.replacing("](" + own, with: "](attachments/")
    }
}

extension LocalLibrary {
    /// Writes the first text of an article again. Only while the app does not run, for an article that nobody has changed.
    func refill(_ id: String, body: String, files: [(name: String, data: Data)]) throws -> Entry {
        guard var entry = try entry(id), entry.rev == 1 else { throw Problem.missing }
        entry.files = try add(files, to: id)
        do { try Data(body.utf8).write(to: folder(id).appending(path: Self.body(1)), options: Self.options) } catch { throw Problem.disk }
        try save(entry)
        return entry
    }
}
