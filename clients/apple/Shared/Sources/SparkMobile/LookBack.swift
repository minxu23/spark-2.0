import Foundation
import SparkCore

/// What the page 「复盘」 begins with. It is counted from what the person did, and no model is asked. The same rules as on Android.
public struct LookBack: Sendable, Equatable {
    /// Words of an article that the person marked.
    public struct Quote: Sendable, Equatable, Identifiable {
        public let article: ShelfItem.Key
        public let title: String
        public let mark: UUID
        public let words, note: String
        public let created: Date
        /// When the mark or its note was changed last.
        let changed: Date
        /// The last part, where what was marked in one go goes over several paragraphs. A note is written there, so that
        /// the parts stay together. Nil where the highlight stands alone.
        var last: UUID? = nil
        public var noted: UUID { last ?? mark }
        public var id: UUID { mark }
    }

    public struct Top: Sendable, Equatable {
        public let name: String
        public let quotes: [Quote]
    }

    /// One article with everything that is known about it.
    struct Read {
        let key: ShelfItem.Key
        let title: String
        let opened: Date?
        let marks: [Highlight]
        let tags: [String]
        /// Where a highlight stands under another name of the article than `key`.
        var holders: [UUID: ShelfItem.Key] = [:]
    }

    static let days = 7
    private static let week = Double(days) * 86_400
    /// Fewer say nothing about what somebody cares for.
    static let least = 4

    /// Articles that were read, and highlights that were made, during the last seven days.
    public let read, marked: Int
    /// The topic of most highlights of these days. Nil without enough of them.
    public let top: Top?
    /// Earlier highlights, in another order every day.
    public let quotes: [Quote]
    /// All highlights.
    public let marks: Int

    init(_ all: [Read], wrong: [String: Date], now: Date) {
        let since = now.addingTimeInterval(-Self.week)
        func quote(_ one: Read, _ mark: Highlight) -> Quote? {
            guard let words = mark.quote, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Quote(article: one.holders[mark.id] ?? one.key, title: one.title, mark: mark.id, words: words, note: mark.note, created: mark.created, changed: mark.updated)
        }
        let late = all.map { one in (one: one, marks: one.marks.filter { $0.created >= since && $0.created <= now }) }.filter { !$0.marks.isEmpty }
        read = all.count { $0.opened.map { $0 >= since && $0 <= now } == true }
        marked = late.reduce(0) { $0 + $1.marks.count }
        marks = all.reduce(0) { $0 + $1.marks.count }
        var weights = [String: Int]()
        for (one, marks) in late { for tag in Set(one.tags) { weights[tag, default: 0] += marks.count } }
        let best = marked < Self.least ? nil : weights.min { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }?.key
        top = best.flatMap { name in
            if let said = wrong[name], now.timeIntervalSince(said) >= 0, now.timeIntervalSince(said) < Self.week { return nil }
            let quotes = late.filter { $0.one.tags.contains(name) }.flatMap { one, marks in marks.compactMap { quote(one, $0) } }.sorted { $0.created > $1.created }
            return quotes.isEmpty ? nil : Top(name: name, quotes: quotes)
        }
        // What was marked a moment ago needs no reminder.
        var seed = Seeded(UInt64(max(0, Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970))))
        let shuffled = all.flatMap { one in one.marks.compactMap { quote(one, $0) } }.sorted { $0.mark.uuidString < $1.mark.uuidString }.shuffled(using: &seed)
        quotes = shuffled.filter { $0.created < since } + shuffled.filter { $0.created >= since }
    }
}

/// The same order for one day, however often the page is opened.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// What the person wrote about one article, as its row in 「读书笔记」 says it.
public struct Jottings: Sendable, Equatable, CustomStringConvertible {
    public let marks, notes, reflections: Int
    public var hasWords: Bool { notes > 0 || reflections > 0 }
    public var description: String {
        [marks > 0 ? "\(marks)处划线" : nil, notes > 0 ? "\(notes)条批注" : nil, reflections > 0 ? "\(reflections)篇读后感" : nil].compactMap { $0 }.joined(separator: "，")
    }
}

