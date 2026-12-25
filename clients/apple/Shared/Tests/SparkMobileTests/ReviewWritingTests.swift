import Foundation
import Testing
@testable import SparkMobile

struct ReviewWritingTests {
    private func source(_ id: String, _ day: String) -> ReviewWriting.Source {
        var source = ReviewWriting.Source(id: id, title: "标题" + id, source: "来源")
        source.day = try? Date(day + "T04:00:00Z", strategy: .iso8601)
        source.summary = "一句话" + id
        return source
    }

    @Test func numbersLeadToArticles() {
        #expect(ReviewWriting.cited("甲 [1]，乙 [资料2]，丙 [1、3]，丁【2】。", count: 3) == "甲 [1]，乙 [2]，丙 [1][3]，丁[2]。")
        #expect(ReviewWriting.cited("没有的 [9]。链接 [1](https://example.com)。", count: 3) == "没有的 。链接 [1](https://example.com)。")
        // Claims point to the older articles, and the newer ones follow them.
        #expect(ReviewWriting.cited("判断 [C2]，依据 [E1]，[C9]", count: 5, claims: [2, 0], old: 3) == "判断 [1]，依据 [4]，")
    }

    @Test func topicKeepsTheOrderOfItsNumbers() throws {
        let prompt = ReviewWriting.topic("电网", [source("a", "2026-01-02"), source("b", "2026-03-04"), source("c", "2026-03-04")])
        let places = try ["[1] 《标题a》", "[2] 《标题b》", "[3] 《标题c》"].map { try #require(prompt.range(of: $0)).lowerBound }
        #expect(places == places.sorted())
        #expect(prompt.hasSuffix(ReviewWriting.numbers))
    }

    @Test func claimsRememberTheirArticle() throws {
        let old = [source("a", "2026-01-02"), source("b", "2026-01-03")], new = [source("c", "2026-06-01")]
        let answer = #"{"claim": "两年内会发生", "who": "甲", "source": 2, "horizon": "两年"}"#
        let next = try #require(ReviewWriting.verdict(answer, old: old, new: new))
        #expect(next.sources == [1])
        #expect(next.prompt.contains("[C1] 两年内会发生") && next.prompt.contains("[E1] 《标题c》"))
        #expect(ReviewWriting.verdict("没有", old: old, new: new) == nil)
    }
}
