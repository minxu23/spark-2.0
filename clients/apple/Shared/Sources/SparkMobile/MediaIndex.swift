import Foundation
import SparkCore

/// Presentation metadata. Gathering remains the source of truth for membership, tracks and summaries.
public enum MediaIndex {
    public enum Kind: String, Sendable { case meeting = "会议", podcast = "播客" }

    public struct Source: Hashable, Sendable {
        public let series: String
        public let year: String
        public var title: String { year.isEmpty ? series : series + " " + year }

        public init(_ item: ShelfItem, kind: Kind) {
            self.init(name: item.source ?? "", kind: kind, path: item.id)
        }

        public init(name: String, kind: Kind, path: String = "") {
            let source = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let folder = Self.folder(path, root: kind.rawValue, file: true)
                ?? Self.folder(source, root: kind.rawValue, file: false)
            if kind == .podcast {
                let name = source.isEmpty || source.contains("播客/") ? folder?.first ?? source : source
                series = name.isEmpty ? "未标注节目" : name
                year = ""
                return
            }
            var parts = folder ?? [source]
            let yearOnly = /(?:19|20)[0-9]{2}年?/
            var name = parts.removeFirst()
            var edition = ""
            if name.wholeMatch(of: yearOnly) != nil, !parts.isEmpty {
                edition = String(name.prefix(4))
                name = parts.removeFirst()
            } else if let next = parts.first, next.wholeMatch(of: yearOnly) != nil {
                edition = String(next.prefix(4))
            }
            let token = /(?:^|[ _·(（-])((?:19|20)[0-9]{2})年?(?![0-9])/
            year = name.firstMatch(of: token).map { String($0.1) } ?? edition
            let clean = name.replacing(/[(（](?:19|20)[0-9]{2}年?[)）]/, with: " ")
                .replacing(token, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ·-_/"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            series = clean.isEmpty ? "未标注会议" : clean
        }

        private static func folder(_ path: String, root: String, file: Bool) -> [String]? {
            let local = path.hasPrefix("local:") ? String(path.dropFirst(6)) : path
            var parts = local.split(separator: "/").map(String.init)
            guard let i = parts.firstIndex(of: root) else { return nil }
            parts.removeFirst(i + 1)
            if file && !parts.isEmpty { parts.removeLast() }
            if let last = parts.last, ["speech", "transcripts"].contains(last) { parts.removeLast() }
            return parts.isEmpty ? nil : parts
        }
    }

    public struct Lead: Sendable {
        public let item: ShelfItem
        public let percent: Int?
        public let resumed: Bool
    }

    /// Only consider progress in this category. Never invent a percentage for old records.
    public static func lead(in items: [ShelfItem], record: (ShelfItem.Key) -> ReadingRecord) -> Lead? {
        var latest: Date?
        var lead: Lead?
        for item in items {
            let state = record(item.key)
            guard let moved = state.moved, latest.map({ $0 < moved }) ?? true,
                  !(state.read?.value ?? item.read ?? false), let section = state.section,
                  let place = state.places[section.rawValue], place.paragraph > 0 else { continue }
            let count = place.paragraphCount ?? 0
            let percent = count > place.paragraph ? min(99, max(1, place.paragraph * 100 / count)) : nil
            lead = Lead(item: item, percent: percent, resumed: true)
            latest = moved
        }
        return lead ?? items.first.map { Lead(item: $0, percent: nil, resumed: false) }
    }

    /// A service supplies flat, paginated rows. Keep the original keys for the reader.
    public static func remoteGroups(_ items: [ShelfItem], kind: Kind) -> [Gathering] {
        var seen = Set<ShelfItem.Key>()
        let parts = items.compactMap { item -> Gatherings.Piece? in
            guard item.category == kind.rawValue, seen.insert(item.key).inserted else { return nil }
            // Of the summaries a service wrote, the one of a theme is not the one of the whole programme or meeting.
            let theme = item.overview == true && item.title != item.source && !item.title.hasPrefix("大会总结")
            return Gatherings.Piece(item: item, seconds: item.seconds ?? 0, published: item.published, updated: item.updated,
                                    track: item.track, number: item.number, role: theme ? MeetingRole.theme.rawValue : nil,
                                    isSummary: !theme && Gatherings.remoteSummary(item))
        }
        return Gatherings.make(parts, category: kind.rawValue)
    }

    public struct Entry: Identifiable, Sendable {
        public let talk: Talk
        public let source: String
        public var id: ShelfItem.Key { talk.id }
    }

    /// Briefs can resume reading, but the latest episode comes from the regular feed.
    public static func shelfLead(recent: [Entry], groups: [Gathering], kind: Kind,
                                 record: (ShelfItem.Key) -> ReadingRecord) -> (lead: Lead, entry: Entry)? {
        let briefs = kind == .podcast ? groups.flatMap { group in
            group.shorts.map { Entry(talk: $0, source: group.title) }
        } : []
        let candidates = recent + briefs
        guard let lead = lead(in: candidates.map { $0.talk.item }, record: record),
              lead.resumed || !recent.isEmpty,
              let entry = candidates.first(where: { $0.id == lead.item.key }) else { return nil }
        return (lead, entry)
    }

    /// Keep the detail order (including agenda numbers) separate from the home feed.
    public static func recent(_ groups: [Gathering], kind: Kind, includingBriefs: Bool = false) -> [Entry] {
        groups.flatMap { group in
            let talks = kind == .podcast && includingBriefs ? group.talks + group.shorts : group.talks
            return talks.map { Entry(talk: $0, source: group.title) }
        }.sorted { lhs, rhs in
            let a = kind == .meeting ? lhs.talk.updated : lhs.talk.moment
            let b = kind == .meeting ? rhs.talk.updated : rhs.talk.moment
            return (a, rhs.talk.item.id) > (b, lhs.talk.item.id)
        }
    }

    /// Prefer the same series, track or overlapping title terms. Skip the first screen of
    /// updates if there is enough history. Small libraries can still suggest another talk.
    public static func recommendations(_ recent: [Entry], lead: ShelfItem.Key?, excluding group: String? = nil) -> [Entry] {
        let current = recent.first { $0.id == lead }
        let anchor = group ?? current?.source
        let track = current?.talk.track
        func terms(_ title: String) -> Set<String> {
            var tokens = Set<String>()
            for word in title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                if word.contains(where: { $0.unicodeScalars.first?.properties.isIdeographic == true }) {
                    for (a, b) in zip(word, word.dropFirst()) { tokens.insert(String([a, b])) }
                } else if word.count >= 3 && !["the", "and", "for", "with", "how", "from"].contains(word) {
                    tokens.insert(String(word))
                }
            }
            return tokens
        }
        let keywords = terms(current?.talk.title ?? "")
        let candidates = recent.enumerated().filter { $0.element.id != lead && $0.element.source != group }
        let older = candidates.filter { $0.offset >= 6 }
        let pool = group == nil && older.count >= 3 ? older : candidates
        return pool.prefix(160).map { index, entry in
            var score = entry.source == anchor ? 2 : 0
            if let track, entry.talk.track == track { score += 3 }
            if entry.talk.item.read != true { score += 1 }
            score += min(4, keywords.intersection(terms(entry.talk.title)).count * 2)
            return (score, index, entry)
        }.sorted { ($0.0, $1.1) > ($1.0, $0.1) }.prefix(24).map(\.2)
    }
}
