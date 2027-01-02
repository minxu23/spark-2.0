import Foundation
import Testing
@testable import SparkMobile

@Suite struct LongReportTests {
    static let outline = """
    ## 报告标题
    推理成本的两条路线

    ## 副标题
    电力先成为约束

    ## 主题簇
    ### T1. 推理成本
    - 概括：单价下降
    - 相关资料：[1][2]
    - 核心张力：需求是否增长得更快
    ### **T2. 电力供应**
    - 概括：并网排队
    - 相关资料：[3]

    ## 全局判断
    - J1. 成本下降，依据 [1]
    """

    @Test func anOutlineIsReadWithItsChapters() {
        let read = LongReport.outline(Self.outline)
        #expect(read.title == "推理成本的两条路线")
        #expect(read.subtitle == "电力先成为约束")
        #expect(read.chapters.map(\.topic) == ["推理成本", "电力供应"])
        #expect(read.chapters.map(\.numbers) == [[1, 2], [3]])
        #expect(read.chapters[0].tension == "需求是否增长得更快")
        #expect(read.chapters[1].tension == "并网排队")
    }

    @Test func judgementsAndSignalsAreReadOutOfAReport() {
        let body = """
        ## 关键判断
        **判断1：推理单价继续下降** [1]
        展开说明。（依据 [2]）
        **判断 2: 电力先成为约束**（依据 [3]）

        ## 信号与展望
        ### 可观测信号
        - 并网排队时间超过4年 [3]
        2. 单价半年降幅低于30%

        ## 启示
        - 不算信号
        """
        #expect(LongReport.judgements(in: body) == ["推理单价继续下降", "电力先成为约束"])
        #expect(LongReport.signals(in: body) == ["并网排队时间超过4年", "单价半年降幅低于30%"])
    }

    @Test func headingsOfASectionStartAtTheSecondLevel() {
        #expect(LongReport.section("```markdown\n# 一\n### 二\n```") == "## 一\n#### 二")
        #expect(LongReport.section("## 一\n正文 #标签") == "## 一\n正文 #标签")
    }

    @Test func aLongTextIsCutBetweenParagraphs() {
        let parts = LongReport.chunks(String(repeating: "甲", count: 60) + "\n" + String(repeating: "乙", count: 60), size: 100)
        #expect(parts == [String(repeating: "甲", count: 60), String(repeating: "乙", count: 60)])
        #expect(LongReport.chunks("", size: 100) == [""])
    }

    @Test func everyCardKeepsAShareOfTheRoom() {
        let cards = (1...10).map { LongReport.Card(number: $0, title: "题\($0)", day: "", text: String(repeating: "字", count: 2000)) }
        let text = LongReport.text(cards, room: 8000)
        #expect(text.count <= 8100)
        #expect(text.contains("[10]"))
    }

    @Test func theEstimateCountsTheCalls() {
        let small = LongReport.estimate([1000, 1000], depth: .brief, smallRoom: 60_000, largeRoom: 60_000)
        #expect(small.cardCalls == 2)
        #expect(small.writeCalls == 8)
        // Three parts and the card that joins them.
        #expect(LongReport.estimate([80_000], depth: .brief, smallRoom: 60_000, largeRoom: 60_000).cardCalls == 4)
    }

