import Foundation

/// What 「今天」 points out of the new material, each with its reason and each only once. The rules are in `contracts/formats/noteworthy.json`.
/// 「今天」 only shows it. It is found when the directory of the material tells of a change, whether a page is open or not.
public struct Noteworthy: Codable, Sendable, Equatable {
    /// A new piece of material, as far as the rules look at it.
    public struct Candidate: Sendable {
        public let id, local, title, revision: String
        /// Names what it goes back to, as the address of a paper. The same for a repost.
        public let origin: String?
        /// The followed names that occur in it, or that the person gave it.
        public let topics: Set<String>
        public init(id: String, local: String, title: String, revision: String, origin: String?, topics: Set<String>) {
            (self.id, self.local, self.title, self.revision, self.origin, self.topics) = (id, local, title, revision, origin, topics)
        }
        var isCorrection: Bool {
            let title = title.lowercased()
            return ["更正", "勘误", "修正声明", "correction", "corrigendum", "erratum", "retraction"].contains { title.contains($0) }
        }
    }

    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public enum Reason: String, Codable, Sendable { case followed, correction }
        public let id, material, local, topic: String
        public let reason: Reason
        /// Seconds since 1970.
        public let at: Int64
        public var later: Int64?
        public var words: String { reason == .correction ? "关注的「\(topic)」有更正" : "关注的「\(topic)」有新资料" }
    }

    public var cursor: MaterialCursor?
    public private(set) var items = [Item]()
    /// What was pointed out or passed over before, the newest last.
    private var seen = [String]()
    static let kept = 5000

    public init() {}

    private static func key(_ parts: String...) -> String { ResearchArchive.fingerprint("noteworthy", parts) }

    /// Goes through changes in their order. `find` answers nil for material that research may not use.
    public mutating func take(_ changes: [MaterialChange], find: (String) -> Candidate?) {
        for change in changes {
            switch change.kind {
            case .removed, .withdrawn: items.removeAll { $0.material == change.material }
            // A person who mends a typo does not want to be told of it.
            case .revised, .granted: break
            case .added:
                guard let candidate = find(change.material) else { continue }
                let origin = Self.key("origin", candidate.origin ?? candidate.revision), text = Self.key("text", candidate.revision)
                let isKnown = seen.contains(origin) || seen.contains(text)
                // An article that is the same word for word is a repost, whatever its heading says.
                let isCorrection = candidate.isCorrection && !seen.contains(text)
                remember([origin, text])
                guard !isKnown || isCorrection else { continue }
                // One line for an article, however many of the names occur in it.
                guard let topic = candidate.topics.sorted().first else { continue }
                items.append(Item(id: Self.key("item", candidate.id, candidate.revision), material: candidate.id, local: candidate.local, topic: topic,
                                  reason: isCorrection ? .correction : .followed, at: change.at))
            }
        }
        items = items.suffix(200)
    }

    private mutating func remember(_ keys: [String]) {
        seen.removeAll { keys.contains($0) }
        seen = (seen + keys).suffix(Self.kept)
    }

    /// Read or put aside: it does not come again.
    public mutating func finish(_ id: String) { items.removeAll { $0.id == id } }
    public mutating func postpone(_ id: String, until date: Date) {
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].later = Int64(date.timeIntervalSince1970) }
    }
    /// The newest first, and only for names that are still followed.
    public func due(at now: Date, follows: Set<String>) -> [Item] {
        items.filter { follows.contains($0.topic) && ($0.later ?? 0) <= Int64(now.timeIntervalSince1970) }.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }
}
