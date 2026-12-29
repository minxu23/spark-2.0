import Foundation
import Testing
@testable import SparkMac

@MainActor
struct PodcastShelfSpecTests {
    @Test func readingPositionCountsAsReadInRailAndFilter() {
        let now = Date.now
        let resumed = episode("resumed", show: "节目 A", date: now)
        let unread = episode("unread", show: "节目 A", date: now)
        let ws = Workspace()
        ws.savedSpots[resumed.id] = .init(part: 0, block: 2, percent: 30)
        ws.catalog.view.status = "未读"

        let shelf = PodcastShelf([resumed, unread], pins: [], now: now) { ws.isRead($0) }

        #expect(!ws.catalog.seen.contains(resumed.id))
        #expect(!ws.catalog.accepts(resumed, workspace: ws))
        #expect(ws.catalog.accepts(unread, workspace: ws))
        #expect(shelf.recentUnread == ["节目 A": 1])
    }

    @Test func recentFallbackDoesNotCountAsPinned() {
        let now = Date.now
        let newest = episode("newest", show: "节目 A", date: now)
        let older = episode("older", show: "节目 B", date: now.addingTimeInterval(-60))
        let fallback = PodcastShelf([newest, older], pins: ["已移除节目"], seen: [], now: now)
        let pinned = PodcastShelf([newest, older], pins: ["节目 B", "节目 B"], seen: [], now: now)

        #expect(fallback.pinned.isEmpty)
        #expect(fallback.featured == ["节目 A", "节目 B"])
        #expect(pinned.pinned == ["节目 B"])
        #expect(pinned.featured == ["节目 B"])
        #expect(pinned.others == ["节目 A"])
    }

    private func episode(_ id: String, show: String, date: Date) -> Article {
        Article(id: id, kind: "播客", source: show, title: id, summary: "", sections: [], modified: date)
    }
}
