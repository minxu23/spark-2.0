import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

@Suite(.serialized)
@MainActor
struct PodcastNavigationTests {
    enum Format: String, CaseIterable {
        case legacy, combined
    }

    enum Edition: String, CaseIterable {
        case note, speech, transcript

        var marker: String {
            switch self {
            case .note: "合成样本小结标记"
            case .speech: "合成样本整理稿标记"
            case .transcript: "合成样本原文标记"
            }
        }
    }

    private static let english = "Synthetic English sample 1."
    private static let chinese = "合成译段第 1 段。"
    private static let quote = "合成原文跨稿批注摘录"
    private static let comment = "合成批注，核对观测条件。"
    private static let speechEnd = "合成整理稿的最后一段"
    private static let closingNote = "合成整理稿结尾回顾：归档观测记录。"

    @Test(arguments: Format.allCases, ["en", "zh"])
    func scrollSwitchReturnAndJump(_ format: Format, language: String) async throws {
        try await withReader(format, editions: Edition.allCases, language: language) { reader in
            try await reader.select(.speech)
            try await checkLanguage(language, in: reader)
            let bottom = try await reader.scrollToBottom()
            try await reader.check(.speech)
            try await reader.select(.transcript)
            let returnedToDraft = try await reader.web.evaluateJavaScript("""
                (() => {
                  const back=document.getElementById('legacy-source')
                  if(back.textContent!=='返回整理稿') return false
                  back.click()
                  return episode.current==='speech' && !document.querySelector('[data-edition="transcript"]')
                })()
                """)
            #expect(returnedToDraft as? Bool == true)
            try await reader.select(.note)
            try await reader.select(.speech)
            let returned = try await reader.metrics()
            #expect(abs(returned.y - bottom.y) <= 8, "切回整理稿时恢复自己的阅读位置")
            try await checkLanguage(language, in: reader)

            let annotation = try #require(reader.workspace.readerNotes.first { $0.quote == Self.quote })
            #expect(annotation.comment == Self.comment)
            // 与 RichArticle.updateNSView 一样，经协调器消费工作区的批注跳转。
            reader.workspace.readerJump = ReaderJump(target: annotation.id)
            reader.coordinator.pendingJump = reader.workspace.readerJump?.target
            reader.coordinator.applyUpdates(to: reader.web)
            try await reader.check(.transcript)
            let focused = try await reader.web.callAsyncJavaScript("""
                const mark = document.getElementById(id)
                const rect = mark?.getBoundingClientRect()
                const navBottom = document.getElementById('episode-nav').getBoundingClientRect().bottom
                return mark?.classList.contains('focused') && rect.height > 0 &&
                  rect.bottom > navBottom && rect.top < innerHeight &&
                  !document.getElementById('reader-jump-status')
                """, arguments: ["id": annotation.id], contentWorld: .page) as? Bool
            #expect(focused == true, "批注进入视口且高亮")
            #expect(reader.workspace.readingLanguage == language)
            try await reader.select(.speech)
            try await checkLanguage(language, in: reader)
        }
    }

    @Test
    func bilingualDraftDoesNotInventSubtitles() async throws {
        try await withReader(.combined, editions: [.speech], language: "zh") { reader in
            try await reader.check(.speech)
            let result = try await reader.web.evaluateJavaScript("""
            (() => {
              const p=document.querySelector('.translated-zh')
              getSelection().selectAllChildren(p.querySelector('p') || p)
              p.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}))
              return !document.querySelector('#subtitle-viewer,#legacy-source') &&
                tools.textContent.includes('划线') && !tools.textContent.includes('查看原话')
            })()
            """)
            #expect(result as? Bool == true)
        }
    }

