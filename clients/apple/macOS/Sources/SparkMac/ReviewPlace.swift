import Foundation

enum ReviewPage: String, CaseIterable {
    case overview = "概览", notes = "读书笔记", reports = "复盘报告", topics = "主题"
}

/// Where the person is under 「复盘」.
enum ReviewPlace: Hashable {
    case page(ReviewPage), ask
    /// The articles of a topic, and what was highlighted in them.
    case topic(String), marks(String)
    /// A report that is being made.
    case report(UUID)
}

/// What the library tells about the person's reading. Counted here, without a model.
struct ReviewFacts {
    struct Noted: Identifiable {
        let article: Article
        let extracts: [ReviewExtract]
        var id: String { article.id }
        var marks: [ReviewExtract] { extracts.filter { $0.label != "读后感" } }
        var hasComment: Bool { extracts.contains { !$0.comment.isEmpty || $0.label == "读后感" } || !article.remark.isEmpty }
    }

    struct Topic: Identifiable, Hashable {
        let name: String
        let count: Int
        var id: String { name }
    }

    struct Passage {
        let article: Article
        let extract: ReviewExtract
    }

    var noted = [Noted]()
    var marks = [Passage]()
    /// By the number of articles, by those of the last 30 days, and by the number of highlights.
    var topics = [Topic](), recent = [Topic](), marked = [Topic]()
    /// Names that differ only in case, spaces or hyphens. The more frequent one comes first.
    var alike = [(name: String, other: String)]()
    var week: ReviewReadingActivity?
    var weekMarks = 0

    init() {}

    @MainActor init(_ workspace: Workspace, now: Date = .now) {
        let articles = workspace.articles.filter { !workspace.isFolded($0) }
        noted = articles.compactMap { article in
            guard article.kind != "简报", workspace.noted(article) || !article.excerpts.isEmpty else { return nil }
            let extracts = workspace.extracts(article)
            return extracts.isEmpty && article.remark.isEmpty ? nil : Noted(article: article, extracts: extracts)
        }.sorted { ($0.article.modified ?? .distantPast, $0.id) > ($1.article.modified ?? .distantPast, $1.id) }
        marks = noted.flatMap { row in row.marks.map { Passage(article: row.article, extract: $0) } }

        let since = now.addingTimeInterval(-30 * 86_400)
        topics = Self.ranked(articles.lazy.map { ($0.tags, 1) })
        recent = Array(Self.ranked(articles.lazy.filter { (BriefScope.arrival($0) ?? .distantPast) >= since }.map { ($0.tags, 1) }).prefix(6))
        marked = Self.ranked(noted.lazy.map { ($0.article.tags, $0.marks.count) })
        alike = Self.alike(topics)

        if workspace.isLocal {
            let known = Set(articles.map(\.id))
            let dates = workspace.journal?.lastReadingDates(for: workspace.recentlyRead.filter(known.contains)) ?? [:]
            let activity = ReviewReadingActivity(dates: dates, now: now, calendar: .autoupdatingCurrent)
            week = activity
            weekMarks = noted.filter { activity.articleIDs.contains($0.id) }.reduce(0) { $0 + $1.marks.count }
        }
    }

    static func ranked(_ rows: some Sequence<(tags: [String], count: Int)>) -> [Topic] {
        var counts = [String: Int]()
        for row in rows where row.count > 0 { for tag in Set(row.tags) { counts[tag, default: 0] += row.count } }
        return counts.map { Topic(name: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    static func alike(_ topics: [Topic]) -> [(name: String, other: String)] {
        var first = [String: String](), pairs = [(name: String, other: String)]()
        for topic in topics {
            let plain = topic.name.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? topic.name
            let key = String(plain.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
            guard !key.isEmpty else { continue }
            if let name = first[key] { pairs.append((name, topic.name)) } else { first[key] = topic.name }
        }
        return pairs
    }
}
