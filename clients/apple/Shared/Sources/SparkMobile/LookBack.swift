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
            return Quote(article: one.holders[mark.id] ?? one.key, title: one.title, mark: mark.id, words: words, note: mark.note, created: mark.created)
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
        [marks > 0 ? "\(marks) 处划线" : nil, notes > 0 ? "\(notes) 条批注" : nil, reflections > 0 ? "\(reflections) 篇读后感" : nil].compactMap { $0 }.joined(separator: "，")
    }
}

extension Connection {
    public func jottings(_ item: ShelfItem) -> Jottings {
        let all = records(item.key)
        var seen = Set<String>()
        let marks = all.flatMap(\.highlights).filter { seen.insert($0.key).inserted }
        return Jottings(marks: marks.count, notes: marks.count { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                        reflections: Set(all.map { $0.reflection.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }).count)
    }

    /// Nil when the library of this phone cannot be read now.
    public func lookBack(now: Date = Date()) async -> LookBack? {
        guard isLocal, let library = session?.library, let entries = try? await library.all().filter({ !$0.archived }) else { return nil }
        let wrong = await library.topicChoices().wrong
        let own = entries.map { (ShelfItem.Key(kind: .doc, id: $0.id), $0.title) }
        let away = guests.map { $0.meld.guests.values.map { ($0.row.key, $0.row.title) } } ?? []
        let all = (own + away).compactMap { key, title -> LookBack.Read? in
            let held = names(key).compactMap { name in (host(name)?.store.record(name.there)).map { (name, $0) } }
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
