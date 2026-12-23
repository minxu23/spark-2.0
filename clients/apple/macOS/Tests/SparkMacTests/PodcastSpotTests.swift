import AppKit
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

@Suite(.serialized)
@MainActor
struct PodcastSpotTests {
    private static let transcriptPath = "Spark/播客/合成节目/transcripts/20261219_样本.md"
    private static let quote = "重复的观测记录。"
    private static let prefix = "🧪 初测："
    private static let separator = "复测："
    private static let comment = "核对复测结果"

    @Test func legacyTranscriptAndSecondOccurrenceSurviveReopen() async throws {
        let (root, suite) = try fixture()
        let markID: String
        do {
            let reader = try await openReader(root, suite: suite)
            defer { reader.close() }
            #expect(try await reader.edition() == "note")
            try await reader.select("speech")
            try await reader.select("transcript")
            #expect(try await reader.body().contains("合成原文第 1 段"))
            #expect(try await !reader.body().contains("Synthetic observation"))

            let offset = (Self.prefix + Self.quote + Self.separator).utf16.count
            let saved = try await reader.js("""
                const paragraph = [...document.querySelectorAll('article:not([hidden]) p')]
                  .find(p => p.textContent.startsWith(prefix))
                if (!paragraph || paragraph.textContent.split(quote).length !== 3) return false
                paragraph.scrollIntoView({block: 'center'})
                const range = document.createRange()
                range.setStart(paragraph.firstChild, offset)
                range.setEnd(paragraph.firstChild, offset + quote.length)
                getSelection().removeAllRanges()
                getSelection().addRange(range)
                paragraph.dispatchEvent(new MouseEvent('mouseup', {bubbles: true}))
                const write = [...document.querySelectorAll('aside button')].find(b => b.textContent === '写批注')
                if (!write) return false
                write.click()
                document.querySelector('aside textarea').value = comment
                const save = [...document.querySelectorAll('aside button')].find(b => b.textContent === '保存批注')
                if (!save) return false
                save.click()
                return true
                """, ["prefix": Self.prefix, "quote": Self.quote, "offset": offset, "comment": Self.comment])
            try #require(saved as? Bool == true)
            try await waitFor("等待保存批注并刷新笔记") {
                reader.workspace.readerNotes.contains { $0.comment == Self.comment }
            }
            let marks = try #require(reader.workspace.journal?.marks(Self.transcriptPath))
            try #require(marks.count == 1)
            let mark = try #require(marks.first)
            #expect(mark.quote == Self.quote)
            #expect(mark.comment == Self.comment)
            #expect(mark.total == 2)
            #expect(mark.start == offset)
            markID = mark.id
        }

        let reader = try await openReader(root, suite: suite)
        defer { reader.close() }
        let note = try #require(reader.workspace.readerNotes.first { $0.id == markID })
        #expect(note.comment == Self.comment)
        try await reader.select("speech")
        reader.workspace.readerJump = ReaderJump(target: note.id)
        reader.update()
        let focused = try await reader.js("""
            const mark = document.getElementById(id)
            if (!mark) return null
            const before = document.createRange()
            before.selectNodeContents(mark.parentElement)
            before.setEndBefore(mark)
            const rect = mark.getBoundingClientRect()
            return {
              prefix: before.toString(),
              quote: mark.textContent,
              markCount: mark.parentElement.querySelectorAll('mark').length,
              visible: mark.classList.contains('focused') &&
                rect.height > 0 && rect.bottom > episode.height() && rect.top < innerHeight
            }
            """, ["id": note.id])
        let anchor = try #require(focused as? [String: Any])
        #expect(try await reader.edition() == "transcript")
        #expect(anchor["prefix"] as? String == Self.prefix + Self.quote + Self.separator)
        #expect(anchor["quote"] as? String == Self.quote)
        #expect(anchor["markCount"] as? Int == 1)
        #expect(anchor["visible"] as? Bool == true)
    }

    @Test func journalRestoresDraftAndBlockAcrossLanguageSwitchAndBack() async throws {
        let (root, suite) = try fixture()
        let recorded: ReadingSpot
        do {
            let reader = try await openReader(root, suite: suite)
            defer { reader.close() }
            try await reader.select("speech")
            let scrolled = try await reader.js("""
                const p = document.querySelector('article:not([hidden]) .original-en:nth-of-type(35)')
                if (!p) return false
                scrollBy(0, p.getBoundingClientRect().top - episode.height() + 4)
                return scrollY > innerHeight && parts[spot().part].blocks[spot().block] === p
                """)
            try #require(scrolled as? Bool == true)
            let block = try await reader.block()
            try await waitFor("等待滚动事件写入 ReadingJournal") {
                let spot = reader.workspace.savedSpots[reader.article.id]
                return spot?.edition == "speech" && spot?.block == block
            }
            recorded = try #require(reader.workspace.savedSpots[reader.article.id])
            #expect(reader.article.documents[recorded.part].tab == "speech")
        }

        let reader = try await openReader(root, suite: suite)
        defer { reader.close() }
        let journal = ReadingJournal(reader.library.location, defaults: reader.defaults)
        #expect(journal.saved(reader.library.articles).first?.1 == recorded)
        #expect(try await reader.edition() == "speech")
        #expect(try await reader.block() == recorded.block)
        let english = "Synthetic observation 35."
        let chinese = "合成译文第 35 段。"
        #expect(try await reader.currentText() == english)

        reader.workspace.readingLanguage = "zh"
        reader.update()
        #expect(try await reader.js("return document.documentElement.dataset.language") as? String == "zh")
        #expect(try await reader.currentText() == chinese)
        #expect(try await !reader.body().contains(english))

        reader.workspace.readingLanguage = "en"
        reader.update()
        #expect(try await reader.js("return document.documentElement.dataset.language") as? String == "en")
        #expect(try await reader.block() == recorded.block)
        #expect(try await reader.currentText() == english)
        #expect(try await !reader.body().contains(chinese))

        try await reader.select("transcript")
        try await reader.select("speech")
        #expect(try await reader.block() == recorded.block)
        reader.workspace.back()
        #expect(reader.workspace.route.space == .library)
        #expect(reader.workspace.selected == nil)
    }

