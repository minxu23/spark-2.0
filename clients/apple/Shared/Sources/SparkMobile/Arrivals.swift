import Foundation
import SparkCore

/// What came lately, as 「新到」 of 「今天」 lists it: one article, or what one meeting or one programme brought.
public enum Arrival: Sendable, Equatable, Identifiable {
    case article(ShelfItem)
    case batch(category: String, name: String, count: Int, updated: Int)

    public var id: String {
        switch self {
        case .article(let item): item.key.kind.rawValue + "/" + item.key.id + (item.away == nil ? "" : "/away")
        case .batch(let category, let name, _, _): category + "\n" + name
        }
    }
}

/// Today's 「简报」, where one was made or came, or else the last words that the person marked or wrote down.
public struct Edition: Sendable, Equatable {
    public enum Kind: Sendable { case brief, highlight, note }
    public var kind = Kind.brief
    public let item: ShelfItem
    /// Its first paragraphs, with the numbers that point to its sources.
    public let words: String
}

extension LocalLibrary {
    /// The newest first, and of a folded source only the newest. What one meeting or programme brought since `since` stands as one line,
    /// where the newest of it would, also when it is one alone. Summaries and other pages about them are no news.
    func arrivals(since: Int, limit: Int, folding: Folding = Folding(), _ own: [String: State], _ there: Guests.Snapshot?) throws -> [Arrival] {
        try load()
        let (lists, states) = lists(own, there), present = lists.present(by: .newest).filter { $0.category != "简报" && !isAbout($0, away: lists.isAway($0.id)) && !($0.category == "播客" && $0.role == MeetingRole.theme.rawValue) }
        func batch(_ entry: Entry) -> String? {
            ["会议", "播客"].contains(entry.category) && !entry.source.isEmpty && entry.updated >= since ? entry.category + "\n" + entry.source : nil
        }
        var counts = [String: Int]()
        for entry in present { if let name = batch(entry) { counts[name, default: 0] += 1 } }
        var result = [Arrival](), listed = Set<String>(), folded = Set<String>()
        let group = folding.groups()
        for entry in present {
            if result.count >= limit { break }
            if let name = batch(entry) {
                if listed.insert(name).inserted { result.append(.batch(category: entry.category, name: entry.source, count: counts[name]!, updated: entry.updated)) }
            } else if let item = item(entry, lists, states) {
                if let name = group(item), !folded.insert(name).inserted { continue }
                result.append(.article(item))
            }
        }
        return result
    }

    /// One that a model wrote counts from `written` on and stands before one that the Mac put together.
    func edition(since: Int, written: Int? = nil, _ own: [String: State], _ there: Guests.Snapshot?) throws -> Edition? {
        try load()
        let (lists, states) = lists(own, there)
        // What others share stands in the lists only.
        let all = lists.present(by: .newest).filter { $0.category == "简报" && $0.updated >= min(since, written ?? since) && !lists.isOfOthers($0.id) }
        guard let entry = all.first(where: { $0.source == PhoneBrief.source && $0.updated >= written ?? since }) ?? all.first(where: { $0.source != PhoneBrief.source && $0.updated >= since }), let item = item(entry, lists, states) else { return nil }
        // The phone keeps the short preview separate from the complete opening in the article.
        let whole: String
        if entry.source == PhoneBrief.source && !entry.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            whole = entry.summary
        } else {
            whole = lists.isAway(entry.id) ? "" : (try? text(entry)) ?? ""
        }
        // A number that is a link stays a number in brackets.
        let body = whole.replacing(/\[\[?(\d+)\]?\]\([^)]*\)/) { "[\($0.1)]" }
        // The first paragraph says it all. The Mac begins with when it was made.
        if entry.source == PhoneBrief.source { return Edition(item: item, words: Gatherings.opening(body, limit: 1)) }
        return Edition(item: item, words: PhoneBrief.cut(Gatherings.opening(body.replacing(/(?m)^生成时间[：:].*$/, with: ""), limit: 300)))
    }
}

extension Connection {
    /// Of the last seven days, today among them.
    public func arrivals(limit: Int = 40, folding: Folding = Folding(), now: Date = Date(), calendar: Calendar = .current) async -> [Arrival]? {
        guard isLocal, let library = session?.library else { return nil }
        let today = calendar.startOfDay(for: now), since = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let found = try? await library.arrivals(since: Int(since.timeIntervalSince1970), limit: limit, folding: folding, store.states, guests?.snapshot)
        // So that their pages can be opened.
        know((found ?? []).compactMap { if case .article(let item) = $0 { item } else { nil } })
        return found
    }

    public func edition(now: Date = Date(), calendar: Calendar = .current) async -> Edition? {
        guard isLocal, let library = session?.library else { return nil }
        let midnight = Int(calendar.startOfDay(for: now).timeIntervalSince1970), written = Int(PhoneBrief.day(now, calendar).timeIntervalSince1970)
        var found = try? await library.edition(since: midnight, written: written, store.states, guests?.snapshot)
        if found == nil { found = await lastWords() }
        if let found { know([found.item]) }
        return found
    }
}
