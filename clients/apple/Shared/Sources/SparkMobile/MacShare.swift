import Foundation
import SparkCore

/// What the library of the person's own Mac and a phone or tablet of the same person say to each other.
/// The Mac answers and the device asks. Nothing here names an account, because both belong to one person.
public enum MacShare {
    /// 8840 from the release on, like the other ports of Spark that have four digits then.
    public static let port: UInt16 = 18764
    /// The port on the iPhone or iPad that the Mac dials over the cable.
    public static let cablePort: UInt16 = 18765
    public static let largest: Int64 = 60 * 1024 * 1024
    /// For an iPad or a Duo.
    public static let largestThere: Int64 = 150 * 1024 * 1024
    /// As much of a file as goes into one answer.
    public static let part = 4 * 1024 * 1024
    /// So many states go into one answer.
    public static let batch = 200

    /// As a phone keeps it.
    public static func title(_ title: String) -> String { title.short(300) }

    public enum Operation: String, Sendable {
        case library, states, article, file, put, change, note
        case research, researchGet = "research_get", researchPut = "research_put"
        case feeds
        /// A batch that a device hands to the Mac: where it would go, the batch itself, and how far it is.
        case taskConditions = "task_conditions", taskSubmit = "task_submit", taskStatus = "task_status", taskCancel = "task_cancel", taskRetry = "task_retry"
    }

    /// One subscription, as both sides need it to begin. What a person changes about it later stays on that side.
    public struct Feed: Codable, Sendable, Equatable {
        /// Every address that it is known by. The first one is the one to ask.
        public var addresses: [String]
        public var title, kind, group: String
        public var skipsShorts: Bool
        /// Whether a person said so, or the kind of the source did. An older build does not tell.
        public var shortsChosen: Bool?
        /// What a person said about short videos there. From an older build only 「skip」 can be taken for that.
        public var shorts: Bool? {
            // A programme that skips without saying who chose does what its kind does anyway.
            guard let shortsChosen else { return skipsShorts && kind != "播客" ? true : nil }
            return shortsChosen ? skipsShorts : nil
        }
        /// Only the Mac says this, and only of a source of 「信息」: it is not checked on its own there. A device follows when this changes.
        public var manual: Bool?
        public init(addresses: [String], title: String, kind: String, group: String, skipsShorts: Bool, shortsChosen: Bool? = nil, manual: Bool? = nil) {
            self.shortsChosen = shortsChosen
            (self.addresses, self.title, self.kind, self.group, self.skipsShorts, self.manual) = (addresses, title, kind, group, skipsShorts, manual)
        }
    }

    /// What a device did with its subscriptions. With nothing in it, it only asks for the list.
    public struct FeedChange: Codable, Sendable, Equatable {
        /// Whether short videos of a source that both have are skipped, where a device changed that.
        public struct Shorts: Codable, Sendable, Equatable {
            public var addresses: [String]
            public var skips: Bool
            public init(addresses: [String], skips: Bool) { (self.addresses, self.skips) = (addresses, skips) }
        }
        public var shorts: [Shorts]?
        public var add: [Feed]
        /// The addresses of each one that a person left there.
        public var remove: [[String]]
        public init(add: [Feed] = [], remove: [[String]] = [], shorts: [Shorts]? = nil) { (self.add, self.remove, self.shorts) = (add, remove, shorts) }
    }

    /// The subscriptions of the Mac after that. One that is missing was only left there when `gone` names it.
    public struct Feeds: Codable, Sendable, Equatable {
        public var feeds: [Feed]
        /// The addresses of what a person left.
        public var gone: [String]
        /// How many stay on the Mac because their address is a key, and how many because only the Mac can read them.
        public var secret, unreadable: Int
        public init(feeds: [Feed], gone: [String], secret: Int = 0, unreadable: Int = 0) { (self.feeds, self.gone, self.secret, self.unreadable) = (feeds, gone, secret, unreadable) }
    }

    /// The research projects of the Mac's library, by what each side has of them. Only the names of commits and texts.
    public struct Studies: Codable, Sendable, Equatable {
        public struct Project: Codable, Sendable, Equatable {
            /// The name of its folder on the Mac.
            public var id: String
            /// `ResearchLog.mark` of each line, by the id of the commit.
            public var lines: [String: String]
            /// The digests of the frozen texts that are there.
            public var texts: [String]
            public init(id: String, lines: [String: String], texts: [String]) { (self.id, self.lines, self.texts) = (id, lines, texts) }
        }
        public var projects: [Project]
        public init(projects: [Project]) { self.projects = projects }
    }

