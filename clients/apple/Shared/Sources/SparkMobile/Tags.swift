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
    /// Another tag in the place of one, on every article. Returns how to take it back without touching what was tagged meanwhile.
    public func merge(topic gone: String, into kept: String) -> TopicMerge {
        let keys = store.all.filter { $0.value.tags.contains(gone) }.map(\.key)
        let earlier = retag(keys) { $0.map { $0 == gone ? kept : $0 } }
        return TopicMerge(gone: gone, kept: kept, changed: earlier.map { ($0.key, $0.value.contains(kept)) })
    }

    public func unmerge(_ merge: TopicMerge) {
        for (key, hadBoth) in merge.changed {
            retag([key]) { tags in hadBoth ? tags + [merge.gone] : tags.map { $0 == merge.kept ? merge.gone : $0 } }
        }
    }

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

/// One merge of two topics, for whoever wants to take it back.
public struct TopicMerge: Sendable {
    let gone, kept: String
    /// The articles, and whether they had both tags before.
    let changed: [(key: ShelfItem.Key, hadBoth: Bool)]
}

/// What the person decided about topics. It stays on this phone.
struct TopicChoices: Codable, Sendable, Equatable {
    var kinds = [String: Topics.Kind]()
    /// Pairs that are not the same.
    var apart = Set<String>()
    /// Topics that did not fit as the one of the week, and when that was said.
    var wrong = [String: Date]()
}

/// The articles of the library by their tags, after Spark 1.0 (`TagIndex.swift`).
public struct Topics: Sendable, Equatable {
    /// The three kinds that a long list of topics is entered by. The same as on Android.
    public enum Kind: String, Codable, Sendable, CaseIterable, Hashable {
        case technology, organization, business
        public var title: String {
            switch self {
            case .technology: "技术"
            case .organization: "机构"
            case .business: "商业"
            }
        }
    }

    public struct Topic: Sendable, Equatable, Hashable, Identifiable {
        public let name: String
        public let count: Int
        /// So many of its articles came during the last thirty days.
        public var fresh = 0
        public var id: String { name }
    }

    /// Two tags that perhaps mean the same. The one with more articles comes first.
    public struct Alike: Sendable, Equatable, Identifiable {
        public let one, other: Topic
        public var id: String { one.name + "\n" + other.name }
    }

    static let freshDays = 30

    public struct Article: Sendable, Equatable, Identifiable {
        public let id, title, kind, source, day: String
    }

    public let all: [Topic]
    private let articles: [String: [Article]]
    private let kinds: [String: Kind]
    public private(set) var alike = [Alike]()

    public func articles(on topic: String) -> [Article] { articles[topic] ?? [] }

