import Foundation
import CoreGraphics
import CoreText
import ImageIO
import Testing
@testable import SparkMac

struct InformationCompatibilityTests {
    @Test func originalLengthControlsSummaryRequests() async throws {
        let short = String(repeating:"a",count:299)
        let translated = short + "\n\n> " + String(repeating:"这是很长的译文。",count:80)
        let doc = try ContentProcessing.Document(path:"短讯.md",original:"# 一个很长但不计入正文的标题\n\n" + translated)
        #expect(doc.summaryInput(kind:"信息") == nil)
        #expect(doc.summaryInput(kind:"剪藏") == nil)
        #expect(doc.body.contains(translated))
        for original in [short, short + "a"] {
            var requests = 0
            if let input = ArticleSummaryInput(markdown:original,kind:"信息") {
                let notes = try await input.material { _ in nil }
                _ = try await input.summarize(notes,progress:{ _ in }) { _, part in
                    requests += 1
                    #expect(part == original)
                    return "假摘要"
                }
            }
            #expect(requests == (original.count == 300 ? 1 : 0))
        }
        let quoted = String(repeating:"甲",count:297) + "\n\n> 中文原文引用"
        #expect(ArticleSummaryInput(markdown:quoted,kind:"信息") != nil)
    }

    @Test func wrappedTranslationsKeepTheSameSummaryBoundary() throws {
        let original = String(repeating:"a",count:299)
        let translation = "   \n> " + String(repeating:"译文",count:80) + "\n> " + String(repeating:"第二行",count:80)
        for kind in ["信息", "剪藏"] {
            for newline in ["\n", "\r\n"] {
                func body(_ text: String) -> String {
                    (text + "\n\n" + translation).replacingOccurrences(of:"\n",with:newline)
                }
                #expect(ArticleSummaryInput(markdown:body(original),kind:kind) == nil)
                let input = try #require(ArticleSummaryInput(markdown:body(original+"a"),kind:kind))
                #expect(input.text == original+"a")
            }
        }
    }

