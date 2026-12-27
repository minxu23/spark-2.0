import Foundation
import SparkMobile

/// What was read, and what 「推荐」 offers.
extension Workspace {
    func isRead(_ article: Article) -> Bool {
        if article.kind == "简报" { return isLocal ? hasReadBrief(article) : briefRead }
        return catalog.seen.contains(article.id) || savedSpots[article.id] != nil || progress[article.id] != nil
    }

    func isFolded(_ article: Article) -> Bool { jobs?.organization.entries[article.id]?.folded == true }

    /// Notes and reports are the person's own, and a report of today has its own state.
    func countsAsUnread(_ article: Article) -> Bool {
        !["随手记", "报告", "简报"].contains(article.kind) && !article.isShowSummary && !isFolded(article) && !isRead(article)
    }

    var unreadByKind: [String: Int] {
        var counts = [String: Int]()
        for article in articles where countsAsUnread(article) { counts[article.kind, default: 0] += 1 }
        counts["全部"] = counts.values.reduce(0, +)
        return counts
    }

    /// The articles read last, without the one that is open.
    func recentArticles(_ limit: Int) -> [Article] {
        guard isLocal else { return [resumeArticle] }
        guard !recentlyRead.isEmpty else { return [] }
        let wanted = Set(recentlyRead.prefix(limit * 3))
        let known = Dictionary(articles.filter { wanted.contains($0.id) }.map { ($0.id, $0) }) { first, _ in first }
        return Array(recentlyRead.prefix(limit * 3).compactMap { known[$0] }.prefix(limit))
    }

    var picks: [Article] {
        let known = Dictionary(articles.filter { pickedIDs.contains($0.id) }.map { ($0.id, $0) }) { first, _ in first }
        return pickedIDs.compactMap { known[$0] }
    }

    /// Another choice needs more unread articles than those three.
    var canPickOthers: Bool { hasMorePicks }

    /// Keeps the choice while one of it is unread, so that the list stands still.
    func pick(others: Bool = false) {
        let now = picks, resumed = shelfContinuation()?.id
        if others { passedPicks.formUnion(pickedIDs) }
        else if now.count == 3, now.contains(where: { !isRead($0) }), !now.contains(where: { $0.id == resumed }) { return }

        let all = articles.filter { !["报告", "简报"].contains($0.kind) && !$0.isShowSummary && !isFolded($0) }
        let dates = journal?.lastReadingDates(for: recentlyRead) ?? [:]
        func choose() -> [String] {
            PickCandidate.choose(from: all.map { article in
                PickCandidate(id: article.id, category: article.kind, source: article.source, updated: article.modified ?? .distantPast,
                              isReady: article.kind != "随手记" && !article.sections.isEmpty && article.id != resumed && !passedPicks.contains(article.id),
                              read: isRead(article), starred: stars.contains(article.id),
                              marks: noted(article) ? max(1, article.excerpts.count) : 0, opened: dates[article.id])
            })
        }
        var chosen = choose()
        // After the last ones it begins anew.
        if others, chosen.count < 3, !passedPicks.isEmpty {
            passedPicks = []
            chosen = choose()
        }
        pickedIDs = chosen
        hasMorePicks = all.lazy.filter { $0.kind != "随手记" && $0.id != resumed && !self.isRead($0) }.prefix(4).count == 4
    }
}
