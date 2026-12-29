import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The cases of Android's `DigestTest.kt`, so that both phones fold the same summaries.
@MainActor @Suite final class ArticleSummaryTests {
    /// Holds the connections, as the session of the app does.
    private let reading = ReadingTests()
    private static let episode = [
        "发表于：2026-12-25 · 时长：12:00", "> 节目的介绍", "原网页：https://a.example/1", "## 小结", "**一句话说完**", "嘉宾：小林", "### 要点", "- 第一点", "- 第二点", "最后一段。",
        "*由 某模型 根据字幕写成，可能有误。*", "## 整理稿", "### 开头", "正文一。", "正文二。", "## 节目简介", "简介。"].joined(separator: "\n\n")

    private func summary(_ body: String, _ own: String = "") -> ArticleSummary? { ArticleSummary(in: [.summary: ArticleBlock.parse(own), .body: ArticleBlock.parse(body)]) }

    private func said(_ body: String, _ summary: ArticleSummary? = nil) -> Set<Int> {
        let document = try! JSONDecoder().decode(ReaderDocument.self, from: JSONSerialization.data(withJSONObject: ReadingTests.document("a", body: body)))
        return ArticleSummary.said(ArticleBlock.parse(body), summary, ArticleFacts(in: body), ReaderPage.original(of: document))
    }