    /// Lines of one project, or one of its texts.
    public struct StudyPart: Codable, Sendable, Equatable {
        public var lines: [String]
        public var text: Data?
        public init(lines: [String] = [], text: Data? = nil) { (self.lines, self.text) = (lines, text) }
    }

    /// About as much as goes into one request to the Mac, which takes three megabytes.
    public static let studyBatch = 1024 * 1024

    /// One article in the list. Each token says only whether something is the same as before. None is higher than another.
    public struct Row: Codable, Sendable, Equatable {
        public var id: String
        public var text: String
        /// Empty when the person has never done anything with the article on the Mac.
        public var state: String
        /// What the article looked like when it was brought to the phone by cable or was last handed out, where the Mac knows.
        public var known: Known?

        public init(id: String, text: String, state: String, known: Known? = nil) { (self.id, self.text, self.state, self.known) = (id, text, state, known) }
    }

    public struct Known: Codable, Sendable, Equatable {
        /// `LocalLibrary.digest` of the title with the text, and of the files.
        public var content, files: String
        /// Whether the article on the Mac is still the one with these digests.
        public var isCurrent: Bool
        public init(content: String, files: String, isCurrent: Bool) { (self.content, self.files, self.isCurrent) = (content, files, isCurrent) }
    }

    public struct Library: Codable, Sendable, Equatable {
        /// Another one when the Mac shares another folder, or lost its record of this one.
        public var library: String
        public var name: String
        /// Stands for the whole list. A device that has it gets no rows.
        public var stamp: String
        /// Nil when the device has this list already.
        public var items: [Row]?
        /// Articles that were deleted on the Mac.
        public var gone: [String]?
        public var supportsReading: Bool?
        /// Pictures that were taken out on the Mac. What a device collects comes without them.
        public var dropped: [String]?

        public init(library: String, name: String, stamp: String, items: [Row]? = nil, gone: [String]? = nil, supportsReading: Bool? = nil) {
            self.supportsReading = supportsReading
            (self.library, self.name, self.stamp, self.items, self.gone) = (library, name, stamp, items, gone)
        }
    }

    public struct Reading: Codable, Equatable, Sendable {
        public let fraction: Double
        /// Unix milliseconds.
        public let updated: Int64
        public init(fraction: Double, updated: Int64) {
            self.fraction = fraction
            self.updated = updated
        }
        public var isValid: Bool {
            (0...1).contains(fraction) && updated > 0 && updated <= Int64(Date().timeIntervalSince1970 * 1000) + 300_000
        }
    }

    /// What the person did with an article on the Mac.
    public struct State: Codable, Sendable, Equatable {
        public struct Mark: Codable, Sendable, Equatable {
            /// Stays the same as long as it is the same mark.
            public var key: String
            public var quote: String
            /// Which of the places with these words, and how many there are.
            public var nth, count: Int
            public var note: String
            public init(key: String, quote: String, nth: Int, count: Int, note: String) { (self.key, self.quote, self.nth, self.count, self.note) = (key, quote, nth, count, note) }
        }
        /// What a cable brought along with the article, as the Mac wrote it down then. Without it a mark that is missing on the phone
        /// could be a new one or one that was taken away there.
        public struct First: Codable, Sendable, Equatable {
            /// The keys of the marks, with their notes.
            public var marks: [String: String]
            public var reflection: String
            public var tags: [String]
            public var starred, later: Bool
            public init(_ state: State) {
                marks = Dictionary(state.marks.map { ($0.key, $0.note) }, uniquingKeysWith: { first, _ in first })
                (reflection, tags, starred, later) = (state.reflection, state.tags, state.starred, state.later)
            }
        }
        public var marks = [Mark]()
        public var reflection = ""
        public var tags = [String]()
        public var starred = false, later = false
        public var reading: Reading?
        public var first: First?
        public init() {}

        /// Marks that stand in the file itself, as Spark 1.0 wrote them, and those that this Spark keeps beside it.
        public static let inline = "t:", own = "m:"
        public var isEmpty: Bool { reading == nil && marks.isEmpty && reflection.isEmpty && tags.isEmpty && !starred && !later }