/// What was written about one article, for the pages that show it without the article.
public struct ArticleNotes: Sendable, Equatable, Identifiable {
    public let article: ShelfItem.Key
    public let title: String
    /// Exactly as it was written.
    public let reflection: String
    /// In the order of the text. The words are empty where a phone does not keep them. Paragraph notes that only a service has are not among them.
    public let quotes: [LookBack.Quote]
    public var id: ShelfItem.Key { article }
    /// Notes written below highlights.
    public var remarks: Int { quotes.count { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    /// When the last highlight was made. A reflection alone has no time.
    public var latest: Date? { quotes.map(\.created).max() }

    /// The highlights in the order of the text. What two names of an article say about one of them is all kept, and what was marked in one go
    /// over several paragraphs reads as one, with the note that stands at its end.
    private static func passages(_ all: [(ShelfItem.Key, Highlight)]) -> [(name: ShelfItem.Key, mark: Highlight, last: UUID, words: String, note: String)] {
        var at = [String: Int](), found = [(name: ShelfItem.Key, mark: Highlight, words: String, notes: [String])]()
        for (name, mark) in all {
            let index = at[mark.key] ?? found.endIndex
            if index == found.endIndex {
                at[mark.key] = index
                found.append((name, mark, "", []))
            }
            if found[index].words.isEmpty { found[index].words = mark.quote ?? "" }
            if !mark.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !found[index].notes.contains(mark.note) {
                found[index].notes.append(mark.note)
                found[index].mark.updated = max(found[index].mark.updated, mark.updated)
            }
        }
        func place(_ mark: Highlight) -> (Int, Int, Int, Int) { (mark.section == .summary ? 0 : 1, mark.paragraph, mark.leaf, mark.start) }
        var joined = [(name: ShelfItem.Key, mark: Highlight, last: UUID, words: String, note: String)]()
        for one in found.sorted(by: { place($0.mark) < place($1.mark) }) {
            let note = one.notes.joined(separator: "\n\n")
            // The parts of one go were made at the same moment.
            if let last = joined.indices.last, joined[last].note.isEmpty, joined[last].mark.section == one.mark.section, joined[last].mark.created == one.mark.created {
                joined[last].words = [joined[last].words, one.words].filter { !$0.isEmpty }.joined(separator: "\n")
                joined[last].note = note
                joined[last].last = one.mark.id
                if !note.isEmpty { joined[last].mark.updated = one.mark.updated }
            } else {
                joined.append((one.name, one.mark, one.mark.id, one.words, note))
            }
        }
        return joined
    }

    init(_ article: ShelfItem.Key, _ title: String, _ held: [(ShelfItem.Key, ReadingRecord)]) {
        var thoughts = Set<String>()
        (self.article, self.title) = (article, title)
        reflection = held.map(\.1.reflection).filter {
            let said = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !said.isEmpty && thoughts.insert(said).inserted
        }.joined(separator: "\n\n")
        quotes = Self.passages(held.flatMap { name, record in record.highlights.map { (name, $0) } })
            .map { one in .init(article: one.name, title: title, mark: one.mark.id, words: one.words, note: one.note, created: one.mark.created, changed: one.mark.updated, last: one.last) }
    }
}

extension [ArticleNotes] {
    /// The highlight whose note was written or changed last, also when it was marked long before.
    public var lastSaid: LookBack.Quote? {
        flatMap(\.quotes).filter { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.max { $0.changed < $1.changed }
    }

    /// One highlight with a note below it, by chance, to stand at the top of the notes. Another than `previous` where there is one.
    public func saying(after previous: UUID? = nil) -> LookBack.Quote? {
        var random = SystemRandomNumberGenerator()
        return saying(after: previous, using: &random)
    }

    func saying(after previous: UUID? = nil, using random: inout some RandomNumberGenerator) -> LookBack.Quote? {
        let all = flatMap(\.quotes).filter { !$0.words.isEmpty && !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let others = all.filter { $0.mark != previous }
        return (others.isEmpty ? all : others).randomElement(using: &random)
    }
}

extension Connection {
    /// Every article on which something was marked or written, the one marked last first.
    public func articleNotes() async -> [ArticleNotes]? {
        guard let named = await articles() else { return nil }
        // Most have nothing written about them, and each date is looked for once, not at every comparison.
        return named.compactMap { key, title -> (Date, ArticleNotes)? in
            let records = held(key)
            guard records.contains(where: { !$0.1.highlights.isEmpty || !$0.1.reflection.isEmpty }) else { return nil }
            let notes = ArticleNotes(key, title, records)
            return notes.quotes.isEmpty && notes.reflection.isEmpty ? nil : (notes.latest ?? .distantPast, notes)
        }
        .sorted { ($0.0, $0.1.title) > ($1.0, $1.1.title) }.map(\.1)
    }

    public func notes(_ item: ShelfItem) -> ArticleNotes { ArticleNotes(item.key, item.title, held(item.key)) }

    /// The articles of this phone that are not archived, and those of a connected service. Nil when the library cannot be read now.
    private func articles() async -> [(ShelfItem.Key, String)]? {
        guard isLocal, let library = session?.library, let entries = try? await library.all().filter({ !$0.archived }) else { return nil }
        return entries.map { (ShelfItem.Key(kind: .doc, id: $0.id), $0.title) }
            + (guests.map { $0.meld.guests.values.map { ($0.row.key, $0.row.title) } } ?? [])
    }

    /// The records of an article under each of its names.
    private func held(_ key: ShelfItem.Key) -> [(ShelfItem.Key, ReadingRecord)] {
        names(key).compactMap { name in (host(name)?.store.record(name.there)).map { (name, $0) } }
    }

    public func jottings(_ item: ShelfItem) -> Jottings {
        let all = records(item.key)
        var seen = Set<String>()
        let marks = all.flatMap(\.highlights).filter { seen.insert($0.key).inserted }
        return Jottings(marks: marks.count, notes: marks.count { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                        reflections: Set(all.map { $0.reflection.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }).count)
    }

    /// Nil when the library of this phone cannot be read now.
    public func lookBack(now: Date = Date()) async -> LookBack? {
        guard let named = await articles(), let library = session?.library else { return nil }
        let wrong = await library.topicChoices().wrong
        let all = named.compactMap { key, title -> LookBack.Read? in
            let held = held(key)
            let records = held.map(\.1)
            guard records.contains(where: { $0 != ReadingRecord() }) else { return nil }
            var seen = Set<String>(), holders = [UUID: ShelfItem.Key]()
            let marks = held.flatMap { name, record in record.highlights.map { (name, $0) } }.filter { seen.insert($0.1.key).inserted }
            for (name, mark) in marks where name != key { holders[mark.id] = name }
            return LookBack.Read(key: key, title: title, opened: records.compactMap { [$0.stayed, $0.moved].compactMap { $0 }.max() }.max(),
                                 marks: marks.map(\.1), tags: Array(Set(records.flatMap(\.tags))), holders: holders)
        }
        return await Task.detached { LookBack(all, wrong: wrong, now: now) }.value
    }

    /// The topic is not what the person cares about, so it does not come back during the next days.
    public func dismiss(topic name: String, now: Date = Date()) async {
        await session?.library?.decide { $0.wrong = $0.wrong.filter { now.timeIntervalSince($0.value) < Double(LookBack.days) * 86_400 }.merging([name: now]) { $1 } }
        store.touch()
    }
}