    @MainActor @Test func theReportIsWrittenFromTheCardsAndKeptCardsAreNotAskedAgain() async throws {
        let materials = (1...4).map { LongReport.Material(id: "\($0)", title: "资料\($0)", day: "2026-12-0\($0)", text: "正文\($0)") }
        var asked = [String]()
        let small: LongReport.Ask = { prompt, _, _ in
            if prompt.contains("资料3") { throw LongReport.Problem("读不了") }
            asked.append("card")
            return "## 一句话主旨\n内容"
        }
        let large: LongReport.Ask = { prompt, _, _ in
            asked.append("large")
            if prompt.contains("设计一份洞察报告的骨架") { return Self.outline }
            return "## 一节\n见 [1]"
        }
        let cards = LongReport.Cards()
        var steps = [LongReport.Step]()
        let result = try await LongReport.write(materials, focus: "推理", depth: .brief, smallRoom: 60_000, largeRoom: 60_000, maker: "甲", cards: cards,
                                                small: small, large: large) { steps.append($0) }
        #expect(result.title == "推理成本的两条路线")
        #expect(result.failed == ["资料3"])
        #expect(result.body.contains("| 第1章 | 推理成本 |"))
        #expect(result.body.contains("有1篇没有读成"))
        // Head, two chapters and tail after the outline, then the check of the one article that is named.
        #expect(asked.filter { $0 == "large" }.count == 6)
        #expect(steps.suffix(2) == [.writing(done: 3, of: 4), .checking(done: 0, of: 1)])
        asked = []
        _ = try await LongReport.write(materials, focus: "推理", depth: .brief, smallRoom: 60_000, largeRoom: 60_000, maker: "甲", cards: cards, small: small, large: large) { _ in }
        #expect(!asked.contains("card"))
    }

    @MainActor @Test func manyCardsReachASmallModelAndAFailedEndIsNotPaidTwice() async throws {
        let materials = (1...60).map { LongReport.Material(id: "\($0)", title: "资料\($0)", day: "", text: "正文") }
        var written = [String](), broken = true
        let large: LongReport.Ask = { prompt, _, _ in
            #expect(prompt.count <= 16_000)
            written.append(prompt)
            if prompt.contains("批次要点，保留") {
                // Every article that went into a batch is still named in its shorter form.
                return prompt.matches(of: /===== \[\d+\]/).map { String($0.0.filter(\.isNumber)) }.joined(separator: " ")
            }
            if prompt.contains("设计一份洞察报告的骨架") { return Self.outline }
            if prompt.contains("的收尾部分"), broken { broken = false; throw LongReport.Problem("超时") }
            return "## 一节"
        }
        let small: LongReport.Ask = { _, _, _ in String(repeating: "卡", count: 1500) }
        let cards = LongReport.Cards()
        func run() async throws -> LongReport.Result {
            try await LongReport.write(materials, focus: "", depth: .brief, smallRoom: 16_000, largeRoom: 16_000, maker: "甲",
                                       cards: cards, small: small, large: large) { _ in }
        }
        await #expect(throws: LongReport.Problem.self) { _ = try await run() }
        let outline = try #require(written.first { $0.contains("设计一份洞察报告的骨架") })
        #expect(outline.contains("59 60"))
        let before = written.count
        _ = try await run()
        #expect(written.count == before + 1)
    }

    @MainActor @Test func whatAReportSaysIsHeldAgainstItsSources() async throws {
        let materials = [
            LongReport.Material(id: "a", title: "甲", day: "2026-10-07", text: "The company raised $7 billion. So this June it was approved. 规模并没有想象中那么大。"),
            LongReport.Material(id: "b", title: "乙", day: "", text: "排队 474 GW。"),
        ]
        var asked = [Int]()
        let (sections, doubts) = try await LongReport.check(
            ["## 第1章\n融资70亿美元 [1]。\n2025年6月获批，规模被低估 [1]。\n排队 474 GW，另有 999 GW [2]。"], materials, room: 60_000,
            ask: { prompt, _, article in
                asked.append(article ?? 0)
                return article == 1 ? "2|||2025年6月|||今年6月\n2|||被低估|||没有想象中那么大\n2|||原文没有的话|||改\n9|||甲|||乙" : "无"
            }) { _ in }
        #expect(asked == [1, 2])
        #expect(sections == ["## 第1章\n融资70亿美元 [1]。\n今年6月获批，规模没有想象中那么大 [1]。\n排队 474 GW，另有 999 GW [2]。"])
        #expect(doubts == ["「原文没有的话」可能与原文不符（[1]）", "999：所引资料 [2] 里没有找到"])
        var lines = ["甲说法 [1]", "- 多余的备注 [1]"]
        #expect(LongReport.apply("0|||多余的备注 [1]|||", to: &lines, number: 1, asked: [0, 1]).isEmpty)
        #expect(lines == ["甲说法 [1]", "\u{0}"])
        #expect(LongReport.unfound(in: "2025年发布 [1]", sources: materials) == ["2025"])
    }

