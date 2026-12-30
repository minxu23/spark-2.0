import CoreGraphics
import CoreText
import Foundation
import os
import SparkCapture
import SparkCore
import Testing
import WebKit
@testable import SparkMobile

/// Papers, PDFs, Xiaohongshu, X and WeChat. Everything comes from made pages.
/// One after the other, because Spark reads only a few files at a time and refuses the next.
@MainActor @Suite(.serialized) struct SitePageTests {
    // MARK: Addresses

    @Test func knowsWhichPagesNeedTheirOwnReader() throws {
        func site(_ address: String) -> SitePages.Site? { URL(string: address).flatMap(SitePages.site) }
        #expect(site("https://x.com/a/status/20") == .x("20") && site("https://mobile.twitter.com/a/statuses/21/photo/1") == .x("21"))
        #expect(site("https://x.com/a") == nil && site("https://notx.com/a/status/20") == nil && site("https://x.com.evil.org/a/status/20") == nil)
        #expect(site("https://xhslink.com/o/abc") == .redNote && site("https://www.xiaohongshu.com/explore/1") == .redNote && site("https://myxhslink.com/o/abc") == nil)
        #expect(site("https://mp.weixin.qq.com/s/abc") == .weChat && site("https://mp.weixin.qq.com/s?__biz=1") == .weChat && site("https://mp.weixin.qq.com/cgi-bin/home") == nil)
        func paper(_ address: String) -> String? { URL(string: address).flatMap(Paper.arxiv) }
        #expect(paper("https://arxiv.org/abs/1706.03762v5") == "1706.03762" && paper("https://arxiv.org/pdf/1706.03762.pdf") == "1706.03762")
        #expect(paper("https://arxiv.org/abs/cs.CL/0501001") == "cs.CL/0501001" && paper("https://arxiv.org/list/cs.CL/recent") == nil && paper("https://example.org/abs/1706.03762") == nil)
    }

    @Test func oneThingUnderTwoAddressesIsKnown() {
        #expect(LinkText.identity("https://arxiv.org/abs/1706.03762") == LinkText.identity("https://arxiv.org/pdf/1706.03762v2.pdf"))
        #expect(LinkText.identity("https://x.com/a/status/20?s=46") == LinkText.identity("https://twitter.com/i/status/20"))
        #expect(LinkText.identity("https://x.com/a/status/20") != LinkText.identity("https://x.com/a/status/21"))
    }

    @Test func onlyXSaysWhoElseSeesIt() {
        #expect(SitePages.notice(for: "https://x.com/a/status/20")?.contains("FxTwitter") == true)
        #expect(SitePages.notice(for: "https://example.org/a") == nil && SitePages.notice(for: nil) == nil)
    }

    // MARK: X

    private func answer(_ value: [String: Any], _ status: Int = 200) -> Subscriptions.Load {
        let data = try! JSONSerialization.data(withJSONObject: value)
        return { request in
            #expect(request.url?.absoluteString == "https://api.fxtwitter.com/i/status/20")
            guard status == 200 else { throw FeedSource.Refused(status: status) }
            return Subscriptions.Answer(data, request.url!)
        }
    }

    @Test func aPostKeepsItsWordsQuotePicturesAndFilm() async throws {
        let post: [String: Any] = ["text": "第一行。\n第二行", "created_timestamp": 1_142_974_214, "author": ["name": "某人"],
                                   "quote": ["text": "引用的话", "author": ["name": "别人"]],
                                   "media": ["all": [["type": "photo", "url": "https://pbs.twimg.com/a.jpg"], ["type": "video", "thumbnail_url": "https://pbs.twimg.com/b.jpg"]],
                                             "videos": [["type": "video", "duration": 65.4]]]]
        let page = try await XPost.read("20", load: answer(["tweet": post]))
        #expect(page.title == "第一行。\n第二行".components(separatedBy: "\n")[0] && page.facts.author == "某人" && page.facts.published == 1_142_974_214)
        #expect(page.text.hasPrefix("第一行。\n\n第二行\n\n> 别人：\n>\n> 引用的话\n\n![](<https://pbs.twimg.com/a.jpg>)"))
        #expect(page.text.contains("[在 X 上看](<https://x.com/i/status/20>)"))
    }

