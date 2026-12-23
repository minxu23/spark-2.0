import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

@MainActor
struct ReaderBriefCompletionTests {
    @Test func recommendationRailUsesSpaceOnlyForAvailableItems() {
        let width: CGFloat = 1048
        let measure: CGFloat = 666
        #expect(ReaderRecommendations.railWidth(width, textWidth: measure, count: 0) == 0)
        #expect(ReaderRecommendations.railWidth(1019, textWidth: measure, count: 2) == 0)
        let rail = ReaderRecommendations.railWidth(width, textWidth: measure, count: 2)
        #expect(rail == 294)
        #expect(width - rail - 2 * ReaderSurface.horizontalInset(width - rail) == measure)
        #expect(ReaderSurface.topInset(width - rail) == 44)
        #expect(ReaderSurface.columnWidth(width, textWidth: measure, rail: 0) == width)
        #expect(ReaderSurface.columnWidth(1228, textWidth: measure, rail: 310) == 754)
        #expect(ReaderSurface.paper("暖纸", night: false) == "#F5E8CF")
        #expect(ReaderSurface.paper("跟随", night: true) == "#202227")
    }

    @Test func briefRendersSourceAndMarksAndOnlyExplicitFinishMarksItRead() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reader-brief-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stamp = "生成时间：2026年12月19日 09:40。本批 1 条新内容。"
        let markdown = """
        \(stamp)

        ## 负载对照

        第一份样本要求==先统一口径==[^note-1]。

        ### 备用测量

        \((1...30).map { "合成测量记录第 \($0) 段。核对当前测量口径和采样范围。" }.joined(separator: "\n\n"))

        ## 本批内容

        1. [合成样本来源](../原始资料.md) — 合成资料

        [^note-1]: 合成批注。
        """
        var brief = Article(id: "local:brief", kind: "简报", source: "合成资料", title: "合成负载简报",
                            summary: "本期核对两个采样时段。", sections: [])
        brief.documents = [.init(path: "简报/本期.md", markdown: markdown)]
        var source = Article(id: "local:source", kind: "信息", source: "合成资料", title: "合成样本来源",
                             summary: "", sections: [])
        source.documents = [.init(path: "原始资料.md", markdown: "原始测量数据。")]
        let original = LocalLibrary(location: try LibraryLocation(root), articles: [brief, source], skipped: 0)
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReaderBriefCompletionTests.\(UUID())")))
        let workspace = Workspace(local: original, defaults: defaults)
        let library = try #require(workspace.local)
        brief = try #require(library.articles.first { $0.title == brief.title })
        source = try #require(library.articles.first { $0.title == source.title })
        let issueDate = try #require(brief.briefDate)
        let now = issueDate.addingTimeInterval(60)
        workspace.open(brief)

        let reader = RichArticle(workspace: workspace, article: brief, library: library,
                                 style: .init(), green: false, night: false, jump: nil,
                                 pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
        let coordinator = reader.makeCoordinator()
        let web = coordinator.makeView()
        web.frame = NSRect(x: 0, y: 0, width: 754, height: 500)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { RichArticle.dismantleNSView(web, coordinator: coordinator); window.close() }
        try await waitUntil { coordinator.loaded || coordinator.lastError != nil }
        try #require(coordinator.loaded)

        let result = try await web.evaluateJavaScript("""
        (() => {
          const main = document.querySelector('main')
          const title = main.querySelector('header h1')
          const h2 = main.querySelector('article h2')
          const h3 = main.querySelector('article h3')
          const footer = main.lastElementChild
          if (title.textContent !== '合成负载简报' || !getComputedStyle(title).fontFamily.includes('system-ui')) return 'title'
          if (h2.textContent !== '负载对照' || h3.textContent !== '备用测量') return 'headings'
          if (parseFloat(getComputedStyle(h2).fontSize) <= parseFloat(getComputedStyle(h3).fontSize)) return 'hierarchy'
          if (main.querySelector('article mark')?.dataset.quote !== '先统一口径') return 'mark'
          if (footer.id !== 'reader-brief-end' || footer.closest('article')) return 'footer position'
          if (main.querySelector('article li a')?.textContent !== '合成样本来源') return 'source'
          return 'ok'
        })()
        """) as? String
        #expect(result == "ok")
        #expect(workspace.readerNotes.contains { $0.quote == "先统一口径" && $0.comment.contains("合成批注") })
        #expect(workspace.savedSpots[brief.id]?.block == -1)

        let sourcePosition = try await web.callAsyncJavaScript("""
        scrollTo(0, document.documentElement.scrollHeight)
        const position = spot()
        await bridge(position)
        document.querySelector('article li a').click()
        return {block: position.block, percent: position.percent}
        """, arguments: [:], in: nil, contentWorld: .page) as? [String: Int]
        try await waitUntil { workspace.selected?.id == source.id }
        #expect(sourcePosition?["percent"] == 100)
        #expect(workspace.savedSpots[brief.id]?.block == sourcePosition?["block"])
        #expect(!workspace.hasReadBrief(brief))
        workspace.back()
        try #require(workspace.selected?.id == brief.id)
        #expect(!TodayEdition(workspace, now: now).leadRead)

        _ = try await web.evaluateJavaScript("document.querySelector('#reader-brief-end button').click(); true")
        try await waitUntil { workspace.selected == nil && workspace.route.space == .today }
        let reopened = Workspace(local: original, defaults: defaults)
        let edition = TodayEdition(reopened, now: now)
        try #require(edition.lead?.id == brief.id)
        #expect(edition.leadRead)
        #expect(reopened.savedSpots[brief.id]?.block == sourcePosition?["block"])
        reopened.openTodayBrief(brief, fromStart: true)
        #expect(reopened.savedSpots[brief.id] == nil)
        #expect(reopened.hasReadBrief(brief))
    }

    @Test func importedCompletionSurvivesRereadingAndOldReaderCannotCompleteAnotherIssue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reader-brief-legacy-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var brief = Article(id: "local:old", kind: "简报", source: "合成资料", title: "旧简报",
                            summary: "", sections: [])
        brief.documents = [.init(path: "旧简报.md", markdown: "合成正文。")]
        var other = Article(id: "local:other", kind: "简报", source: "合成资料", title: "另一份简报",
                            summary: "", sections: [])
        other.documents = [.init(path: "另一份简报.md", markdown: "另一份合成正文。")]
        let original = LocalLibrary(location: try LibraryLocation(root), articles: [brief, other], skipped: 0)
        let workspace = Workspace(local: original, defaults: nil)
        let library = try #require(workspace.local)
        workspace.open(brief)
        workspace.recordSpot(brief, .init(part: 0, block: 0, percent: 100))
        #expect(workspace.journal?.flag("briefRead", brief.id) == nil)
        workspace.recordReaderSpot(brief, .init(part: 0, block: 0, percent: 6))
        #expect(workspace.progress[brief.id] == 6)
        #expect(workspace.hasReadBrief(brief))
        workspace.open(other)
        #expect(!workspace.completeLocalBrief(brief, in: library))
        #expect(!workspace.hasReadBrief(other))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(condition())
    }
}
