import Foundation
import SparkCore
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
        try await put(library, "e1", "播客", "编造节目", title: "一期", body: "# 一期\n\n## 节目总结\n本期内容。", role: "theme")
        try await put(library, "e2", "播客", "编造节目", title: "编造节目 第12期", at: 1_796_000_000, body: "# 编造节目 第12期\n\n## 节目总结\n本期内容。", role: "theme")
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
        #expect(show.showWords(now: now, calendar: calendar) == "编造的访谈节目。最近几期谈编造的事。最新一期发布于12月11日。")
        let meetings = try await library.gathered("会议", [:], nil)
        // By when they were held, although the videos of the older one came later.
        #expect(meetings.map(\.name) == ["新大会", "旧大会 2025"])
        #expect(meetings[0].meetingWords(now: now, calendar: calendar) == "编造的大会，10月12日至15日在某地举行，收录2个议题。重点是散热。")
        #expect(meetings[1].held(now: now, calendar: calendar) == "2025年4月")
        #expect(meetings[1].meetingWords(now: now, calendar: calendar) == "2025年4月，收录1个议题。")
    }

    @Test func wholeSentencesLeaveWhereThereIsNoRoom() {
        var group = Gatherings.make([], category: "播客").first
        #expect(group == nil)
        let item = try! JSONDecoder().decode(ShelfItem.self, from: Data(#"{"kind":"doc","id":"a","title":"一期","rev":1,"updated":1796947200,"source":"节目"}"#.utf8))
        group = Gatherings.make([.init(item: item, published: 1_796_947_200, updated: 1_796_947_200)], category: "播客").first
        group?.introduction = .init(about: String(repeating: "介", count: 17) + "。", topics: String(repeating: "题", count: 30) + "。")
        #expect(group?.showWords(now: now, calendar: calendar) == String(repeating: "介", count: 17) + "。最新一期发布于12月11日。")
        group?.introduction.about = String(repeating: "介", count: 60)
        #expect(group?.showWords(now: now, calendar: calendar) == "最新一期发布于12月11日。")
    }
}
