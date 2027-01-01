import Foundation
import Testing
import UniformTypeIdentifiers
import WebKit
@testable import SparkMobile

@Suite(.serialized) @MainActor struct SharedArticleTests {
    private let wechat = "https://mp.weixin.qq.com/s/article_43"
    private let post = "https://x.com/author/status/12345"
    private let body = "正文开头，今天我们复核了这份调查的样本。\n\n第二段分别记录了数据来源和调查结论。"

    private func read(_ providers: [NSItemProvider], title: String? = nil, content: String? = nil) async -> ShareIntake {
        let item = NSExtensionItem()
        item.attributedTitle = title.map { NSAttributedString(string: $0) }
        item.attributedContentText = content.map { NSAttributedString(string: $0) }
        item.attachments = providers
        return await ShareIntake.read([item], readsVisiblePage: true)
    }

    private func link(_ value: String) -> NSItemProvider { NSItemProvider(object: URL(string: value)! as NSURL) }
    private func words(_ value: String) -> NSItemProvider { NSItemProvider(object: value as NSString) }

    @Test func rejectedURLCannotReturnThroughMultiFileFallback() async {
        let bad = NSExtensionItem(), note = NSExtensionItem()
        bad.attachments = [link("https://example.org/session/invalid")]
        note.attachments = [words("另一项独立的笔记")]
        let result = await ShareIntake.read([bad, note], readsVisiblePage: true)
        #expect(result.address == nil && result.visiblePage == nil && result.missed == 1)
        #expect(!result.text.contains("invalid") && !result.title.contains("invalid"))
    }

    @Test func contentIsSeparateFromTitleAndSurvivesOfflineReopen() async throws {
        let shared = await read([link(wechat + "?pass_ticket=discard")], title: "调查结果", content: body)
        #expect(shared.title == "调查结果" && shared.address == wechat && shared.sharedByApp)
        #expect(shared.visiblePage?.kind == .article && shared.visiblePage?.text == body)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = InboxFolder(root.appending(path: "Inbox"))
        _ = try inbox.add(title: shared.title, address: shared.address, text: shared.text, remark: shared.remark,
                          files: shared.files, shared: true, visiblePage: shared.visiblePage)
        let item = try #require(inbox.load().items.first)
        #expect(item.text == body && !item.body.contains(LocalLibrary.placeholder))
        let library = root.appending(path: "Library")
        let id = try await LocalLibrary(library).collect(item, files: [])
        let reopened = LocalLibrary(library)
        let row = try #require(try await reopened.entry(id))
        #expect(try await reopened.text(row) == "原网页：" + wechat + "\n\n" + body)
        let again = await read([link(wechat), words("点击查看全文")])
        let linkOnly = try inbox.add(title: again.title, remark: again.remark, shared: true, visiblePage: again.visiblePage)
        #expect(try await reopened.collect(linkOnly, files: []) == id)
        #expect(try await reopened.waiting().isEmpty)
        let clipper = Clipper(library: reopened, read: { _ in
            Issue.record("Offline articles must never invoke the page reader.")
            throw URLError(.notConnectedToInternet)
        }, load: nil)
        await clipper.run()
        #expect(clipper.states.isEmpty)
    }

    @Test func plainContentNeedsNoAddressAndMissingSafariTitleComesFromThePage() async {
        let plain = await read([], title: "调查结果", content: body)
        #expect(plain.title == "调查结果" && plain.text == body && plain.address == nil)
        let json = #"{"address":"\#(wechat)","kind":"article","text":"第一段正文。","title":""}"#
        let envelope = [NSExtensionJavaScriptPreprocessingResultsKey: ["spark": json]] as NSDictionary
        let safari = NSItemProvider(item: envelope, typeIdentifier: UTType.propertyList.identifier)
        let shared = await read([safari], title: "未验证的标题", content: body)
        #expect(shared.title == "第一段正文。")
        #expect(shared.address == wechat)
        #expect(shared.visiblePage?.text == "第一段正文。")
    }

