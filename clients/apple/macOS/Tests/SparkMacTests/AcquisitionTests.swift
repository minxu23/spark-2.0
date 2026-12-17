import AppKit
import PDFKit
import Testing
@testable import SparkMac

@MainActor struct AcquisitionTests {
    private let url=URL(string:"https://example.org/feed")!
    @Test func delayedAndRedirected() async throws {
        _ = NSApplication.shared
        #expect(WebCapture.allows(URL(string:"https://www.example.org/next")!,from:url))
        #expect(!WebCapture.allows(URL(string:"https://example.org:9443/next")!,from:url))
        #expect(!WebCapture.allows(URL(string:"https://different.example/next")!,from:url))
        let page=try await WebCapture().capture(url,fixture:"""
        <title>列表</title><article>载入中</article>
        <script>setTimeout(()=>document.body.innerHTML='<article>第一篇</article><article>第二篇</article>',1900)</script>
        """)
        #expect(page.markdown.contains("第一篇") && page.markdown.contains("第二篇"))
    }

    @Test func partialFeedFailure() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let feed=Subscription(title:"测试节目",kind:"播客",url:url,download:true)
        let read:@Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = {_,_ in
            ["a","b"].map {FeedParser.Entry(title:$0,body:"测试内容",key:$0,enclosure:"https://example.org/"+$0+".wav")}
        }
        do {
            _=try await LocalTasks.update(feed,library:lib,authorized:{false},read:read)
            Issue.record("取消后仍更新")
        } catch is CancellationError {}
        let empty=try await LocalLibrary.scan(loc)
        #expect(empty.files.isEmpty)
        do {
            _=try await LocalTasks.update(feed,library:lib,read:read,fetch:{ url,_,_ in
                if url.lastPathComponent=="a.wav" {throw URLError(.timedOut)}
                return OfflineCapture.Asset(data:Data("RIFF".utf8),ext:"wav")
            })
            Issue.record("未提示首集失败")
        } catch is LibraryWriter.Failure {}
        let loaded=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(loaded.articles.count==2)
        #expect(loaded.articles.filter{!$0.meta.audio.isEmpty}.map(\.title)==["b"])
    }

    @Test func interruptedQueue() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let prefs=try #require(UserDefaults(suiteName:"QueueTest."+UUID().uuidString))
        let jobs=LibraryJobs(loc,defaults:prefs)
        let first=Subscription(title:"技术峰会",kind:"会议",url:url)
        let next=Subscription(title:"信息",kind:"信息",url:url.appendingPathComponent("two"))
        jobs.subscriptions=[first,next]
        let entry=FeedParser.Entry(title:"演讲",body:"内容",key:"one",published:"2025-12-01")
        await jobs.perform([first,next],library:library,media:nil,automatic:false) { source,lib in
            if source.id==next.id { throw URLError(.timedOut) }
            return try LocalTasks.store(source,library:lib,entries:[entry])
        }
        let again=LibraryJobs(loc,defaults:prefs)
        #expect(again.unfinished.map(\.id)==[next.id])
        let pending=Task {
            await again.perform(again.unfinished,library:library,media:nil,automatic:false) { source,lib in
                _ = try LocalTasks.store(source,library:lib,entries:[entry])
                withUnsafeCurrentTask { $0?.cancel() }
                try Task.checkCancellation()
                return 1
            }
        }
        await pending.value
        #expect(again.unfinished.count==1)
        await again.perform(again.unfinished,library:library,media:nil,automatic:false) { source,lib in
            try LocalTasks.store(source,library:lib,entries:[entry])
        }
        #expect(again.unfinished.isEmpty)
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(fresh.articles.count==2)
        #expect(fresh.articles.first{$0.kind=="会议"}?.edition=="技术峰会 · 2025")
        try prefs.set(JSONEncoder().encode(loc),forKey:BackgroundRefresh.key)
        await jobs.perform([first],library:fresh,media:nil,automatic:true){_,_ in 0}
        #expect(jobs.completed==1)
        prefs.set(Data(),forKey:BackgroundRefresh.key)
        await BackgroundRefresh.run(prefs)
        #expect(BackgroundRefresh.target(prefs)==nil)
    }

    @Test func assets() async throws {
        let root=try WorkflowTests().root()
        let loc=try LibraryLocation(root)
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let path="Spark/信息/插图.md"
        let png=try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/SparkMac/海边书房.png"))
        let text=try await OfflineCapture.images(in:"![a](<https://example.org/a>) ![b](<https://example.org/b>)",origin:url,path:path,library:lib) { link,_,_ in
            if link.lastPathComponent=="b" {throw URLError(.notConnectedToInternet)}
            return OfflineCapture.Asset(data:png,ext:"png")
        }
        #expect(!text.contains("https://example.org/a") && text.contains("https://example.org/b"))
        let name=OfflineCapture.Asset(data:png,ext:"png").name
        #expect(try Data(contentsOf:root.appendingPathComponent("Spark/信息/"+name))==png)
        let example="~~~\n![a](<https://example.org/a>)\n~~~"
        let unchanged=try await OfflineCapture.images(in:example,origin:url,path:path,library:lib) {_,_,_ in
            Issue.record("不应下载代码中的链接")
            throw URLError(.badURL)
        }
        #expect(unchanged==example)
        let file=root.appendingPathComponent("video.zh-Hans.vtt")
        #expect(throws:(any Error).self) {try OfflineCapture.readCaptions(in:root)}
        try "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\n你好\n你好\n".write(to:file,atomically:true,encoding:.utf8)
        #expect(try OfflineCapture.readCaptions(in:root)=="你好")
        let rect=CGRect(x:0,y:0,width:600,height:800)
        let doc=NSMutableData()
        var box=rect
        let consumer=try #require(CGDataConsumer(data:doc))
        let context=try #require(CGContext(consumer:consumer,mediaBox:&box,nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:context,flipped:false)
        let abstract="Abstract: Two reading methods were compared in a controlled study.\n1 Introduction"
        (abstract as NSString).draw(in:rect,withAttributes:[.font:NSFont.systemFont(ofSize:14)])
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        let pdf=OfflineCapture.Asset(data:doc as Data,ext:"pdf")
        let content=try OfflineCapture.paper(pdf)
        #expect(content.1.contains("原文摘要") && content.1.contains("第 1 页"))
        try OfflineCapture.store(pdf,at:"Spark/论文/文.md",library:lib)
        #expect(PDFDocument(url:root.appendingPathComponent("Spark/论文/"+pdf.name))?.pageCount==1)
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_ASR_TEST"]=="1"))
    func episode() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let samples=try #require(ProcessInfo.processInfo.environment["SPARK_MEDIA_FIXTURE"])
        let audio=try Data(contentsOf:URL(fileURLWithPath:samples).appendingPathComponent("voice.wav"))
        let feed=Subscription(title:"示例",kind:"播客",url:url,download:true)
        let count=try await LocalTasks.update(feed,library:lib,read:{_,_ in
            [FeedParser.Entry(title:"测试集",body:"收听测试",key:"1",enclosure:"https://example.org/a.wav",duration:"00:30")]
        },fetch:{_,_,_ in OfflineCapture.Asset(data:audio,ext:"wav")})
        #expect(count==1)
        let loaded=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(try await Transcription.scan(loaded)==1)
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let item=try #require(fresh.articles.first{$0.kind=="播客"})
        #expect(item.track(fresh) != nil)
        #expect(item.documents.contains{$0.tab=="transcript"})
        let block=try #require(item.parts.last?.index)
        #expect(EvidenceAnchor(item,block:block)?.locate(in:item)?.part==1)
        let prefs=try #require(UserDefaults(suiteName:"Playback."+UUID().uuidString))
        let player=ShelfAudio()
        player.configure(prefs,key:"position")
        player.active=item.id
        player.seek(1)
        let reopened=ShelfAudio()
        reopened.configure(prefs,key:"position")
        reopened.restore([item])
        #expect(reopened.position==1)
    }
}
