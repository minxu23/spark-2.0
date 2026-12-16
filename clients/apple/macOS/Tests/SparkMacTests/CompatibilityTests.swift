import AppKit
import Foundation
import PDFKit
import SwiftUI
import Testing
import WebKit
import AVFoundation
@testable import SparkMac

@MainActor struct CompatibilityTests {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("SparkReader-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Spark/论文/attachments"), withIntermediateDirectories: true)
        let md = #"""
        ---
        title: 兼容样例
        pdf: Spark/论文/attachments/paper.pdf
        ---
        # 兼容样例

        ==条件 = 结果==[^note-1][^note-2]。还有==**第二处**==。

        ==重复== 和 ==重复==，====不划线====，`==代码==`。

        | 项目 | 说明 |
        | --- | --- |
        | 进度 | 跨次恢复 |

        > 有一句引用

        - [x] 已完成
        - [ ] 未完成

        ```swift
        let x = "==代码=="
        ```

        $x^2 + y^2$ 与 ~~删除~~。

        ![样图](attachments/a%20b.png)

        ![[attachments/paper.pdf|内嵌原稿]]

        ![离线](https://example.invalid/test.png)

        <script>window.unsafe=true</script>

        ## 读后感

        一点心得。

        [^note-1]: 第一条批注。
        [^note-2]: 第二条批注。
        """#
        try md.write(to:root.appendingPathComponent("Spark/论文/文章.md"),atomically:true,encoding:.utf8)
        let image = NSImage(size:NSSize(width:16,height:16))
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x:0,y:0,width:16,height:16).fill()
        image.unlockFocus()
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:]))
        try png.write(to:root.appendingPathComponent("Spark/论文/attachments/a b.png"))
        let pdf = PDFDocument()
        for i in 0...2 { pdf.insert(try #require(PDFPage(image:image)), at:i) }
        try #require(pdf.dataRepresentation()).write(to:root.appendingPathComponent("Spark/论文/attachments/paper.pdf"))
        return root
    }
    @Test func positionsAndHistory() async throws {
        _ = NSApplication.shared
        let root = try fixture()
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let prefs = try #require(UserDefaults(suiteName:"ReadingTest.\(UUID())"))
        let ws = Workspace(local:local,defaults:prefs)
        let article = try #require(local.articles.first)
        ws.libraryScope = "我的笔记"
        #expect(ws.shelfItems.count == 1)
        let extracts = ws.extracts(article)
        #expect(extracts.count == 5)
        #expect(extracts.first?.comment.contains("第二条批注") == true)
        #expect(extracts.filter { $0.text == "重复" }.map(\.occurrence) == [0,1])
        #expect(extracts.last?.text == "一点心得。")
        _ = try ws.importReading(Data(#"{"path":"Spark/论文/文章.md","at":1760000000}"#.utf8))
        #expect(ws.canResume && ws.progress[article.id] == nil)
        let old = Data(#"{"docs":[{"path":"Spark/论文/文章.md","spots":{"doc":2,"pdf":1}},{"path":"../x","spots":{"doc":3}}]}"#.utf8)
        _ = try ws.importReading(old)
        #expect(ws.savedSpots[article.id]?.block == 2)
        #expect(ws.journal?.page("Spark/论文/attachments/paper.pdf") == 1)
        ws.open(article)
        let spot = ReadingSpot(part:0,block:3,offset:0.5,percent:67)
        ws.recordSpot(article,spot)
        ws.toggleFlag(article, star:true)
        ws.toggleFlag(article, star:false)
        _ = try ws.importReading(old)
        let next = Workspace(local:local,defaults:prefs)
        #expect(next.savedSpots[article.id] == spot)
        #expect(next.progress[article.id] == 67)
        #expect(next.later.contains(article.id) && next.stars.contains(article.id))
        let path = try #require(article.documents.first?.path)
        let mark = LocalMark(id:"mine-test",block:1,start:0,quote:"原文",comment:"我的批注",total:1,before:"",after:"")
        try ws.journal?.save(mark,path:path)
        let reopened = Workspace(local:local,defaults:prefs)
        #expect(reopened.journal?.marks(path).first?.comment == "我的批注")
        #expect(reopened.journal?.annotated(path) == true)
        let other = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(fixture())))
        #expect(!Workspace(local:other,defaults:prefs).canResume)
        #expect(throws: (any Error).self) { try ws.importReading(Data("bad".utf8)) }
    }

    @Test func relativeReferences() async throws {
        _ = NSApplication.shared
        let root = try fixture()
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let source = "Spark/论文/文章.md"
        let path = try #require(LibraryAsset.resolve("attachments/a%20b.png",from:source))
        let asset = try #require(local.asset(path))
        let bytes = try await asset.read()
        #expect(NSImage(data:bytes) != nil)
        for href in ["file:///x","/etc/hosts","../../../x","%2e%2e/%2e%2e/../x","../保险箱/x.png","https://example.invalid","../.git/x"] {
            #expect(LibraryAsset.resolve(href,from:source) == nil)
        }
        let file = root.appendingPathComponent(path)
        let other = file.appendingPathExtension("saved")
        try FileManager.default.moveItem(at:file,to:other)
        try FileManager.default.createSymbolicLink(at:file,withDestinationURL:other)
        await #expect(throws: (any Error).self) { try await asset.read() }
    }

    @Test func offlineWebKit() async throws {
        _ = NSApplication.shared
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(fixture())))
        let ws = Workspace(local:local)
        var article = try #require(local.articles.first)
        article.documents.append(.init(path:"Spark/论文/同稿.md", markdown:"==第二部分==[^note-1]\n\n[^note-1]: 另一篇的注释。"))
        ws.open(article)
        var pdf: PDFItem?
        var layout = ReaderPreferences.Layout()
        layout.body = "LXGWWenKai-Regular"
        layout.heading = "SourceHanSansCN-Medium"
        let reader = RichArticle(workspace:ws,article:article,library:local,style:layout,green:false,night:false,jump:nil,
                                 pdf:Binding(get:{ pdf },set:{ pdf = $0 }),external:.constant(nil),failed:.constant(false))
        let coordinator = reader.makeCoordinator()
        let web = coordinator.makeView()
        web.frame = NSRect(x:0,y:0,width:820,height:600)
        let window = NSWindow(contentRect:web.frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { RichArticle.dismantleNSView(web,coordinator:coordinator); window.close() }
        for _ in 0..<300 {
            if coordinator.loaded || coordinator.lastError != nil { break }
            try await Task.sleep(for:.milliseconds(30))
        }
        let message = coordinator.lastError ?? "页面未加载"
        try #require(coordinator.loaded, Comment(rawValue:message))
        let count = try await web.evaluateJavaScript("document.querySelectorAll('mark').length") as? Int
        let fonts = try await web.evaluateJavaScript("Array.from(document.fonts).filter(f=>f.family.startsWith('Spark') && f.status==='loaded').length") as? Int
        #expect(fonts == 2)
        let links = try await web.evaluateJavaScript("document.querySelectorAll('a.attachment').length") as? Int
        #expect(links == 2)
        #expect(count == 5)
        #expect(ws.readerNotes.count == 6)
        #expect(ws.readerNotes.first?.comment.contains("第二条批注") == true)
        #expect(ws.readerNotes.last?.comment.contains("另一篇") == true)
        let image = try Data(contentsOf:local.location.folder.appendingPathComponent("Spark/论文/attachments/a b.png"))
        let pixels = try #require(NSBitmapImageRep(data:image)?.pixelsWide)
        let ok = try await web.evaluateJavaScript("""
            !window.unsafe && ['table','input[type=checkbox]','pre code','del','.katex','blockquote','img'].every(s=>!!document.querySelector(s))
            && document.images.length===1 && document.images[0].naturalWidth===\(pixels)
            """) as? Bool
        #expect(ok == true)
        _ = try await web.evaluateJavaScript("document.querySelector('sup a').click();document.querySelector('.attachment').click();true")
        for _ in 0..<100 {
            if pdf != nil { break }
            try await Task.sleep(for:.milliseconds(25))
        }
        #expect(pdf?.document.pageCount == 3)
        let target = try await web.evaluateJavaScript("document.querySelector('.focused')?.id") as? String
        #expect(target == "p0-user-content-fn-note-1")
        _ = try await web.evaluateJavaScript("document.querySelector('mark').click();true")
        try await Task.sleep(for:.milliseconds(100))
        #expect(ws.route.inspector == .notes)
        _ = try await web.evaluateJavaScript("""
            (()=>{
            const e=document.querySelector('blockquote p')
            const range=document.createRange()
            range.selectNodeContents(e)
            getSelection().removeAllRanges()
            getSelection().addRange(range)
            e.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}))
            const b=document.querySelector('aside button')
            if (!b) return false
            b.click()
            return true
            })()
            """)
        for _ in 0..<80 {
            if ws.readerNotes.count == 7 { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        let saved = try await web.evaluateJavaScript("!!document.querySelector('blockquote mark')") as? Bool
        #expect(saved == true)
        #expect(ws.journal?.marks(article.documents[0].path).first?.quote == "有一句引用")
        let orphan = try await web.evaluateJavaScript("""
          applyMark({id:'test-wrong',block:0,start:0,total:2,quote:'条件',before:'',after:'',comment:'另一处'},0);
          notes.at(-1).label
        """) as? String
        #expect(orphan == "原文已变化 · 待核对")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_MEDIA_FIXTURE"] != nil))
    func media() async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["SPARK_MEDIA_FIXTURE"])
        let root = try fixture()
        for name in ["movie.mp4","audio.m4a"] {
            try FileManager.default.copyItem(at:URL(fileURLWithPath:folder).appendingPathComponent(name),
                                             to:root.appendingPathComponent("Spark/论文/attachments/" + name))
        }
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        for name in ["movie.mp4","audio.m4a"] {
            let asset = try #require(local.asset("Spark/论文/attachments/" + name))
            let media = try LibraryMedia(asset)
            let item = try #require(media.player.currentItem)
            media.player.isMuted = true
            for _ in 0..<180 {
                if item.status != .unknown { break }
                try await Task.sleep(for:.milliseconds(25))
            }
            try #require(item.status == .readyToPlay)
            media.player.play()
            for _ in 0..<100 {
                if item.currentTime().seconds > 0.1 { break }
                try await Task.sleep(for:.milliseconds(25))
            }
            #expect(item.currentTime().seconds > 0.1)
            media.player.pause()
        }
    }

    @Test func phoneBlockThenMacResume() async throws {
        _ = NSApplication.shared
        let root = try fixture()
        let paragraphs = (0..<56).map { "样例位置第\($0)段" }.joined(separator:"\n\n")
        let source = "# 阅读位置\n\n- 来源：样例\n- 日期：12月\n\n## 正文\n\n" + paragraphs
        try source.write(to:root.appendingPathComponent("Spark/论文/位置.md"),atomically:true,encoding:.utf8)
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let article = try #require(local.articles.first { $0.title == "阅读位置" })
        let prefs = try #require(UserDefaults(suiteName:"SpotTest.\(UUID())"))
        for expected in [12,29] {
            let ws = Workspace(local:local,defaults:prefs)
            if expected == 12 {
                _ = try ws.importReading(Data(#"{"docs":[{"path":"Spark/论文/位置.md","spots":{"doc":12}}]}"#.utf8))
            }
            ws.open(article)
            let reader = RichArticle(workspace:ws,article:article,library:local,style:.init(),green:false,night:false,jump:nil,
                                     pdf:.constant(nil),external:.constant(nil),failed:.constant(false))
            let c = reader.makeCoordinator()
            let web = c.makeView()
            web.frame = NSRect(x:0,y:0,width:820,height:580)
            let window = NSWindow(contentRect:web.frame,styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            window.contentView = web
            defer { RichArticle.dismantleNSView(web,coordinator:c); window.close() }
            for _ in 0..<200 {
                if c.loaded { break }
                try await Task.sleep(for:.milliseconds(25))
            }
            try #require(c.loaded)
            let top = try await web.evaluateJavaScript("""
              [...document.querySelectorAll('article > p')].find(e=>e.getBoundingClientRect().bottom>0)?.textContent
              """) as? String
            #expect(top == "样例位置第\(expected)段")
            if expected == 12 {
                _ = try await web.evaluateJavaScript("document.querySelectorAll('article > p')[29].scrollIntoView();true")
                for _ in 0..<80 {
                    if (ws.progress[article.id] ?? 0) > 45 { break }
                    try await Task.sleep(for:.milliseconds(25))
                }
                #expect((ws.progress[article.id] ?? 0) > 45)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_LEGACY_FIXTURE"] != nil))
    func legacyWebKit() async throws {
        _ = NSApplication.shared
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_LEGACY_FIXTURE"])
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(URL(fileURLWithPath:path))))
        let ws = Workspace(local:local)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:916,height:760),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var images = 0, marks = 0, comments = 0, reflections = 0
        for article in local.articles {
            if article.title.contains("延长开放时间"), let cited = article.excerpts.first {
                ws.cite(article,cited)
            } else { ws.open(article) }
            let reader = RichArticle(workspace:ws,article:article,library:local,style:.init(),green:false,night:false,jump:nil,
                                     pdf:.constant(nil),external:.constant(nil),failed:.constant(false))
            let c = reader.makeCoordinator()
            let web = c.makeView()
            web.frame = NSRect(x:0,y:0,width:916,height:760)
            window.contentView = web
            defer { RichArticle.dismantleNSView(web,coordinator:c); ws.back() }
            for _ in 0..<200 {
                if c.loaded || c.lastError != nil { break }
                try await Task.sleep(for:.milliseconds(30))
            }
            let hint = c.lastError ?? "未完成排版"
            try #require(c.loaded,Comment(rawValue:hint))
            #expect(ws.readerNotes.count == article.excerpts.count)
            let counts = try await web.evaluateJavaScript("""
              [document.querySelectorAll('article').length,document.querySelectorAll('mark').length,
               Array.from(document.images).filter(e=>e.naturalWidth>0).length,
               document.querySelectorAll('.message').length,document.documentElement.scrollWidth-innerWidth]
              """) as? [Int]
            let n = try #require(counts)
            #expect(n[0] == article.documents.count)
            // 旧版样例刻意只带温度计文章的第一幅图，第二幅仅有来源记录。
            #expect(n[3] == (article.title.contains("Window Thermometer") ? 1 : 0))
            #expect(n[4] <= 1)
            marks += n[1]
            images += n[2]
            comments += ws.readerNotes.filter { $0.label == "批注" }.count
            reflections += ws.readerNotes.filter { $0.label == "读后感" }.count
            if article.title.contains("延长开放时间") {
                #expect(n[1] == 3)
                let focused = try await web.evaluateJavaScript("document.querySelector('.focused')?.id") as? String
                #expect(focused == "note-0")
                #expect(ws.readerNotes.filter { !$0.comment.isEmpty }.count == 2)
                _ = try await web.evaluateJavaScript("jump('note-1');true")
                try await Task.sleep(for:.milliseconds(220))
                #expect((ws.progress[article.id] ?? 0) > 0)
                if let dir = ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
                    let image = try await web.takeSnapshot(configuration:nil)
                    let tiff = try #require(image.tiffRepresentation)
                    let data = try #require(NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:]))
                    try data.write(to:URL(fileURLWithPath:dir).appendingPathComponent("旧版论文划线.png"))
                }
            }
        }
        print("旧版 WebKit 验收", local.articles.count, "篇", images, "图片", marks, "划线", comments, "批注", reflections, "读后感")
        #expect(local.articles.count == 31)
        #expect(images == 4)
        #expect(marks == 9)
        #expect(comments == 5)
        #expect(reflections == 1)
    }
}
