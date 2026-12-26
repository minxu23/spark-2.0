import CoreText
import SparkMobile
import Testing

/// With made-up judgements.
struct VerdictLinesTests {
    private let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 25, "zh-Hans" as CFString)!
    private func letters(_ line: String) -> Int { line.filter { $0.isLetter || $0.isNumber }.count }

    @Test func theLastLineIsNeverLeftWithALetterOrTwo() {
        let words = "城市储能的回本时间会在两年内缩短一半以上并带动电网改造的订单持续增长到后年"
        for length in 10...words.count {
            for width in [260.0, 304, 348, 520] {
                let text = String(words.prefix(length)) + "。"
                let plain = VerdictLines.broken(text, font: font, width: width), lines = VerdictLines.balanced(text, font: font, width: width)
                #expect(lines.count == plain.count)
                #expect(lines.joined() == text)
                if lines.count > 1 { #expect(letters(lines.last!) >= 3, "\(width): \(lines)") }
            }
        }
    }

    @Test func whatIsOverTheMostLinesGoesIntoTheLast() {
        #expect(VerdictLines.cut(["甲", "乙"], to: 3) == ["甲", "乙"])
        #expect(VerdictLines.cut(["甲", "乙", "丙", "丁"], to: 3) == ["甲", "乙", "丙丁"])
    }

    @Test func nothingBeforeTheWidthIsKnown() {
        #expect(VerdictLines.broken("一个判断", font: font, width: 0) == [])
    }
}