    @Test func onlyWhatThePageShowsElsewhereIsLeftOut() {
        func left(_ first: String) -> Set<Int> { said(first + "\n\n正文。\n\n再一段。") }
        #expect(left("发表于：2026-12-25 · 时长：12:00 · 作者：小林") == [0])
        #expect(left("原网页：https://a.example/1") == [0])
        for line in ["作者：[小林](https://a.example)", "发表于：昨天", "时长：约两小时", "作者：小林\n一行别的话", "发表于：2026-12-25 上午修订过"] { #expect(left(line).isEmpty, "\(line)") }
        // What is told about the author at the end of a long article is known from nowhere else.
        #expect(said((1...30).map { "第 \($0) 段。" }.joined(separator: "\n\n") + "\n\n作者：小林，某大学教授。").isEmpty)
    }

    @Test func whatStandsBeforeTheTextGoesBehindIt() {
        let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12))!
        let facts = ArticleFacts(published: Int(noon.timeIntervalSince1970), seconds: 3600)
        func opening(_ body: String, isEpisode: Bool = true) -> (said: Set<Int>, after: [String]) {
            let blocks = ArticleBlock.parse(body), found = facts.opening(blocks, isEpisode: isEpisode, source: "某节目", original: URL(string: "https://a.example/1"))
            return (found.said, found.after.compactMap { id in
                switch blocks.first(where: { $0.id == id })?.kind { case .paragraph(let text), .item(let text, _, _): text; case .quote: "引用"; default: nil }
            })
        }
        // The day is the same although the service knows the hour.
        let phone = opening("发表于：2026-12-02 · 时长：1:00:00\n\n> 介绍\n\n原网页：https://a.example/1\n\n正文。")
        #expect(phone.said == [0, 2] && phone.after == ["引用"])
        let old = opening("- 时长：约 0:00\n- 播出时间：2026-12-02\n- 说明：本文由 AI 整理\n\n## 小结\n\n正文。")
        #expect(old.said == [0, 1] && old.after == ["说明：本文由 AI 整理"])
        // What the page does not say above its title stays, at the end.
        #expect(opening("发表于：2026-11-30\n\n正文。").after == ["发表于：2026-11-30"])
        // A text may begin with a quote or a list of its own.
        for body in ["> 一句引语\n\n正文。", "- 第一点\n- 第二点\n\n正文。", "正文。\n\n发表于：2026-12-02"] {
            #expect(opening(body).said.isEmpty && opening(body).after.isEmpty, "\(body)")
        }
        #expect(opening("- 作者：小林\n\n正文。", isEpisode: false).after.isEmpty)
    }

    @Test func aSummaryWithoutPlainWordsIsStillThere() throws {
        let found = try #require(summary("正文。", "| 甲 | 乙 |\n|---|---|\n| 1 | 2 |"))
        #expect(found.sentence == nil && found.rest.isEmpty && found.left == 6)
        #expect(summary(Self.episode)?.left == 2)
    }

    @Test func theSummaryStandsInFrontAndTheTextBelowIt() throws {
        let found = try #require(summary(Self.episode))
        #expect(found.sentence == "一句话说完" && found.rest == "第一点\n第二点\n最后一段。" && found.places == 4..<10)
        // The facts, the two names of the parts and the signature. The introduction of the source stays.
        #expect(said(Self.episode, found) == [0, 2, 3, 10, 11])
    }

    @Test func aChapterOfTheAuthorIsNoSummary() {
        #expect(summary("开头。\n\n## 小结\n\n作者自己的小结。") == nil)
        #expect(summary("## 原文\n\n一。\n\n## 小结\n\n二。\n\n## 原文\n\n三。") == nil)
        // Nothing would be left below it.
        #expect(summary("## 小结\n\n一。\n\n## 原文") == nil)
        #expect(summary("", "只有小结。") == nil && summary("只有正文。") == nil)
        #expect(said("原网页：https://a.example/1").isEmpty)
    }

    @Test func aSummaryOfItsOwnIsTheSame() throws {
        let found = try #require(summary("正文。", "## 小结\n\n**很短**\n\n第一段。"))
        #expect(found.section == .summary && found.sentence == "很短" && found.rest == "第一段。")
        #expect(summary("正文。", "第一段。\n\n第二段。")?.sentence == nil)
    }

    @Test func theSameWordsFindTheSameArticlesAsOnTheService() {
        func text(_ id: String, _ title: String, _ opening: String = "") -> Related.Text { .init(id: id, title: title, opening: opening) }
        let focus = text("a", "数据中心的液冷方案", "机柜功率越来越高，Meta 和 Google 都在换液冷。")
        let others = [text("b", "Liquid cooling at Meta", "The racks get hotter."), text("c", "液冷方案怎么选", "冷板与浸没。"), text("d", "早晨的咖啡", "今天天气很好。"), text("e", "数据中心用电", "电力是瓶颈。")]
        let found = Related.find(focus, others)
        #expect(found.map(\.id) == ["c", "e", "b"] && found.map(\.words) == [["液冷方案"], ["数据中心"], ["meta"]])
        #expect(Related.find(text("a", "今天的文章"), others).isEmpty)
        #expect(Related.find(text("a", "港口潮汐计怎样校准"), [text("b", "怎样过早晨"), text("c", "晚饭吃什么")]).isEmpty)
    }

    @Test func feedbackExamples() throws {
        for term in ["labs", "亿美元", "时代最", "之父", "mp.weixin.qq.com"] { #expect(!Related.useful(term)) }
        let urls = Related.find(.init(id: "a", title: "mp.weixin.qq.com/s/abcd", opening: ""),
                                [.init(id: "b", title: "mp.weixin.qq.com/s/efgh", opening: "")])
        #expect(urls.isEmpty)
        let firms = Related.find(.init(id: "a", title: "Majestic Labs 新订单", opening: ""), [
            .init(id: "b", title: "Majestic Labs 融资", opening: ""),
            .init(id: "c", title: "Example Labs 新产品", opening: "")])
        #expect(firms.map(\.id) == ["b"] && firms.first?.words == ["Majestic Labs"])
        let fragments = Related.find(.init(id: "a", title: "光伏电池", opening: ""),
                                     [.init(id: "b", title: "伏电故障", opening: "")])
        #expect(fragments.isEmpty)
        let blocks = ArticleBlock.parse("## 整理\n\n- 视频链接：https://example.org/talk\n- 时长：18:58\n- 发言人：甲\n- 说明：整理稿\n\n## 议题小结\n\n正文")
        let details = try #require(TalkDetails(blocks))
        #expect(details.caption == "甲 · 18:58" && details.ids.count == 5 && details.video?.host == "example.org")
        #expect(TalkDetails(ArticleBlock.parse("- 说明：普通项目\n\n正文")) == nil)
        let chapters = ArticleBlock.parse("## 第1章 电力\n\n## 第10章 设备")
        #expect(ReportMap.destination("第1章", in: chapters) == chapters.first?.id)
        #expect(ReportMap.destination("第1章", in: chapters + chapters) == nil)
        #expect(ReportMap.destination("第2章", in: chapters) == nil)
        let style = try JSONDecoder().decode(ReadingStyle.self, from: Data(#"{"gaps":"large"}"#.utf8))
        #expect(style.paragraphGap == 1.55)
    }

    // MARK: On the page

    private func open(_ body: String, summary: String = "", section: String = "body", paragraph: Int = 0) async throws -> ReaderPage {
        let service = FakeService()
        await service.set { $0.documents["a"] = ReadingTests.document("a", kind: "job", body: body, summary: summary, section: section, paragraph: paragraph) }
        let page = try await reading.connection(service).page(.sample("a", kind: "job"))
        await page.open()
        return page
    }

    @Test func theSummaryAndTheTextStandOnOnePage() async throws {
        let page = try await open(Self.episode)
        #expect(page.text == .body && page.summary?.section == .body)
        #expect(page.shown(asSummary: true, in: .both).map(\.id) == Array(4..<10))
        // The publisher's first words stand behind the text.
        #expect(page.shown(asSummary: false, in: .both).map(\.id) == [12, 13, 14, 15, 16, 1])
        // Its headings are no parts of the text.
        #expect(page.chapters(in: .both).map(\.title) == ["开头", "节目简介"])
        #expect(page.isSummary(7, in: .body) && !page.isSummary(13, in: .body))
    }

    @Test func aHighlightInTheSummaryStaysThere() async throws {
        // Both drafts have a paragraph with this number.
        let own = try await open("正文第一段。\n\n正文第二段。", summary: "小结第一段。\n\n小结第二段。")
        #expect(own.section == .body)
        let mark = try #require(own.highlight(0..<2, at: [1], in: .summary))
        #expect(own.record.highlights.first?.section == .summary && own.highlights(at: [1], in: .summary).map(\.highlight.id) == [mark])
        #expect(own.highlights(at: [1], in: .body).isEmpty && own.section == .body)
        #expect(own.spots[mark]?.quote == "小结")
        let inside = try await open(Self.episode)
        #expect(inside.highlight(0..<3, at: [7], in: .body) != nil && inside.highlights(at: [7], in: .body).count == 1)
    }

    @Test func revisedSummaryAndBodyKeepNotesWithoutGuessing() throws {
        let now = Date()
        func mark(_ quote: String, _ section: ReadingSection, _ paragraph: Int) -> Highlight {
            Highlight(id: UUID(), section: section, paragraph: paragraph, leaf: 0, start: 0,
                      seal: PassageSeal(quote), quote: quote, note: "注：" + quote,
                      created: now, updated: now, occurrenceCount: 1)
        }
        let marks = [mark("保留", .summary, 0), mark("移除", .summary, 1), mark("重复", .body, 0)]
        let saved = try JSONEncoder().encode(marks)
        let restored = try JSONDecoder().decode([Highlight].self, from: saved)
        let spots = ReaderPage.locate(restored, in: [
            .summary: ArticleBlock.parse("新开头。\n\n保留。"),
            .body: ArticleBlock.parse("重复。\n\n重复。\n\n移除。")
        ])
        #expect(spots.count == 1)
        #expect(spots[marks[0].id]?.quote == "保留")
        #expect(restored.map(\.note) == ["注：保留", "注：移除", "注：重复"])
        #expect(restored.compactMap(\.quote) == ["保留", "移除", "重复"])
    }

    @Test func thePlaceFollowsBothDrafts() async throws {
        let page = try await open("一。\n\n二。\n\n三。", summary: "甲。\n\n乙。")
        page.stands(at: .init(.summary, 1))
        #expect(page.section == .summary && page.stand == .init(.summary, 1) && page.record.part == 0)
        page.stands(at: .init(.body, 1))
        #expect(page.section == .body && page.stand == .init(.body, 1) && page.record.part.map { $0 > 0.5 } == true)
        // Above the title is the beginning of the text, and does not unfold the summary.
        page.stands(at: nil)
        #expect(page.section == .body && page.stand == nil)
        page.go(to: .summary, block: 1)
        #expect(page.takeGoal() == .init(.summary, 1) && page.takeGoal() == nil)
    }
}

/// Most tests have an article of one draft.
extension ReaderPage {
    @discardableResult func highlight(_ range: Range<Int>, at path: [Int]) -> UUID? { highlight(range, at: path, in: section) }
    @discardableResult func highlight(_ parts: [RunMap.Part]) -> [UUID] { highlight(parts, in: section) }
    func highlights(at path: [Int]) -> [(highlight: Highlight, range: Range<Int>)] { highlights(at: path, in: section) }
    func footnote(_ label: String) -> String? { footnote(label, in: section) }
}
