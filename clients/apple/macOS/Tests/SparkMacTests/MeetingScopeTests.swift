import Testing
@testable import SparkMac

@MainActor
struct MeetingScopeTests {
    private func article(_ id: String, order: Int, format: String = "") -> Article {
        var item = Article(id: id, kind: "会议", source: "开放硬件大会 · 亚太场 2026",
                           title: id, summary: "", sections: [])
        item.meta.series = "开放硬件大会"
        item.meta.agendaOrder = order
        item.meta.format = format
        return item
    }

    @Test func summariesFollowTheSelectedScope() {
        let talk = article("local-talk", order: 1)
        let summary = article("local-summary", order: 0)
        let folded = article("folded-summary", order: 0)
        let shared = article("diffusion", order: 0)
        let items = [folded, shared, summary, talk]
        let visible = items.filter {
            MeetingIndex.isVisible($0, place: "本机", ownership: "仅自己", folded: $0.id == folded.id)
        }
        #expect(visible.map(\.id) == [summary.id, talk.id])
        #expect(!MeetingIndex.isVisible(shared, place: "全部", ownership: "仅自己", folded: false))
        #expect(!MeetingIndex.isVisible(shared, place: "本机", ownership: "全部", folded: false))

        let index = MeetingIndex(items, all: visible)
        let detail = index.detail(talk.edition, format: "", searching: false, order: [:],
                                  seen: Set(items.map(\.id)))
        #expect(index.caption(talk) == "1 篇资料")
        #expect(index.recent.map(\.id) == [talk.id])
        #expect(detail.summary?.id == summary.id)
        #expect(detail.sections.isEmpty)
        #expect(detail.readCount == 1)
        #expect(MeetingIndex.title(talk) == "开放硬件大会 · 亚太场 2026")
    }

    @Test func zeroTalkMatchesKeepsTheDetailAndShowsTheEmptyState() {
        let keynote = article("keynote", order: 1, format: "主旨演讲")
        let panel = article("panel", order: 2, format: "圆桌讨论")
        let summary = article("summary", order: 0)
        let scope = [summary, keynote, panel]
        let index = MeetingIndex([summary], all: scope, searching: true)
        let empty = index.detail(keynote.edition, format: "", searching: true, order: [:], seen: [])
        #expect(empty.shown.isEmpty)
        #expect(empty.summary == nil)
        #expect(empty.showSessions)
        #expect(empty.formats == ["主旨演讲", "圆桌讨论"])

        let browsing = MeetingIndex(scope, all: scope)
        let filtered = browsing.detail(keynote.edition, format: "圆桌讨论", searching: false, order: [:],
                                       seen: [keynote.id])
        #expect(filtered.shown.map(\.id) == [panel.id])
        #expect(filtered.summary == nil)
        #expect(filtered.readCount == 1)
    }

    @Test func summaryOnlyEditionRetainsAnEntryWithoutBecomingATalk() {
        let summary = article("summary", order: 0)
        let index = MeetingIndex([summary], all: [summary])
        #expect(index.editions.map(\.id) == [summary.id])
        #expect(index.recent.isEmpty)
        let detail = index.detail(summary.edition, format: "", searching: false, order: [:], seen: [])
        #expect(detail.summary?.id == summary.id)
        #expect(!detail.showSessions)
    }

    @Test func timelineAnchorRestoresBothAxes() {
        var anchor = MeetingTimelineAnchor(nil)
        #expect(anchor.id == nil)
        anchor.series = "开放计算 · 区域峰会"
        anchor.year = "2021"
        let restored = MeetingTimelineAnchor(anchor.id)
        #expect(restored.series == anchor.series)
        #expect(restored.year == anchor.year)
    }
}