    @MainActor @Test func aModelThatAlwaysFailsStopsTheWork() async {
        let materials = (1...20).map { LongReport.Material(id: "\($0)", title: "资料\($0)", day: "", text: "正文") }
        var asked = 0
        await #expect(throws: LongReport.Problem.self) {
            _ = try await LongReport.write(materials, focus: "", depth: .brief, smallRoom: 60_000, largeRoom: 60_000, maker: "甲", cards: LongReport.Cards(),
                                           small: { _, _, _ in asked += 1; throw LongReport.Problem("没有密钥") },
                                           large: { _, _, _ in "" }) { _ in }
        }
        #expect(asked <= 2 * LongReport.atOnce + 1)
    }

    @MainActor @Test func theOutlineAndTheEndSeeEveryCardAsSparkOneDid() async throws {
        let materials = (1...27).map { LongReport.Material(id: "\($0)", title: "资料\($0)", day: "", text: "正文") }
        var asked = [String]()
        let large: LongReport.Ask = { prompt, _, _ in
            asked.append(prompt)
            return prompt.contains("设计一份洞察报告的骨架") ? Self.outline : "## 一节"
        }
        // The median card that Spark 1.0 kept.
        let small: LongReport.Ask = { _, _, number in String(repeating: "卡", count: 3300) + "尾\(number ?? 0)。" }
        _ = try await LongReport.write(materials, focus: "推理", depth: .brief, smallRoom: 150_000, largeRoom: 150_000, maker: "甲",
                                       cards: LongReport.Cards(), small: small, large: large) { _ in }
        #expect(!asked.contains { $0.contains("批次要点，保留") })
        for mark in ["设计一份洞察报告的骨架", "## 执行摘要", "的收尾部分"] {
            let prompt = try #require(asked.first { $0.contains(mark) })
            #expect(prompt.contains("尾1。") && prompt.contains("尾27。"))
        }
    }

    @Test func aCardIsMadeTowardTheTopicAndNotTowardALongFocus() {
        let long = "先看推理成本。" + String(repeating: "再看电力供应的各个方面。", count: 20)
        #expect(LongReport.cardFocus("推理。" + long, about: "推理") == "推理")
        #expect(LongReport.cardFocus(long, about: "") == "先看推理成本")
        #expect(LongReport.cardFocus("成本。电力", about: "") == "成本。电力")
    }

    @Test func theReportSaysHowItsArticlesWereChosen() {
        let trail = TopicFinder.Trail(topic: "电网", words: [("电网", 3), ("变压器", 1)], scanned: 40, matched: 9, judged: [
            .init(id: "a", title: "甲", relevance: 5, reason: "整篇在讲"), .init(id: "b", title: "乙", relevance: 2, reason: "顺带提到"),
            .init(id: "c", title: "已收回", relevance: 1, reason: "")])
        let lines = trail.lines(used: ["a"], allowed: ["a", "b"]).joined(separator: "\n")
        #expect(lines.contains("全文扫描40篇，命中9篇，取打分最高的3篇判定相关度，最后用了1篇"))
        #expect(lines.contains("核心检索词：电网") && lines.contains("线索检索词：变压器"))
        #expect(lines.contains("- 乙（相关度2：顺带提到）") && !lines.contains("- 甲") && !lines.contains("已收回"))
        let body = LongReport.assemble(subtitle: "", map: "", sections: [], materials: [.init(id: "a", title: "甲", day: "", text: "")],
                                       used: 1, failed: [], depth: .brief, method: trail.lines(used: ["a"], allowed: ["a", "b"]))
        #expect(body.contains("## 方法与局限") && body.contains("### 资料怎么选的"))
    }

    @Test func fifteenOfTheBestAreTakenAtTheStart() {
        let hits = (1...20).map { TopicFinder.Hit(id: "\($0)", relevance: $0 <= 18 ? 4 : 2) }
        #expect(TopicFinder.taken(hits) == Set((1...15).map(String.init)))
        #expect(TopicFinder.taken([.init(id: "a", relevance: 2)]).isEmpty)
    }
}