    static func ranked(_ tags: some Sequence<[String]>) -> [Topic] {
        var count = [String: Int]()
        for names in tags { for name in Set(names) { count[name, default: 0] += 1 } }
        return count.map { Topic(name: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// What grew most lately.
    public var latest: [Topic] { Array(all.filter { $0.fresh > 0 }.sorted { $0.fresh != $1.fresh ? $0.fresh > $1.fresh : Self.precedes($0, $1) }.prefix(5)) }
    /// As in Spark 1.0, a topic is about technology until somebody says otherwise.
    public func kind(_ name: String) -> Kind { kinds[name] ?? .technology }
    public func of(_ kind: Kind) -> [Topic] { all.filter { self.kind($0.name) == kind } }
    public func count(_ name: String) -> Int { articles[name]?.count ?? 0 }
    /// So few fit on one page and need no order.
    public var isSmall: Bool { all.count < 40 }
    public func search(_ words: String) -> [Topic] {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? latest : all.filter { $0.name.localizedCaseInsensitiveContains(words) }
    }

    init(_ texts: [LibraryText], _ states: [String: LocalLibrary.State], choices: TopicChoices = TopicChoices(), since: String = "9") {
        var articles = [String: [Article]](), fresh = [String: Int]()
        for text in Self.newest(texts) {
            for tag in states[text.id]?.tags ?? [] {
                articles[tag, default: []].append(.init(id: text.id, title: text.title, kind: text.kind, source: text.source, day: text.day))
                if text.collected >= since { fresh[tag, default: 0] += 1 }
            }
        }
        self.articles = articles
        kinds = choices.kinds
        all = Self.ranked(texts.lazy.map { states[$0.id]?.tags ?? [] }).map { Topic(name: $0.name, count: $0.count, fresh: fresh[$0.name] ?? 0) }
        alike = Self.alike(all, apart: choices.apart)
    }

    private static func precedes(_ one: Topic, _ other: Topic) -> Bool { one.count != other.count ? one.count > other.count : one.name < other.name }

    /// The words that may follow a topic without making it another one, such as 「储能」 and 「储能技术」.
    private static let ends = ["技术", "行业", "产业", "领域", "公司", "系统"]

    static func pair(_ one: String, _ other: String) -> String { [one, other].sorted().joined(separator: "\n") }

    /// Neither case nor width nor marks between the letters make another topic.
    private static func folded(_ name: String) -> String {
        let folded = name.precomposedStringWithCompatibilityMapping.lowercased(with: Locale(identifier: "en_US_POSIX")).filter { $0.isLetter || $0.isNumber }
        return folded.isEmpty ? name : folded
    }

    /// `all` begins with those of most articles. The same rule as on Android.
    static func alike(_ all: [Topic], apart: Set<String>) -> [Alike] {
        var found = [Alike](), seen = Set<String>()
        func add(_ one: Topic, _ other: Topic) {
            let name = pair(one.name, other.name)
            if !apart.contains(name), seen.insert(name).inserted { found.append(Alike(one: one, other: other)) }
        }
        let groups = Dictionary(grouping: all) { folded($0.name) }
        for topic in all { if let same = groups[folded(topic.name)], same.first?.name == topic.name { for other in same.dropFirst() { add(topic, other) } } }
        // The one with most articles stands for those of one writing.
        let known = groups.mapValues { $0[0] }
        for topic in all {
            let name = folded(topic.name)
            for end in ends where name.count > end.count + 1 && name.hasSuffix(end) {
                guard let other = known[String(name.dropLast(end.count))] else { continue }
                if precedes(topic, other) { add(topic, other) } else { add(other, topic) }
            }
        }
        return found.enumerated().sorted { ($0.element.one.count + $0.element.other.count, $1.offset) > ($1.element.one.count + $1.element.other.count, $0.offset) }.map(\.element)
    }

    static func newest(_ texts: [LibraryText]) -> [LibraryText] { texts.sorted { $0.day != $1.day ? $0.day > $1.day : $0.id < $1.id } }

    static func on(_ topic: String, _ texts: [LibraryText], _ states: [String: LocalLibrary.State]) -> [LibraryText] {
        newest(texts.filter { states[$0.id]?.tags.contains(topic) == true })
    }
}

extension Episodes {
    /// Nil when the library cannot be read now.
    public func topics(now: Date = Date()) async -> Topics? {
        guard let texts = try? await library.texts() else { return nil }
        let states = states, choices = await library.topicChoices()
        let since = LibraryText.day(now.addingTimeInterval(-Double(Topics.freshDays) * 86_400))
        return await Task.detached { Topics(texts, states, choices: choices, since: since) }.value
    }

    public func setKind(_ topic: String, _ kind: Topics.Kind) async {
        await library.decide { $0.kinds[topic] = kind }
        session?.local?.store.touch()
    }

    /// The two are not the same, or after all they are.
    public func setApart(_ pair: Topics.Alike, _ apart: Bool = true) async {
        let name = Topics.pair(pair.one.name, pair.other.name)
        await library.decide { if apart { $0.apart.insert(name) } else { $0.apart.remove(name) } }
        session?.local?.store.touch()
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