        public var token: String {
            guard !isEmpty || first != nil else { return "" }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(self)).map { String(SparkTransport.fingerprint($0).prefix(32)) } ?? "?"
        }
    }

    public struct States: Codable, Sendable {
        public struct One: Codable, Sendable {
            public var token: String
            public var state: State
            public init(token: String, state: State) { (self.token, self.state) = (token, state) }
        }
        public var items: [String: One]
        public init(items: [String: One]) { self.items = items }
    }

    public struct Article: Codable, Sendable, Equatable {
        public struct File: Codable, Sendable, Equatable {
            public var name, digest: String
            public var size: Int
            public init(name: String, digest: String, size: Int) { (self.name, self.digest, self.size) = (name, digest, size) }
        }
        /// A file that stays on the Mac, because it is too large for the device.
        public struct Left: Codable, Sendable, Equatable {
            public var name: String
            public var size: Int64
            public init(name: String, size: Int64) { (self.name, self.size) = (name, size) }
        }
        public var id, text: String
        public var title, category, source, summary, body: String
        public var files: [File]
        public var left: [Left]
        public var created, updated: Int
        public var published, seconds, number: Int?
        public var link, author, track, role, writer: String?

        /// `copy` without the signs of its marks, which go with the state.
        public init(_ copy: PhoneCopy.Article, id: String, text: String, left: [Left]) {
            let clean = PhoneCopy.clean(copy.body)
            (self.id, self.text, self.left) = (id, text, left)
            // As `PhoneCopy.add` writes them, so that both ways lead to the same article.
            (title, body) = (copy.title.short(300), clean)
            category = LocalLibrary.categories.contains(copy.category) ? copy.category : "随手记"
            source = String(copy.source.prefix(200))
            summary = copy.summary.isEmpty ? LocalLibrary.excerpt(clean) : copy.summary.short(160)
            files = copy.files.map { .init(name: $0.name, digest: SparkTransport.fingerprint($0.data), size: $0.data.count) }
            (created, updated) = (Int(copy.created.timeIntervalSince1970), Int(copy.updated.timeIntervalSince1970))
            published = copy.published.map { Int($0.timeIntervalSince1970) }
            seconds = copy.seconds > 0 ? copy.seconds : nil
            (link, author, track, number, role) = (copy.link, copy.author, copy.track?.short(200), copy.number, copy.role?.rawValue)
            writer = copy.isSummarized ? "Spark 1.0" : nil
        }

        public var known: Known {
            .init(content: LocalLibrary.digest(title, body), files: LocalLibrary.digest(of: files.map { ($0.name, $0.digest) }), isCurrent: true)
        }
    }
}

extension PhoneCopy {
    public nonisolated static func clean(_ marked: String) -> String { String(marked.filter { $0 != opens && $0 != closes }) }
}

/// The words of an article as a screen shows them, to say where a mark stands without counting paragraphs.
/// A picture more or less in the text does not move them.
public struct MarkedText: Sendable {
    let passages: [Passage]
    let texts: [[UnicodeScalar]]

    public init(_ body: String, title: String) {
        passages = Passage.all(in: ArticleBlock.parse(body, title: title))
        texts = passages.map { Self.scalars($0.source) }
    }

    /// Plain prose needs no Markdown renderer. Keep this allowlist narrow. In particular,
    /// escapes, links, formulas, combining marks and line breaks take the regular path.
    static func scalars(_ source: String) -> [UnicodeScalar] {
        if source.utf8.count <= 4096, source.unicodeScalars.allSatisfy({ scalar in
            switch scalar.value {
            case 32, 48...57, 65...90, 97...122, 0x4E00...0x9FFF,
                 0x3001, 0x3002, 0xFF0C, 0xFF1A, 0xFF1B, 0xFF01, 0xFF1F, 0xF5A0, 0xF5A1: true
            default: false
            }
        }) { return Array(source.unicodeScalars) }
        return Array(ArticleText.plain(source).unicodeScalars)
    }

    struct Place: Equatable { let passage, start: Int }

    func places(_ quote: String) -> [Place] {
        let seal = PassageSeal(Array(quote.unicodeScalars))
        guard seal.length > 0 else { return [] }
        return texts.indices.flatMap { index in seal.places(in: texts[index]).map { Place(passage: index, start: $0) } }
    }

