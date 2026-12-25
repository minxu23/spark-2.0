import Foundation
import SparkCore

/// An article that 「推荐」 shows, and why. No model is asked.
public struct Pick: Sendable, Equatable {
    public var item: ShelfItem
    public let reason: String
}

/// Chooses three articles from what the person did before: marks, stars and what was read to its end.
struct Picks {
    struct Article {
        let id, category, source: String
        let updated: Int
        /// Has a text, and is no note of the person.
        let isReady: Bool
        let state: LocalLibrary.State
        /// Somebody shared it a few days ago.
        var isGift = false

        var group: String { source.isEmpty ? "/" + category : source }
    }

    /// What the person did with the articles of one source or category.
    private struct Taste {
        var count = 0, marks = 0, stars = 0, read = 0
        /// Never read counts as longest ago.
        var opened = Date.distantPast
        /// With few articles one more or less says little.
        var worth: Double { (Double(marks) + 3 * Double(stars) + 2 * Double(read)) / Double(count + 4) }

        mutating func add(_ state: LocalLibrary.State) {
            count += 1
            marks += min(5, state.notes)
            if state.starred { stars += 1 }
            if state.read { read += 1 }
            opened = max(opened, state.opened ?? .distantPast)
        }
    }

    private let all: [Article]
    private var sources = [String: Taste](), categories = [String: Taste]()

    init(_ all: [Article]) {
        self.all = all
        for one in all {
            sources[one.group, default: Taste()].add(one.state)
            categories[one.category, default: Taste()].add(one.state)
        }
    }

    private func worth(_ one: Article) -> Double { (one.isGift ? 1 : 0) + sources[one.group]!.worth + categories[one.category]!.worth / 2 }

    private func reason(_ one: Article) -> String {
        let taste = sources[one.group]!
        return if one.isGift { "最近分享给你" } else if taste.marks > 0 { "在这个来源划过线" } else if taste.stars > 0 { "给这个来源加过星标" }
            else if taste.read > 0 { "常读这个来源" } else if worth(one) > 0 { "常读这个分类" } else { "最近更新" }
    }

    /// Pairs of an article and the reason. The last of three comes from what was hardly read of late, so that the choice does not narrow.
    func choose() -> [(id: String, reason: String)] {
        let open = all.filter { $0.isReady && !$0.state.read }.map { (one: $0, worth: worth($0)) }
            .sorted { $0.worth != $1.worth ? $0.worth > $1.worth : ($0.one.updated, $1.one.id) > ($1.one.updated, $0.one.id) }.map(\.one)
        // One of each source, as long as there are enough of them.
        var groups = Set<String>(), chosen = [Article]()
        for one in open.filter({ groups.insert($0.group).inserted }) + open where chosen.count < 2 && !chosen.contains(where: { $0.id == one.id }) { chosen.append(one) }
        var result = chosen.map { (id: $0.id, reason: reason($0)) }
        let known = Set(chosen.map(\.group)), rest = open.filter { one in !chosen.contains { $0.id == one.id } }
        func opened(_ one: Article) -> Date { sources[one.group]!.opened }
        let last = rest.min {
            let isKnown = (known.contains($0.group), known.contains($1.group))
            if isKnown.0 != isKnown.1 { return isKnown.1 }
            return opened($0) != opened($1) ? opened($0) < opened($1) : ($0.updated, $1.id) > ($1.updated, $0.id)
        }
        if let last { result.append((last.id, known.contains(last.group) ? reason(last) : opened(last) == .distantPast ? "还没有读过这个来源" : "最近很少读这个来源")) }
        return result
    }
}

/// An article of a client that keeps its own library, such as the Mac, as 「推荐」 sees it.
public struct PickCandidate: Sendable {
    let id, category, source: String
    let updated: Date
    let isReady: Bool
    let state: LocalLibrary.State

    public init(id: String, category: String, source: String, updated: Date, isReady: Bool, read: Bool, starred: Bool, marks: Int, opened: Date?) {
        self.id = id
        self.category = category
        self.source = source
        self.updated = updated
        self.isReady = isReady
        // Only how many there are counts here.
        state = LocalLibrary.State(read: read, starred: starred, opened: opened, more: marks)
    }

    /// Up to three articles, chosen like those on the phone.
    public static func choose(from all: [PickCandidate]) -> [String] {
        Picks(all.map {
            Picks.Article(id: $0.id, category: $0.category, source: $0.source, updated: Int(max(0, $0.updated.timeIntervalSince1970)),
                          isReady: $0.isReady, state: $0.state)
        }).choose().map(\.id)
    }
}
