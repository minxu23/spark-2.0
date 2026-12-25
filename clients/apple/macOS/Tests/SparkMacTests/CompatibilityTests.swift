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
        let prefs = try #require(UserDefaults(suiteName:testSuite("ReadingTest.\(UUID())")))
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
        let prefs = try #require(UserDefaults(suiteName:testSuite("OfflineReaderTest.\(UUID())")))
        let ws = Workspace(local:local,defaults:prefs)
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
        let footnote: (id: String?, visible: Bool?) = try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript("""
                const start = scrollY
                document.querySelector('#part-0 a[data-footnote-ref]').click()
                // The click sets focus synchronously, and its outline expires independently of scrolling.
                const target = document.querySelector('.focused')
                if (!target) return {id:'', visible:false}
                const id = target.id
                const reached = () => {
                    const rect = target.getBoundingClientRect()
                    return scrollY > start && rect.top >= 0 && rect.bottom <= innerHeight
                }
                const visible = reached() || await new Promise(resolve => {
                    const finish = value => {
                        clearTimeout(deadline)
                        window.removeEventListener('scroll', onScroll)
                        resolve(value)
                    }
                    const onScroll = () => { if (reached()) finish(true) }
                    const deadline = setTimeout(() => finish(false), 5000)
                    window.addEventListener('scroll', onScroll)
                })
                return {id, visible}
                """, arguments:[:],in:nil,in:.page) { result in
                continuation.resume(with:result.map { value in
                    let state = value as? [String:Any]
                    return (id: state?["id"] as? String, visible: state?["visible"] as? Bool)
                })
            }
        }
        #expect(footnote.id == "p0-user-content-fn-note-1")
        #expect(footnote.visible == true)
        _ = try await web.evaluateJavaScript("document.querySelector('.attachment').click();true")
        for _ in 0..<100 {
            if pdf != nil { break }
            try await Task.sleep(for:.milliseconds(25))
        }
        #expect(pdf?.document.pageCount == 3)
        _ = try await web.evaluateJavaScript("document.querySelector('mark').click();true")
        try await Task.sleep(for:.milliseconds(100))
        let marked = try await web.evaluateJavaScript(
            "document.querySelector('.reader-note.current')?.dataset.note === document.querySelector('mark').id")
        #expect(marked as? Bool == true)
        #expect(ws.route.inspector == nil)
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
        enum PlaybackEvent: Equatable, Sendable {
            case ready, failed, progressed
        }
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
            let (events, continuation) = AsyncStream.makeStream(of: PlaybackEvent.self)
            let status = item.observe(\.status, options:[.initial]) { @Sendable observedItem, _ in
                switch observedItem.status {
                case .readyToPlay: continuation.yield(.ready)
                case .failed: continuation.yield(.failed)
                default: break
                }
            }
            media.player.isMuted = true
            let timeObserver = media.player.addPeriodicTimeObserver(
                forInterval:CMTime(value:1,timescale:30), queue:.main
            ) { time in
                if time.isNumeric && time.seconds > 0.1 { continuation.yield(.progressed) }
            }
            let deadline = Task {
                try await Task.sleep(for:.seconds(15))
                continuation.finish()
            }
            defer {
                deadline.cancel()
                continuation.finish()
                status.invalidate()
                media.player.removeTimeObserver(timeObserver)
                media.player.pause()
            }
            var iterator = events.makeAsyncIterator()
            let readiness = await iterator.next()
            try #require(readiness == .ready, "\(name) 未就绪（\(String(describing:readiness))）")
            media.player.play()
            let progress = await iterator.next()
            #expect(progress == .progressed, "\(name) 播放未超过 0.1 秒（\(String(describing:progress))）")
        }
    }

    @Test func bilingualReader() async throws {
        _ = NSApplication.shared
        let root = try fixture()
        let paragraphs = (0..<48).map { "English paragraph \($0)\n\n> 中文段落 ==位置\($0)==" }.joined(separator:"\n\n")
        let source = "# 阅读位置\n\n- 来源：样例\n- 日期：12月\n\n## 正文\n\n" + paragraphs
        try source.write(to:root.appendingPathComponent("Spark/论文/位置.md"),atomically:true,encoding:.utf8)
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let article = try #require(local.articles.first { $0.title == "阅读位置" })
        let prefs = try #require(UserDefaults(suiteName:testSuite("SpotTest.\(UUID())")))
        do {
            let ws = Workspace(local:local,defaults:prefs)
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
            #expect(ws.bilingualArticleID == article.id)
            let result = try await web.evaluateJavaScript("""
            (()=>{
              const english=document.querySelectorAll('.original-en'), chinese=document.querySelectorAll('.translated-zh')
              const shown=e=>!!e.getClientRects().length
              if(english.length!==48 || shown(english[12]) || !shown(chinese[12])) return 'initial'
              chinese[12].scrollIntoView()
              const original=spot()
              setLanguage('en')
              if(!shown(english[12]) || shown(chinese[12]) || Math.abs(english[12].getBoundingClientRect().top)>3) return 'english'
              setLanguage('both')
              if(!shown(english[12]) || !shown(chinese[12])) return 'both'
              setLanguage('zh')
              restore(original)
              if(spot().block!==original.block) return 'position'
              setLanguage('en')
              jump(chinese[12].querySelector('mark').id)
              if(!shown(chinese[12])) return 'hidden note'
              const root=document.createElement('article')
              root.innerHTML='<p>普通中文引言</p><blockquote>中文引用</blockquote>'
              if(translations(root).length) return 'quote'
              root.innerHTML='<h2>正文</h2><p>One sentence.</p><blockquote>一句话。</blockquote>'
              if(translations(root).length!==1) return 'short'
              root.innerHTML='<p>Standalone</p><blockquote>引用</blockquote>'
              if(translations(root).length) return 'isolated'
              root.innerHTML='<p>A</p><blockquote>甲</blockquote><p>B</p><blockquote>乙</blockquote><p>Extra</p>'
              if(translations(root).length!==2 || root.lastChild.lang) return 'partial'
              return 'ok'
            })()
            """) as? String
            #expect(result == "ok")
            if let path = ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
                let folder = URL(fileURLWithPath:path)
                for mode in ["zh","en","both"] {
                    _ = try await web.evaluateJavaScript("scrollTo(0,0); setLanguage('\(mode)'); scrollTo(0,0);true")
                    let image = try await web.takeSnapshot(configuration:nil)
                    let data = try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data:$0) }?.representation(using:.png,properties:[:]))
                    try data.write(to:folder.appendingPathComponent("阅读-"+mode+".png"))
                }
                try await ShelfTests().capture(WorkspaceView(workspace:ws).environment(ReaderPreferences(defaults:nil)),CGSize(width:1024,height:760),folder,"阅读语言")
                try await ShelfTests().capture(WorkspaceView(workspace:ws).environment(ReaderPreferences(defaults:nil)),CGSize(width:1440,height:900),folder,"宽屏阅读语言")
                try await ShelfTests().capture(WorkspaceView(workspace:ws).environment(ReaderPreferences(defaults:nil)),CGSize(width:1024,height:760),folder,"深色阅读语言",dark:true)
            }
            ws.readingLanguage = "en"
            #expect(Workspace(local:local,defaults:prefs).readingLanguage == "en")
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
        let prefs = try #require(UserDefaults(suiteName:testSuite("SpotTest.\(UUID())")))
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

    // Only opt in with a private, disposable copy containing the six selected bilingual works.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_LANGUAGE_COPY"] != nil))
    func copiedBilingualWorks() async throws {
        _ = NSApplication.shared
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_LANGUAGE_COPY"])
        let root = URL(fileURLWithPath:path).resolvingSymlinksInPath()
        try #require(root.lastPathComponent.hasPrefix("spark2-language-") && root.deletingLastPathComponent().path == URL(fileURLWithPath:"/private/tmp").resolvingSymlinksInPath().path)
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let articles = local.articles.sorted { $0.id < $1.id }
        #expect(articles.count==6)
        for kind in ["播客","会议","信息"] {
            #expect(articles.filter { $0.kind == kind }.count >= 2)
        }
        for (index, article) in articles.enumerated() {
          let prefs = try #require(UserDefaults(suiteName:testSuite("ReaderQA.\(UUID())")))
          var saved: ReadingSpot?
          let modes = ["zh","both","zh","en"]
          for pass in modes.indices {
            let ws = Workspace(local:local,defaults:prefs)
            if pass > 0 {
                #expect(ws.savedSpots[article.id] == saved)
                #expect(ws.readingLanguage == modes[pass])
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
            // 旧播客首次打开的是小结。通过实际入口进入双语整理稿，后续打开必须自行恢复。
            if pass == 0 && article.kind == "播客" {
                let draft = try await web.evaluateJavaScript("""
                  (() => {
                    document.querySelector('[data-edition="speech"]')?.click()
                    return episode.current
                  })()
                  """) as? String
                try #require(draft == "speech")
            }
            try #require(ws.bilingualArticleID == article.id)
            if pass == 0 {
                let output: [Int] = try await withCheckedThrowingContinuation { continuation in
                web.callAsyncJavaScript("""
                const p=parts.find(p=>p.pairs.length>0)
                const pairs=p.pairs.filter(([a,b])=>a.matches('p') && b.querySelector('p') && a.textContent.length>60 && b.textContent.length>30)
                const [en,zh]=pairs[Math.floor(pairs.length/2)]
                const counts=[p.pairs.length,p.root.querySelectorAll(':scope > blockquote:not(.translated-zh)').length]
                const wait=ms=>new Promise(r=>setTimeout(r,ms))
                async function annotate(el,comment) {
                  const w=document.createTreeWalker(el,NodeFilter.SHOW_TEXT)
                  let n
                  while((n=w.nextNode()) && (n.length<16 || n.parentElement.closest('code,.katex,mark,button,a,sup'))) {}
                  if (!n) throw Error('no selectable range')
                  const r=document.createRange()
                  r.setStart(n,1); r.setEnd(n,13)
                  const sel=getSelection()
                  sel.removeAllRanges();sel.addRange(r)
                  el.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}))
                  const b=[...tools.querySelectorAll('button')].find(button=>button.textContent===(comment?'写批注':'划线'))
                  if (!b) throw Error('missing controls')
                  b.click()
                  if(comment) {
                    tools.querySelector('textarea').value='QA-comment'
                    tools.querySelectorAll('button')[1].click()
                  }
                  for(let i=0;i<80 && tools.dataset.saving;i++) await wait(20)
                  if(!el.querySelector('mark[id^="mine-"]')) throw Error('mark missing')
                }
                zh.scrollIntoView()
                await annotate(zh,true)
                const percentages=[]
                for(const mode of ['zh','en','both','en','zh','both']){
                  setLanguage(mode)
                  await wait(45)
                  const line=document.getElementById('episode-nav')?.getBoundingClientRect().bottom ?? 0
                  const top=(mode==='zh'?zh:en).getBoundingClientRect().top-line
                  if(mode!=='both' && Math.abs(top)>5) throw Error('lost position '+mode+' '+top)
                  if(!!zh.getClientRects().length!==(mode!=='en') || !!en.getClientRects().length!==(mode!=='zh')) throw Error('wrong language')
                  if(mode==='en' && !en.querySelector('mark[id^="mine-"]')) await annotate(en,false)
                  percentages.push(spot().percent)
                }
                setLanguage('en')
                jump(zh.querySelector('mark[id^="mine-"]').id)
                if (!zh.getClientRects().length) throw Error('jump failed')
                en.scrollIntoView()
                await wait(380)
                return [...counts,...percentages]
                """, arguments:[:],in:nil,in:.page) { result in
                    continuation.resume(with: result.map { $0 as? [Int] ?? [] })
                }
                }
                print("QA",index,article.kind,output)
                #expect(output.count==8)
                #expect(output.dropFirst().first == 0)
                #expect(Set(output.dropFirst(2)).count==1)
                // Wait for the actual scroll event to cross the WebKit bridge under load.
                let expectedBlock=try #require(try await web.evaluateJavaScript("spot().block") as? Int)
                for _ in 0..<80 {
                    if ws.savedSpots[article.id]?.block==expectedBlock {break}
                    try await Task.sleep(for:.milliseconds(25))
                }
                saved=ws.savedSpots[article.id]
                #expect(saved?.block==expectedBlock)
                #expect((saved?.block ?? -1)>0)
                #expect(ws.readingLanguage=="both")
            } else {
                let state = try await web.evaluateJavaScript("""
                [spot().block,spot().part,document.querySelectorAll('.translated-zh mark[title="QA-comment"]').length,
                 document.querySelectorAll('.original-en mark[id^="mine-"]').length]
                """) as? [Int]
                #expect(state == [saved?.block ?? -1,saved?.part ?? -1,1,1])
                #expect(ws.readerNotes.contains{$0.comment=="QA-comment"})
                let visible = try await web.evaluateJavaScript("""
                  [document.documentElement.dataset.language,
                  ...['.translated-zh','.original-en'].map(selector=>
                    document.querySelector(selector+' mark[id^="mine-"]').getClientRects().length?'shown':'hidden')]
                  """) as? [String]
                #expect(visible == [modes[pass],pass==3 ? "hidden":"shown",pass==2 ? "hidden":"shown"])
                let offset = try await web.evaluateJavaScript("spot().offset") as? Double
                #expect(abs((offset ?? -1)-(saved?.offset ?? 0))<0.05)
                if pass<3 {
                    let mode = modes[pass+1]
                    ws.readingLanguage=mode
                    _ = try await web.evaluateJavaScript("""
                      setLanguage('\(mode)');
                      (()=>{
                        const el=document.querySelector('\(mode == "zh" ? ".translated-zh" : ".original-en") mark[id^="mine-"]').closest('article > *')
                        el.scrollIntoView()
                        scrollBy(0,el.getBoundingClientRect().height*0.35)
                        return true
                      })()
                      """)
                    try await Task.sleep(for:.milliseconds(380))
                    saved=ws.savedSpots[article.id]
                    #expect(abs((saved?.offset ?? 0)-0.35)<0.05)
                }

            }
          }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INHERIT_COPY"] != nil))
    func inheritedReader() async throws {
        _ = NSApplication.shared
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_INHERIT_COPY"])
        let root = URL(fileURLWithPath:path).resolvingSymlinksInPath()
        try #require(root.lastPathComponent.hasPrefix("spark2-inherit-") && root.deletingLastPathComponent().path == URL(fileURLWithPath:"/private/tmp").resolvingSymlinksInPath().path)
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root.appendingPathComponent("library"))))
        let prefs = try #require(UserDefaults(suiteName:testSuite("ImportQA.\(UUID())")))
        let model=Workspace(local:local,defaults:prefs)
        _ = try model.importReading(Data(contentsOf:root.appendingPathComponent("events.jsonl")))
        print("INHERIT logs",model.recentlyRead.count)
        #expect(model.recentlyRead.count>=5)
        model.libraryScope="播客"
        let folder=root.appendingPathComponent(ProcessInfo.processInfo.environment["SPARK_CAPTURE"] ?? "windows")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for width in [1260,1024,1440] {
            try await ShelfTests().capture(WorkspaceView(workspace:model).environment(ReaderPreferences(defaults:nil)),CGSize(width:width,height:width==1440 ? 900:820),folder,"播客\(width)")
        }
        var works=0, highlights=0, comments=0
        for article in local.articles where article.documents.contains(where:{$0.markdown.contains("==[^")}) {
            works+=1
            let ws = Workspace(local:local, defaults:prefs)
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
            let rule = try NSRegularExpression(pattern:#"(?<!=)==([^=\n](?:=?[^=\n])*)==(?!=)"#)
            let expected = article.documents.reduce(0) { $0+rule.numberOfMatches(in:$1.markdown,range:NSRange(location:0,length:$1.markdown.utf16.count)) }
            let count = article.documents.reduce(0) { $0+$1.markdown.matches(of:/==\[\^/).count }
            let marks=ws.readerNotes.filter{$0.label=="批注" || $0.label=="划线"}
            let annotated=marks.filter{!$0.comment.isEmpty}
            print("INHERIT",article.kind,expected,marks.count,count,annotated.count,ws.bilingualArticleID != nil,ws.recentlyRead.contains(article.id))
            highlights+=marks.count
            comments+=annotated.count
            #expect(marks.count==expected)
            #expect(annotated.count==count)
            for mode in ["zh","en","both"] {
                let result=try await web.evaluateJavaScript("""
                (()=>{
                  setLanguage('\(mode)')
                  for(const note of notes.filter(n=>n.label==='批注'||n.label==='划线')){
                    const el=document.getElementById(note.id)
                    jump(note.id)
                    const r=el.getBoundingClientRect()
                    if(!el.getClientRects().length||r.bottom<0||r.top>innerHeight||el.textContent!==note.quote)return false
                    setLanguage('\(mode)')
                  }
                  return true
                })()
                """) as? Bool
                #expect(result==true)
            }
        }
        print("INHERIT total",works,highlights,comments)
        #expect(works>=3)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INHERIT_COPY"] != nil))
    func inheritedReaderBlocks() async throws {
        _ = NSApplication.shared
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_INHERIT_COPY"])
        let root = URL(fileURLWithPath:path).resolvingSymlinksInPath()
        try #require(root.lastPathComponent.hasPrefix("spark2-inherit-") && root.deletingLastPathComponent().path == URL(fileURLWithPath:"/private/tmp").resolvingSymlinksInPath().path)
        let local = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root.appendingPathComponent("library"))))
        let data=try Data(contentsOf:root.appendingPathComponent("derived.json"))
        let rows=try #require((JSONSerialization.jsonObject(with:data) as? [String:Any])?["docs"] as? [[String:Any]])
        for (idx,row) in rows.enumerated() {
            let prefs=try #require(UserDefaults(suiteName:testSuite("ReaderBlocks.\(UUID())")))
            let ws=Workspace(local:local,defaults:prefs)
            let name=try #require(row["path"] as? String)
            let article=try #require(local.articles.first{$0.documents.contains{$0.path==name}})
            let expected=try #require(row["expected"] as? String)
            try #require(expected.wholeMatch(of:/[\p{Han}a-zA-Z ]+/) != nil)
            ws.readingLanguage="both"
            _ = try ws.importReading(JSONSerialization.data(withJSONObject:["docs":[row]]))
            let saved=try #require(ws.savedSpots[article.id] as ReadingSpot?)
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
            let check = try await web.evaluateJavaScript("""
            (()=>{
              const p=parts[\(saved.part)],match=p.blocks.find(n=>n.textContent.includes('\(expected)'))
              if(!match)return [-999]
              const offsets=[]
              for(const mode of ['both','zh','en','both']){
                setLanguage(mode)
                const el=counterparts.get(match.closest('.translation-hidden')) || match
                const line=document.getElementById('episode-nav')?.getBoundingClientRect().bottom ?? 0
                if(!el.getClientRects().length) throw Error('hidden inherited anchor')
                offsets.push(Math.round(el.getBoundingClientRect().top-line))
              }
              return offsets
            })()
            """) as? [Int]
            print("INHERIT blocks",idx,saved.tab ?? "-",saved.block,check ?? [])
            #expect(check?.count==4 && check?.allSatisfy{abs($0)<=5}==true)
        }
    }
}
