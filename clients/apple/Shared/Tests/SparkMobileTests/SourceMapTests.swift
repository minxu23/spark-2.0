import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@Suite struct SourceMapTests {
    private func map(_ paragraph: String) throws -> (map: SourceMap, texts: [String]) {
        let texts = Passage.all(in: ArticleBlock.parse(paragraph)).map(\.source)
        return (try #require(SourceMap(paragraph: paragraph, texts: texts)), texts.map(ArticleText.plain))
    }

    /// The Markdown behind the first place where the words stand in one text.
    private func quote(_ words: String, in paragraph: String, leaf: Int = 0) throws -> String? {
        let (map, texts) = try map(paragraph)
        let start = try #require(PassageSeal(words).places(in: Array(texts[leaf].unicodeScalars)).first)
        let range = start..<(start + words.unicodeScalars.count)
        guard let found = map.source(leaf: leaf, range) else { return nil }
        // Every other device finds the same words again.
        let back = map.shown(found.range)
        #expect(back.count == 1 && back.first?.leaf == leaf && back.first?.range == range, "\(paragraph)")
        #expect(map.quote(found.range) == found.quote)
        return found.quote
    }

    @Test func wordsAreFoundInTheMarkdown() throws {
        #expect(try quote("两项安排", in: "先列出两项**安排**。") == "两项**安排**")
        #expect(try quote("安排", in: "先列出两项**安排**。") == "安排")
        #expect(try quote("bc", in: "[a](https://bc.example/bc)bc") == "bc")
        // What looks like an address inside code is shown as it is.
        #expect(try quote("example.org", in: "写作 `[甲](example.org/abc)` 即可") == "example.org")
        #expect(try quote("甲乙", in: "[甲](https://a.example)乙") == "[甲](https://a.example)乙")
        #expect(try quote("1 个苹果", in: "1. 1 个苹果") == "1 个苹果")
        #expect(try quote("二", in: "- 一\n- 二", leaf: 1) == "二")
        #expect(try quote("同", in: "- 同\n- 同", leaf: 1) == "同")
        #expect(try quote("标题", in: "## 标题") == "标题")
        #expect(try quote("乙", in: "> 甲\n> 乙") == "乙")
        #expect(try quote("丙", in: "| 甲 | 乙 |\n|---|---|\n| 乙 | 丙 |", leaf: 1) == "丙")
        #expect(try quote("x^2", in: "设 $x^2$ 为正") != nil)
        #expect(try quote("三口", in: "👨‍👩‍👧 一家三口出门。") == "三口")
        #expect(try quote("A&B", in: "看 A&amp;B 吧") == "A&amp;B")
    }

    @Test func theSameWordsAreToldApart() throws {
        let (map, texts) = try map("甲说可以。**乙说**不行。")
        #expect(texts == ["甲说可以。乙说不行。"])
        #expect(map.source(leaf: 0, 6..<7)?.range == 8..<9)
    }

    @Test func aRangeMayReachOverSeveralItems() throws {
        let (map, _) = try map("- 一二\n- 三四")
        let found = map.shown(3..<8)
        #expect(found.map(\.leaf) == [0, 1] && found.map(\.range) == [1..<2, 0..<1])
    }

    @Test func aParagraphThatReadsDifferentlyIsLeftAlone() {
        #expect(SourceMap(paragraph: "甲\n```", texts: ["别的"]) == nil)
        // The article leaves out a first heading that repeats its title.
        #expect(SourceMap(paragraph: "# 标题\n正文", texts: ["正文"])?.source(leaf: 0, 0..<2)?.quote == "正文")
    }
}
