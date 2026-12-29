import Testing
@testable import SparkMac

@MainActor
struct MediaQuickReadTests {
    @Test func legacyTopicSummaryStopsBeforeTheTalk() {
        let speech = "# OCP\n- 所属会议：OCP\n\n## 议题小结\n\n**结论**\n\n- 方法\n\n## 演讲稿\n正文"
        #expect(MediaQuickRead.summarySection(in: speech) == "**结论**\n\n- 方法")
        #expect(MediaQuickRead.summarySection(in: "## 文字记录\n正文") == nil)
        #expect(MediaQuickRead.summarySection(in: "## 本期小结\n重点\n## 整理稿\n全文") == "重点")
    }
    @Test func legacyNoteKeepsHighlightsWithoutMetadataOrTranscript() {
        let note = "---\n节目: a16z\n---\n# Title\n- 发布时间：昨天\n\n> 导语\n### 本期要点\n- 观点\n### 分段\n正文"
        #expect(MediaQuickRead.displayLines(MediaQuickRead.legacyNote(note) ?? "") == ["导语", "### 本期要点", "•  观点"])
    }
    @Test func previewOrderEndsAtLastAndRespectsCurrentScope() throws {
        let ws = Workspace()
        ws.libraryScope = "播客"
        let next = try #require(ws.articles.first { $0.id == "diffusion" })
        var first = next
        first.id = "first"
        ws.catalog.preview(first, in: [first, next])
        #expect(ws.catalog.nextPreview(in: ws)?.id == next.id)
        ws.ownership = "仅自己"
        #expect(ws.catalog.nextPreview(in: ws) == nil)
        ws.ownership = "全部"
        ws.catalog.quickReadID = next.id
        #expect(ws.catalog.nextPreview(in: ws) == nil)
        ws.catalog.quickReadID = nil
        #expect(ws.catalog.nextPreview(in: ws) == nil)
    }
    @Test func scopedPreviewRespectsLibraryKindAndOwnership() {
        let ws = Workspace()
        ws.libraryScope = "播客"
        #expect(ws.visibleMedia(.podcast))
        ws.ownership = "仅自己"
        #expect(!ws.visibleMedia(.podcast))
        ws.ownership = "全部"
        ws.libraryScope = "会议"
        #expect(!ws.visibleMedia(.podcast))
    }
}
