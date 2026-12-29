import Foundation

struct MeetingIndex {
    struct Detail {
        let sessions: [Article]
        let shown: [Article]
        let summary: Article?
        let sections: [Article]
        let formats: [String]
        let readCount: Int
        let filtering: Bool

        var showSessions: Bool {
            filtering || !sessions.isEmpty || (summary == nil && sections.isEmpty)
        }
    }

    let all: [String: [Article]]
    let matches: [String: [Article]]
    private let totals: [String: Int]
    let recent: [Article]
    let editions: [Article]
    let years: [String]
    let series: [String]
    let counts: [String: [String: Int]]
    let topics: [String: String]
    private let subjects: [String: String]

    func subject(_ item: Article) -> String {
        subjects[item.edition] ?? item.shelfSubject
    }

    private static func subjectLabel(_ entries: [Article]) -> String {
        let talks = entries.filter(isSession)
        let tracks = Set(talks.map { Meeting.Classification($0).track }.filter { !$0.isEmpty })
        if tracks.count > 1 { return "\(tracks.count) 个分会场" }
        let labels = Set(talks.map(\.shelfSubject).filter { $0 != "未分组" && !$0.isEmpty })
        if labels.count > 1 { return "\(labels.count) 个主题" }
        return labels.first ?? tracks.first ?? entries.first?.shelfSubject ?? ""
    }

    init(_ items: [Article], all source: [Article], searching: Bool = false) {
        let scoped = Dictionary(grouping: source, by: \.edition)
        all = scoped
        let withSessions = Set(scoped.compactMap { edition, entries in
            entries.contains(where: Self.isSession) ? edition : nil
        })
        let browse = searching ? source : source.filter {
            Self.isSession($0) || !withSessions.contains($0.edition)
        }
        let allowed = Set(browse.map(\.id))
        totals = Dictionary(grouping: browse, by: \.edition).mapValues(\.count)
        let ordered = items.filter { allowed.contains($0.id) }.sorted {
            ($0.meta.collected ?? $0.modified ?? .distantPast, $0.id) >
                ($1.meta.collected ?? $1.modified ?? .distantPast, $1.id)
        }
        recent = ordered.filter(Self.isSession)
        let groups = Dictionary(grouping: ordered, by: \.edition)
        matches = groups
        let heads = orderedUnique(ordered.map(\.edition)).compactMap { groups[$0]?.first }
        editions = heads
        years = Array(Set(heads.map(\.eventYear))).sorted(by: >)
        series = orderedUnique(heads.map(\.seriesName))
        var counts = [String: [String: Int]]()
        let byEdition = scoped.mapValues(Self.subjectLabel)
        subjects = byEdition
        var topics = [String: String]()
        for head in heads {
            counts[head.seriesName, default: [:]][head.eventYear] = groups[head.edition]?.count
            if topics[head.seriesName] == nil { topics[head.seriesName] = byEdition[head.edition] }
        }
        self.counts = counts
        self.topics = topics
    }

    static func isSession(_ article: Article) -> Bool {
        !article.isMeetingSummary && !MeetingSummary.isSummary(article)
    }

    static func isVisible(_ article: Article, place: String, ownership: String, folded: Bool) -> Bool {
        article.kind == "会议" && !folded &&
            (place == "全部" || article.place == place) &&
            (ownership == "全部" || article.ownership == ownership)
    }

    static func title(_ article: Article) -> String {
        let meeting = Meeting.Classification(article)
        return meeting.name.isEmpty ? article.edition : meeting.name
    }

    func detail(_ edition: String, format: String, searching: Bool,
                order: [String: Int], seen: Set<String>) -> Detail {
        let entries = all[edition] ?? []
        let sessions = entries.filter(Self.isSession).sorted {
            (order[$0.id] ?? .max, $0.meta.agendaOrder ?? .max, $0.id) <
                (order[$1.id] ?? .max, $1.meta.agendaOrder ?? .max, $1.id)
        }
        let filtering = searching || !format.isEmpty
        let matchingIDs = searching ? Set((matches[edition] ?? []).map(\.id)) : []
        let shown = sessions.filter {
            (!searching || matchingIDs.contains($0.id)) && (format.isEmpty || $0.meta.format == format)
        }
        let about = filtering ? [] : entries.filter { !Self.isSession($0) }.sorted {
            ($0.meta.agendaOrder ?? .max, $0.title) < ($1.meta.agendaOrder ?? .max, $1.title)
        }
        let summary = about.first {
            MeetingSummary.isSummary($0) || $0.documents.first?.markdown.contains("## 大会总结") == true
        }
        return Detail(sessions: sessions, shown: shown, summary: summary,
                      sections: about.filter { $0.id != summary?.id }, formats: orderedUnique(sessions.map(\.meta.format)),
                      readCount: sessions.lazy.filter { seen.contains($0.id) }.count, filtering: filtering)
    }

    func resume(_ history: [String], spots: [String: ReadingSpot]) -> Article? {
        Self.resume(recent, history: history, spots: spots)
    }

    static func resume(_ sessions: [Article], history: [String], spots: [String: ReadingSpot]) -> Article? {
        let ids = Set(sessions.map(\.id))
        guard let id = history.first(where: { ids.contains($0) && spots[$0]?.canResume == true }) else { return nil }
        return sessions.first { $0.id == id }
    }

    func caption(_ item: Article) -> String {
        let n = matches[item.edition]?.count ?? 0, total = totals[item.edition] ?? 0
        return n == total ? "\(n) 篇资料" : "\(n) / \(total) 篇匹配"
    }
}