    /// The marks between the signs of `PhoneCopy`, and those whose words stand nowhere.
    public static func inline(_ marked: String, title: String, notes: [String]) -> (marks: [MacShare.State.Mark], lost: [(quote: String, note: String)]) {
        let clean = PhoneCopy.clean(marked)
        guard clean != marked else { return ([], []) }
        let text = MarkedText(clean, title: title)
        let (placed, lost) = PhoneCopy.highlights(marked, clean: clean, title: title, notes: notes, at: Date(timeIntervalSince1970: 0), in: text)
        // Find each exact quote once. Keep only the requested offsets, not every hit in the
        // document. A word that occurs unmarked still counts towards both nth and count.
        struct Anchor: Hashable {
            let paragraph, leaf, start: Int
        }
        // PhoneCopy has already sealed the exact displayed scalars. Reuse the seal so that
        // grouping does not keep another copy of every quote in memory.
        let byQuote = Dictionary(grouping: placed.indices) { placed[$0].seal.digest }
        var positions = Array(repeating: (nth: 0, count: 0), count: placed.count)
        for indices in byQuote.values {
            guard let first = indices.first else { continue }
            var wanted = [Anchor: Int]()
            for i in indices {
                let mark = placed[i]
                wanted[Anchor(paragraph: mark.paragraph, leaf: mark.leaf, start: mark.start)] = -1
            }
            var count = 0
            let seal = placed[first].seal
            for (p, scalars) in text.texts.enumerated() {
                let passage = text.passages[p]
                for start in seal.places(in: scalars) {
                    let anchor = Anchor(paragraph: passage.paragraph, leaf: passage.leaf, start: start)
                    if wanted[anchor] == -1 { wanted[anchor] = count }
                    count += 1
                }
            }
            for i in indices {
                let mark = placed[i]
                let anchor = Anchor(paragraph: mark.paragraph, leaf: mark.leaf, start: mark.start)
                positions[i] = (max(0, wanted[anchor] ?? 0), count)
            }
        }
        var same = [String: Int](), marks = [MacShare.State.Mark]()
        for (i, mark) in placed.enumerated() {
            guard let quote = mark.quote else { continue }
            let order = same[quote, default: 0]
            same[quote] = order + 1
            marks.append(.init(key: MacShare.State.inline + mark.seal.digest.prefix(16) + ":\(order)", quote: quote, nth: positions[i].nth, count: positions[i].count, note: mark.note))
        }
        return (marks, lost)
    }

    /// The place of a mark that is known by its words and by what stands around them. Nil when the text does not have it, or has it more than once.
    public func find(_ quote: String, before: String, after: String) -> (nth: Int, count: Int)? {
        let quote = SparkText.nfc(quote), places = places(quote)
        guard places.count != 1 else { return (0, 1) }
        func words(_ text: some Collection<UnicodeScalar>) -> [UnicodeScalar] { text.filter { !$0.properties.isWhitespace } }
        let length = quote.unicodeScalars.count, ahead = words(before.unicodeScalars).suffix(20), behind = words(after.unicodeScalars).prefix(20)
        guard !ahead.isEmpty || !behind.isEmpty else { return nil }
        let right = places.indices.filter { index in
            let text = texts[places[index].passage], start = places[index].start
            let front = words(text[..<start]), rest = words(text[(start + length)...])
            // The surroundings may reach beyond this paragraph.
            return zip(front.reversed(), ahead.reversed()).allSatisfy { $0 == $1 } && zip(rest, behind).allSatisfy { $0 == $1 }
        }
        return right.count == 1 ? (right[0], places.count) : nil
    }

    /// Nil when the words are gone, or when nobody can tell which of several places is meant.
    func highlight(_ mark: MacShare.State.Mark, at date: Date) -> Highlight? {
        let places = places(mark.quote)
        guard places.count == mark.count, places.indices.contains(mark.nth) else { return nil }
        let place = places[mark.nth], passage = passages[place.passage]
        return Highlight(id: UUID(), section: .body, paragraph: passage.paragraph, leaf: passage.leaf, start: place.start,
                         seal: PassageSeal(Array(mark.quote.unicodeScalars)), quote: mark.quote, note: mark.note, created: date, updated: date, occurrenceCount: mark.count)
    }
}

// MARK: From the device to the Mac

extension MacShare {
    /// As much of a file as goes to the Mac at once.
    public static let sent = 512 * 1024

