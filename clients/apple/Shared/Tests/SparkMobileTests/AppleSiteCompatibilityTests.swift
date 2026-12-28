import Foundation
import SparkCapture
import Testing
import WebKit
@testable import SparkMobile

@MainActor @Suite(.serialized) struct AppleSiteCompatibilityTests {
    private let article = URL(string: "https://mp.weixin.qq.com/s/fixture")!
    private let noNetwork: Subscriptions.Load = { _ in
        Issue.record("Unexpected request")
        throw URLError(.unsupportedURL)
    }

    @Test func longWeChatLinkPreservesSignedQueryAndRejectsAnotherPart() async throws {
        let original = URL(string: "https://mp.weixin.qq.com/s?__biz=demo%2Btest&mid=192&idx=1&signature=A%2FB%2bC")!
        let values = ["", "<p>第一篇正文</p>", "标题", "", "", "", ""]
        let page = try await SitePages.read(original, load: noNetwork, look: { requested, _, _ in
            #expect(requested.absoluteString == original.absoluteString)
            return (values, original)
        })
        #expect(page?.text == "第一篇正文")
        for address in [original.absoluteString.replacingOccurrences(of: "idx=1", with: "idx=2"), article.absoluteString] {
            await #expect(throws: SitePages.Failure.self) {
                try await SitePages.read(original, load: noNetwork, look: { _, _, _ in (values, URL(string: address)!) })
            }
        }
    }

    @Test func weChatContainerExcludesCardsAndReportsVerificationAfterRedirect() async throws {
        let html = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
        <title>公众号正文</title>
        <div id="img-content">
          <h1 id="activity-name">公众号正文</h1>
          <div class="rich_media_meta_list">作者卡</div>
          <p>\(String(repeating: "这段文字属于正文。", count: 15))</p>
          <mp-ad>广告卡</mp-ad><span hidden>隐藏卡</span>
        </div>
        """
        let view = WKWebView(frame: .zero)
        view.loadHTMLString(html, baseURL: nil)
        while view.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        let values = try await PageLook.run(WeChatPage.script, in: view)
        let page = try await SitePages.weChatResult(article, values, at: article)
        #expect(page.markdown == String(repeating: "这段文字属于正文。", count: 15))

        let captcha = URL(string: "https://mp.weixin.qq.com/mp/wappoc_appmsgcaptcha")!
        do {
            _ = try await SitePages.weChatResult(article, ["", "", "", "", "", "", "环境异常，请完成验证"], at: captcha)
            Issue.record("Verification page accepted")
        } catch { #expect(error.localizedDescription.contains("验证")) }
    }

    @Test func weChatPictureNotesKeepIntroOrderAndOneReferencePerImage() async throws {
        let first = "https://mmbiz.qpic.cn/mmbiz_png/first/640?wx_fmt=png"
        let variant = "https://mmbiz.qpic.cn/mmbiz_png/first/0?wx_fmt=webp"
        let next = "https://mmbiz.qpic.cn/mmbiz_png/second/0"
        let cover = ["", "", "标题", "", "", "图片简介", ""]
        let pure = try WeChatPage.page(cover + [first, first, variant, next], at: article)
        #expect(pure.text.hasPrefix("图片简介\n\n"))
        #expect(PagePictures.references(in: pure.text).map(\.address) == [first, next])

        var short = cover
        short[1] = "<p>短正文</p><img src=\"\(first)\"><img src=\"\(variant)\">"
        let wordsAndPictures = try WeChatPage.page(short + [first, variant, next], at: article)
        #expect(wordsAndPictures.text.hasPrefix("图片简介\n\n短正文"))
        #expect(PagePictures.references(in: wordsAndPictures.text).map(\.address) == [first, next])
        let firstPNG = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAb0lEQVR4nO3PAQkAAAyEwO9feoshgnABdLep8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3IPanc8OLDQitxAAAAAElFTkSuQmCC"))
        let nextPNG = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAb0lEQVR4nO3PAQkAAAyEwO9feoshgnABdNvJ8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ3I8QUNyPEFDcjxBQ2oPcf88OIhvJ6vAAAAAElFTkSuQmCC"))
        let assets = [first: firstPNG, next: nextPNG]
        let pictures = PagePictures(load: { request in
            guard let url = request.url, let data = assets[url.absoluteString] else {
                Issue.record("Unexpected image request")
                throw URLError(.unsupportedURL)
            }
            return .init(data, url)
        })
        let attachments = await pictures.take(wordsAndPictures.text, of: article.absoluteString, beside: [], isNew: true)
        #expect(attachments.missing == 0 && attachments.files.count == 2)
    }

    @Test func redNoteMatchesDesktopIDAndSupportsOGVideo() throws {
        let id = "0123456789abcdef01234567", other = "fedcba9876543210fedcba98"
        let address = URL(string: "https://www.xiaohongshu.com/explore/" + id)!
        let state = """
        window.__INITIAL_STATE__={"note":{"noteDetailMap":{
          "\(other)":{"note":{"title":"另一篇","desc":"不应收录"}},
          "\(id)":{"note":{"title":"指定视频","desc":"指定正文","type":"video",
            "cover":{"urlDefault":"https://img.example/cover.jpg"}}}
        }}}
        """
        let note = try RedNote.page([state, "", "", ""], at: address)
        #expect(note.title == "指定视频" && note.text.contains("指定正文") && note.text.contains("视频笔记") && note.text.contains("cover.jpg"))
        let og = try RedNote.page(["", "标题 - 小红书", "OG 正文", "video.other", "https://img.example/og.jpg"], at: address)
        #expect(og.title == "标题" && og.text.contains("视频笔记") && og.text.contains("og.jpg"))

        let wrong = """
        window.__INITIAL_STATE__={"note":{"noteDetailMap":{
          "\(other)":{"note":{"title":"另一篇","desc":"不应收录"}}
        }}}
        """
        #expect(throws: SitePages.Failure.self) { try RedNote.page([wrong, "", "", ""], at: address) }
    }

    @Test func aUniqueRelativePaperButtonKeepsCoverTitleAndPDFAttachment() async throws {
        let url = URL(string: "https://example.org/research/cover")!
        let target = URL(string: "https://example.org/research/download")!
        let pdf = SitePageTests.pdf([[SitePageTests.long, "This is the ending."]])
        let load: Subscriptions.Load = { request in
            if request.url == url {
                return .init(Data(#"<h1>封面标题</h1><a href="download#top">READ THE FULL PAPER →</a>"#.utf8), url)
            }
            #expect(request.url == target && request.value(forHTTPHeaderField: "Range") == Paper.beginning)
            return .init(pdf, target)
        }
        let paper = try #require(try await Paper.follow(url, cover: nil, load: { request in
            if request.url == url && request.value(forHTTPHeaderField: "Range") != nil { return .init(Data("<h1>".utf8), url) }
            return try await load(request)
        }, large: { request in
            #expect(request.url == target)
            return .init(pdf, target)
        }, capture: { _ in throw URLError(.unsupportedURL) }))
        #expect(paper.title == "封面标题" && paper.category == "论文")
        #expect(paper.text.contains("This is the ending.") && paper.files.count == 1 && paper.files.first?.data == pdf)
    }

    @Test func ambiguousPaperButtonsAndSubstantialCoverDoNotFollowLinks() async throws {
        let url = URL(string: "https://example.org/cover")!
        let short = WebCapture.Page(title: "封面", markdown: "内容简介", url: url)
        let substantial = WebCapture.Page(title: short.title, markdown: String(repeating: "封面已有可读正文。", count: 20), url: url)
        let buttons = #"<a href="/a.pdf">Read the paper</a><a href="/b.pdf">查看论文</a>"#
        let load: Subscriptions.Load = { request in
            #expect(request.url == url)
            return .init(Data(buttons.utf8), url)
        }
        let unused: Clipper.WebRead = { _ in
            Issue.record("Unexpected paper request")
            throw URLError(.unsupportedURL)
        }
        #expect(try await Paper.follow(url, cover: short, load: load, large: noNetwork, capture: unused) == nil)
        #expect(try await Paper.follow(url, cover: substantial, load: noNetwork, large: noNetwork, capture: unused) == nil)
    }

    @Test func macKeepsAnImplicitScannedPDFAsAnAttachment() async throws {
        let url = URL(string: "https://example.org/scanned")!
        let data = SitePageTests.pdf([[]])
        let pdf: Subscriptions.Load = { request in
            #expect(request.url == url)
            return .init(data, url)
        }
        let found = try await Paper.hidden(at: url, load: pdf, large: pdf, keepLargePDF: true)
        #expect(found?.category == "论文" && found?.text == Paper.scanned && found?.files.first?.data == data)
    }

    @Test func aUniquePaperHTMLLinkKeepsTheCoverAndFollowsOnlyOnce() async throws {
        let cover = URL(string: "https://example.org/research/cover")!
        let target = URL(string: "https://example.org/research/paper")!
        let title = "封面标题"
        let markdown = String(repeating: "这是论文正文中的一段话。", count: 16)
        let page = WebCapture.Page(title: title, markdown: "简介", url: cover)
        let load: Subscriptions.Load = { request in
            if request.url == cover {
                return .init(Data(#"<a href="paper">Read the paper</a>"#.utf8), cover)
            }
            #expect(request.url == target && request.value(forHTTPHeaderField: "Range") == Paper.beginning)
            return .init(Data("<article>".utf8), target)
        }
        let paper = try await Paper.expand(page, from: cover, load: load, large: noNetwork, capture: { requested in
            #expect(requested == target)
            return .init(title: "内页标题", markdown: markdown, url: target)
        })
        #expect(paper?.title == title && paper?.text == markdown && paper?.category == "论文" && paper?.files.isEmpty == true)
    }

    @Test func aServerThatRejectsRangeCanStillReturnAnImplicitPDF() async throws {
        let url = URL(string: "https://example.org/download")!
        let data = SitePageTests.pdf([[SitePageTests.long, "This is the ending."]])
        let load: Subscriptions.Load = { request in
            #expect(request.url == url)
            if request.value(forHTTPHeaderField: "Range") != nil { throw FeedSource.Refused(status: 416) }
            return .init(data, url)
        }
        let found = try await Paper.follow(url, cover: nil, load: load, large: noNetwork, capture: { _ in
            Issue.record("Full response already contained the PDF")
            throw URLError(.unsupportedURL)
        })
        #expect(found?.category == "论文" && found?.files.first?.data == data)
    }

    @Test func missingPageDoesNotStartPaperRecovery() async throws {
        let missing = URL(string: "https://example.org/missing")!
        do {
            _ = try await Clipper.captureForMac(missing, load: noNetwork, large: noNetwork, capture: { requested in
                #expect(requested == missing)
                throw CapturePolicy.HTTPFailure(status: 404)
            })
            Issue.record("A 404 produced archived content")
        } catch let failure as CapturePolicy.HTTPFailure {
            #expect(failure.status == 404)
        }
    }

    @Test func missingPaperProbeDoesNotFetchHTMLOrAttachment() async throws {
        let missing = URL(string: "https://example.org/download")!
        let initial: Subscriptions.Load = { request in
            #expect(request.url == missing && request.value(forHTTPHeaderField: "Range") == Paper.beginning)
            throw FeedSource.Refused(status: 404)
        }
        do {
            _ = try await Paper.follow(missing, cover: nil, load: initial, large: noNetwork, capture: { _ in
                Issue.record("Unexpected browser retry after 404")
                throw URLError(.unsupportedURL)
            })
            Issue.record("A 404 did not stop paper recovery")
        } catch let failure as Paper.Refused {
            #expect(failure.status == 404)
        }
    }

}
