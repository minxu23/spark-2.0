import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// Texts that share one view, and highlights that go over several of them.
@Suite struct RowTests {
    private func rows(_ text: String, start: Int? = nil) -> [ReadingRow] { ReadingRow.rows(ArticleBlock.parse(text), start: start) }
    private func texts(_ row: ReadingRow) -> [String] { if case .run(let pieces) = row { pieces.map(\.text) } else { [] } }

    @Test func neighboursShareAViewUntilSomethingElseComes() {
        let rows = rows("一\n\n二\n\n- 三\n- 四\n\n> 五\n>\n> 六\n\n## 七\n\n八\n\n![图](a.png)\n\n九\n\n十")
        #expect(rows.map(texts) == [["一", "二", "三", "四", "五", "六"], [], [], [], ["九", "十"]])
        guard case .run(let pieces) = rows[0] else { return }
        #expect(pieces[4].style == .quote && pieces[2].style == .item(marker: "•", depth: 0))
        // The same names that a highlight uses.
        let known = Set(Passage.all(in: ArticleBlock.parse("一\n\n二\n\n- 三\n- 四\n\n> 五\n>\n> 六")).map(\.path))
        #expect(Set(pieces.map(\.path)) == known)
    }

    @Test func aQuoteAloneIsOneViewUnlessItIsHuge() {
        #expect(rows("## 题\n\n> 一\n>\n> 二\n\n## 题").map { texts($0).count } == [0, 2, 0])
        #expect(rows("## 题\n\n" + (0..<100).map { "> 第\($0)段" }.joined(separator: "\n>\n")).map { texts($0).count } == [0, 0])
    }

    @Test func aRowBeginsWhereTheReaderGoes() {
        let blocks = ArticleBlock.parse("一\n\n二\n\n三\n\n四"), rows = rows("一\n\n二\n\n三\n\n四", start: blocks[2].id)
        #expect(rows.map(\.id) == [blocks[0].id, blocks[2].id] && rows.map(texts) == [["一", "二"], ["三", "四"]])
    }

    @Test func aRowHasItsLimits() {
        let many = rows((0..<100).map { "第\($0)段" }.joined(separator: "\n\n"))
        #expect(many.map { texts($0).count } == [40, 40, 20])
        let long = String(repeating: "长", count: 5000)
        #expect(rows([long, long, "短"].joined(separator: "\n\n")).map { texts($0).count } == [0, 2])
        #expect(rows("> 引\n>\n> ## 题\n\n一\n\n二").map { texts($0).count } == [0, 2])
    }

    @Test func aSelectionIsLedToEveryText() {
        func map(_ text: String) -> TextMap { var map = TextMap(); map.add(text); return map }
        var run = RunMap()
        run.add(map("一二😀"), at: 0, path: [0])
        // 「•」 and a tab stand before it.
        run.add(map("三四"), at: 7, path: [1])
        #expect(run.parts(NSRange(location: 1, length: 7)) == [.init(path: [0], range: 1..<3), .init(path: [1], range: 0..<1)])
        #expect(run.parts(NSRange(location: 4, length: 3)).isEmpty && run.parts(NSRange(location: 8, length: 1)) == [.init(path: [1], range: 1..<2)])
        #expect(run.all.count == 2)
    }
}
