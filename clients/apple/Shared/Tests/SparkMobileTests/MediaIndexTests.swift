import Foundation
import SparkCore
import Testing
@testable import SparkMobile

struct MediaIndexTests {
    private func row(_ id: String, _ source: String?, category: String = "会议") -> ShelfItem {
        ShelfItem(kind: .doc, id: id, title: id, rev: 1, updated: 123, category: category, source: source)
    }

    @Test func summaryIsNotTheFirstEpisodeOrTalk() throws {
        for kind in [MediaIndex.Kind.podcast, .meeting] {
            let source = "AI Now"
            let label = kind == .podcast ? "节目总结" : "会议总结"
            var summary = row("summary", source, category: kind.rawValue)
            summary.title = "AI Now · " + label
            summary.updated = 900
            let episode = row("第一期", source, category: kind.rawValue)
            let legacy = row(source, source, category: kind.rawValue)
            #expect(MediaIndex.remoteGroups([legacy], kind: kind).first?.overview?.id == legacy.key)
            #expect(!Gatherings.remoteSummary(title: source, source: source, category: kind.rawValue,
                                              seconds: 200, number: nil, track: nil, link: nil))
            let other = row("AI Now 第五期 " + label, source, category: kind.rawValue)
            let groups = MediaIndex.remoteGroups([summary, episode, summary, other], kind: kind)
            let group = try #require(groups.first)
            #expect(group.overview?.id == summary.key)
            #expect(Set(group.talks.map(\.id)) == [episode.key, other.key])
            #expect(!MediaIndex.recent(groups, kind: kind).contains { $0.id == summary.key })
            let alone = try #require(MediaIndex.remoteGroups([summary], kind: kind).first)
            #expect(alone.talks.isEmpty)
            #expect(alone.overview?.id == summary.key)
            #expect(MediaIndex.recent([alone], kind: kind).isEmpty)
        }
    }

    // A service marks what it wrote about a programme. A theme is named freely, and only the mark tells it from an episode.
    @Test func aMarkedPageOfAServiceIsNoEpisode() throws {
        func item(_ id: String, _ title: String, overview: Bool) throws -> ShelfItem {
            let mark = overview ? #","overview":true"# : ""
            let wire = #"{"kind":"doc","id":"\#(id)","title":"\#(title)","rev":1,"updated":5,"category":"播客","source":"示例节目"\#(mark)}"#
            return try JSONDecoder().decode(ShelfItem.self, from: Data(wire.utf8))
        }
        let episode = try item("1", "第一期", overview: false)
        let summary = try item("2", "示例节目", overview: true)
        let theme = try item("3", "共同的问题", overview: true)
        #expect(Gatherings.remoteSummary(theme) && Gatherings.remoteSummary(summary) && !Gatherings.remoteSummary(episode))
        let group = try #require(MediaIndex.remoteGroups([theme, episode, summary], kind: .podcast).first)
        #expect(group.talks.map(\.id) == [episode.key] && group.overview?.id == summary.key)
        #expect(group.roundups.map(\.id) == [theme.key])
    }

    @Test func editionAndTrack() {
        let a = row("local:会议/2026/OCP Global Summit/speech/001.md", "Keynote")
        let b = row("2", "2026 OCP Global Summit")
        let c = row("3", "OCP Global Summit (2025)")
        let d = row("4", "OCP Global Summit 2026", category: "播客")
        #expect(MediaIndex.Source(a, kind: .meeting) == MediaIndex.Source(b, kind: .meeting))
        #expect(MediaIndex.Source(c, kind: .meeting).title == "OCP Global Summit 2025")
        let groups = MediaIndex.remoteGroups([a,b,a,c,d], kind: .meeting)
        #expect(MediaIndex.recent(groups, kind: .meeting).count == 3)
    }

    @Test func resumeOnlyUnfinishedInCategory() {
        let a = row("1", "硅谷 101", category: "播客")
        let b = row("2", "Huberman Lab", category: "播客")
        let c = row("3", "AI Ascent 2026")
        let items = MediaIndex.recent(MediaIndex.remoteGroups([a,b,c], kind: .podcast), kind: .podcast).map { $0.talk.item }
        var state = ReadingRecord()
        state.section = .body
        state.moved = Date()
        state.places[ReadingSection.body.rawValue] = ReadingPlace(paragraph: 4, paragraphCount: 10, seal: PassageSeal("x"))
        let lead = MediaIndex.lead(in: items) { $0 == a.key ? ReadingRecord() : state }
        #expect(lead?.item == b)
        #expect(lead?.percent == 40)
        state.places[ReadingSection.body.rawValue]?.paragraphCount = nil
        #expect(MediaIndex.lead(in: items) { _ in state }?.percent == nil)
        state.read = LocalFlag(value: true, was: false)
        let latest = MediaIndex.lead(in: items) { _ in state }
        #expect(latest?.item == a)
        #expect(latest?.resumed == false)
    }

    @Test func podcastShelfResumesBriefsButKeepsThemOutOfUpdates() throws {
        let episode = row("episode", "节目", category: "播客")
        let brief = row("brief", "简讯节目", category: "播客")
        let briefPiece = Gatherings.Piece(item: brief, seconds: 90, published: 2000)
        let groups = Gatherings.make([
            Gatherings.Piece(item: episode, seconds: 1800, published: 1000),
            briefPiece,
        ], category: "播客")
        let recent = MediaIndex.recent(groups, kind: .podcast)
        #expect(recent.map(\.id) == [episode.key])

        func progress(at seconds: TimeInterval) -> ReadingRecord {
            var state = ReadingRecord()
            state.section = .body
            state.moved = Date(timeIntervalSince1970: seconds)
            state.places[ReadingSection.body.rawValue] = ReadingPlace(paragraph: 4, paragraphCount: 10, seal: PassageSeal("x"))
            return state
        }

        let resumed = try #require(MediaIndex.shelfLead(recent: recent, groups: groups, kind: .podcast) {
            progress(at: $0 == brief.key ? 20 : 10)
        })
        #expect(resumed.entry.id == brief.key)
        #expect(resumed.entry.source == "简讯节目")
        #expect(resumed.lead.resumed)
        #expect(resumed.lead.percent == 40)

        let latest = try #require(MediaIndex.shelfLead(recent: recent, groups: groups, kind: .podcast) { key in
            guard key == brief.key else { return ReadingRecord() }
            var state = progress(at: 20)
            state.read = LocalFlag(value: true, was: false)
            return state
        })
        #expect(latest.entry.id == episode.key)
        #expect(!latest.lead.resumed)

        let onlyBriefs = Gatherings.make([briefPiece], category: "播客")
        #expect(MediaIndex.shelfLead(recent: [], groups: onlyBriefs, kind: .podcast) { _ in ReadingRecord() } == nil)
        #expect(MediaIndex.shelfLead(recent: [], groups: onlyBriefs, kind: .podcast) { _ in progress(at: 20) }?.entry.id == brief.key)
    }

    @Test func suggestionsOmitLeadAndVisibleUpdatesAndUseRelevantTitles() throws {
        let items = (0...9).map { index in
            var item = row(String(index), index == 6 || index == 0 ? "A" : "B")
            item.title = index == 0 || index == 9 ? "数据中心的能源" : "范例"
            return item
        }
        let recent = MediaIndex.recent(MediaIndex.remoteGroups(items, kind: .meeting), kind: .meeting)
        let lead = try #require(recent.first)
        let suggestions = MediaIndex.recommendations(recent, lead: lead.id)
        #expect(suggestions.first?.talk.item.id == "9")
        #expect(Set(suggestions.map(\.id)).isDisjoint(with: recent.prefix(6).map(\.id)))
        let inDetail = MediaIndex.recommendations(recent, lead: lead.id, excluding: "A")
        #expect(inDetail.count == 8)
        #expect(inDetail.allSatisfy { $0.source != "A" })
        #expect(MediaIndex.recommendations([lead], lead: lead.id).isEmpty)
    }

    @Test func paginationAndMissingSources() {
        let items = (0..<201).map { row(String($0), $0 < 200 ? "NeurIPS 2026" : nil) }
        let groups = MediaIndex.remoteGroups(items, kind: .meeting)
        #expect(groups.map(\.title) == ["NeurIPS 2026", "未归类"])
        #expect(MediaIndex.recent(groups, kind: .meeting).count == 201)
        #expect(MediaIndex.lead(in: []) { _ in ReadingRecord() } == nil)
    }
}
