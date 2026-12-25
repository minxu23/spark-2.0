import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// What 「复盘」 counts, and the topics of a long list. The same rules as on Android.
@Suite struct LookBackTests {
    private static let now = Date(timeIntervalSince1970: 1_798_000_000)

    private func mark(_ daysAgo: Double, _ words: String = "划下的一句话", note: String = "") -> Highlight {
        let made = Self.now.addingTimeInterval(-daysAgo * 86_400)
        return Highlight(id: UUID(), section: .body, paragraph: 0, leaf: 0, start: 0, seal: PassageSeal(Substring(words).unicodeScalars[...]), quote: words, note: note, created: made, updated: made)
    }

    private func article(_ id: String, _ tags: [String], _ marks: [Highlight], opened: Double? = nil) -> LookBack.Read {
        LookBack.Read(key: .init(kind: .doc, id: id), title: id, opened: opened.map { Self.now.addingTimeInterval(-$0 * 86_400) }, marks: marks, tags: tags)
    }

    @Test func theTopicOfTheWeekNeedsFourHighlightsAndATag() {
        let three = LookBack([article("a", ["电网"], [mark(1), mark(2), mark(3)])], wrong: [:], now: Self.now)
        #expect(three.top == nil && three.marked == 3)
        let four = LookBack([article("a", ["电网"], [mark(1), mark(2)], opened: 1), article("b", ["电网", "储能"], [mark(3), mark(4), mark(9)], opened: 20)], wrong: [:], now: Self.now)
        #expect(four.top?.name == "电网" && four.top?.quotes.count == 4)
        #expect(four.read == 1 && four.marked == 4 && four.marks == 5)
        #expect(LookBack([article("a", [], [mark(1), mark(1), mark(1), mark(1)])], wrong: [:], now: Self.now).top == nil)
    }

    @Test func aDismissedTopicStaysAwayForAWeek() {
        let all = [article("a", ["电网"], [mark(1), mark(1), mark(1), mark(1)])]
        #expect(LookBack(all, wrong: ["电网": Self.now.addingTimeInterval(-86_400)], now: Self.now).top == nil)
        #expect(LookBack(all, wrong: ["电网": Self.now.addingTimeInterval(-8 * 86_400)], now: Self.now).top != nil)
    }

    @Test func earlierHighlightsStandBeforeThoseOfTheWeekAndKeepTheirOrderForADay() {
        let old = (0..<6).map { mark(Double(20 + $0), "旧\($0)") }
        let all = [article("a", [], old + [mark(1, "新")])]
        let first = LookBack(all, wrong: [:], now: Self.now), again = LookBack(all, wrong: [:], now: Self.now.addingTimeInterval(60))
        #expect(first.quotes.map(\.words) == again.quotes.map(\.words))
        #expect(first.quotes.last?.words == "新" && first.quotes.count == 7)
    }

    private func text(_ id: String, _ daysAgo: Int) -> LibraryText {
        let time = Int(Self.now.timeIntervalSince1970) - daysAgo * 86_400
        return LibraryText(LocalLibrary.Entry(id: id, title: id, rev: 1, created: time, updated: time, category: "剪藏", source: "报", summary: ""), in: URL(filePath: "/nowhere"))
    }

    private func topics(_ tags: [(String, [String], Int)], choices: TopicChoices = TopicChoices()) -> Topics {
        let states = Dictionary(uniqueKeysWithValues: tags.map { id, names, _ in var state = LocalLibrary.State(); state.tags = names; return (id, state) })
        return Topics(tags.map { text($0.0, $0.2) }, states, choices: choices, since: LibraryText.day(Self.now.addingTimeInterval(-30 * 86_400)))
    }

    @Test func theLatestTopicsCountWhatCameLatelyAndTheKindsStartAsTechnology() {
        var choices = TopicChoices()
        choices.kinds["公司甲"] = .organization
        let found = topics([("a", ["储能", "公司甲"], 1), ("b", ["储能"], 40), ("c", ["电网"], 2), ("d", ["电网"], 3), ("e", ["旧事"], 90)], choices: choices)
        #expect(found.latest.map(\.name) == ["电网", "储能", "公司甲"])
        #expect(found.latest.first?.fresh == 2)
        #expect(found.kind("储能") == .technology && found.of(.organization).map(\.name) == ["公司甲"] && found.of(.business).isEmpty)
        #expect(found.isSmall && found.search("储").map(\.name) == ["储能"])
    }

    @Test func alikeTagsAreThoseOfOneWritingOrWithAWordThatSaysNothing() {
        let found = topics([("a", ["储能", "AI 芯片"], 1), ("b", ["储能", "储能技术"], 1), ("c", ["ai芯片", "AI 芯片"], 1), ("d", ["电网公司", "电网"], 1)])
        #expect(Set(found.alike.map { "\($0.one.name)/\($0.other.name)" }) == ["AI 芯片/ai芯片", "储能/储能技术", "电网/电网公司"])
        var choices = TopicChoices()
        choices.apart = [Topics.pair("储能技术", "储能")]
        let apart = topics([("a", ["储能"], 1), ("b", ["储能技术"], 1)], choices: choices)
        #expect(apart.alike.isEmpty)
    }
}
