import Foundation
import Testing
@testable import SparkMobile

/// The summaries and the cards of meetings and programmes. All material here is made up.
@Suite struct IntroductionsTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "spark-intros-" + UUID().uuidString)
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "UTC")!
        return value
    }
    /// 2026-12-26.
    private let now = Date(timeIntervalSince1970: 1_798_286_400)

    private func put(_ library: LocalLibrary, _ id: String, _ category: String, _ source: String, title: String, at updated: Int = 1_796_947_200, body: String = "正文", role: String? = nil) async throws {
        var entry = LocalLibrary.Entry(id: id, title: title, rev: 1, created: updated, updated: updated)
        (entry.category, entry.source, entry.role, entry.published) = (category, source, role, updated)
        let folder = await library.folder(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: folder.appending(path: LocalLibrary.body(1)))
        try await library.save(entry)
    }

    @Test func aSummaryIsNoIssue() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        try await put(library, "about", "播客", "编造节目", title: "编造节目", body: "# 编造节目\n\n### 节目总结\n内容。", role: "index")
        try await put(library, "e1", "播客", "编造节目", title: "一期", body: "# 一期\n\n## 节目总结\n本期内容。")
        try await put(library, "e2", "播客", "编造节目", title: "编造节目 第12期", at: 1_796_000_000, body: "# 编造节目 第12期\n\n## 节目总结\n本期内容。")
        try await put(library, "same", "播客", "别的节目", title: "别的节目", body: "只是同名的一期")
        try await put(library, "sum", "会议", "编造大会", title: "编造大会", body: "# 编造大会\n\n> 本目录由 某工具 生成于今天\n\n## 大会总结\n\n### 大会概览\n\n重点是散热。还有别的。")
        try await put(library, "talk", "会议", "编造大会", title: "议题")
        try await put(library, "list", "会议", "编造大会", title: "目录", role: "index")

        let shows = try await library.gathered("播客", [:], nil)
        let show = try #require(shows.first { $0.name == "编造节目" })
        #expect(show.talks.map(\.item.id) == ["e1", "e2"] && show.overview?.item.id == "about")
        #expect(shows.first { $0.name == "别的节目" }?.talks.map(\.item.id) == ["same"])
        let meeting = try #require(try await library.gathered("会议", [:], nil).first)
        #expect(meeting.talks.map(\.item.id) == ["talk"] && meeting.overview?.item.id == "sum" && meeting.pages.map(\.item.id) == ["list"])
        #expect(meeting.about == "重点是散热。")

        let news = try await library.arrivals(since: 0, limit: 20, [:], nil)
        #expect(Set(news.map(\.id)) == ["播客\n编造节目", "播客\n别的节目", "会议\n编造大会"])
        #expect(news.compactMap { if case .batch(_, "编造节目", let count, _) = $0 { count } else { nil } } == [2])
    }

    @Test func newerOverviewDoesNotReplaceTheOnlyEpisodeOrTalk() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        for category in ["播客", "会议"] {
            let source = "测试" + category
            try await put(library, category + "a", category, source, title: "唯一一篇", at: 100)
            try await put(library, category + "b", category, source, title: "跨期总览", at: 200, role: "overview")
            try await put(library, category + "c", category, "只有总结", title: "总览", at: 300, role: "overview")
            let groups = try await library.gathered(category, [:], nil)
            let group = try #require(groups.first { $0.name == source })
            #expect(group.talks.map(\.item.id) == [category + "a"])
            #expect(group.overview?.item.id == category + "b")
            #expect(groups.first { $0.name == "只有总结" }?.talks.isEmpty == true)
        }
        let news = try await library.arrivals(since: 0, limit: 10, [:], nil)
        #expect(news.count == 2)
        for arrival in news {
            guard case .batch(_, _, let count, let updated) = arrival else {
                Issue.record("A single issue must still open its source list")
                continue
            }
            #expect(count == 1 && updated == 100)
        }
    }

    @MainActor @Test func allShelfAndSearchHideOnlyMediaOverviews() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        let show = "编造节目", meeting = "编造大会"
        let query = "量子温室"
        let body = "正文讨论\(query)。"
        // The shared term occurs only in the body, including the two hidden overviews.
        try await put(library, "show-overview", "播客", show, title: show, body: "## 节目总结\n\n\(body)")
        try await put(library, "same-title", "播客", show, title: show, body: body)
        try await put(library, "episode", "播客", show, title: "\(show) 第12期", body: "## 节目总结\n\n\(body)")
        try await put(library, "meeting-overview", "会议", meeting, title: meeting, body: "## 大会总结\n\n\(body)")
        try await put(library, "meeting-index", "会议", meeting, title: "议程目录", body: body, role: "index")
        try await put(library, "meeting-theme", "会议", meeting, title: "会议主题", body: body, role: "theme")
        try await put(library, "talk", "会议", meeting, title: "大会发言", body: body)
        try await put(library, "article", "剪藏", meeting, title: meeting, body: "## 大会总结\n\n\(body)")

        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: library,
                                    readPage: { _ in throw URLError(.notConnectedToInternet) },
                                    loadFeed: { _ in throw URLError(.notConnectedToInternet) })
        session.openLibrary()
        let connection = try #require(session.local)
        // Let the library's opening refresh go first so it cannot supersede a test reload.
        let deadline = ContinuousClock.now + .seconds(10)
        while connection.revision == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(connection.revision > 0)

        let shelf = connection.shelf
        let visible: Set<String> = ["same-title", "episode", "meeting-index", "meeting-theme", "talk", "article"]
        await shelf.reload()
        #expect(shelf.loaded && shelf.problem == nil)
        #expect(Set(shelf.items.map(\.id)) == visible)

        await shelf.reload(query: query)
        #expect(shelf.query == query && shelf.problem == nil)
        #expect(Set(shelf.items.map(\.id)) == visible)

        for (category, name, id) in [("播客", show, "show-overview"), ("会议", meeting, "meeting-overview")] {
            let groups = try #require(try await connection.gathered(category))
            let overview = try #require(groups.first { $0.name == name }?.overview?.item)
            #expect(overview.id == id)
            let page = connection.page(overview)
            await page.open()
            #expect(page.document?.body.contains(query) == true)
        }
    }

    @Test func theCardsSayWhatWasWritten() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        try await put(library, "e1", "播客", "编造节目", title: "一期")
        try await put(library, "a", "会议", "旧大会 2025", title: "甲", at: 1_798_000_000)
        try await put(library, "b", "会议", "新大会", title: "乙", at: 1_000_000_000)
        try await put(library, "c", "会议", "新大会", title: "丙", at: 1_000_000_000)
        try Data(#"{"节目":{"编造节目":{"介绍":"编造的访谈节目。","近期话题":"最近几期谈编造的事。"}},"会议":{"新大会":{"介绍":"编造的大会","会期":"10月12日至15日","开始":"2026-10-12","地点":"在某地举行","重点":"重点是散热。"},"旧大会 2025":{"会期":"4月","开始":null}}}"#.utf8)
            .write(to: root.appending(path: Introductions.file))
        let show = try #require(try await library.gathered("播客", [:], nil).first)
        #expect(show.showWords(now: now, calendar: calendar) == ["编造的访谈节目。最近几期谈编造的事。12月11日更新。", "编造的访谈节目。12月11日更新。", "12月11日更新。"])
        let meetings = try await library.gathered("会议", [:], nil)
        // By when they were held, although the videos of the older one came later.
        #expect(meetings.map(\.name) == ["新大会", "旧大会 2025"])
        #expect(meetings[0].meetingWords(now: now, calendar: calendar) == ["编造的大会，收录2个议题。重点是散热。10月12日至15日。", "编造的大会，收录2个议题。10月12日至15日。", "收录2个议题。10月12日至15日。"])
        #expect(meetings[1].held(now: now, calendar: calendar) == "2025年4月")
        #expect(meetings[1].meetingWords(now: now, calendar: calendar) == ["收录1个议题。2025年4月。"])
    }

    @Test func oneMeetingUnderTwoNamesIsShownOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        try await put(library, "a1", "会议", "编造大会", title: "甲")
        try await put(library, "a2", "会议", "编造大会", title: "乙")
        try await put(library, "b1", "会议", "编造大会 别名", title: "甲")
        try await put(library, "b2", "会议", "编造大会 别名", title: "乙")
        try await put(library, "b3", "会议", "编造大会 别名", title: "丙")
        try Data(#"{"合并":{"编造大会 别名":"编造大会"}}"#.utf8).write(to: root.appending(path: Introductions.file))
        // The hidden copy of 甲 was read; the one of 乙 carries the only note, so it is the one shown.
        var read = LocalLibrary.State(), noted = LocalLibrary.State()
        read.read = true
        noted.reflection = "编造的感想"
        let meetings = try await library.gathered("会议", ["b1": read, "b2": noted], nil)
        #expect(meetings.map(\.name) == ["编造大会"])
        #expect(Set(meetings[0].talks.map(\.item.id)) == ["a1", "b2", "b3"])
        #expect(meetings[0].talks.first { $0.item.id == "a1" }?.item.read == true)
        let news = try await library.arrivals(since: 0, limit: 20, [:], nil)
        #expect(news.compactMap { if case .batch(_, "编造大会", let count, _) = $0 { count } else { nil } } == [3])
        // With notes on both sides, both stay to be found.
        let both = try await library.gathered("会议", ["a2": noted, "b2": noted], nil)
        #expect(Set(both[0].talks.map(\.item.id)) == ["a1", "a2", "b2", "b3"])
        // Nothing of the library itself changed.
        #expect(await library.entries["b1"]?.source == "编造大会 别名")
    }
}
