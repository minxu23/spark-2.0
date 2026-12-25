import Foundation
import SparkCore

/// The tags of one article, what the service has of them, and where they come from.
struct ArticleTags: Codable, Sendable, Equatable {
    /// In the order in which they came.
    private(set) var names = [String]()
    /// What this phone and the service had in common, and what was sent since and perhaps arrived.
    private(set) var agreed: [String]?
    private(set) var sent: [String]?
    /// Those that a model gave. Another summary gives others instead of them.
    private(set) var given: [String]?
    /// Those that the person took away. No model brings them back.
    private(set) var dropped: [String]?
    /// The accounts that tags came from, in the library of this phone. Also of tags that were taken away, because they may come back.
    private var origins: [String: String]?
    /// The accounts of the tags that the article has now.
    var sources: [String: String] { (origins ?? [:]).filter { names.contains($0.key) } }

    /// As much as the service takes. One tag that it refuses would keep every other choice about the article from it.
    static let longest = 64, most = 50

    /// A tag as the service takes it. Nil when nothing is left of it.
    static func cleaned(_ name: String) -> String? {
        let words = name.precomposedStringWithCanonicalMapping.split { $0.isWhitespace || $0.isNewline }.joined(separator: " ")
        let short = String(String.UnicodeScalarView(words.unicodeScalars.prefix(longest))).trimmingCharacters(in: .whitespaces)
        return short.isEmpty || !SparkTags.isVisible(short) ? nil : short
    }

    static func cleaned(_ names: [String]) -> [String] {
        var known = Set<String>()
        return Array(names.compactMap(cleaned).filter { known.insert($0).inserted }.prefix(most))
    }

    /// Every side counts with what it added and what it took away since both had `base`.
    static func joined(_ mine: [String], _ theirs: [String], base: Set<String>) -> [String] {
        let own = Set(mine), other = Set(theirs)
        return cleaned(theirs.filter { own.contains($0) || !base.contains($0) } + mine.filter { !other.contains($0) && !base.contains($0) })
    }

    var waits: Bool { Set(names) != Set(agreed ?? []) }
    /// What the service has yet to hear. Empty takes all of them away.
    var missing: [String]? { waits ? names : nil }

    /// A choice of the person, here or on another device.
    mutating func set(_ new: [String], origin: String? = nil) {
        let new = Self.cleaned(new), now = Set(new), old = Set(names)
        guard new != names else { return }
        let gone = names.filter { !now.contains($0) }
        dropped = Self.kept((dropped ?? []).filter { !now.contains($0) } + gone)
        given = Self.kept((given ?? []).filter(now.contains))
        if let origin { for name in new where !old.contains(name) { origins = (origins ?? [:]).merging([name: origin]) { $1 } } }
        names = new
        forget()
    }

    /// What a model found. The tags of the person stay as they are.
    mutating func give(_ found: [String]) {
        let old = Set(given ?? []), own = names.filter { !old.contains($0) }, known = Set(own + (dropped ?? []))
        let new = Self.cleaned(found).filter { !known.contains($0) }
        names = Self.cleaned(own + new)
        given = Self.kept(new.filter(Set(names).contains))
        forget()
    }

    private mutating func forget() {
        let known = Set(names + (dropped ?? []))
        origins = origins?.filter { known.contains($0.key) }
        if origins?.isEmpty == true { origins = nil }
    }

    private static func kept(_ names: [String]) -> [String]? { names.isEmpty ? nil : Array(names.suffix(200)) }

    // MARK: The service

    mutating func trying(_ tags: [String]) { sent = tags }

    mutating func arrived(_ tags: [String]) { (agreed, sent) = (tags.isEmpty ? nil : tags, nil) }

    /// The service was set back to an older copy.
    mutating func startOver() { (agreed, sent) = (nil, nil) }

    mutating func join(_ service: [String]) {
        let service = Self.cleaned(service), there = Set(service), agreed = Set(agreed ?? []), sent = sent.map(Set.init)
        // What was sent may have arrived, and what it left out may be gone there.
        let base = Set((names + service).filter { there.contains($0) ? agreed.contains($0) || sent?.contains($0) == true : agreed.contains($0) && sent?.contains($0) != false })
        set(Self.joined(names, service, base: base))
        arrived(service)
    }
}

public enum SparkTags {
    public static let longest = ArticleTags.longest, most = ArticleTags.most
    /// A topic with so many articles stands in the cloud, and a report can be written about it. As in Spark 1.0.
    public static let least = 3

