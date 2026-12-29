import AppKit
import PDFKit
import Testing
@testable import SparkMac

@MainActor struct AcquisitionTests {
    private let url=URL(string:"https://example.org/feed")!
    @Test(arguments: [
        ("<script type='application/ld+json'>{\"@graph\":[{\"@type\":\"WebSite\",\"name\":\"站\"},{\"@type\":[\"NewsArticle\"],\"datePublished\":\"2026-12-01T08:30:00+08:00\",\"author\":[{\"name\":\"林一\"},{\"name\":\"周文\"}]}]}</script><meta name='author' content='网站'>", "林一、周文", "2026-12-01T08:30:00+08:00"),
        ("<meta name='author' content=' Lin  Yi '><meta property='article:published_time' content='2026-12-01'>", "Lin Yi", "2026-12-01"),
        ("<script type='application/ld+json'>{broken</script><meta property='article:author' content='林一'>", "林一", ""),
        ("<script type='application/ld+json'>{\"@type\":\"Article\",\"datePublished\":{\"toString\":null,\"valueOf\":null},\"author\":{\"name\":{\"toString\":null,\"valueOf\":null}}}</script><meta name='author' content='林一'>", "林一", ""),
        ("", "", "")])
    @MainActor func aPageTellsItsAuthorAndDate(_ head:String,_ author:String,_ published:String) async throws {
        let text = String(repeating:"这是一段足够长的合成正文，用来检查网页自己写明的作者和日期。",count:12)
        let page = try await WebCapture().capture(try #require(URL(string:"https://example.org/story")),requiresBody:true,
            fixture:"<html><head><title>合成网页</title>\(head)</head><body><article><h1>合成网页</h1><p>\(text)</p><p>\(text)</p></article></body></html>")
        #expect(page.author == author && page.published == published && page.markdown.contains("合成正文"))
    }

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
        let prefs=try #require(UserDefaults(suiteName:testSuite("QueueTest."+UUID().uuidString)))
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
        #expect(jobs.completed==0)
        jobs.subscriptions[0].automatic=true
        let enabled=jobs.subscriptions[0]
        await jobs.perform([enabled],library:fresh,media:nil,automatic:true,scheduledAt:Date().addingTimeInterval(7200)){_,_ in 0}
        #expect(jobs.completed==1)
        prefs.set(Data(),forKey:BackgroundRefresh.key)
        await BackgroundRefresh.run(prefs)
        #expect(BackgroundRefresh.target(prefs)==nil)
    }

    @Test func shortAudioWriteDoesNotBlockLaterEpisodesAndCanResume() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let feed=Subscription(title:"合成节目",kind:"播客",url:url,download:true)
        let entries=["a","b","c"].map {
            FeedParser.Entry(title:$0,key:$0,enclosure:"https://example.org/"+$0+".wav")
        }
        let read:@Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = {_,_ in entries}
        var rows=[FeedResult]()
        await #expect(throws:LibraryWriter.Failure.self) {
            try await LocalTasks.update(feed,library:library,record:{rows=$0},read:read,writeAudio:{file,data in
                try file.write(contentsOf:data.first==98 ? Data(data.prefix(1)):data)
            },fetch:{url,_,_ in .init(data:Data(url.lastPathComponent.utf8),ext:"wav")})
        }
        let reopened=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(reopened.articles.count==3)
        #expect(Set(reopened.articles.filter{!$0.meta.audio.isEmpty}.map(\.title))==["a","c"])
        #expect(rows.filter{$0.error != nil}.map(\.title)==["b"])
        let added=try await LocalTasks.update(feed,library:reopened,read:read,fetch:{url,_,_ in
            #expect(url.lastPathComponent=="b.wav")
            return .init(data:Data(url.lastPathComponent.utf8),ext:"wav")
        })
        #expect(added==0)
        let finished=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(finished.articles.count==3 && finished.articles.allSatisfy{!$0.meta.audio.isEmpty})
    }

    @Test func websiteRefreshSavesReadableArticlesAndRetriesOnlyTheFailure() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let defaults=try #require(UserDefaults(suiteName:testSuite("ArticleBatch."+UUID().uuidString)))
        let feed=Subscription(title:"合成栏目",kind:"信息",url:URL(string:"https://example.invalid/news")!,format:"article")
        let read:@Sendable (Bool,Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = { recovered,feed,library in
            try await FeedSource.articles(feed,library:library) { link,requiresBody in
                if link==feed.url {
                    #expect(!requiresBody)
                    let markdown="""
                    [甲](<https://example.invalid/news/a>)
                    [乙](<https://example.invalid/news/b>)
                    [丙](<https://example.invalid/news/c>)
                    ![配图](<https://example.invalid/news/cover.png>)
                    """
                    return .init(title:"栏目",markdown:markdown,url:link)
                }
                #expect(requiresBody)
                #expect(link.pathExtension.isEmpty)
                if recovered { #expect(link.lastPathComponent=="b") }
                let title=link.lastPathComponent
                if !recovered && title=="b" {throw LibraryWriter.Failure("网页要求登录")}
                return .init(title:title,markdown:"这是一篇合成文章的完整正文。",url:link)
            }
        }
        let jobs=LibraryJobs(loc,defaults:defaults)
        jobs.mergeFeeds([feed])
        await jobs.perform([feed],library:blank,media:nil,automatic:false,read:{try await read(false,$0,$1)})
        let reopened=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(Set(reopened.articles.map(\.title))==["a","c"])
        let resumed=LibraryJobs(loc,defaults:defaults)
        #expect(resumed.unfinished.map(\.id)==[feed.id])
        #expect(resumed.subscriptions.first?.result?.contains("1 篇网页正文读取失败")==true)
        await resumed.perform(resumed.unfinished,library:reopened,media:nil,automatic:false,read:{try await read(true,$0,$1)})
        #expect(resumed.unfinished.isEmpty)
        let finished=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(finished.articles.count==3 && Set(finished.articles.map(\.title))==["a","b","c"])
    }

    @Test func assets() async throws {
        let root=try WorkflowTests().root()
        let loc=try LibraryLocation(root)
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let path="Spark/信息/插图.md"
        let png=try Data(contentsOf:URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/SparkMac/海边书房.png"))
        let text=try await OfflineCapture.images(in:"![a](<https://example.org/a>) ![b](<https://example.org/b>)",origin:url,path:path,library:lib, fetch: { link,_,_ in
            if link.lastPathComponent=="b" {throw URLError(.notConnectedToInternet)}
            return OfflineCapture.Asset(data:png,ext:"png")
        })
        #expect(!text.text.contains("https://example.org/a") && text.text.contains("https://example.org/b") && text.missing == 1)
        let name=OfflineCapture.Asset(data:png,ext:"png").name
        #expect(try Data(contentsOf:root.appendingPathComponent("Spark/信息/"+name))==png)
        let example="~~~\n![a](<https://example.org/a>)\n~~~"
        let unchanged=try await OfflineCapture.images(in:example,origin:url,path:path,library:lib, fetch: {_,_,_ in
            Issue.record("不应下载代码中的链接")
            throw URLError(.badURL)
        })
        #expect(unchanged.text == example && unchanged.notice == nil)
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
        let note = "Spark/论文/文.md"
        let link = try OfflineCapture.storeAttachment(pdf, title:"研究 / [样稿] #1", at:note, library:lib)
        #expect(link == "attachments/研究 样稿 1-" + pdf.name.prefix(12) + ".pdf")
        let pdfPath = try #require(LibraryAsset.resolve(link, from:note))
        let pdfFile = root.appendingPathComponent(pdfPath)
        #expect(try Data(contentsOf:pdfFile) == pdf.data)
        #expect(PDFDocument(url:pdfFile)?.pageCount == 1)
        let draft = LibraryWriter.document("研究样稿", kind:"论文", source:"本机", body:"合成论文")
        try LibraryWriter.write(loc, path:note, text:"---\npdf: \(link)\n" + draft.dropFirst(4))
        let loaded = try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(loaded.records[note]?.article.documents.first?.pdf == link)
        #expect(loaded.asset(pdfPath)?.mime == "application/pdf")
    }

    @Test func namedVideoChecksEveryByteAndReusesIdenticalFiles() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let note = "Spark/剪藏/独立视频.md"
        let title = "独立视频"
        var bytes = Data(repeating: 65, count: 1_048_577)
        let asset = OfflineCapture.Asset(data:bytes, ext:"mp4")
        bytes[bytes.count - 1] = 66
        let different = OfflineCapture.Asset(data:bytes, ext:"mp4")
        let expected = "attachments/独立视频-" + asset.name.prefix(12) + ".mp4"
        let folder = root.appendingPathComponent("Spark/剪藏/attachments")
        let file = root.appendingPathComponent("Spark/剪藏/" + expected)

        #expect(throws: LibraryIssue.changed) {
            _ = try OfflineCapture.storeAttachment(asset, title:title, at:note, library:library) { handle, _ in
                try handle.write(contentsOf:different.data)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty)
        let link = try OfflineCapture.storeAttachment(asset, title:title, at:note, library:library)
        #expect(link == expected)
        let repeated = try OfflineCapture.storeAttachment(asset, title:title, at:note, library:library) { _, _ in
            Issue.record("相同附件不应重新写入")
        }
        #expect(repeated == link)
        let other = try OfflineCapture.storeAttachment(different, title:title, at:note, library:library)
        #expect(other != link)

        try different.data.write(to:file)
        #expect(throws: LibraryIssue.changed) {
            _ = try OfflineCapture.storeAttachment(asset, title:title, at:note, library:library)
        }
        #expect(try Data(contentsOf:file) == different.data)
    }

    @Test func attachmentTitleKeepsSafeRelativePathAndBoundedUnicodeName() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let note = "Spark/独立视频.md"
        let asset = OfflineCapture.Asset(data:Data("abc".utf8), ext:"mp4")
        let unnamed = try OfflineCapture.storeAttachment(asset, title:" .. / #%&[]()", at:note, library:library)
        #expect(unnamed == "attachments/附件-ba7816bf8f01.mp4")
        let long = try OfflineCapture.storeAttachment(asset, title:String(repeating:"👩🏽‍🔬", count:100),
                                                      at:note, library:library)
        #expect(long.hasSuffix("-ba7816bf8f01.mp4"))
        #expect((long as NSString).lastPathComponent.utf8.count <= 255)
        #expect(LibraryAsset.resolve(long, from:note) == "Spark/" + long)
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
        let prefs=try #require(UserDefaults(suiteName:testSuite("Playback."+UUID().uuidString)))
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
