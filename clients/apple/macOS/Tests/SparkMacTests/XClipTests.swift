import Foundation
import AppKit
import SwiftUI
import WebKit
import SparkMobile
import Testing
@testable import SparkMac

@MainActor struct XClipTests {
    @Test func readerLoadsSavedPostAndUsesTurkishForTheOriginal() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("post-reader-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var article = Article(id: "synthetic", kind: "剪藏", source: "x.com", title: "标题", summary: "", sections: [])
        article.meta.episodeURL = URL(string: "https://x.com/example/status/123")
        let markdown = "Türkiye'de sanayi üretimi ve teknoloji yatırımları hızla büyüyor. Bu çalışmada yerli şirketlerin üretim kapasitesini inceliyoruz.\n\n> 土耳其的工业生产和技术投资正在增长。\n\n![](<https://pbs.twimg.com/media/abc.jpg?name=orig>)"
        article.documents = [.init(path: "post.md", markdown: markdown)]
        let library = LocalLibrary(location: try LibraryLocation(root), articles: [article], skipped: 0)
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReaderSceneTests.\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)
        workspace.readingLanguage = "zh"
        workspace.open(article)
        var reader = RichArticle(workspace: workspace, article: article, library: library,
                                 style: .init(), green: false, night: false, jump: nil,
                                 pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
        reader.loadPostPicture = { url in
            #expect(url.host == "pbs.twimg.com")
            return Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        }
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
        var state = ""
        for _ in 0..<80 {
            state = try await web.evaluateJavaScript("""
            [document.querySelector('.original-en')?.lang, document.querySelector('article img')?.naturalWidth].join(':')
            """) as? String ?? ""
            if state == "tr:1" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(state == "tr:1")
        let language = try await web.evaluateJavaScript("document.body.innerText.includes('原文：土耳其语')")
        #expect(language as? Bool == true)
    }

    @Test func aLongerFirstSentenceIsNotCutInHalf() {
        let first = "Türkiye'de yeni nesil robotlar fabrikalarda çalışmaya başladı."
        #expect(SitePages.postTitle(first + " İkinci cümle burada.") == first)
        #expect(SitePages.postTitle("第一行。\n第二行") == "第一行。")
        #expect(SitePages.postTitle(String(repeating: "a", count: 500)).count == 41)
    }

    @Test func postPicturesAreLimitedToThePostHost() throws {
        let origin = try #require(URL(string: "https://x.com/example/status/123"))
        var filing = LinkFiling()
        #expect(filing.savesPictures(origin))
        filing.postPictures = false
        #expect(!filing.savesPictures(origin))
        let photo = try #require(URL(string: "https://pbs.twimg.com/media/Abc_12.jpg?name=orig"))
        #expect(PagePictureSource.acceptsPicture(photo, from: origin))
        #expect(!PagePictureSource.acceptsPicture(photo, from: URL(string:"https://example.org")!))
        for address in ["https://pbs.twimg.com.evil.org/media/id.png", "https://pbs.twimg.com:8443/media/id.png",
                        "http://pbs.twimg.com/media/id.png", "https://pbs.twimg.com/other/id.png"] {
            #expect(!PagePictureSource.acceptsPicture(URL(string: address)!, from: origin))
        }
    }

    @Test func translatedClipKeepsSourcesAndSkipsChinese() async throws {
        let text = "Türkiye'de sanayi üretimi ve teknoloji yatırımları hızla büyüyor. Bu çalışmada yerli şirketlerin üretim kapasitesini inceliyoruz."
        let photo = "![](<https://pbs.twimg.com/media/example.jpg>)"
        let body = text + "\n\n" + photo + "\n\n这是中文。"
        #expect(ArticleTranslation.sourceLanguage(body) == "tr")
        let result = try await ArticleTranslation.translatedBody(body) { prompt, numbered in
            #expect(prompt.contains("土耳其语") && numbered.contains(text) && !numbered.contains("example.jpg") && !numbered.contains("这是中文"))
            return "[1] 土耳其的工业生产和技术投资正快速增长。这项研究考察了当地企业的生产能力。"
        }
        #expect(result.hasPrefix(text + "\n\n> 土耳其") && result.hasSuffix(photo + "\n\n这是中文。"))
        #expect(ArticleTranslation.missing(result) == 0)
        let doc = try ContentProcessing.Document(path: "a.md", original: "---\ntldr: 中文简介\n---\n\n# 标题\n\n" + body)
        #expect(doc.clipText?.trimmingCharacters(in: .whitespacesAndNewlines) == body)
    }

    @Test func shortClipKeepsNoteGuardAndInformationThreshold() throws {
        let body = "This English sample should be translated only on request."
        let doc = try ContentProcessing.Document(path: "post.md", original: body)
        #expect(doc.translationInput(kind: "剪藏") != nil)
        #expect(doc.translationInput(kind: "信息") == nil)
        for heading in ["## 读后感", "## 我的笔记"] {
            let marked = try ContentProcessing.Document(path: "post.md", original: body + "\n\n" + heading + "\nPrivate")
            #expect(marked.translationInput(kind: "剪藏") == nil)
        }
    }

    @Test func requestsConsentBeforeSendingForeignClip() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clip-menu-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try LibraryLocation(root)
        let original = LibraryWriter.document("样本", kind: "剪藏", source: "x.com", body: "This English sample should be translated only on request.", link: "https://x.com/demo/status/42")
        try LibraryWriter.write(location, path: "剪藏/测试.md", text: original)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let article = try #require(library.articles.first)
        let workspace = Workspace(local: library, defaults: nil)
        let jobs = try #require(workspace.jobs)
        jobs.episodeProvider = .router
        jobs.episodeCloudModels = [ModelService.router.rawValue: "synthetic"]
        let menu = EpisodeSupplementMenu()
        #expect(menu.actions(for: article, in: workspace).contains(.translate))
        menu.request(.translate, articleID: article.id, in: workspace)
        let confirmation = try #require(menu.confirmation)
        #expect(confirmation.isArticle && confirmation.action == .translate && confirmation.articleID == article.id && !confirmation.rewrite && !jobs.busy)
        #expect(try LibraryWriter.latest(location, path: "剪藏/测试.md") == original)
    }

    @Test func articleRestoresLinksBoldAndPreview() async throws {
        let json = #"""
        {"tweet":{"author":{"name":"Example"},"article":{"title":"Demo",
        "content":{"blocks":[{"type":"unstyled","text":"📚 Read more","entityRanges":[{"key":0,"offset":3,"length":4}],"inlineStyleRanges":[{"offset":8,"length":4,"style":"Bold"}]},
        {"type":"atomic","text":" ","entityRanges":[{"key":1}]}],
        "entityMap":[{"key":"0","value":{"type":"LINK","data":{"url":"https://example.org/test"}}},{"key":"1","value":{"type":"MEDIA","data":{"mediaItems":[{"mediaId":"42"}]}}}]},
        "media_entities":[{"media_id":"42","media_info":{"preview_image":{"original_img_url":"https://pbs.twimg.com/tweet_video_thumb/demo.jpg"}}}]}}}
        """#
        let url = URL(string:"https://x.com/demo/status/123")!
        let page = try await SparkMac.WebCapture().read(url, load: { request in .init(Data(json.utf8), request.url!) })
        #expect(page.markdown.contains("[Read](<https://example.org/test>) **more**"))
        #expect(page.markdown.contains("tweet_video_thumb/demo.jpg"))
        var draft = LibraryTools.Drafts.Capture()
        draft.kind = "剪藏"
        draft.applyPage(page)
        #expect(draft.source(for:"剪藏") == "Example")
    }
}