    public static func cleaned(_ name: String) -> String? { ArticleTags.cleaned(name) }

    static func isVisible(_ text: String) -> Bool { text.unicodeScalars.contains { !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .control } }

    /// The tags in an answer of a model, as Spark 1.0 reads them (`Clips.swift`).
    static func read(_ line: Substring) -> [String] {
        found(line.split { "，,、;；".contains($0) }.map(String.init), most: 4)
    }

    /// A whole sentence is no tag.
    static func found(_ names: [String], most: Int) -> [String] {
        Array(ArticleTags.cleaned(names.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " #\"`*[]<>。")) }).filter { $0.count <= 12 && $0 != "无" }.prefix(most))
    }
}

extension ReadingRecord {
    public var tags: [String] { tagged?.names ?? [] }

    mutating func edit(tags change: (inout ArticleTags) -> Void) {
        var new = tagged ?? ArticleTags()
        change(&new)
        tagged = new == ArticleTags() ? nil : new
    }

    mutating func setTags(_ names: [String]) { edit { $0.set(names) } }
}

extension ReaderPage {
    /// The list that this article is from, to change its tags.
    public var library: Connection? { connection }
    /// Tags belong to articles, and a page without its connection cannot keep any.
    public var canTag: Bool { item.kind == .doc && connection?.ended == false && document != nil }
}

extension Connection {
    /// Every change of tags goes this way. Returns the tags that the changed articles had, for whoever wants to take it back.
    @discardableResult public func retag(_ articles: [ShelfItem.Key], _ change: ([String]) -> [String]) -> [ShelfItem.Key: [String]] {
        var earlier = [ShelfItem.Key: [String]]()
        guard !ended else { return earlier }
        sync.gather {
            for key in articles where key.kind == .doc {
                let old = store.record(key).tags
                store.change(key) { $0.setTags(change(old)) }
                if store.record(key).tags != old { earlier[key] = old }
            }
        }
        return earlier
    }

    /// The tags of all articles that this phone knows, those of most articles first.
    public var usedTags: [String] {
        Topics.ranked(store.all.values.lazy.map(\.tags)).map(\.name)
    }
}

/// The articles of the library by their tags, after Spark 1.0 (`TagIndex.swift`).
public struct Topics: Sendable, Equatable {
    public struct Topic: Sendable, Equatable, Hashable, Identifiable {
        public let name: String
        public let count: Int
        public var id: String { name }
    }

    public struct Article: Sendable, Equatable, Identifiable {
        public let id, title, kind, source, day: String
    }

    public let all: [Topic]
    private let articles: [String: [Article]]

    public func articles(on topic: String) -> [Article] { articles[topic] ?? [] }

    static func ranked(_ tags: some Sequence<[String]>) -> [Topic] {
        var count = [String: Int]()
        for names in tags { for name in Set(names) { count[name, default: 0] += 1 } }
        return count.map { Topic(name: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    init(_ texts: [LibraryText], _ states: [String: LocalLibrary.State]) {
        var articles = [String: [Article]]()
        for text in Self.newest(texts) {
            for tag in states[text.id]?.tags ?? [] { articles[tag, default: []].append(.init(id: text.id, title: text.title, kind: text.kind, source: text.source, day: text.day)) }
        }
        self.articles = articles
        all = Self.ranked(texts.lazy.map { states[$0.id]?.tags ?? [] })
    }

    static func newest(_ texts: [LibraryText]) -> [LibraryText] { texts.sorted { $0.day != $1.day ? $0.day > $1.day : $0.id < $1.id } }

    static func on(_ topic: String, _ texts: [LibraryText], _ states: [String: LocalLibrary.State]) -> [LibraryText] {
        newest(texts.filter { states[$0.id]?.tags.contains(topic) == true })
    }
}

extension Episodes {
    /// Nil when the library cannot be read now.
    public func topics() async -> Topics? {
        guard let texts = try? await library.texts() else { return nil }
        let states = states
        return await Task.detached { Topics(texts, states) }.value
    }

    /// The tags that a model may use again. Those of an account, or of an article that came from one, say something about it, so no question about another article names them.
    func ownTags() async throws -> [String] {
        let foreign = Set(try await library.all().filter { $0.origin != nil }.map(\.id))
        guard let store = session?.local?.store else { return [] }
        return Set(store.all.filter { !foreign.contains($0.key.id) }.values.flatMap { record in
            let sources = record.tagged?.sources ?? [:]
            return record.tags.filter { sources[$0] == nil }
        }).sorted()
    }
}
