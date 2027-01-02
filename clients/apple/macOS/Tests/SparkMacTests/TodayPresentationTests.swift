import Foundation
import Testing
@testable import SparkMac

@MainActor struct TodayPresentationTests {
    @Test func columnNeedsRoom() {
        // Grouped categories begin where the centered list begins.
        #expect(PageShape(width: 1515, open: true).lead == (1515 - PageShape(width: 1515, open: true).column - 840) / 2)
        #expect(PageShape(width: 1000, open: true).lead == 64)
        #expect(PageShape(width: 800, open: true).lead == 32)
        #expect(!PageShape(width: 899, open: true).hasColumn)
        #expect(!PageShape(width: 1400, open: false).hasColumn)
        #expect(PageShape(width: 900, open: true).column == 272)
        #expect(PageShape(width: 2200, open: true).column == 320)
    }

    @Test func onlyExplicitEventsFromTodayForward() throws {
        let now = try #require(Article.contentDate([:], "20261219"))
        let notes = ["20261218", "20261228", "20261222", "20261219", "无日期"].map { stamp in
            var item = Article.samples[0]
            item.id = stamp
            item.meta = ShelfMetadata(["published": "20261220", "事件日期": stamp])
            return item
        }
        let events = TodayEvent.upcoming(notes, local: true, now: now.addingTimeInterval(3600))
        #expect(events.map(\.id) == ["20261219", "20261222"])
        #expect(TodayEvent.upcoming([], local: true, now: now).isEmpty)
    }
}
