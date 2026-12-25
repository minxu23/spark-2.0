import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

/// The right column with the contents and the notes, and the recommendations at the end of the article.
@MainActor
struct ReaderColumnTests {
    private func withReader(width: CGFloat, _ check: (WKWebView, Workspace) async throws -> Void) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reader-column-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func body(_ name: String) -> String { (1...14).map { "\(name)合成段落第 \($0) 段，核对目录和笔记的位置。" }.joined(separator: "\n\n") }
        let marks = (1...6).map { "==合成划线\($0)==" }.joined(separator: "，")
        let markdown = "## 摘要\n\n\(body("甲"))\n\n## 第一节\n\n\(marks)\n\n\(body("乙"))\n\n## 读后感\n\n合成感想。"
        var article = Article(id: "local:column", kind: "剪藏", source: "合成资料", title: "合成长文", summary: "", sections: [])
        article.documents = [.init(path: "剪藏/合成长文.md", markdown: markdown)]
        var other = Article(id: "local:other", kind: "剪藏", source: "合成来源", title: "合成相关文章", summary: "合成摘要。", sections: [])
        other.documents = [.init(path: "剪藏/合成相关文章.md", markdown: "合成内容。")]
        let library = LocalLibrary(location: try LibraryLocation(root), articles: [article, other], skipped: 0)
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReaderColumnTests.\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)
        let opened = try #require(workspace.articles.first { $0.title == article.title })
        let related = try #require(workspace.articles.first { $0.title == other.title })
        workspace.open(opened)
        var reader = RichArticle(workspace: workspace, article: opened, library: try #require(workspace.local),
                                 style: .init(), green: false, night: false, jump: nil,
                                 pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
        reader.footer = [.init(id: related.id, label: "剪藏，合成来源", title: related.title, summary: "合成摘要。", reason: "合成理由", saved: false)]
        let coordinator = reader.makeCoordinator()
        let web = coordinator.makeView()
        web.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { RichArticle.dismantleNSView(web, coordinator: coordinator); window.close() }
        for _ in 0..<400 where !coordinator.loaded && coordinator.lastError == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(coordinator.loaded)
        _ = try await web.callAsyncJavaScript("showReaderRelated(items); return true",
            arguments: ["items": [["id": related.id, "label": "剪藏，合成来源", "title": related.title, "summary": "合成摘要。", "reason": "", "saved": false]]],
            in: nil, contentWorld: .page)
        try await check(web, workspace)
    }

    @Test func wideWindowShowsContentsAndNotesBesideTheText() async throws {
        try await withReader(width: 1400) { web, workspace in
            let result = try await web.evaluateJavaScript("""
            (() => {
              const rail = document.getElementById('reader-rail'), notes = document.getElementById('reader-notes')
              const names = [...rail.querySelectorAll('.toc-link')].map(x => x.textContent).join('|')
              if (names !== '开头|摘要|第一节|读后感|相关推荐') return names
              if (notes.parentElement !== rail) return 'notes'
              if (rail.getBoundingClientRect().right > document.documentElement.clientWidth) return 'right edge'
              if (document.querySelector('main').getBoundingClientRect().width !== 840) return 'width'
              if (document.documentElement.scrollWidth > document.documentElement.clientWidth) return 'sideways'
              if (notes.querySelectorAll('.reader-note').length !== 3) return 'folded'
              notes.querySelector('.note-more').click()
              if (notes.querySelectorAll('.reader-note').length !== 7) return 'unfolded'
              rail.querySelector('[data-toc=related]').click()
              const related = document.getElementById('reader-related')
              if (related !== document.querySelector('main').lastElementChild) return 'related place'
              if (related.getBoundingClientRect().top > innerHeight - 40) return 'related out of view'
              if (rail.querySelector('[aria-current]').textContent !== '相关推荐') return 'current'
              return 'ok'
            })()
            """) as? String
            #expect(result == "ok")
            // 六条划线，加上读后感。
            #expect(workspace.readerNotes.count == 7)
        }
    }

    @Test func narrowWindowOpensTheContentsOverTheText() async throws {
        try await withReader(width: 800) { web, _ in
            let result = try await web.evaluateJavaScript("""
            (() => {
              const rail = document.getElementById('reader-rail'), notes = document.getElementById('reader-notes')
              if (rail.getClientRects().length) return 'visible'
              if (notes.nextElementSibling?.id !== 'reader-related') return 'notes'
              column.toggle()
              if (!rail.getClientRects().length) return 'closed'
              rail.querySelectorAll('.toc-link')[2].click()
              if (rail.getClientRects().length) return 'still open'
              const heading = [...document.querySelectorAll('article h2')].find(x => x.textContent === '第一节')
              return Math.abs(heading.getBoundingClientRect().top) < 60 ? 'ok' : 'jump'
            })()
            """) as? String
            #expect(result == "ok")
        }
    }

    @Test func openingTheColumnLeavesFocus() {
        let workspace = Workspace(), prefs = ReaderPreferences(defaults: nil)
        workspace.focus = true
        workspace.showColumn(true, prefs)
        #expect(!workspace.focus && prefs.layout.column == true)
        workspace.showColumn(false, prefs)
        #expect(prefs.layout.column == false)
    }
}