    @Test func shortBodyRequiresActualImageTextExceptForPapers() async throws {
        let body = String(repeating:"字",count:299)
        let markdown = body + "\n\n![](assets/blank.png)"
        for kind in ["信息","剪藏"] {
            let input = try #require(ArticleSummaryInput(markdown:markdown,kind:kind))
            for empty: String? in [nil,""," \n\t"] {
                await #expect(throws:ArticleSummaryInput.NoImageText.self) {
                    _ = try await input.material { _ in empty }
                }
            }
            let notes = try await input.material { _ in "图表文字" }
            #expect(notes.paragraphs.joined().contains("图表文字"))
            let full = try #require(ArticleSummaryInput(markdown:"字" + markdown,kind:kind))
            _ = try await full.material { _ in nil }
        }
        let paper = try #require(ArticleSummaryInput(markdown:markdown,kind:"论文"))
        _ = try await paper.material { _ in nil }
    }

    @Test func imageAndPaperUseGroundedSummaryInputs() async throws {
        for body in ["![](assets/chart.png)", "几字\n\n![](assets/chart.png)"] {
            let input = try #require(ArticleSummaryInput(markdown:body,kind:"剪藏"))
            var reads = [String]()
            let notes = try await input.material { link in
                reads.append(link)
                return "图中显示样本为 42。"
            }
            var requests = 0
            _ = try await input.summarize(notes,progress:{ _ in }) { instruction, part in
                requests += 1
                #expect(part.contains("样本为 42"))
                #expect(!part.contains("chart.png"))
                #expect(!instruction.contains("论文导读"))
                return "假摘要"
            }
            #expect(reads == ["assets/chart.png"])
            #expect(requests == 1)
        }
        let image = try #require(ArticleSummaryInput(markdown:"![](https://images.invalid/chart.png)",kind:"剪藏"))
        await #expect(throws:ArticleSummaryInput.NoImageText.self) { _ = try await image.material { _ in nil } }
        let paper = try #require(ArticleSummaryInput(markdown:"实验发现 A。\n\n## References\n\n合成参考文献",kind:"论文"))
        let notes = try await paper.material { _ in nil }
        var requests = 0
        _ = try await paper.summarize(notes,progress:{ _ in }) { instruction, part in
            requests += 1
            #expect(instruction.contains("论文导读"))
            #expect(part.contains("实验发现 A"))
            #expect(!part.contains("合成参考文献"))
            return "假导读"
        }
        #expect(requests == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_TEST_VISION_OCR"] == "1"))
    func pureImageUsesTextFromTheSavedAttachment() async throws {
        let root = try WorkflowTests().root()
        let path = "Spark/剪藏/纯图.md"
        let link = "attachments/fixture.png"
        let imageURL = root.appendingPathComponent("Spark/剪藏/" + link)
        try FileManager.default.createDirectory(at:imageURL.deletingLastPathComponent(),withIntermediateDirectories:true)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(data:nil,width:800,height:180,bitsPerComponent:8,bytesPerRow:0,
            space:colorSpace,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray:1,alpha:1))
        context.fill(CGRect(x:0,y:0,width:800,height:180))
        let font = CTFontCreateWithName("Helvetica" as CFString,52,nil)
        let attributes: [String: Any] = [kCTFontAttributeName as String:font,
            kCTForegroundColorAttributeName as String:CGColor(gray:0,alpha:1)]
        let caption = try #require(CFAttributedStringCreate(nil,"SAMPLE COUNT 42" as CFString,attributes as CFDictionary))
        context.textPosition = CGPoint(x:32,y:58)
        CTLineDraw(CTLineCreateWithAttributedString(caption),context)
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(imageURL as CFURL,"public.png" as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,nil)
        #expect(CGImageDestinationFinalize(destination))
        let location = try LibraryLocation(root)
        try LibraryWriter.write(location,path:path,text:"![](\(link))\n")
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let saved = try #require(library.articles.first,"The pure-image document must appear in the local library.")
        let doc = try ContentProcessing.Document(saved)
        let input = try #require(doc.summaryInput(kind:"剪藏"),"The saved image must qualify for a summary.")
        let notes = try await input.material {
            try await ArticleSummaryInput.recognize($0,from:doc.path,library:library)
        }
        var requestCount = 0
        let result = try await input.summarize(notes,progress:{ _ in }) { _, part in
            requestCount += 1
            #expect(part.contains("SAMPLE COUNT 42"))
            return "样本数为 42。"
        }
        #expect(requestCount == 1 && result == "样本数为 42。")
    }

    private func rss(_ body: String, article: URL) -> Data {
        Data("""
        <rss xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><item>
        <title>合成文章</title><guid>post-one</guid><link>\(article.absoluteString)</link>
        <description>摘要字段</description><content:encoded><![CDATA[\(body)]]></content:encoded>
        </item></channel></rss>
        """.utf8)
    }

    @Test func rssPaidTailRequiresSubstackAndLastSelfLink() throws {
        let substack = URL(string:"https://writer.substack.com/p/story")!
        let custom = URL(string:"https://journal.example.org/p/story")!
        let lead = "<p>这是完整句子的公开部分。</p>"
        let selfTail = #"<p><a href="/p/story/?utm_source=feed">Read more</a></p>"#
        let other = #"<p><a href="/p/other">Read more</a></p>"#
        let cdn = #"<p><img src="https://substackcdn.com/image/report.png"></p>"#
        let examples: [(URL, String, Bool)] = [
            (substack,lead + selfTail,true),
            (substack,lead + other,false),
            (substack,lead + selfTail + "<p>末段属于全文。</p>",false),
            (substack,lead + #"<p>See <a href="/p/story">Read more</a></p>"#,false),
            (custom,lead + selfTail,false),
            (custom,cdn + lead + selfTail,true),
            (custom,lead + #"<a href="https://substackcdn.com.other.invalid/a">图片</a>"# + selfTail,false)
        ]
        for (article, html, paid) in examples {
            let feed = article.deletingLastPathComponent().appendingPathComponent("feed")
            let entry = try #require(FeedParser().parse(rss(html,article:article),source:feed,informationRSS:true).first)
            #expect(entry.paidPreview == paid)
            #expect(entry.body.contains("这是完整句子的公开部分"))
            #expect(entry.body.contains("Read more") == !paid)
        }
        let unclassified = try #require(FeedParser().parse(rss(lead + selfTail,article:substack),source:substack).first)
        #expect(!unclassified.paidPreview)
    }

    @MainActor @Test func paidRSSLeadIsLabelledAndIneligibleForSummary() async throws {
        let article = URL(string:"https://writer.substack.com/p/story")!
        let feed = Subscription(title:"合成源",kind:"信息",url:URL(string:"https://writer.substack.com/feed")!,format:"rss")
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let empty = try await LocalLibrary.load(LocalLibrary.scan(location))
        let lead = String(repeating:"公开导语。", count:100)
        let html = "<p>" + lead + #"</p><p><a href="/p/story">Read more</a></p>"#
        #expect(try LocalTasks.sync(feed,library:empty,data:rss(html,article:article)) == 1)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let saved = try #require(library.articles.first)
        let path = try #require(saved.documents.first?.path)
        let original = try LibraryWriter.latest(location,path:path)
        #expect(original.contains("\npaid: true\n"))
        #expect(original.contains(lead))
        #expect(!original.contains("Read more"))
        #expect(ArticleBody(article:saved,path:path)?.status == .paidPreview)
        #expect(try ContentProcessing.Document(saved).summaryInput(kind:"信息") == nil)
    }

    @MainActor @Test func freeRSSFullTextWithOtherPostTailReachesSummaryGenerator() async throws {
        let article = URL(string:"https://writer.substack.com/p/story")!
        let feed = Subscription(title:"合成源",kind:"信息",url:URL(string:"https://writer.substack.com/feed")!,format:"rss")
        let location = try LibraryLocation(WorkflowTests().root())
        let empty = try await LocalLibrary.load(LocalLibrary.scan(location))
        let full = String(repeating:"实验分为三个阶段，第二阶段收集了独立的数据。",count:24)
        let html = "<p>\(full)</p>\n\n" + #"<p><a href="/p/other">Read more</a></p>"#
        #expect(try LocalTasks.sync(feed,library:empty,data:rss(html,article:article)) == 1)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let saved = try #require(library.articles.first)
        let doc = try ContentProcessing.Document(saved)
        #expect(!doc.paidPreview)
        #expect(doc.body.split(whereSeparator:\.isNewline).contains {
            $0.trimmingCharacters(in:.whitespaces) == "Read more"
        })
        let input = try #require(doc.summaryInput(kind:"信息"))
        try await Self.checkSummary(input, full: full)
    }

    private static func checkSummary(_ input: ArticleSummaryInput, full: String) async throws {
        let notes = try await input.material { _ in nil }
        var requests = 0
        let summary = try await input.summarize(notes,progress:{ _ in }) { _, part in
            requests += 1
            #expect(part.filter { !$0.isWhitespace }.contains(full))
            return "合成摘要"
        }
        #expect(requests == 1)
        #expect(summary == "合成摘要")
    }

    @Test func markdownPaidTailRequiresKnownSourceAndStandaloneSelfLink() {
        let full = String(repeating:"这是已保存的实验正文。",count:36)
        let substack = "https://writer.substack.com/p/story"
        let custom = "https://journal.example.org/p/story"
        let examples: [(String, String, Bool)] = [
            (substack,"[Read more](</p/story/?utm_source=feed>)",true),
            (substack,"[Read more](</p/other>)",false),
            (substack,"[Read more](<https://another.substack.com/p/story>)",false),
            (substack,"[Read more](</p/story?post_id=2>)",false),
            (substack,"[Read more](<#results>)",false),
            (substack,"Read more",false),
            (substack,"[Read more](</p/story>)\n同段还包含正文。",false),
            (substack,"See [Read more](</p/story>)",false),
            (custom,"[Read more](</p/story>)",false),
            (custom,"![](https://substackcdn.com/image/chart.png)\n\n[Read more](</p/story>)",true),
        ]
        for (source, tail, paid) in examples {
            let markdown = "\(full)\n\n\(tail)\n\n[原文](<\(source)>)"
            #expect((ArticleSummaryInput(markdown:markdown,kind:"信息") == nil) == paid, "尾段：\(tail)")
        }
        let unknown = "\(full)\n\n[Read more](<\(substack)>)"
        #expect(ArticleSummaryInput(markdown:unknown,kind:"信息") != nil)
        #expect(ArticleSummaryInput(markdown:unknown,kind:"信息",paid:true) == nil)
        let english = String(repeating:"This text only describes the introduction. ",count:15)
        let translated = english + "\n\n[Read more](</p/story>)\n\n> 阅读剩余文章。\n\n[原文](<\(substack)>)"
        #expect(ArticleSummaryInput(markdown:translated,kind:"信息") == nil)
    }

    @MainActor @Test func refreshAndSupplementKeepAnnotatedFullText() async throws {
        let url = URL(string:"https://writer.substack.com/p/story")!
        let feed = Subscription(title:"合成源",kind:"信息",url:URL(string:"https://writer.substack.com/feed")!,format:"rss")
        let location = try LibraryLocation(WorkflowTests().root())
        let empty = try await LocalLibrary.load(LocalLibrary.scan(location))
        let full = String(repeating:"实验分为三个阶段，第二阶段收集了独立的数据。",count:24)
        #expect(try LocalTasks.sync(feed,library:empty,data:rss("<p>\(full)</p>",article:url)) == 1)
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(location))
        let saved = try #require(fresh.articles.first)
        let path = try #require(saved.documents.first?.path)
        let old = try LibraryWriter.latest(location,path:path)
        let marked = old + "\n==第二阶段==[^note-1]\n\n[^note-1]: 核对原数据\n"
        try LibraryWriter.write(location,path:path,text:marked,expected:old)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let annotated = try #require(library.articles.first)
        let body = try #require(ArticleBody(article:annotated,path:path))
        let summary = "这份简讯只概述了准备阶段。"
        let paywall = #"<p>付费导语。</p><p><a href="/p/story">Read more</a></p>"#
        for html in ["<p>\(summary)</p>",paywall] {
            let entries = try FeedParser().parse(rss(html,article:url),source:feed.url,informationRSS:true)
            #expect(try await LocalTasks.update(feed,library:library,read:{ _,_ in entries }) == 0)
        }
        await #expect(throws:URLError.self) {
            _ = try await LocalTasks.update(feed,library:library,read:{ _,_ in throw URLError(.notConnectedToInternet) })
        }
        for markdown in [summary,"公开导语。\n\n[Read more](<\(url.absoluteString)>)"] {
            let page = WebCapture.Page(title:"网页短版",markdown:markdown,url:url)
            #expect(throws:LibraryWriter.Failure.self) { try body.appending(page,to:marked) }
        }
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        let retained = try #require(reopened.articles.first)
        #expect(reopened.articles.count == 1)
        #expect(retained.id == annotated.id)
        #expect(retained.hasNotes)
        #expect(try LibraryWriter.latest(location,path:path) == marked)
        #expect(ArticleBody(article:retained,path:path)?.status == body.status)
    }

    @MainActor @Test func savedSupplementWithAnOtherPostLinkCanBeSummarized() async throws {
        let url = URL(string:"https://writer.substack.com/p/story")!
        let feed = Subscription(title:"合成源",kind:"信息",url:URL(string:"https://writer.substack.com/feed")!,format:"rss")
        let location = try LibraryLocation(WorkflowTests().root())
        let empty = try await LocalLibrary.load(LocalLibrary.scan(location))
        let lead = "这段公开导语只在原始 RSS 出现。"
        let html = "<p>\(lead)</p>" + #"<p><a href="/p/story">Read more</a></p>"#
        #expect(try LocalTasks.sync(feed,library:empty,data:rss(html,article:url)) == 1)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let article = try #require(library.articles.first)
        let path = try #require(article.documents.first?.path)
        let before = try LibraryWriter.latest(location,path:path)
        let body = try #require(ArticleBody(article:article,path:path))
        #expect(body.status == .paidPreview)
        let full = String(repeating:"实验分为三个阶段，第二阶段收集了独立的数据。",count:24)
        let selfLink = WebCapture.Page(title:"仍是导语",markdown:full + "\n\n[Read more](</p/story>)",url:url)
        #expect(throws:LibraryWriter.Failure.self) { try body.appending(selfLink,to:before) }
        let translatedTail = WebCapture.Page(title:"仍是导语",markdown:selfLink.markdown + "\n\n> 继续阅读。",url:url)
        #expect(throws:LibraryWriter.Failure.self) { try body.appending(translatedTail,to:before) }
        let method = WebCapture.Page(title:"全文",markdown:full + "\n\nRead more about our methodology.",url:url)
        let withMethod = try body.appending(method,to:before)
        #expect(withMethod.contains("Read more about our methodology."))
        #expect(InformationBody.isExcerpt(full + "\n\nContinue reading on the blog",article:url))
        let related = WebCapture.Page(title:"已补全",markdown:full + "\n\n[Read more](</p/other>)",url:url)
        let supplemented = try body.appending(related,to:before)
        #expect(supplemented.hasPrefix(before))
        try LibraryWriter.write(location,path:path,text:supplemented,expected:before)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        let saved = try #require(reopened.articles.first)
        #expect(ArticleBody(article:saved,path:path)?.status == .reviewed)
        let document = try ContentProcessing.Document(saved)
        let input = try #require(document.summaryInput(kind:"信息"))
        #expect(!input.text.contains(lead))
        try await Self.checkSummary(input, full:full)
        let output = try document.updated("已根据补取的全文生成摘要")
        try LibraryWriter.write(location,path:path,text:output,expected:supplemented)
        #expect(try LibraryWriter.latest(location,path:path).hasSuffix(document.body))
    }

    @Test func unflaggedSupplementDoesNotCountSavedPreviewTowardThreshold() throws {
        let preview = String(repeating:"旧",count:350)
        let link = "[正文来源](<https://example.invalid/story>)"
        for length in [299,300] {
            let full = String(repeating:"新",count:length)
            let original = preview + "\n\n## 补取的网页正文\n\n" + link + "\n\n" + full
            let doc = try ContentProcessing.Document(path:"信息.md",original:original)
            #expect(doc.summaryInput(kind:"信息")?.text == (length == 300 ? full : nil))
        }
    }

}
