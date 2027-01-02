import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The tags of articles, the topics made of them, and what a model does with both. The model here is a made one.
@MainActor @Suite final class TagTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-tags-" + UUID().uuidString)
    private let world = World(), keys = Keys(), store = MemoryStore()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func session() throws -> MobileSession {
        let session = MobileSession(store: store, notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, loadFeed: world.load, keys: keys, askModel: world.model,
                                    hear: { _, _, _ in [] }, send: FakeService().send)
        held.append(session)
        session.showLibrary()
        #expect(try #require(session.episodes).assistant.save(ModelChoice(provider: .openRouter, model: "maker/model"), key: "synthetic") == nil)
        return session
    }

    private func add(_ session: MobileSession, _ id: String, _ title: String, tags: [String] = [], category: String = "剪藏", daysAgo: Int = 0, tldr: String = "") async throws {
        let time = Int(Date().timeIntervalSince1970) - daysAgo * 86_400
        var entry = LocalLibrary.Entry(id: id, title: title, rev: 1, created: time, updated: time, category: category, source: "报", summary: tldr)
        if !tldr.isEmpty { entry.writer = "m" }
        try await #require(session.library).make(entry, String(repeating: title + "的正文要足够长。", count: 60))
        if !tags.isEmpty { session.local?.retag([.init(kind: .doc, id: id)]) { _ in tags } }
    }

    private func tags(_ session: MobileSession, _ id: String) -> [String] { session.local?.store.record(.init(kind: .doc, id: id)).tags ?? [] }

    private func summed(_ session: MobileSession, _ id: String) async throws -> Episodes.Job? {
        let episodes = try #require(session.episodes)
        episodes.start(id, title: id)
        await episodes.finished()
        return episodes.job(id)
    }

    // MARK: The rules

    @Test func aTagIsAsTheServiceTakesIt() {
        #expect(SparkTags.cleaned("  AI \n 芯片 ") == "AI 芯片")
        #expect(SparkTags.cleaned("e\u{301}")?.unicodeScalars.count == 1)
        #expect(SparkTags.cleaned(" \u{3000}\t") == nil && SparkTags.cleaned("\u{200b}") == nil)
        #expect(SparkTags.cleaned(String(repeating: "👨‍👩‍👧", count: 40)).map { $0.unicodeScalars.count <= 64 } == true)
        #expect(ArticleTags.cleaned((0..<80).map(String.init) + ["1"]).count == 50)
    }

    @Test func everyChangeOfBothSidesCounts() {
        func joined(_ mine: [String], _ theirs: [String], agreed: [String]?, sent: [String]? = nil) -> [String] {
            var tags = ArticleTags()
            tags.set(agreed ?? [])
            if let agreed { tags.arrived(agreed) }
            tags.set(mine)
            if let sent { tags.trying(sent) }
            tags.join(theirs)
            return tags.names.sorted()
        }
        #expect(joined(["a"], ["b"], agreed: nil) == ["a", "b"])
        #expect(joined(["a", "c"], ["b"], agreed: ["a", "b"]) == ["c"])
        #expect(joined(["a"], [], agreed: ["a"]) == [])
        // `b` was sent and arrived, and then the person took it away. Another device added `c` meanwhile.
        #expect(joined(["a"], ["a", "b", "c"], agreed: ["a"], sent: ["a", "b"]) == ["a", "c"])
        // Taken away, which arrived, and then put back.
        #expect(joined(["a"], [], agreed: ["a"], sent: []) == ["a"])
        // The service was set back, so what is missing there says nothing.
        var tags = ArticleTags()
        tags.set(["a"])
        tags.arrived(["a"])
        tags.startOver()
        tags.join([])
        #expect(tags.names == ["a"] && tags.missing == ["a"])
    }

    @Test func aModelNeverOverrulesThePerson() {
        var tags = ArticleTags()
        tags.set(["自己的", "共同"])
        tags.give(["共同", "甲", "乙"])
        #expect(tags.names == ["自己的", "共同", "甲", "乙"])
        tags.set(["自己的", "共同", "乙"])
        // Another summary: `乙` goes, `甲` stays away, and those of the person stay.
        tags.give(["甲", "丙"])
        #expect(tags.names == ["自己的", "共同", "丙"])
        // Unless the person wants it again.
        tags.set(["甲"])
        tags.give(["丙"])
        #expect(tags.names == ["甲"])
    }

    @Test func theLineWithTheTagsIsNoPartOfTheSummary() {
        for line in ["TAGS: 具身智能，AI芯片、#OpenAI, 这一个标签实在是太长了不能要", "**TAGS**：具身智能、AI芯片、`OpenAI`", "- tags：具身智能;AI芯片；OpenAI"] {
            let found = EpisodePrompt.parseArticle("TLDR: 一句话\n\(line)\n- 要点")
            #expect(found.topics == ["具身智能", "AI芯片", "OpenAI"] && found.body == "- 要点" && found.tldr == "一句话")
        }
        #expect(EpisodePrompt.parsePaper("TLDR: 一句话\nTAGS: 甲、乙\n说明").topics == ["甲", "乙"])
        #expect(EpisodePrompt.parseArticle("TLDR: 一句话\n- 要点").topics.isEmpty)
        #expect(!EpisodePrompt.article(source: "", title: "", text: "正文").contains("已经用过的标签"))
        #expect(EpisodePrompt.article(source: "", title: "", text: "正文", used: ["甲", "乙"]).contains("不合适再起新的）：甲、乙\n"))
    }

    /// A file of the version before tags must open, or every note of the person would be out of reach.
    @Test func filesOfTheVersionBeforeAreStillRead() throws {
        let record = #"{"places":{},"seen":0,"pages":{},"highlights":[],"reflection":"读后感","starred":{"value":true,"was":false}}"#
        let old = try JSONDecoder().decode(ReadingRecord.self, from: Data(record.utf8))
        #expect(old.reflection == "读后感" && old.tags.isEmpty)
        let state = try JSONDecoder().decode(LibrarySync.Personal.self, from: Data(#"{"read":true,"starred":false,"later":false,"reflection":"","notes":{}}"#.utf8))
        #expect(state.read && state.tags == nil)
        let item = try JSONDecoder().decode(ReviewPrompt.Item.self, from: Data(#"{"id":"a","title":"t","show":"","date":"","collected":"","tldr":"","body":"","text":"","notes":"","isRead":true}"#.utf8))
        #expect(item.tags == nil)
    }

    // MARK: Summaries

    @Test func aSummaryBringsItsTags() async throws {
        world.answers { _ in "TLDR: 一句话\nTAGS: 具身智能、机器人\n- 要点一" }
        let session = try session()
        try await add(session, "a", "甲", tags: ["自己的"])
        #expect(try await summed(session, "a")?.state == .done)
        #expect(tags(session, "a") == ["自己的", "具身智能", "机器人"])
        #expect(world.asked.last?.contains("）：自己的\n") == true)
        let body = try await #require(session.local).client.reader(kind: .doc, id: "a").body
        #expect(!body.contains("TAGS") && !body.contains("话题："))
        // The tag that the person took away stays away.
        session.local?.retag([.init(kind: .doc, id: "a")]) { $0.filter { $0 != "机器人" } }
        #expect(try await summed(session, "a")?.state == .done)
        #expect(tags(session, "a") == ["自己的", "具身智能"])
    }

    /// The question names the tags in use. Others that come meanwhile must not make another question of it.
    @Test func aRetryAsksTheSameQuestion() async throws {
        world.answers { _ in throw URLError(.networkConnectionLost) }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲")
        try await add(session, "b", "乙", tags: ["先有的"])
        episodes.start("a", title: "甲")
        await episodes.finished()
        let first = try #require(world.asked.last)
        session.local?.retag([.init(kind: .doc, id: "b")]) { $0 + ["后来的"] }
        world.answers { _ in "TLDR: 一句话\nTAGS: 甲类\n- 要点一" }
        episodes.goOn()
        await episodes.finished()
        #expect(episodes.job("a")?.state == .done && world.asked.last == first && first.contains("先有的"))
    }

    // MARK: Topics

    @Test func topicsAreCountedAndListedFromTheNewestOn() async throws {
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲", tags: ["机器人", "芯片"], daysAgo: 3)
        try await add(session, "b", "乙", tags: ["机器人"], daysAgo: 1)
        try await add(session, "c", "丙", tags: ["机器人"], category: "报告")
        try await add(session, "d", "丁", tags: ["机器人"])
        try await session.library?.setArchived("d", true)
        let topics = try #require(await episodes.topics())
        #expect(topics.all.map { "\($0.name)\($0.count)" } == ["机器人2", "芯片1"])
        #expect(topics.articles(on: "机器人").map(\.id) == ["b", "a"] && topics.articles(on: "没有").isEmpty)
        let hits = try #require(await session.local?.notes(with: SearchWords("芯片")))
        #expect(hits.hits.values.map(\.place) == [.tag])
    }

    @Test func aTopicBecomesAReport() async throws {
        world.answers { _ in "TITLE: 机器人的几条主线\n## 这些内容合起来在讲什么\n一段。" }
        let session = try session(), episodes = try #require(session.episodes)
        for index in 0..<2 { try await add(session, "a\(index)", "第\(index)篇", tags: ["机器人"], daysAgo: index, tldr: "一句\(index)") }
        let review = Review(.tag, topic: "机器人")
        #expect(await episodes.outlook(review).problem != nil)
        for index in 2..<43 { try await add(session, "a\(index)", "第\(index)篇", tags: ["机器人"], daysAgo: index, tldr: "一句\(index)") }
        try await add(session, "x", "不相干")
        let outlook = await episodes.outlook(review)
        #expect(outlook.articles == 40 && outlook.all == 43 && outlook.questions == 1 && outlook.problem == nil)
        episodes.start(review)
        await episodes.finished()
        #expect(world.asked.count == 1)
        let prompt = try #require(world.asked.first)
        #expect(prompt.contains("[1] 剪藏　《第0篇》") && prompt.contains("第二行单独写一句：「这个主题共 43 篇，这里只读了最近 40 篇。」") && !prompt.contains("不相干") && !prompt.contains("《第40篇》"))
        let report = try #require(try await session.library?.all().first { $0.category == "报告" })
        #expect(report.title == "主题综述：机器人的几条主线" && report.sources?.count == 40)
    }

    @Test func theReportOnClippingsKnowsTheTags() async throws {
        world.answers { _ in "TITLE: 机器人\n正文。" }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "new", "新的剪藏", tags: ["机器人"])
        try await add(session, "old", "旧的剪藏", tags: ["芯片", "机器人"], daysAgo: 60)
        try await add(session, "near", "机器人量产", category: "播客", tldr: "年底前量产")
        try await add(session, "far", "谈谈晚饭", category: "播客", tldr: "吃什么")
        episodes.start(Review(.clips, days: 30))
        await episodes.finished()
        let prompt = try #require(world.asked.first)
        #expect(prompt.contains("标签：机器人") && prompt.contains("机器人（1 篇）、芯片（1 篇）"))
        #expect(prompt.contains("共 1 篇）=====\n- 《机器人量产》") && prompt.contains("年底前量产") && !prompt.contains("谈谈晚饭"))
    }

    @Test func aDiscussionKeepsToItsTopic() async throws {
        world.answers { $0.contains("检索词") && !$0.contains("[1]") ? "量产" : "年底 [1]。" }
        let session = try session(), episodes = try #require(session.episodes), name = "AI/机器人" + String(repeating: "长", count: 50)
        try await add(session, "a", "量产的时间", tags: [name], tldr: "年底")
        try await add(session, "b", "另一篇", tags: [name], daysAgo: 1, tldr: "补上来的一句")
        try await add(session, "c", "别处的量产", tldr: "不该出现")
        let talk = episodes.discussion(.tag(name))
        // Nothing is paid for before it is clear that there is something to read.
        #expect(await !episodes.discussion(.tag("没有的主题")).ask("有吗？") && world.asked.isEmpty)
        #expect(await talk.ask("什么时候？"), "\(talk.problem ?? "")")
        let prompt = try #require(world.asked.last)
        #expect(prompt.contains("（范围限定在「\(name)」这个主题下的文章）") && prompt.contains("补上来的一句") && !prompt.contains("不该出现"))
        #expect(talk.turns.first?.sources.map(\.id) == ["a"])
        // It has a place of its own and is there the next time.
        #expect(await episodes.library.answer("turns", for: .questions(.tag(name))) != nil)
        #expect(await episodes.library.answer("turns", for: .questions(.library)) == nil)
        await talk.keep()
        let id = try #require(talk.report)
        #expect(try await #require(session.local).client.reader(kind: .doc, id: id).body.contains("范围：主题「\(name)」"))
    }
}
