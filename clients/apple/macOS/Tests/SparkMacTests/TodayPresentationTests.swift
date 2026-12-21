import Foundation
import Testing
@testable import SparkMac

@MainActor struct TodayPresentationTests {
    @Test func explicitRisksOnly() {
        #expect(!TodayLine(id: "a", topic: "会议", text: "无新增风险").isRisk)
        #expect(TodayLine(id: "b", topic: "项目", text: "风险预警：交付延期").isRisk)
        #expect(TodayLine(id: "c", topic: "提醒", text: "延期", flagged: true).isRisk)
    }

    @Test func compactCategoryRowsPreserveShelfOrder() {
        let rows = TodayFilters.compactRows
        #expect(rows.map(\.count) == [4, 4])
        #expect(rows.flatMap { $0 } == Article.shelfTabs)
    }

    @Test func categoriesHaveStableAccessibilityIdentifiers() {
        let identifiers = Article.shelfTabs.map { TodayFilters.categoryIdentifier($0) }
        #expect(identifiers == [
            "today.category.全部", "today.category.剪藏", "today.category.随手记", "today.category.播客",
            "today.category.会议", "today.category.论文", "today.category.信息", "today.category.简报",
        ])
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