    @Test func separateItemsNeverBorrowBodyOrTitle() async {
        let url = NSExtensionItem(), note = NSExtensionItem()
        url.attachments = [link(wechat)]
        note.attributedContentText = NSAttributedString(string: body)
        note.attributedTitle = NSAttributedString(string: "无关的笔记")
        note.attachments = [words(body)]
        for inputs in [[url, note], [note, url]] {
            let result = await ShareIntake.read(inputs, readsVisiblePage: true)
            #expect(result.address == wechat && result.visiblePage?.kind == .link)
            #expect(result.visiblePage?.text.isEmpty == true && result.text.isEmpty && result.remark.isEmpty)
            #expect(!result.title.contains("无关") && result.missed > 0)
        }
    }

    @Test func oneProviderCanSupplyBothURLAndPost() async throws {
        let provider = link(post)
        let text = "这是我在现场看到的第一场雪。"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { done in
            done(Data(text.utf8), nil)
            return nil
        }
        let shared = await read([provider])
        #expect(shared.address == post && shared.visiblePage?.text == text)
        #expect(shared.visiblePage?.kind == .article && shared.remark.isEmpty)
    }

    @Test func combinedAndRepeatedRepresentationsKeepParagraphs() async {
        for text in [body, String(repeating: body + "\n\n", count: 150) + "末段"] {
            let combined = text + "\n" + post
            let shared = await read([words(combined)], content: text)
            #expect(shared.address == post && shared.visiblePage?.text == text)
            #expect(shared.remark.isEmpty)
        }
        for providers in [[link(wechat), words(body)], [words(body), link(wechat)]] {
            let shared = await read(providers, content: body)
            #expect(shared.visiblePage?.text == body && !shared.title.contains("mp.weixin"))
        }
    }

    @Test func neitherAnInvitationNorASensitiveFieldIsAnArticle() async throws {
        for url in [wechat, post] {
            for content in [nil, "标题", "点击查看全文，复制链接后打开客户端，阅读更多精彩内容。", "password=discard\n" + body] {
                let shared = await read([link(url)], title: "标题", content: content)
                #expect(shared.visiblePage?.kind == .link && shared.text.isEmpty)
                #expect(shared.visiblePage?.text.isEmpty == true && shared.remark.isEmpty)
                #expect(shared.address == url && shared.title == "标题")
            }
        }
        let different = await read([link(wechat), link(post)], content: body)
        #expect(different.visiblePage?.kind == .link && different.missed > 0)
        let local = await read([link("https://127.0.0.1/private")], content: body)
        #expect(local.isEmpty)
    }

    @Test func safariSnapshotAlwaysWinsOverCompanionRepresentations() async throws {
        for kind in ["article", "selection", "partial", "link"] {
            let json = #"{"address":"\#(wechat)","kind":"\#(kind)","text":"仅此一段","title":"当前页面"}"#
            let envelope = [NSExtensionJavaScriptPreprocessingResultsKey: ["spark": json]]
            let bytes = try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)
            let provider = NSItemProvider(item: bytes as NSData, typeIdentifier: UTType.propertyList.identifier)
            let shared = await read([link(wechat), words(body), provider], title: "其他标题", content: body)
            #expect(shared.visiblePage?.kind.rawValue == kind && !shared.sharedByApp)
            #expect(shared.visiblePage?.text == (kind == "link" ? "" : "仅此一段"))
            #expect(shared.text.isEmpty && shared.remark.isEmpty && shared.title == "当前页面")
        }
    }

    @Test func safariReadsTheRequestedPostNotItsParent() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 410, height: 800), configuration: configuration)
        let url = try #require(URL(string: post))
        view.loadHTMLString("""
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
        <article><a href="/other/status/20"><time>昨天</time></a>
        <div data-testid="tweetText">另一条帖子的正文，不能混入当前要保存的内容里。</div></article>
        <article><a href="/author/status/12345"><time>今天</time></a>
        <div data-testid="tweetText">第一场雪。</div></article>
        """, baseURL: url)
        let end = ContinuousClock.now + .seconds(8)
        while view.isLoading && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(25)) }
        let page = try await VisiblePage.extract(from: view, expected: url)
        #expect(page.kind == .article && page.text == "第一场雪。")
        _ = try await view.evaluateJavaScript("document.querySelectorAll('article')[1].remove()")
        let gone = try await VisiblePage.extract(from: view, expected: url)
        #expect(gone.kind == .link && gone.text.isEmpty)
    }
}
