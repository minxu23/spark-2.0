import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

@MainActor struct ReaderSceneTests {
    @Test func recommendationWidthReservesTheFullReadingMeasure() {
        #expect(!ReaderRecommendations.fitsBesideArticle(1019, textWidth: 666))
        #expect(ReaderRecommendations.fitsBesideArticle(1020, textWidth: 666))
        #expect(ReaderRecommendations.sideWidth(1048, textWidth: 666) == 294)
        #expect(!ReaderRecommendations.fitsBesideArticle(1048, textWidth: 820))
    }

    @Test func assistantExtractUsesOnlyThePassedArticle() {
        let article = Article(id: "synthetic", kind: "随手记", source: "样例", title: "标题", summary: "摘要",
                              sections: ["## 观察", "这份样例的箱子里有三颗球。", "另一个段落。"])
        #expect(AssistantBox.excerpts(matching: "三颗球", in: article) == [article.sections[1]])
        #expect(AssistantBox.excerpts(matching: "观察", in: article).isEmpty)
        #expect(AssistantBox.excerpts(matching: "另一篇文章", in: article).isEmpty)
    }

    @Test func exampleQuestionOnlyFillsABlankDraft() {
        var draft = "  正在编辑的合成问题\n第二行  "
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let prompt = "合成示例问题？"
        #expect(!AssistantBox.fillExample(prompt, in: binding))
        #expect(draft == "  正在编辑的合成问题\n第二行  ")
        for blank in ["", " \n\t"] {
            draft = blank
            #expect(AssistantBox.fillExample(prompt, in: binding))
            #expect(draft == prompt)
        }
        #expect(!AssistantBox.fillExample("另一条合成示例？", in: binding))
        #expect(draft == prompt)
    }

    @Test func invalidFontLeavesChoicesAndSavedLayoutIntact() throws {
        let font = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-\(UUID()).ttf")
        try Data("synthetic invalid font bytes".utf8).write(to: font)
        let prefs = ReaderPreferences(defaults: nil)
        let available = prefs.faces.map(\.id)
        let layout = prefs.layout
        #expect(throws: CocoaError.self) { try prefs.addFont(font) }
        #expect(prefs.faces.map(\.id) == available)
        #expect(prefs.layout == layout)
        #expect(!prefs.usesTemporaryFont)
    }

    @Test func localReflowAndFooterPreserveBilingualMarks() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reader-scenes-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let markdown = "## 正文\n\n" + (0..<42).map {
            "English synthetic paragraph \($0).\n\n> 中文样例 ==重复摘录==，段号 \($0)。"
        }.joined(separator: "\n\n")
        var article = Article(id: "synthetic", kind: "随手记", source: "样例", title: "标题", summary: "摘要", sections: [])
        article.documents = [.init(path: "synthetic.md", markdown: markdown)]
        let library = LocalLibrary(location: try LibraryLocation(root), articles: [article], skipped: 0)
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReaderSceneTests.\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)
        workspace.readingLanguage = "zh"
        workspace.open(article)
        let reader = RichArticle(workspace: workspace, article: article, library: library,
                                 style: .init(), green: false, night: false, jump: nil,
                                 pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
        let coordinator = reader.makeCoordinator()
        let web = coordinator.makeView()
        web.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { RichArticle.dismantleNSView(web, coordinator: coordinator); window.close() }
        for _ in 0..<200 {
            if coordinator.loaded || coordinator.lastError != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(coordinator.loaded)
        let result = try await web.evaluateJavaScript("""
        (() => {
          const chinese = document.querySelectorAll('.translated-zh')
          if (chinese.length !== 42) return 'pairing'
          const first = chinese[0].querySelector('mark'), second = chinese[12].querySelector('mark')
          if (!first || !second || first.id === second.id) return 'marks'
          chinese[12].scrollIntoView()
          const original = spot()
          updateReaderLayout({size:'30px', width:'480px'}, [], '', '')
          if (spot().block !== original.block) return 'reflow'
          showReaderRelated([{id:'sample', label:'随手记', title:'<无 HTML>', reason:'同主题', saved:false}])
          if (document.querySelector('.related-title')?.textContent !== '<无 HTML>') return 'footer'
          if (spot().block !== original.block) return 'footer position'
          updateReaderLayout(null, [], 'en', second.id)
          if (document.documentElement.dataset.language !== 'both' || !second.classList.contains('focused')
              || first.classList.contains('focused')) return 'hidden mark'
          updateReaderLayout(null, [], '', 'missing-marker')
          if (!document.getElementById('reader-jump-status')) return 'missing mark'
          return 'ok'
        })()
        """) as? String
        #expect(result == "ok")
    }
}