    /// A text that is new or was changed on the device, or an article that was thrown away there.
    /// The same `request` is carried out only once, however often it arrives.
    public struct Change: Codable, Sendable, Equatable {
        public var id, request: String
        /// The token of the text that was changed. Empty for an article that the Mac does not have.
        public var base: String
        public var reading: Reading?
        public var isTrash = false
        public var title = "", body = "", category = "", source = ""
        public var link, author: String?
        /// What says which episode this is, whatever the title.
        public var video, audio: String?
        public var published, created, seconds: Int?
        public var summary: String?
        public var files = [Article.File]()
        // A progress-only change deliberately omits required legacy article fields.
        // An older receiver must reject it before reaching the article writer.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            request = try c.decode(String.self, forKey: .request)
            base = try c.decode(String.self, forKey: .base)
            reading = try c.decodeIfPresent(Reading.self, forKey: .reading)
            if let reading, !c.contains(.body) {
                guard reading.isValid, !base.isEmpty, !c.contains(.isTrash), !c.contains(.title), !c.contains(.files) else {
                    throw DecodingError.dataCorruptedError(forKey: .reading, in: c, debugDescription: "Invalid progress change")
                }
                return
            }
            isTrash = try c.decode(Bool.self, forKey: .isTrash)
            title = try c.decode(String.self, forKey: .title)
            body = try c.decode(String.self, forKey: .body)
            category = try c.decode(String.self, forKey: .category)
            source = try c.decode(String.self, forKey: .source)
            files = try c.decode([Article.File].self, forKey: .files)
            link = try c.decodeIfPresent(String.self, forKey: .link)
            author = try c.decodeIfPresent(String.self, forKey: .author)
            published = try c.decodeIfPresent(Int.self, forKey: .published)
            created = try c.decodeIfPresent(Int.self, forKey: .created)
            seconds = try c.decodeIfPresent(Int.self, forKey: .seconds)
            summary = try c.decodeIfPresent(String.self, forKey: .summary)
            video = try c.decodeIfPresent(String.self, forKey: .video)
            audio = try c.decodeIfPresent(String.self, forKey: .audio)
        }
        public init(id: String, request: String, base: String) { (self.id, self.request, self.base) = (id, request, base) }
    }

    public enum Outcome: String, Codable, Sendable {
        /// It stands in the library of the Mac now.
        case written
        /// The Mac kept its own text, and that of the device beside it.
        case copied
        /// So much was thrown away at once that the person is asked on the Mac first.
        case asked
        /// The Mac has it no more, or changed it since. Nothing was done.
        case passed
    }

    public struct Done: Codable, Sendable, Equatable {
        public var outcome: Outcome
        /// With `passed`: the article of the Mac that is the same episode, so that nothing was added.
        public var same: String?
        /// Whether that one holds at least as much, so that the copy of the device can go.
        public var covers: Bool?
        public init(_ outcome: Outcome, same: String? = nil, covers: Bool? = nil) { (self.outcome, self.same, self.covers) = (outcome, same, covers) }
    }

    /// What was done with an article on the device since both sides last agreed.
    public struct Note: Codable, Sendable, Equatable {
        public struct Mark: Codable, Sendable, Equatable {
            public var id: UUID
            public var quote, before, after, note: String
            public init(id: UUID, quote: String, before: String, after: String, note: String) { (self.id, self.quote, self.before, self.after, self.note) = (id, quote, before, after, note) }
            /// What the Mac calls it from then on.
            public var key: String { State.own + "phone-" + id.uuidString }
        }
        public struct Words: Codable, Sendable, Equatable {
            public var old, new: String
            public init(old: String, new: String) { (self.old, self.new) = (old, new) }
        }
        public var id, request: String
        public var added = [Mark]()
        /// By the keys of the marks.
        public var notes = [String: Words]()
        public var removed = [String]()
        public var reflection: Words?
        public var tagged = [String](), untagged = [String]()
        public var starred, later: Bool?
        public init(id: String, request: String) { (self.id, self.request) = (id, request) }
        public var isEmpty: Bool { added.isEmpty && notes.isEmpty && removed.isEmpty && reflection == nil && tagged.isEmpty && untagged.isEmpty && starred == nil && later == nil }
    }

    public struct Noted: Codable, Sendable, Equatable {
        /// What found no place on the Mac: the keys of marks, or `reflection` and `tags`.
        public var missed: [String]
        public init(missed: [String]) { self.missed = missed }
    }
}