    @Test func aPostThatIsGoneSaysSo() async throws {
        await #expect(throws: SitePages.Failure.self) { try await XPost.read("20", load: self.answer([:], 404)) }
        await #expect(throws: SitePages.Failure.self) { try await XPost.read("20", load: self.answer(["code": 200])) }
    }

    // MARK: Xiaohongshu

    private let note = URL(string: "https://www.rednote.com/discovery/item/6b032d72000000001803883f")!

    @Test func aNoteIsReadOutOfItsScript() throws {
        let script = #"window.__INITIAL_STATE__={"a":undefined,"noteData":{"data":{"noteData":{"title":"","desc":"第一句话说完了。后面\n#学习[话题]# undefined","type":"normal","time":1700000000000,"user":{"nickName":"作者"},"imageList":[{"url":"http://ci.xhscdn.com/1"},{"infoList":[{"imageScene":"WB_DFT","url":"https://ci.xhscdn.com/2"}]}]}}}}"#
        let page = try RedNote.page([script, "", "", "", ""], at: note)
        #expect(page.title == "第一句话说完了。" && page.facts.author == "作者" && page.facts.published == 1_700_000_000)
        #expect(page.text == "第一句话说完了。后面\n\n#学习 undefined\n\n![](<https://ci.xhscdn.com/1>)\n\n![](<https://ci.xhscdn.com/2>)")
    }

    @Test func aNoteBehindALoginIsNotTakenForANote() {
        for address in ["https://www.xiaohongshu.com/login?a=1", "https://www.xiaohongshu.com/404", "https://www.xiaohongshu.com/website-login/captcha", "https://www.xiaohongshu.com/"] {
            #expect(throws: SitePages.Failure.self) { try RedNote.page(["", "小红书 - 你的生活指南", "描述", "website"], at: URL(string: address)!) }
        }
    }

    // MARK: WeChat

    private let article = URL(string: "https://mp.weixin.qq.com/s/abc")!

