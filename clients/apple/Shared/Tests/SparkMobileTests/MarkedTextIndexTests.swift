import Foundation
import SparkCore
import Testing
@testable import SparkMobile

struct MarkedTextIndexTests {
    private typealias Mark = MacShare.State.Mark

    @Test func importedSecondQuoteRejectsChangedTotals() throws {
        let raw = "同文。\n\n" + marked("同文") + "。"
        let result = PhoneCopy.highlights(raw, clean: PhoneCopy.clean(raw), title: "", notes: ["第二处"], at: Date())
        let mark = try #require(result.placed.first)
        #expect(mark.occurrenceCount == 2)
        #expect(mark.note == "第二处" && mark.quote == "同文")
        for body in ["同文。", "同文。\n\n同文。\n\n同文。"] {
            #expect(Highlight.locate([mark], in: ArticleBlock.parse(body)).isEmpty)
        }
    }

    @Test func partialSelectionAmongRepeatedQuotes() {
        check("echo \(marked("echo")) echo \(marked("echo")) echo", notes: ["second", "fourth"], marks: [
            expected("echo", nth: 1, count: 5, order: 0, note: "second"),
            expected("echo", nth: 3, count: 5, order: 1, note: "fourth"),
        ])
    }

    @Test func oneHundredTwentyOccurrencesKeepTheirOrdinals() {
        let quote = "repeated passage"
        let notes = (0..<120).map { "note \($0)" }
        let body = Array(repeating: marked(quote), count: notes.count).joined(separator: " / ")
        check(body, notes: notes, marks: notes.enumerated().map { nth, note in
            expected(quote, nth: nth, count: 120, order: nth, note: note)
        })
    }

    @Test func interleavedQuotesIncludeOverlappingOccurrences() {
        check("ab\(marked("aba")) | \(marked("ba")) | \(marked("aba"))", notes: ["inner", "middle", "last"], marks: [
            expected("aba", nth: 1, count: 3, order: 0, note: "inner"),
            expected("ba", nth: 2, count: 4, order: 0, note: "middle"),
            expected("aba", nth: 2, count: 3, order: 1, note: "last"),
        ])
    }

    @Test func countsFollowPassagesAndTableCellsInReadingOrder() {
        let body = """
        echo

        | Left | Right |
        | --- | --- |
        | echo | \(marked("echo")) |
        | \(marked("echo")) | echo |

        \(marked("echo"))
        """
        check(body, notes: ["right cell", "left cell", "paragraph"], marks: [
            expected("echo", nth: 2, count: 6, order: 0, note: "right cell"),
            expected("echo", nth: 3, count: 6, order: 1, note: "left cell"),
            expected("echo", nth: 5, count: 6, order: 2, note: "paragraph"),
        ])
    }

    @Test func missingAndAmbiguousQuotesKeepTheirNotesWithoutShiftingLaterNotes() {
        // Link destinations are present in Markdown but absent from the rendered passages.
        let body = """
        [First](https://example.invalid/\(marked("ghost"))) \(marked("keep"))
        [Second](https://example.invalid/\(marked("echo"))) echo echo \(marked("finish"))
        """
        check(body, notes: ["missing", "visible", "ambiguous"], marks: [
            expected("keep", nth: 0, count: 1, order: 0, note: "visible"),
            expected("finish", nth: 0, count: 1, order: 0, note: ""),
        ], lost: [
            .init(quote: "ghost", note: "missing"),
            .init(quote: "echo", note: "ambiguous"),
        ])
    }

    @Test func unicodeQuotesAfterMultiScalarGraphemesKeepTheirPositions() {
        let quote = "汉字👩🏽‍💻"
        let accent = "e\u{301}"
        check("🙂\(quote) / \(accent) / 👨‍👩‍👧‍👦\(marked(quote)) / \(marked(accent))",
              notes: ["emoji", "accent"], marks: [
            expected(quote, nth: 1, count: 2, order: 0, note: "emoji"),
            expected("é", nth: 1, count: 2, order: 0, note: "accent"),
        ])
    }

    @Test func simpleTextMatchesTheFullRenderer() {
        for source in ["  这是第 1 段，Hello World！  ", marked("重点"), "a  b", "123", "中文。！？、：；",
                       "   ", "中文。**原话**", "录音[链接](https://example.invalid)", "e\u{301} 🧭",
                       String(repeating: "文", count: 4096) + "."] {
            #expect(MarkedText.scalars(source) == Array(ArticleText.plain(source).unicodeScalars))
        }
    }

    private struct Lost: Equatable {
        let quote, note: String
    }

    private func marked(_ quote: String) -> String {
        "\(PhoneCopy.opens)\(quote)\(PhoneCopy.closes)"
    }

    private func expected(_ quote: String, nth: Int, count: Int, order: Int, note: String) -> Mark {
        let digest = SparkTransport.fingerprint(Data(quote.utf8)).prefix(16)
        return Mark(key: "t:\(digest):\(order)", quote: quote, nth: nth, count: count, note: note)
    }

    private func check(_ body: String, notes: [String], marks: [Mark], lost: [Lost] = [],
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let title = "Synthetic article"
        let actual = MarkedText.inline(body, title: title, notes: notes)
        let baseline = unindexedInline(body, title: title, notes: notes)
        let actualLost = actual.lost.map { Lost(quote: $0.quote, note: $0.note) }
        #expect(actual.marks == marks, sourceLocation: sourceLocation)
        #expect(actualLost == lost, sourceLocation: sourceLocation)
        #expect(actual.marks == baseline.marks, sourceLocation: sourceLocation)
        #expect(actualLost == baseline.lost, sourceLocation: sourceLocation)
    }

    /// Mirrors the original inline path by scanning every passage separately for each placed mark.
    private func unindexedInline(_ body: String, title: String, notes: [String]) -> (marks: [Mark], lost: [Lost]) {
        let clean = PhoneCopy.clean(body)
        guard clean != body else { return ([], []) }
        let page = MarkedText(clean, title: title)
        let highlights = PhoneCopy.highlights(body, clean: clean, title: title, notes: notes,
                                              at: Date(timeIntervalSince1970: 0), in: page)
        var orders: [String: Int] = [:]
        let marks = highlights.placed.compactMap { highlight -> Mark? in
            guard let quote = highlight.quote else { return nil }
            let seal = PassageSeal(Array(quote.unicodeScalars))
            let places = page.texts.enumerated().flatMap { passage, text in
                seal.places(in: text).map { (passage: passage, start: $0) }
            }
            let nth = places.firstIndex { place in
                let passage = page.passages[place.passage]
                return passage.paragraph == highlight.paragraph
                    && passage.leaf == highlight.leaf
                    && place.start == highlight.start
            }
            let order = orders[quote, default: 0]
            orders[quote] = order + 1
            return expected(quote, nth: nth ?? 0, count: places.count, order: order, note: highlight.note)
        }
        return (marks, highlights.lost.map { Lost(quote: $0.quote, note: $0.note) })
    }
}
