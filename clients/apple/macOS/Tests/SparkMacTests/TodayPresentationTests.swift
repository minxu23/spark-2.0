import Foundation
import Testing
@testable import SparkMac

@MainActor struct TodayPresentationTests {
    @Test func explicitRisksOnly() {
        #expect(!TodayLine(id: "a", topic: "会议", text: "无新增风险").isRisk)
        #expect(TodayLine(id: "b", topic: "项目", text: "风险预警：交付延期").isRisk)
        #expect(TodayLine(id: "c", topic: "提醒", text: "延期", flagged: true).isRisk)
    }

    @Test func columnNeedsRoom() {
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