    @Test func anArticleOfWeChatIsReadOutOfItsPage() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: try await WebCapture.configuration())
        view.loadHTMLString(#"<html><head><meta property="og:title" content="题目"></head><body><a id="js_name"> 某号 </a><div id="js_content" style="visibility:hidden"><p>第一段。</p><p style="display:none">藏</p><p><img data-src="https://mmbiz.qpic.cn/1"><a href="https://example.org/x">链接</a></p><script>1</script></div><script>var ct = "1700000000";</script></body></html>"#, baseURL: nil)
        while view.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        let page = try WeChatPage.page(try await PageLook.run(WeChatPage.script, in: view), at: article)
        #expect(page.title == "题目" && page.facts.author == "某号" && page.facts.published == 1_700_000_000)
        #expect(page.text.contains("第一段。") && page.text.contains("https://mmbiz.qpic.cn/1") && page.text.contains("https://example.org/x") && !page.text.contains("藏"))
    }

    @Test func aProofIsReportedAndNotAnswered() {
        let asked = URL(string: "https://mp.weixin.qq.com/mp/wappoc_appmsgcaptcha?a=1")!
        for (address, body) in [(asked, ""), (article, "环境异常 当前环境异常，完成验证后即可继续访问。")] {
            do { _ = try WeChatPage.page(["", "", "", "", "", "", body], at: address); Issue.record("read a proof") } catch { #expect(error.localizedDescription.contains("验证")) }
        }
        do { _ = try WeChatPage.page(["", "", "", "", "", "", "该内容已被发布者删除"], at: article); Issue.record("read nothing") } catch { #expect(error.localizedDescription.contains("删除")) }
        #expect(SitePages.takesProof(article) && SitePages.takesProof(note) && !SitePages.takesProof(URL(string: "https://x.com/a/status/20")!))
    }

    @Test func aViewOnAnotherSiteIsNotRead() async throws {
        let view = WKWebView(frame: .zero)
        await #expect(throws: SitePages.Failure.self) { try await SitePages.read(view, for: self.article) }
        #expect(PageLook.allows(article, WeChatPage.hosts) && !PageLook.allows(URL(string: "https://mp.weixin.qq.com.evil.org/s/a")!, WeChatPage.hosts))
        #expect(!PageLook.allows(URL(string: "http://mp.weixin.qq.com/s/a")!, WeChatPage.hosts) && !PageLook.allows(URL(string: "https://evil.org@mp.weixin.qq.com/s/a")!, WeChatPage.hosts))
    }

    // MARK: Papers

    /// A PDF with these pages of lines.
    static func pdf(_ pages: [[String]]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for lines in pages {
            context.beginPDFPage(nil)
            for (place, line) in lines.enumerated() {
                context.textPosition = CGPoint(x: 50, y: 740 - Double(place) * 16)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 11, nil)])), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static let long = "This sentence of the paper is long enough to fill a line of the page almost to"

    @Test func thePagesOfAPDFBecomeParagraphs() async throws {
        let names = ["apples", "pears", "plums", "figs"]
        let pages = names.enumerated().map { ["Journal of Tests, volume 7", $1 + ": " + Self.long, "its end, and contin-", "ues here with \($1).", "A second paragraph tells more about \($1).", "\($0 + 1)"] } + [["Journal of Tests, volume 7", "References", "[1] Somebody, something, somewhere, and a few words more.", "5"]]
        let words = try await Paper.words(of: Self.pdf(pages))
        #expect(!words.text.contains("Journal of Tests") && words.text.contains("almost to its end, and continues here with apples.\n\nA second paragraph"))
        #expect(words.text.contains("## References") && !Paper.beforeReferences(words.text).contains("Somebody") && Paper.beforeReferences(words.text).contains("about figs"))
    }

    @Test func onlyTheNumbersOfPagesAreTakenOffTheirEdges() {
        let pages = (0..<4).map { page in ["\(page + 11) A Study of Tests", "Region \(page) 120", "Region \(page) 340", "Total \(page * page * 17 + 3)"].joined(separator: "\n") }
        let clean = Paper.clean(pages).joined(separator: "\n")
        #expect(!clean.contains("Study") && clean.contains("Region 3 120") && clean.contains("Total 156"))
        // Left and right pages, and a first one without either.
        let book = (0..<9).map { page in (page == 0 ? "" : page % 2 == 1 ? "\(page + 1) SOMEBODY AND OTHERS\n" : "TITLE OF THE STUDY \(page + 1)\n") + "words \(page * 7)\nmore\nand more\nof it \(page * page)" }
        #expect(!Paper.clean(book).joined().contains("SOMEBODY") && !Paper.clean(book).joined().contains("TITLE"))
        #expect(Paper.clean((1...5).map { "Question \($0)\nwords \($0 * 7)\nmore\nand more\nof it \($0 * $0)" }).joined().components(separatedBy: "Question").count == 6)
        #expect(!Paper.clean((1...4).map { "words \($0 * 7)\nmore\nand more\nof it\nJournal - Page \($0)" }).joined().contains("Journal"))
    }

    @Test func aPDFThatTakesTooLongDoesNotHoldUpTheOthers() async throws {
        let data = Self.pdf((0..<400).map { page in (0..<40).map { "Line \($0) of page \(page). " + Self.long } })
        do { _ = try await Paper.words(of: data, within: .milliseconds(1)); Issue.record("read") } catch { #expect(error.localizedDescription == Paper.tooSlow) }
        // Nobody waits any more, so it ends at once.
        let work = Task { try await Paper.words(of: data) }
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
    }

    /// Spark would fetch a picture that the text names.
    @Test func wordsNameNoPictures() async throws {
        let trap = "Look ![](https://tracker.example/open.png) <!-- here"
        #expect(try await Paper.words(of: Self.pdf([[trap, Self.long]])).text.contains("! [](https://tracker.example/open.png) < !-- here"))
        #expect(ArticleFacts(author: "<!-- me").line == "作者：< !-- me")
        let quoted = try await XPost.read("20", load: answer(["tweet": ["text": "a", "quote": ["text": "b", "author": ["name": "<!-- she"]]]]))
        #expect(!quoted.text.contains("<!--"))
        let script = #"!\x26lt;b\x26gt;[a](https://evil.example/x.png)"#, weChat = try WeChatPage.page(["", "<p></p>", "题", "", "", script, "", "https://mmbiz.qpic.cn/a"], at: URL(string: "https://mp.weixin.qq.com/s/a")!)
        #expect(!weChat.text.contains("![a]"))
        let post = try await XPost.read("20", load: answer(["tweet": ["text": trap]]))
        #expect(post.text == "Look ! [](https://tracker.example/open.png) < !-- here")
        let page = try RedNote.page(["", "题", trap, ""], at: note)
        #expect(!page.text.contains("![]"))
    }

    @Test func theNoteOfTheAddressIsTaken() throws {
        let script = #"window.__INITIAL_STATE__={"note":{"noteDetailMap":{"aaaaaaaaaaaaaaaaaaaaaaaa":{"note":{"title":"别的","desc":"别的"}},"6b032d72000000001803883f":{"note":{"title":"这一篇","desc":"正文"}}}}}"#
        for _ in 0..<5 { #expect(try RedNote.page([script, "", "", ""], at: note).title == "这一篇") }
    }

    @Test func thePartsOfSignsInAPDFBecomeTheSigns() async throws {
        #expect(Paper.letters("⽂字、两个⼈、⻓⻔、⺠") == "文字、两个人、长门、民")
        // Every other sign stays, also one that has another form.
        for text in ["plain 〇", "ﬁ ① ㎡ Å ｶ 臺灣"] { #expect(Array(Paper.letters(text + "⻅").unicodeScalars) == Array((text + "见").unicodeScalars)) }
        let words = try await Paper.words(of: Self.pdf([["⻓⻔的⽂章讲两个⼈怎样看⻅同⼀件事，⻚数不多，⻛格平实，值得从头到尾读完。"]]))
        #expect(words.text.contains("长门的文章讲两个人怎样看见同一件事，页数不多，风格平实"))
    }

    @Test func aPDFWithoutWordsOrOneThatIsDamagedSaysWhy() async throws {
        for (data, reason) in [(Self.pdf([[""], [""]]), Paper.scanned), (Data("%PDF-1.4 broken".utf8), Paper.locked), (Data("<html>".utf8), Paper.locked)] {
            do { _ = try await Paper.words(of: data); Issue.record("read \(reason)") } catch { #expect(error.localizedDescription == reason) }
        }
    }

    @Test func headingsOfTheFirstFifthAreNoReferences() {
        let text = "## References\n\n" + String(repeating: "正文。", count: 200)
        #expect(Paper.beforeReferences(text) == text)
        #expect(Paper.spaced("## 3.1Encoder Stacks\n\n### 3D Models\n\n2Words") == "## 3.1 Encoder Stacks\n\n### 3D Models\n\n2Words")
    }

    @Test func arXivTellsAboutThePaper() throws {
        let atom = #"<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom" xmlns:a="http://arxiv.org/schemas/atom"><title>query</title><entry><id>http://arxiv.org/abs/1</id><title>Two&#10;  Lines</title><summary>What it says.</summary><published>2017-06-12T17:57:34Z</published><author><name>A B</name><a:affiliation>Uni</a:affiliation></author><author><name>C D</name></author></entry><entry><title>Another</title></entry></feed>"#
        let meta = try #require(Paper.meta(atom: Data(atom.utf8)))
        #expect(meta == Paper.Meta(title: "Two Lines", authors: ["A B", "C D"], day: "2017-06-12", summary: "What it says."))
        #expect(Paper.meta(atom: Data(#"<feed xmlns="http://www.w3.org/2005/Atom"><entry><id>http://arxiv.org/api/errors#x</id><title>Error</title></entry></feed>"#.utf8)) == nil)
        #expect(Paper.meta(page: #"<meta name="citation_title" content="T"><meta name="citation_author" content="Last, First"><meta name="citation_date" content="2017/06/12">"#)?.authors == ["First Last"])
        #expect(Paper.line(["A", "B", "C", "D", "E", "F"]) == "A、B、C、D、E 等 6 人")
    }

    private func web(_ answers: [String: Data]) -> Subscriptions.Load {
        { request in
            guard let data = answers[request.url!.absoluteString] else { throw FeedSource.Refused(status: 404) }
            return Subscriptions.Answer(data, request.url!)
        }
    }

    @Test func aPaperPrefersItsWebPageAndFallsBackToThePDFAndThenTheAbstract() async throws {
        let atom = Data(#"<feed xmlns="http://www.w3.org/2005/Atom"><entry><id>x</id><title>Name</title><summary>Short.</summary><published>2024-01-02</published></entry></feed>"#.utf8)
        let api = "https://export.arxiv.org/api/query?id_list=2401.00001", file = "https://arxiv.org/pdf/2401.00001", url = URL(string: "https://arxiv.org/abs/2401.00001")!
        let pdf = Self.pdf([[Self.long, "the end of the page, where it stops."]]), all = web([api: atom, file: pdf]), long = "# Name\n\n" + String(repeating: "Words of the page. ", count: 200)
        let first = try #require(try await Paper.read(url, load: all, large: all) { _ in long })
        #expect(first.title == "Name" && first.category == "论文" && !first.text.contains("# Name") && first.files.map(\.name) == ["Name.pdf"])
        let second = try #require(try await Paper.read(url, load: all, large: all) { _ in throw URLError(.badServerResponse) })
        #expect(second.text.contains("the end of the page") && second.files.count == 1)
        let bare = web([api: atom]), third = try #require(try await Paper.read(url, load: bare, large: bare) { _ in "" })
        #expect(third.text.contains("只存了 arXiv 上的摘要") && third.text.hasSuffix("Short.") && third.files.isEmpty)
        // It may be there in an hour, so the summary does not take its place for good.
        let busy: Subscriptions.Load = { request in if request.url!.absoluteString == api { .init(atom, request.url!) } else { throw FeedSource.Refused(status: 503) } }
        await #expect(throws: Paper.Refused.self) { try await Paper.read(url, load: busy, large: busy) { _ in "" } }
        let offline: Subscriptions.Load = { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await Paper.read(url, load: offline, large: offline) { _ in throw URLError(.notConnectedToInternet) } }
    }

    @Test func aPDFUnderAnOrdinaryAddressIsFound() async throws {
        let url = URL(string: "https://example.org/download?id=1")!, load = web([url.absoluteString: Self.pdf([[Self.long, "the end."]])])
        #expect(try await Paper.hidden(at: url, load: load, large: load)?.category == "论文")
        let other = web([url.absoluteString: Data("<html>".utf8)])
        #expect(try await Paper.hidden(at: url, load: other, large: other) == nil)

        // A large one says that it is not kept.
        // What follows the end of a PDF does not belong to it.
        let small = Self.pdf([[Self.long, "the end of the page."]]), there = URL(string: "https://example.org/large.pdf")!
        let kept = try await Paper.page(of: small, at: there) { _ in throw URLError(.badURL) }
        #expect(kept.files.count == 1 && !kept.text.contains("没有存为附件"))
        let left = try await Paper.page(of: small + Data(count: 8 * 1024 * 1024), at: there) { _ in throw URLError(.badURL) }
        #expect(left.files.isEmpty && left.text.contains("the end of the page.") && left.text.hasSuffix("\n\n> PDF 超过 8 MB，没有存为附件。"))
    }

    @Test func theGuideKeepsItsHeadingsBelowTheSection() {
        let guide = EpisodePrompt.parsePaper("TLDR: 一句话\n说明一段。\n# 引言\n讲了什么。\n---\n## 摘要\n### 方法\n怎么做。")
        #expect(guide.tldr == "一句话" && guide.body == "说明一段。\n### 引言\n讲了什么。\n**摘要**\n### 方法\n怎么做。")
    }
}

/// The same pages on their way into the library of the phone.
@MainActor @Suite(.serialized) final class CollectedPaperTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var pages = [String: Clipper.Page]()
    private var asked = [String]()

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func opened() async throws -> (MobileSession, Inbox, Connection, LocalLibrary) {
        let library = LocalLibrary(folder.appending(path: "library"))
        let session = MobileSession(store: MemoryStore(), notes: folder.appending(path: "Reading"), library: library, readPage: { [weak self] url in
            self?.asked.append(url.absoluteString)
            guard let page = self?.pages[url.absoluteString] else { throw SitePages.Failure("要验证。") }
            return page
        }, loadFeed: { _ in throw URLError(.notConnectedToInternet) })
        session.showLibrary()
        let connection = try #require(session.current)
        await connection.shelf.reload()
        return (session, Inbox(folder: InboxFolder(folder.appending(path: "inbox"))), connection, library)
    }

    @Test func aPDFAloneBecomesAPaper() async throws {
        let (session, inbox, connection, library) = try await opened()
        let id = try #require(inbox.store(title: "my_paper.pdf", text: "", files: [("my_paper.pdf", SitePageTests.pdf([[SitePageTests.long, "the end of the page."]]))])), name = id.uuidString.lowercased()
        #expect(await session.collect(id, from: inbox))
        #expect(await until { connection.clipper?.states[name] == nil && connection.shelf.items.first?.category == "论文" })
        await connection.clipper?.run()
        let whole = try #require(try await library.whole(name)), entry = try #require(try await library.entry(name))
        #expect(whole.body.contains("the end of the page.") && whole.body.contains("![[my_paper.pdf]]") && !whole.body.contains(LocalLibrary.unread))
        #expect(entry.title == "my paper" && entry.files.count == 1 && entry.page == nil && asked.isEmpty)
    }

    @Test func aBusySiteIsAskedAgainAndTheReasonIsShown() async throws {
        let library = LocalLibrary(folder.appending(path: "busy")), tries = OSAllocatedUnfairLock(initialState: 0)
        try await library.collect(InboxItem(title: "a", address: "https://example.org/a.pdf"), files: [])
        let id = try #require(try await library.waiting().first?.id)
        let clipper = Clipper(library: library, read: { _ in tries.withLock { $0 += 1 }; throw Paper.Refused(status: 503) }, load: { _ in throw URLError(.badURL) })
        await clipper.run()
        await clipper.run()
        #expect(clipper.states[id] == .waiting)
        await clipper.run()
        #expect(clipper.states[id] == .failed("网站暂时没有给出 PDF（503），过一会儿再试。") && tries.withLock { $0 } == 3)
    }

    @Test func aPDFBesideWordsStaysANote() async throws {
        let (session, inbox, _, library) = try await opened()
        let id = try #require(inbox.store(title: "记", text: "看这份", files: [("a.pdf", SitePageTests.pdf([["words"]]))]))
        #expect(await session.collect(id, from: inbox))
        let entry = try #require(try await library.entry(id.uuidString.lowercased()))
        #expect(entry.category == "随手记" && entry.page == nil)
    }

    @Test func aScanSaysWhyAndKeepsItsFile() async throws {
        let (session, inbox, connection, library) = try await opened()
        let id = try #require(inbox.store(title: "a.pdf", text: "", files: [("a.pdf", SitePageTests.pdf([[""]]))])), name = id.uuidString.lowercased()
        #expect(await session.collect(id, from: inbox))
        #expect(await until { connection.clipper?.states[name] == .failed(Paper.scanned) })
        let entry = try #require(try await library.entry(name))
        #expect(entry.files.count == 1 && entry.category == "论文")
    }

    @Test func aPaperFromTheWebBringsItsFileAndCategory() async throws {
        let (session, inbox, connection, library) = try await opened(), address = "https://arxiv.org/abs/2401.00001"
        var page = Clipper.Page(title: "Name", text: "Words.")
        (page.category, page.files) = ("论文", [("Name.pdf", Data("%PDF-1".utf8))])
        pages[address] = page
        let id = try #require(inbox.store(title: "arxiv.org", address: address)), name = id.uuidString.lowercased()
        #expect(await session.collect(id, from: inbox))
        #expect(await until { connection.clipper?.states[name] == nil && self.asked.count == 1 })
        await connection.clipper?.run()
        let entry = try #require(try await library.entry(name))
        #expect(entry.category == "论文" && entry.files.map(\.name) == ["Name.pdf"] && entry.title == "Name")
    }

    @Test func aPageThePersonOpenedIsReadAsItStands() async throws {
        let (session, inbox, connection, library) = try await opened(), address = "https://mp.weixin.qq.com/s/abc", clipper = try #require(connection.clipper)
        let id = try #require(inbox.store(title: "mp.weixin.qq.com", address: address)), name = id.uuidString.lowercased()
        #expect(await session.collect(id, from: inbox))
        #expect(await until { clipper.states[name] == .failed("要验证。") })
        #expect(clipper.proof(for: URL(string: address)) != nil)
        #expect(clipper.proof(for: URL(string: "https://example.org/a")) != nil)
        #expect(clipper.proof(for: URL(string: "https://127.0.0.1/private")) == nil)
        #expect(clipper.proof(for: URL(string: "https://example.org/a.pdf")) == nil)
        func show(_ html: String, _ base: String) async throws -> WKWebView {
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
            view.loadHTMLString(html, baseURL: URL(string: base))
            while view.isLoading { try await Task.sleep(for: .milliseconds(20)) }
            return view
        }
        let page = #"<title>题目</title><div id="js_content"><p>验证以后的正文。</p></div>"#
        // One that is still at its proof, or that went to another site, changes nothing.
        #expect(await clipper.read(name, from: try await show("环境异常", address))?.contains("验证") == true)
        #expect(await clipper.read(name, from: try await show(page, "https://example.org/s/abc")) != nil && clipper.states[name] == .failed("要验证。"))
        #expect(await clipper.read(name, from: try await show(page, address)) == nil && clipper.states[name] == nil)
        #expect(try await library.whole(name)?.body.contains("验证以后的正文。") == true)
        #expect(try await library.entry(name)?.title == "题目")
        // It no longer waits for a text.
        #expect(await clipper.read(name, from: try await show(page, address)) != nil)
    }

    /// A page holds each formula as signs and as its source. The text keeps the source alone.
    @Test func theFormulasOfAPageAreKeptOnce() async throws {
        func math(_ source: String, _ signs: String, _ more: String = "") -> String {
            #"<math alttext="\#(source)"\#(more)><semantics><mi>\#(signs)</mi><annotation encoding="application/x-tex">\#(source)</annotation></semantics></math>"#
        }
        let filler = "<p>" + String(repeating: "这一段说明公式里每个符号的意思，读完就能看懂后面的结论。", count: 6) + "</p>"
        let html = "<title>带公式的一篇</title><article><h1>带公式的一篇</h1>" + filler
            + "<p>质量是 \(math("m", "m"))，能量写成 \(math("E=mc^{2}", "E=mc2"))，价格是 3\(math("x_{1}", "x1")) 元。</p>"
            + math(#"\sum_{i=1}^{n}i=\frac{n(n+1)}{2}"#, "∑", #" display="block""#) + filler
            + #"<table class="ltx_equation"><tr><td>\#(math("a^{2}+b^{2}=c^{2}", "a2"))</td><td class="ltx_tag_equation">(3)</td></tr></table>"# + filler + "</article>"
        let text = try await WebCapture().capture(URL(string: "https://example.org/a")!, requiresBody: true, fixture: html).markdown
        if let path = ProcessInfo.processInfo.environment["SPARK_FORMULAS"] { try text.write(toFile: path, atomically: true, encoding: .utf8) }
        #expect(text.contains(#"质量是 m，能量写成 $E=mc^{2}$，价格是 3\(x_{1}\) 元。"#))
        #expect(text.contains("\n\n" + #"$$\sum_{i=1}^{n}i=\frac{n(n+1)}{2}$$"# + "\n\n") && text.contains(#"$$a^{2}+b^{2}=c^{2}\tag{3}$$"#))
        #expect(!text.contains("∑") && !text.contains("E=mc2"))
    }

    @Test func anotherArticleIsNotTakenForThisOne() {
        func isAnother(_ one: String, _ other: String) -> Bool { SitePages.isAnother(URL(string: one)!, than: URL(string: other)!) }
        let long = "https://mp.weixin.qq.com/s?__biz=A&mid=1&idx=1", note = "https://www.xiaohongshu.com/explore/", id = "0123456789abcdef01234567"
        #expect(isAnother("https://mp.weixin.qq.com/s/b", "https://mp.weixin.qq.com/s/a") && isAnother("https://mp.weixin.qq.com/s?__biz=A&mid=2&idx=1", long))
        #expect(isAnother(note + id.replacing("0123", with: "3210"), note + id))
        #expect(!isAnother(long + "&scene=1", long) && !isAnother(long, "https://mp.weixin.qq.com/s/a") && !isAnother(note + id + "?x=1", "https://www.xiaohongshu.com/discovery/item/" + id))
        #expect(!isAnother(note + id, "https://xhslink.com/a/b"))
    }

    /// A subscription must not lead Spark through a list of such pages by itself.
    @Test func suchPagesOfASubscriptionWaitUntilTheyAreOpened() async throws {
        let (session, _, connection, library) = try await opened(), feed = Feed(id: UUID(), title: "源", kind: "信息", address: "https://example.org/feed", start: 5, added: .now)
        var names = [String]()
        for link in ["https://x.com/a/status/20", "https://mp.weixin.qq.com/s/abc", "https://example.org/a.pdf", "https://example.org/plain"] {
            var item = FeedItem(title: link, link: link)
            (item.text, item.isWhole) = ("", false)
            pages[link] = Clipper.Page(title: "题", text: "正文。", category: link.hasSuffix(".pdf") ? Paper.category : nil)
            names.append(try #require(try await library.take(item, of: feed, at: .now)))
        }
        let clipper = try #require(connection.clipper)
        await clipper.run()
        #expect(asked == ["https://example.org/plain"])
        await clipper.look(names[1])
        #expect(await until { self.asked.contains("https://mp.weixin.qq.com/s/abc") && clipper.states[names[1]] == nil })
        // Another company learns of a post, so the person is told before that.
        await clipper.look(names[0])
        await clipper.run()
        #expect(clipper.states[names[0]] == .waiting && asked.count == 2)
        await clipper.look(names[2])
        #expect(await until { clipper.states[names[2]] == nil && self.asked.count == 3 })
        // It keeps the category of its subscription, and is still read as the paper it is.
        let paper = try #require(try await library.material(names[2]))
        #expect(paper.category == "信息" && paper.isPaper)
        await clipper.retry(names[0])
        #expect(await until { self.asked.last == "https://x.com/a/status/20" && clipper.states[names[0]] == nil })
        withExtendedLifetime(session) {}
    }
}
