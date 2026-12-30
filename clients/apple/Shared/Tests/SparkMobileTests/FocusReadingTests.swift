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
