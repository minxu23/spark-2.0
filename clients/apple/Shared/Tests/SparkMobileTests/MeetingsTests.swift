import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// What the pages 「会议」 and 「播客」 make of the articles of a category. All material here is made up.
@Suite struct MeetingsTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func moment(_ year: Int, _ month: Int, _ day: Int) -> Int {
        Int(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!.timeIntervalSince1970)
    }

    private func piece(_ id: String, _ title: String, of source: String, at moment: Int = 1000, seconds: Int = 0, link: String? = nil,
                       track: String? = nil, number: Int? = nil, role: String? = nil) -> Gatherings.Piece {
        let item = try! JSONDecoder().decode(ShelfItem.self, from: JSONSerialization.data(withJSONObject: ["kind": "doc", "id": id, "title": title, "rev": 1, "updated": moment, "source": source]))
        return Gatherings.Piece(item: item, link: link, seconds: seconds, published: moment, updated: moment, track: track, number: number, role: role)
    }

    @Test func archiveAndDirectoryAgreeOnLegacyMeetingTitles() throws {
        for (seconds, number, isSummary) in [(0, nil as Int?, true), (0, 3, false), (600, nil, false)] {
            let title = "大会总结 · 年度回顾"
            let part = piece("item", title, of: "示例大会", seconds: seconds, number: number)
            let meeting = try #require(Gatherings.make([part], category: "会议").first)
            #expect((meeting.overview != nil) == isSummary)
            #expect(Gatherings.remoteSummary(title: title, source: "示例大会", category: "会议",
                                             seconds: seconds, number: number, track: nil, link: nil) == isSummary)
        }
    }

    @Test func overviewPrefixAloneDoesNotHideAnArticleOrTrackTalk() throws {
        for (title, track) in [("大会总结方法与实践", nil as String?), ("大会总结：工程闭幕", "分会")] {
            let part = piece("talk", title, of: "示例大会", track: track)
            let group = try #require(Gatherings.make([part], category: "会议").first)
            #expect(group.talks.map(\.item.id) == ["talk"])
            #expect(!Gatherings.remoteSummary(title: title, source: "示例大会", category: "会议",
                                              seconds: nil, number: nil, track: track, link: nil))
        }
    }

    @Test func previousSummariesAreNotTopics() throws {
        let group = try #require(Gatherings.make([
            piece("old", "示例", of: "示例", role: "overview"),
            piece("new", "大会总结", of: "示例", at: 2000, role: "overview"),
            piece("topic", "示例", of: "示例", role: "theme")
        ], category: "会议").first)
        #expect(group.general.map(\.item.id) == ["topic"])
        #expect(group.previousOverviews.map(\.item.id) == ["old"])
        #expect(group.overview?.item.id == "new")
        #expect(Gatherings.focus("## 大会简介\n集中讨论供电") == "集中讨论供电")
        #expect(Gatherings.focus("## Overview\nGrid 2.0 is ready. More.") == "Grid 2.0 is ready.")
        #expect(Gatherings.focus("## 主题综述\n## 议题\n不是简介。").isEmpty)
    }

    /// A programme whose 1.0 summary stays beside the one written on the Mac.
    @Test func aSecondShowSummaryIsNoEpisode() throws {
        // The shelf marks an overview as a summary before the pieces are gathered.
        var old = piece("old", "示例节目", of: "示例节目", role: "overview"), new = piece("new", "示例节目", of: "示例节目", at: 2000, role: "overview")
        (old.isSummary, new.isSummary) = (true, true)
        let group = try #require(Gatherings.make([
            piece("talk", "第一期", of: "示例节目", seconds: 600), old, new,
            piece("topic", "共同的问题", of: "示例节目", at: 3000, role: "theme")
        ], category: "播客").first)
        #expect(group.talks.map(\.item.id) == ["talk"] && group.shorts.isEmpty)
        #expect(group.overview?.item.id == "new")
        #expect(group.pages.map(\.item.id) == ["old"] && group.roundups.map(\.item.id) == ["topic"])
        #expect(group.latest?.item.id == "talk")
    }

    @Test func recentFeedKeepsAgendaOrderInTheDetailOnly() throws {
        let groups = Gatherings.make([
            piece("open", "开场", of: "示例大会", at: 1000, number: 1),
            piece("close", "闭幕", of: "示例大会", at: 3000, number: 2),
            piece("summary", "大会总结", of: "示例大会", at: 4000, role: "overview"),
            piece("middle", "演讲", of: "另一场", at: 2000)
        ], category: "会议")
        let feed = MediaIndex.recent(groups, kind: .meeting)
        #expect(feed.map(\.talk.item.id) == ["close", "middle", "open"])
        #expect(feed.map(\.source) == ["示例大会", "另一场", "示例大会"])
        let detail = try #require(groups.first { $0.name == "示例大会" })
        #expect(detail.talks.map(\.item.id) == ["open", "close"])
        #expect(detail.overview?.item.id == "summary")
    }

    @Test func agendaMetadataOutweighsSummaryLikeTitles() throws {
        let group = try #require(Gatherings.make([
            piece("intro", "大会总结：展望", of: "示例大会", number: 1),
            piece("closing", "大会总结答疑", of: "示例大会", seconds: 480),
            piece("overview", "示例大会", of: "示例大会", role: "overview"),
            piece("track", "分会总结", of: "示例大会", track: "甲", role: "overview")
        ], category: "会议").first)
        #expect(group.overview?.item.id == "overview")
        #expect(Set(group.talks.map(\.item.id)) == ["intro", "closing"])
        #expect(group.pages.map(\.item.id) == ["track"])
    }

    @Test func meetingsKeepTheirListsAndPages() throws {
        let groups = Gatherings.make([
            piece("b", "Cooling the rack | Example Summit 2026", of: "示例大会", at: 2000, track: "Cooling", number: 9),
            piece("a", "Power at scale presented by Acme | Example Summit 2026", of: "示例大会", at: 3000, track: "Power", number: 4),
            piece("c", "Closing", of: "示例大会", track: "Cooling", number: 12),
            piece("s", "大会总结", of: "示例大会"),
            piece("i", "目录", of: "示例大会", role: "index"),
            piece("x", "较早的会", of: "另一场会", at: 500),
            piece("n", "没有会议名", of: "", at: 9000),
        ], category: "会议")
        #expect(groups.map(\.name) == ["示例大会", "另一场会", ""])
        let first = try #require(groups.first)
        #expect(first.talks.map(\.item.id) == ["a", "b", "c"])
        #expect(first.talks.map(\.title) == ["Power at scale", "Cooling the rack", "Closing"])
        #expect(first.talks[0].by == "presented by Acme")
        #expect(first.tracks.map(\.name) == ["Cooling", "Power"])
        #expect(first.overview?.item.id == "s")
        #expect(first.pages.map(\.item.id) == ["i"])
        #expect(first.found("acme").map(\.item.id) == ["a"])
        #expect(first.found("cool").map(\.item.id) == ["b", "c"])
        #expect(groups[2].title == "未归类")
    }

    /// What a phone holds before the list of a meeting has come: no track, no number, no role.
    @Test func talksWithoutAListStillMakeAMeeting() throws {
        let group = try #require(Gatherings.make([piece("b", "后讲的", of: "示例大会", at: 2000), piece("a", "先讲的", of: "示例大会", at: 1000)], category: "会议").first)
        #expect(group.talks.map(\.item.id) == ["a", "b"])
        #expect(group.tracks.isEmpty && group.overview == nil && group.pages.isEmpty)
    }

    @Test func aTitleIsMarkedAsCutOnlyWhenNothingElseWasTakenFromIt() {
        let long = String(repeating: "很长的题目", count: 20)
        #expect(Gatherings.said(long + " | Example Summit 2026").title == long)
        #expect(Gatherings.said(long).title == long + "…")
        #expect(Gatherings.said("A talk | Nascent ideas").title == "A talk | Nascent ideas")
    }

    @Test func aPageOfATrackWithoutTalksStaysReachable() throws {
        let group = try #require(Gatherings.make([piece("a", "议题", of: "会", track: "电网"), piece("p", "别的分会小结", of: "会", track: "河道", role: "theme"),
                                                   piece("q", "本分会小结", of: "会", track: "电网", role: "theme")], category: "会议").first)
        #expect(group.general.map(\.item.id) == ["p"])
        let show = try #require(Gatherings.make([piece("e", "一期", of: "节目", role: "theme")], category: "播客").first)
        // In a programme it is what several episodes say about one theme.
        #expect(show.talks.isEmpty && show.pages.isEmpty && show.roundups.map(\.item.id) == ["e"])
    }

    @Test func briefsRequireKnownDurationUnderThreeMinutes() throws {
        let watch = "https://www.youtube.com/watch?v=abcdefghijk"
        let groups = Gatherings.make([
            piece("long", "一期", of: "节目", at: 3000, seconds: 2400, link: watch),
            piece("brief", "短的", of: "节目", at: 4000, seconds: 90, link: watch),
            piece("edge", "三分钟", of: "节目", at: 2500, seconds: 180),
            piece("under", "两分五十九秒", of: "节目", at: 1500, seconds: 179),
            piece("digest", "综述", of: "节目", seconds: 45, role: "theme"),
            piece("short", "时长未知", of: "节目", at: 2000, link: "https://www.youtube.com/shorts/abcdefghijk"),
            piece("audio", "只有声音", of: "节目", at: 1000, seconds: 90, link: "https://example.org/episode"),
        ], category: "播客")
        let show = try #require(groups.first)
        #expect(show.talks.map(\.item.id) == ["long", "edge", "short"])
        #expect(show.shorts.map(\.item.id) == ["brief", "under", "audio"])
        #expect(show.roundups.map(\.item.id) == ["digest"])
        #expect(!Gatherings.isBrief(category: "会议", seconds: 90))
        #expect(!Gatherings.isBrief(category: "播客", seconds: -1))
        #expect(Gatherings.length(179) == "2分59秒")
        #expect(show.latest?.item.id == "long")
        #expect(MediaIndex.recent(groups, kind: .podcast).map(\.talk.item.id) == ["long", "edge", "short"])
        let archive = MediaIndex.recent(groups, kind: .podcast, includingBriefs: true)
        #expect(archive.map(\.talk.item.id) == ["brief", "long", "edge", "short", "under", "audio"])
    }

    @Test func datesAndLengthsAreSaidShortly() {
        #expect(Gatherings.span(moment(2026, 10, 12), moment(2026, 10, 12), calendar: calendar) == "2026年10月12日")
        #expect(Gatherings.span(moment(2026, 10, 12), moment(2026, 10, 15), calendar: calendar) == "2026年10月12日至15日")
        #expect(Gatherings.span(moment(2026, 4, 28), moment(2026, 5, 27), calendar: calendar) == "2026年4月28日至5月27日")
        #expect(Gatherings.span(moment(2026, 12, 30), moment(2027, 1, 2), calendar: calendar) == "2026年12月30日至2027年1月2日")
        #expect(Gatherings.length(0) == "" && Gatherings.length(45) == "45秒" && Gatherings.length(2374) == "40分钟")
    }

    @Test func aNameKeepsItsPattern() {
        #expect(Gatherings.pattern("示例大会", titles: [], of: 12) == Gatherings.pattern("示例大会", titles: [], of: 12))
        #expect((0..<12).contains(Gatherings.pattern("Example Summit", titles: [], of: 12)))
        // The name decides first, in the order of the kinds, then the titles.
        #expect(Gatherings.pattern("Example OCP Summit", titles: [], of: 12) == 9)
        #expect(Gatherings.pattern("示例AI大会", titles: ["液冷一", "液冷二", "液冷三"], of: 12) == 10)
        #expect(Gatherings.pattern("示例大会", titles: ["液冷一", "液冷二", "液冷三", "别的"], of: 12) == 11)
        #expect(Gatherings.pattern("示例大会", titles: ["液冷一", "液冷二"], of: 12) == Gatherings.pattern("示例大会", titles: [], of: 12))
        #expect(Gatherings.pattern("示例大会", titles: ["液冷一", "液冷二", "液冷三"] + Array(repeating: "别的", count: 30), of: 12) == Gatherings.pattern("示例大会", titles: [], of: 12))
    }

    @Test func theOverviewBeginsWithItsWords() {
        let body = "# 大会总结\n\n原网页：https://example.org\n\n## 概览\n\n- **电力**成为[主要限制](a.md)。\n\n第二段。"
        #expect(Gatherings.opening(body) == "电力成为主要限制。\n第二段。")
    }
}
