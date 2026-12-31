import Foundation
import SparkCore
import Testing
@testable import SparkMobile

struct FocusReadingTests {
    private func row(_ i: Int) -> ShelfItem {
        ShelfItem(kind: .doc, id: String(i), title: "Item", rev: 1, updated: 1)
    }

    @Test func shortQueuesAndDuplicates() {
        #expect(FocusReading.queue([[], []]) { $0 }.isEmpty)
        let groups = [[row(1)], [row(1), row(3)], [row(3), row(1), row(2)]]
        for _ in 0..<2 {
            let picked = FocusReading.queue(groups) { $0 }
            #expect(picked.map(\.id) == ["1", "3", "2"])
        }
    }

    @Test func stopAtFiveUnreadAfterLocalChanges() {
        var visits = 0
        let groups = [[row(0)], (0...100).map(row)]
        let picked = FocusReading.queue(groups) { original in
            visits += 1
            var item = original
            item.read = item.id == "1"
            return item
        }
        #expect(picked.map(\.id) == ["0", "2", "3", "4", "5"])
        #expect(visits == 7)
    }

    @Test func focusSkipsMediaOverviewsBeforeApplyingLimit() {
        let overviews = ["播客", "会议"].map {
            ShelfItem(kind: .doc, id: $0, title: $0 == "播客" ? "节目总结" : "大会总结",
                      rev: 1, updated: 1, category: $0, source: "测试副本")
        }
        let article = ShelfItem(kind: .doc, id: "clip", title: "大会总结", rev: 1, updated: 1, category: "剪藏")
        let picked = FocusReading.queue([overviews, [article], (1...6).map(row)]) { $0 }
        #expect(picked.map(\.id) == ["clip", "1", "2", "3", "4"])
    }

    @Test func progressRequiresAValidDenominator() {
        var record = ReadingRecord()
        record.section = .body
        let body = ReadingSection.body.rawValue
        record.places[body] = ReadingPlace(paragraph: 4, paragraphCount: 10, seal: PassageSeal("x"))
        #expect(record.readingFraction == 0.4)
        record.places[body]?.paragraphCount = nil
        #expect(record.readingFraction == nil)
        record.places[body]?.paragraphCount = 4
        #expect(record.readingFraction == nil)
    }
}