    private func fixture() throws -> (URL, String) {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SparkPodcastSpot-\(UUID())", isDirectory: true)
        let folder = "Spark/播客/合成节目/"
        let speech = (1...72).map { "Synthetic observation \($0).\n\n> 合成译文第 \($0) 段。" }
        let transcript = (1...72).map { index in
            index == 35 ? Self.prefix + Self.quote + Self.separator + Self.quote : "合成原文第 \(index) 段。"
        }
        let files = [
            folder + "notes/20261219_样本.md": "## 小结\n\n合成小结。",
            folder + "speech/20261219_样本.md": (["## 整理稿"] + speech).joined(separator: "\n\n"),
            Self.transcriptPath: (["## 原文"] + transcript).joined(separator: "\n\n"),
            folder + ".manifest.json": #"""
                {"content_type":"series","entries":{"sample":{"ok":true,
                "note_relative_path":"notes/20261219_样本.md",
                "speech_relative_path":"speech/20261219_样本.md",
                "relative_path":"transcripts/20261219_样本.md"}}}
                """#
        ]
        for (path, content) in files {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(content.utf8).write(to: file, options: .withoutOverwriting)
        }
        let suite = "SparkPodcastSpot.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defaults.set("en", forKey: "spark2.reader.language")
        return (root, suite)
    }

    private func openReader(_ root: URL, suite: String) async throws -> Reader {
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let workspace = Workspace(quietDay: true, local: library, defaults: defaults)
        let bound = try #require(workspace.local)
        try #require(bound.articles.count == 1)
        let article = try #require(bound.articles.first)
        try #require(article.documents.map(\.tab) == ["note", "speech", "transcript"])
        workspace.open(article)
        let reader = Reader(workspace, article: article, library: bound, defaults: defaults)
        do {
            try await waitFor("等待 WebKit 加载") {
                reader.coordinator.loaded || reader.coordinator.lastError != nil
            }
            try #require(reader.coordinator.loaded, Comment(rawValue: reader.coordinator.lastError ?? ""))
            return reader
        } catch {
            reader.close()
            throw error
        }
    }

    private func waitFor(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(condition(), Comment(rawValue: message))
    }

    @MainActor
    private final class Reader {
        let workspace: Workspace
        let article: Article
        let library: LocalLibrary
        let defaults: UserDefaults
        let coordinator: RichArticle.Coordinator
        let web: WKWebView
        let window: NSWindow

        init(_ workspace: Workspace, article: Article, library: LocalLibrary, defaults: UserDefaults) {
            self.workspace = workspace
            self.article = article
            self.library = library
            self.defaults = defaults
            _ = NSApplication.shared
            coordinator = Self.view(workspace, article: article, library: library).makeCoordinator()
            web = coordinator.makeView()
            let frame = NSRect(x: 0, y: 0, width: 820, height: 640)
            web.frame = frame
            window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = web
        }

        private static func view(_ workspace: Workspace, article: Article, library: LocalLibrary) -> RichArticle {
            RichArticle(workspace: workspace, article: article, library: library, style: .init(),
                        green: false, night: false, jump: workspace.readerJump, language: workspace.readingLanguage,
                        pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
        }

        func update() {
            let view = Self.view(workspace, article: article, library: library)
            // 驱动 RichArticle.updateNSView 使用的协调器，保留真实的布局和跳转逻辑。
            if coordinator.parent.jump?.id != view.jump?.id { coordinator.pendingJump = view.jump?.target }
            coordinator.parent = view
            coordinator.applyUpdates(to: web)
        }

        func close() {
            RichArticle.dismantleNSView(web, coordinator: coordinator)
            window.close()
        }

        func js(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
            try await web.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
        }

        func select(_ edition: String) async throws {
            let selected = try await js("""
                const button = edition==='transcript' ? document.querySelector('#legacy-source') : document.querySelector('#episode-nav button[data-edition="' + edition + '"]')
                if (!button || button.disabled) return false
                button.click()
                return episode.current===edition
                """, ["edition": edition])
            try #require(selected as? Bool == true)
        }

        func edition() async throws -> String {
            let result = try await js("return episode.current")
            return try #require(result as? String)
        }

        func body() async throws -> String {
            let result = try await js("return document.querySelector('main').innerText")
            return try #require(result as? String)
        }

        func block() async throws -> Int {
            let result = try await js("return spot().block")
            return try #require(result as? Int)
        }

        func currentText() async throws -> String {
            let result = try await js("const p = spot(); return parts[p.part].blocks[p.block].textContent.trim()")
            return try #require(result as? String)
        }
    }
}
