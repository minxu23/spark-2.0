import Testing
import SparkMobile
@testable import SparkMac

@Suite struct QuoteTextTests {
    @Test func dropsMarkdownSignsAndKeepsListsAndHeadings() {
        let blocks = QuoteMarkup.blocks("### 结论\n**组合优化**（如[芯片布局](https://example.com/a)）很难。[^note-1]\n\n- 更快==搜索==\n2. 联合优化")
        #expect(blocks.map(\.kind) == [.heading, .paragraph, .item("•"), .item("2.")])
        let words = blocks.map { String(QuoteMarkup.inline($0.text).characters) }
        #expect(words == ["结论", "组合优化（如芯片布局）很难。", "更快搜索", "联合优化"])
        #expect(QuoteMarkup.inline(blocks[1].text).runs.allSatisfy { $0.link == nil })
    }

    @Test func foldsOnlyLongQuotes() {
        #expect(QuoteMarkup.folded(QuoteMarkup.blocks(String(repeating: "字", count: 280))).cut == false)
        let long = QuoteMarkup.folded(QuoteMarkup.blocks("**" + String(repeating: "字", count: 400) + "**"))
        #expect(long.cut)
        #expect(String(QuoteMarkup.inline(long.blocks[0].text).characters) == String(repeating: "字", count: 238) + "…")
        #expect(QuoteMarkup.folded(QuoteMarkup.blocks(Array(repeating: "- 项", count: 9).joined(separator: "\n"))).blocks.count == 6)
    }
}
