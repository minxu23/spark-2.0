import Foundation

/// Compute the rail from the whole shelf so a search or unread filter doesn't change its order.
struct PodcastShelf {
    let episodes: [Article]
    let groups: [String: [Article]]
    let pinned: [String]
    let featured: [String]
    let others: [String]
    let recentUnread: [String: Int]

    var topicCounts: [String: Int] {
        groups.values.reduce(into: [:]) { counts, entries in
            for topic in Set(entries.map(\.shelfSubject)) { counts[topic, default: 0] += 1 }
        }
    }

    init(_ articles: [Article], pins: [String], seen: Set<String>, now: Date) {
        self.init(articles, pins: pins, now: now, isRead: { seen.contains($0.id) })
    }

    init(_ articles: [Article], pins: [String], now: Date, isRead: (Article) -> Bool) {
        let sorted = articles.sorted { ($0.podcastDate ?? .distantPast) > ($1.podcastDate ?? .distantPast) }
        episodes = sorted
        groups = Dictionary(grouping: sorted, by: \.showName)
        let names = orderedUnique(sorted.map(\.showName))
        let valid = Array(orderedUnique(pins).filter(names.contains).prefix(4))
        pinned = valid
        let top = valid.isEmpty ? Array(names.prefix(4)) : valid
        featured = top
        others = Array(names.lazy.filter { !top.contains($0) }.prefix(5))
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        recentUnread = sorted.reduce(into: [:]) { result, article in
            if let date = article.podcastDate, (week..<tomorrow).contains(date), !isRead(article) {
                result[article.showName, default: 0] += 1
            }
        }
    }
}
