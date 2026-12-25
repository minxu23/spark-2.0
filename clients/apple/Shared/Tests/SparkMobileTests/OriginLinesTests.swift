import Testing
@testable import SparkMobile

@Suite struct OriginLinesTests {
    @Test func theListAtTheStartJoinsTheLineBelowTheTitle() throws {
        let blocks = ArticleBlock.parse("- 来源：城市笔记\n- 发布时间：2025-03-02 10:00\n- 收录时间：2025年3月5日\n- 备注：别的\n\n正文。")
        let lines = try #require(OriginLines(blocks, year: 2026))
        #expect(lines.source == "城市笔记" && lines.published == "2025 年 3 月 2 日发布" && lines.collected == "2025 年 3 月 5 日收录")
        #expect(lines.hidden == Set(blocks.prefix(3).map(\.id)))
        #expect(OriginLines(blocks, kept: [blocks[0].id], year: 2025)?.hidden.count == 2)
    }

    @Test func aQuoteOfThePhoneKeepsItsSigns() {
        #expect(!QuoteMarkup.isMarked("if a == b and *c* # install"))
        #expect(QuoteMarkup.literal("# install\na == b").map(\.text) == ["# install", "a == b"])
        #expect(QuoteMarkup.isMarked("**重点**") && QuoteMarkup.isMarked("- 一项") && QuoteMarkup.isMarked("### 结论"))
    }

    @Test func aListThatSaysSomethingElseStays() {
        #expect(OriginLines(ArticleBlock.parse("- 来源：城市笔记\n- 别的")) == nil)
        #expect(OriginLines(ArticleBlock.parse("- 发布时间：[今天](https://example.org)")) == nil)
        #expect(OriginLines(ArticleBlock.parse("一\n\n二\n\n三\n\n四\n\n- 收录时间：2025-03-05")) == nil)
    }
}