    @Test func selectedTranslationChecksTimedSourceInPlace() async throws {
        let raw = "WEBVTT\n\n00:01.000 --> 00:02.000\nSynthetic English\n\n00:02.000 --> 00:03.000\nsample 24.\n\n00:04.000 --> 00:05.000\n<img src=x>"
        try await withReader(.combined, editions: [.note, .speech], language: "zh", raw: raw) { reader in
            let result = try await reader.web.callAsyncJavaScript(#"""
              const raw='WEBVTT\n\n00:01.000 --> 00:02.000\nSynthetic English\n\n00:02.000 --> 00:03.000\nsample 24.\n\n00:04.000 --> 00:05.000\n<img src=x>'
              if(document.querySelector('[data-edition="transcript"]')) return 'tab'
              document.querySelector('[data-edition="speech"]').click()
              const p=[...document.querySelectorAll('.translated-zh')].find(el=>el.textContent.includes('24'))
              p.scrollIntoView({block:'center'})
              const before=JSON.stringify(spot()), y=scrollY
              getSelection().selectAllChildren(p.querySelector('p') || p)
              p.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}))
              const verify=tools.querySelector('[aria-haspopup=dialog]')
              if(verify?.textContent!=='查看原话') return 'selection'
              verify.click()
              const dialog=document.querySelector('#subtitle-viewer')
              if(!dialog.open || !dialog.contains(document.activeElement) ||
                 dialog.querySelectorAll('time').length!==2 || dialog.textContent.includes('<img')) return 'match'
              dialog.querySelector('button').click()
              if(!dialog.textContent.includes(raw) || dialog.querySelector('img')) return 'full'
              dialog.close()
              await new Promise(resolve=>setTimeout(resolve,50))
              if(y!==scrollY || before!==JSON.stringify(spot()) || document.activeElement!==p) return 'restore'
              const other=document.querySelector('.translated-zh')
              getSelection().selectAllChildren(other)
              document.dispatchEvent(new KeyboardEvent('keyup',{key:'Shift',bubbles:true}))
              if(document.activeElement.textContent!=='查看原话') return 'keyboard'
              document.activeElement.click()
              if(!dialog.textContent.includes('无法可靠定位') || !dialog.textContent.includes(raw) ||
                 dialog.querySelector('time')) return 'fallback'
              return 'ok'
              """#, arguments: [:], contentWorld: .page)
            #expect(result as? String == "ok")
        }
    }

    @Test func quoteControlsAreScopedToMatchedPassage() async throws {
        let raw = "WEBVTT\n\n00:01.000 --> 00:02.000\nSynthetic English sample 24."
        try await withReader(.combined, editions: [.note, .speech], width: 1160, language: "zh", raw: raw) { reader in
            let result = try await reader.web.callAsyncJavaScript("""
              if(document.querySelector('.episode-player')) return 'note'
              document.querySelector('[data-edition="speech"]').click()
              if(document.querySelector('.episode-player')) return 'speech'
              const p=[...document.querySelectorAll('.translated-zh')].find(el=>el.textContent.includes('24'))
              p.scrollIntoView({block:'center'})
              const y=scrollY, pos=JSON.stringify(spot())
              episode.verify(p)
              const panel=document.querySelector('#subtitle-viewer')
              const emphasis=getComputedStyle(panel.querySelector('.cue.current'))
              if(panel.matches(':modal') || !panel.querySelector('.episode-player') ||
                 emphasis.borderRadius!=='0px' || emphasis.borderLeftWidth!=='2px') return 'quote'
              panel.querySelector('button').click()
              if(document.querySelector('.episode-player')) return 'full'
              panel.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'}))
              await new Promise(resolve=>setTimeout(resolve,100))
              return !panel.open && y===scrollY && pos===JSON.stringify(spot()) && document.activeElement===p ? 'ok':'return'
              """, arguments: [:], contentWorld: .page)
            #expect(result as? String == "ok")
        }
    }

    @Test func speedBelongsToOneEpisode() {
        let audio = ShelfAudio()
        audio.cyclePlaybackRate(for:"b")
        #expect(audio.playbackRate(for:"a") == 1)
        #expect(audio.playbackRate(for:"b") == 1.25)
    }

    @Test func editionKeyboardKeepsFocusOnTheActiveButton() async throws {
        try await withReader(.legacy, editions: Edition.allCases) { reader in
            let result = try await reader.web.evaluateJavaScript("""
            (()=>{
              document.querySelector('[data-edition="note"]').focus()
              return ['ArrowRight','End','Home','ArrowLeft'].map(key=>{
                document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true}))
                const selected=document.querySelector('#episode-nav [aria-pressed=true]')
                return document.activeElement===selected ? selected.dataset.edition : 'lost'
              })
            })()
            """)
            #expect(result as? [String] == ["speech","speech","note","speech"])
        }
    }

    @Test func annotationDraftSurvivesAccidentalClicksAndEditionChanges() async throws {
        try await withReader(.legacy, editions: Edition.allCases) { reader in
            let state = try await reader.web.evaluateJavaScript("""
            (()=>{
              editNote({comment:''},0,{left:40,top:80,bottom:100})
              const field=tools.querySelector('textarea')
              field.value='保留这段批注'
              document.body.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true}))
              document.body.click()
              const tab=document.querySelector('[data-edition="speech"]')
              tab.click()
              const intact=field.isConnected && field.value==='保留这段批注' && episode.current==='note'
              tools.querySelector('button').click()
              tab.click()
              return intact && tools.hidden && episode.current==='speech'
            })()
            """)
            #expect(state as? Bool == true)
        }
    }

    @Test
    func legacyPartRootJumpSavesTheDestinationWithoutScrollEvents() async throws {
        try await withReader(.legacy, editions: Edition.allCases, bindLegacyDocuments: true) { reader in
            try await reader.check(.note)
            let page = reader.coordinator.parent
            let article = page.article
            try #require(reader.workspace.savedSpots[article.id]?.edition == Edition.note.rawValue)
            let defaults = try #require(reader.workspace.journal?.preferences)
            let before = ReadingJournal(page.library.location, defaults: defaults).saved([article]).first?.1
            try #require(before?.part == 0, "旧稿的初始位置可通过文稿绑定读回")
            _ = try await reader.web.evaluateJavaScript("""
                for (const type of ['scroll', 'scrollend']) {
                  window.addEventListener(type, event => event.stopImmediatePropagation(), {capture: true})
                }
                """)

            // 库内链接通过协调器消费 part-N；屏蔽滚动事件以验证跳转主动上报。
            let jump = ReaderJump(target: "part-2")
            reader.workspace.readerJump = jump
            reader.coordinator.pendingJump = jump.target
            reader.coordinator.applyUpdates(to: reader.web)
            try await reader.check(.transcript)
            for _ in 0..<100 {
                if reader.workspace.savedSpots[article.id]?.part == 2 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let saved = try #require(reader.workspace.savedSpots[article.id])
            #expect(saved.part == 2)
            #expect(saved.edition == Edition.transcript.rawValue)
            let journal = ReadingJournal(page.library.location, defaults: defaults)
            #expect(journal.saved([article]).first?.1 == saved)
        }
    }

    @Test
    func closingSummaryStaysInTheFullDraft() async throws {
        try await withReader(.combined, editions: [.speech], bilingual: false,
                             closingSummary: true) { reader in
            try await reader.check(.speech)
            let text = try await reader.bodyText()
            #expect(text.contains("合成整理稿第 1 段。"))
            #expect(text.contains(Self.speechEnd))
            #expect(text.contains(Self.closingNote))
            _ = try await reader.scrollToBottom()
        }
    }

    @Test(arguments: Format.allCases)
    func absentEditionHasNoButton(_ format: Format) async throws {
        try await withReader(format, editions: [.note, .transcript]) { reader in
            try await reader.select(.note)
            try await reader.select(.transcript)
        }
    }

    @Test(arguments: Format.allCases, Edition.allCases)
    func singleEditionHasNoEditionSwitcher(_ format: Format, edition: Edition) async throws {
        try await withReader(format, editions: [edition], bilingual: false) { reader in
            try await reader.check(edition)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_PODCAST_SNAPSHOTS"] == "1"))
    func windowSnapshotsAtEndOfEdition() async throws {
        let output = try Self.temporaryFolder("screenshots")
        print("PodcastNavigationTests PNG: \(output.path)")
        let widths: [CGFloat] = [480, 820, 1160]
        for format in Format.allCases {
            for width in widths {
                for night in [false, true] {
                    try await withReader(format, editions: Edition.allCases, width: width, night: night,
                                         language: "both", showWindow: true) { reader in
                        try await reader.select(.speech)
                        try await checkLanguage("both", in: reader)
                        _ = try await reader.scrollToBottom()
                        try await reader.check(.speech)
                        #expect(reader.window.isVisible)
                        #expect(reader.web.bounds.width == width)
                        let image = try await reader.web.takeSnapshot(configuration: nil)
                        let tiff = try #require(image.tiffRepresentation)
                        let bitmap = try #require(NSBitmapImageRep(data: tiff))
                        try #require(bitmap.pixelsWide >= Int(width))
                        try #require(bitmap.pixelsHigh >= Int(reader.web.bounds.height))
                        let png = try #require(bitmap.representation(using: .png, properties: [:]))
                        let theme = night ? "dark" : "light"
                        let filename = "\(format.rawValue)-\(Int(width))-\(theme)-speech-end.png"
                        try png.write(to: output.appendingPathComponent(filename), options: .withoutOverwriting)
                    }
                }
            }
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: output.path)
        #expect(files.filter { $0.hasSuffix(".png") }.count == 12)
    }

    private func checkLanguage(_ mode: String, in reader: Reader) async throws {
        let actual = try await reader.web.evaluateJavaScript("document.documentElement.dataset.language") as? String
        let text = try await reader.bodyText()
        #expect(actual == mode)
        #expect(text.contains(Self.english) == (mode != "zh"))
        #expect(text.contains(Self.chinese) == (mode != "en"))
        #expect(reader.workspace.readingLanguage == mode)
    }

    private static func temporaryFolder(_ purpose: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("spark-podcast-navigation-\(purpose)-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func withReader(
        _ format: Format, editions: [Edition], width: CGFloat = 820, night: Bool = false,
        language: String = "en", bilingual: Bool = true, showWindow: Bool = false,
        closingSummary: Bool = false, bindLegacyDocuments: Bool = false, raw: String? = nil,
        _ exercise: (Reader) async throws -> Void
    ) async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1",
                     "请使用 SPARK_NO_BROWSER=1 运行")
        let root = try Self.temporaryFolder("fixture")
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkPodcastNavigation.\(UUID())")))
        let sample = Self.fixture(format, editions: editions, bilingual: bilingual, closingSummary: closingSummary)
        let library: LocalLibrary
        if let raw {
            let asset = OfflineCapture.Asset(data: Data(raw.utf8), ext: "vtt", episodeTranscript: true)
            let directory = root.appendingPathComponent("Spark/播客/样本")
            let attachments = directory.appendingPathComponent("attachments")
            try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
            try asset.data.write(to: attachments.appendingPathComponent(asset.name))
            let note = LibraryWriter.document("样本", kind: "播客", source: "样本", body: sample.documents[0].markdown,
                                              transcript: "attachments/" + asset.name)
            try Data(note.utf8).write(to: directory.appendingPathComponent("样本.md"))
            library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        } else if bindLegacyDocuments {
            library = try await Self.scanLegacyFixture(sample, at: root)
        } else {
            library = LocalLibrary(location: try LibraryLocation(root), articles: [sample], skipped: 0)
        }
        let workspace = Workspace(quietDay: true, local: library, defaults: defaults)
        let bound = try #require(workspace.local)
        try #require(bound.articles.count == 1)
        let article = try #require(bound.articles.first)
        if bindLegacyDocuments {
            try #require(article.documents.map(\.tab) == editions.map(\.rawValue))
        }
        workspace.readingLanguage = language
        workspace.open(article)

        _ = NSApplication.shared
        let reader = Reader(workspace: workspace, article: article, library: bound, editions: editions,
                            width: width, night: night, language: language)
        defer {
            RichArticle.dismantleNSView(reader.web, coordinator: reader.coordinator)
            reader.window.close()
        }
        if showWindow {
            reader.window.center()
            reader.window.orderFrontRegardless()
        }
        for _ in 0..<400 {
            if reader.coordinator.loaded || reader.coordinator.lastError != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let loaded = reader.coordinator.loaded
        try #require(loaded, "WebKit 加载失败：\(reader.coordinator.lastError ?? "等待超时")")
        try await exercise(reader)
    }

    private static func scanLegacyFixture(_ article: Article, at root: URL) async throws -> LocalLibrary {
        let folder = root.appendingPathComponent("Spark/播客/合成节目", isDirectory: true)
        let paths = ["note": "notes/20261219_样本.md",
                     "speech": "speech/20261219_样本.md",
                     "transcript": "transcripts/20261219_样本.md"]
        for document in article.documents {
            let path = try #require(paths[document.tab])
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(document.markdown.utf8).write(to: file, options: .withoutOverwriting)
        }
        let entry: [String: Any] = [
            "ok": true,
            "note_relative_path": try #require(paths["note"]),
            "speech_relative_path": try #require(paths["speech"]),
            "relative_path": try #require(paths["transcript"])
        ]
        let manifest: [String: Any] = ["content_type": "series", "entries": ["sample": entry]]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: folder.appendingPathComponent(".manifest.json"), options: .withoutOverwriting)
        return try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
    }

    private static func fixture(
        _ format: Format, editions: [Edition], bilingual: Bool, closingSummary: Bool
    ) -> Article {
        var article = Article(id: format.rawValue, kind: "播客", source: "合成播客",
                              title: "观测日志与数据校对", summary: "", sections: [])
        func markdown(_ edition: Edition) -> String {
            switch edition {
            case .note:
                return "## 单集小结\n\n\(edition.marker)｜本集讨论如何校对观测记录。"
            case .speech:
                let paragraphs = (1...48).map { index in
                    bilingual ? "Synthetic English sample \(index).\n\n> 合成译段第 \(index) 段。"
                              : "合成整理稿第 \(index) 段。"
                }
                let closing = closingSummary ? ["## 小结", Self.closingNote] : []
                return (["## 整理稿", edition.marker, "### 样本比对"]
                        + paragraphs + ["### 复核结尾", Self.speechEnd] + closing).joined(separator: "\n\n")
            case .transcript:
                let paragraphs = (1...36).map { index in
                    index == 24 ? "记录 ==\(Self.quote)==[^sample]，复查之后再归档。"
                                : "合成原文第 \(index) 段，校对数据记录。"
                }
                return (["## 原文", edition.marker] + paragraphs
                        + ["[^sample]: \(Self.comment)"]).joined(separator: "\n\n")
            }
        }
        switch format {
        case .legacy:
            let labels: [Edition: String] = [.note: "小结", .speech: "整理稿", .transcript: "文字记录"]
            article.documents = editions.map { edition in
                .init(path: "播客/样本/\(edition.rawValue)/样本.md", markdown: markdown(edition),
                      label: editions.count > 1 ? labels[edition, default: ""] : "", tab: edition.rawValue)
            }
        case .combined:
            article.documents = [.init(path: "Spark/播客/样本.md",
                                       markdown: editions.map(markdown).joined(separator: "\n\n"))]
        }
        return article
    }

    @MainActor
    private final class Reader {
        let workspace: Workspace
        let editions: [Edition]
        let coordinator: RichArticle.Coordinator
        let web: WKWebView
        let window: NSWindow

        init(workspace: Workspace, article: Article, library: LocalLibrary, editions: [Edition],
             width: CGFloat, night: Bool, language: String) {
            self.workspace = workspace
            self.editions = editions
            let article = RichArticle(workspace: workspace, article: article, library: library, style: .init(),
                                      green: false, night: night, jump: nil, language: language,
                                      pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
            coordinator = article.makeCoordinator()
            web = coordinator.makeView()
            let frame = NSRect(x: 0, y: 0, width: width, height: 640)
            web.frame = frame
            window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
            window.contentView = web
        }

        func bodyText() async throws -> String {
            let text = try await web.evaluateJavaScript("document.querySelector('main').innerText")
            return try #require(text as? String)
        }

        func metrics() async throws -> (y: Double, end: Double) {
            let value = try await web.evaluateJavaScript(
                "[scrollY, document.scrollingElement.scrollHeight - innerHeight]"
            )
            let numbers = try #require(value as? [Double])
            try #require(numbers.count == 2)
            return (numbers[0], numbers[1])
        }

        func scrollToBottom() async throws -> (y: Double, end: Double) {
            _ = try await web.evaluateJavaScript(
                "scrollTo({top:document.scrollingElement.scrollHeight, behavior:'instant'}); scrollY"
            )
            let result = try await metrics()
            try #require(result.end > 640, "合成长稿需要跨越至少一屏的滚动距离")
            try #require(abs(result.end - result.y) <= 2, "已经滚动到正文底部")
            return result
        }

        func select(_ edition: Edition) async throws {
            let clicked = try await web.callAsyncJavaScript("""
                const button = id==='transcript' ? document.querySelector('#legacy-source') : document.querySelector('#episode-nav button[data-edition="' + id + '"]')
                if (!button || button.disabled) return false
                const r = button.getBoundingClientRect()
                if (!button.contains(document.elementFromPoint(r.x + r.width/2, r.y + r.height/2))) return false
                button.click()
                return true
                """, arguments: ["id": edition.rawValue], contentWorld: .page) as? Bool
            try #require(clicked == true, "可点击的分稿按钮：\(edition.rawValue)")
            try await check(edition)
        }

        func check(_ edition: Edition) async throws {
            let result = try await web.evaluateJavaScript("""
                (() => {
                  const navs = document.querySelectorAll('#episode-nav')
                  const buttons = [...document.querySelectorAll('button[data-edition]')]
                  const reachable = button => {
                    const r = button.getBoundingClientRect()
                    return !!button.closest('#episode-nav') && !button.disabled &&
                      r.width > 0 && r.height > 0 && r.left >= 0 && r.right <= innerWidth &&
                      r.top >= 0 && r.bottom <= innerHeight &&
                      button.contains(document.elementFromPoint(r.x + r.width/2, r.y + r.height/2))
                  }
                  return {
                    navs: navs.length,
                    chapterOptions: [...document.querySelectorAll('#episode-nav select option')].map(o => o.title),
                    buttons: buttons.map(b => b.dataset.edition),
                    pressed: buttons.filter(b => b.getAttribute('aria-pressed') === 'true').map(b => b.dataset.edition),
                    reachable: buttons.every(reachable)
                  }
                })()
                """)
            let state = try #require(result as? [String: Any])
            let expected = editions.count > 1 ? editions.filter { $0 != .transcript }.map(\.rawValue).sorted() : []
            let buttons = try #require(state["buttons"] as? [String])
            #expect(buttons.sorted() == expected)
            // A standalone speech fixture has two real chapters but no edition switcher.
            let chapterOnly = editions.count == 1 && edition == .speech
            #expect(state["navs"] as? Int == (expected.isEmpty && !chapterOnly ? 0 : 1))
            if chapterOnly {
                let options = try #require(state["chapterOptions"] as? [String])
                #expect(options.contains("样本比对"))
                #expect(options.contains("复核结尾"))
            }
            #expect(state["pressed"] as? [String] == (expected.contains(edition.rawValue) ? [edition.rawValue] : []))
            #expect(state["reachable"] as? Bool == true)
            let text = try await bodyText()
            for candidate in Edition.allCases {
                #expect(text.contains(candidate.marker) == (candidate == edition),
                        "当前稿 \(edition.rawValue)，核对 \(candidate.rawValue) 的正文隔离")
            }
        }

    }
}
