import CoreGraphics
import Foundation
import ImageIO
import SparkCore
import Testing
import UniformTypeIdentifiers
@testable import SparkMobile

/// Pictures of saved pages.
@MainActor @Suite final class PictureTests {
    private actor Web {
        var files = [String: Data]()
        private(set) var asked = [URLRequest]()
        /// The site whose pages alone may show the pictures.
        private var wanted: String?
        func shows(only site: String) { wanted = site }
        func set(_ files: [String: Data]) { self.files = files }
        nonisolated var load: Subscriptions.Load { { try await self.answer($0) } }
        private func answer(_ request: URLRequest) throws -> Subscriptions.Answer {
            asked.append(request)
            if let wanted, request.value(forHTTPHeaderField: "Referer") != wanted { throw FeedSource.Refused(status: 403) }
            guard let data = files[request.url!.absoluteString] else { throw URLError(.fileDoesNotExist) }
            return .init(data, request.url!)
        }
    }

    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-pictures-" + UUID().uuidString)
    private let web = Web()
    private var text = ""
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private nonisolated static func picture(_ width: Int, _ height: Int, noisy: Bool = false, seed: UInt32 = 7) -> Data {
        let page = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if noisy {
            let bytes = page.data!.assumingMemoryBound(to: UInt8.self)
            var value = seed
            for index in 0..<(width * height * 4) { value = value &* 1_664_525 &+ 1_013_904_223; bytes[index] = index % 4 == 3 ? 255 : UInt8(value >> 24) }
        } else { page.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); page.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
        let data = NSMutableData(), target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, page.makeImage()!, nil)
        _ = CGImageDestinationFinalize(target)
        return data as Data
    }

    private func session(_ send: @escaping SparkTransport.Send = FakeService().send) -> MobileSession {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { [weak self] _ in .init(title: "题目", text: self?.text ?? "") }, loadFeed: web.load, send: send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.showLibrary()
        return session
    }

    @Test func aPictureThatIsRefusedIsAskedForAgainWithTheNameOfTheSite() async {
        let address = "https://cdn.example/1.png"
        await web.set([address: Self.picture(50, 50)])
        await web.shows(only: "https://site.example/")
        let pictures = PagePictures(load: web.load)
        #expect(await pictures.take("![](\(address))", of: "https://site.example/post/7?a=b", beside: [], isNew: true).files.count == 1)
        #expect(await web.asked.map { $0.value(forHTTPHeaderField: "Referer") } == [nil, "https://site.example/"])
        let original = "开头\r\n- ![](\(address))\r\n结尾"
        let missing = await pictures.take(original, beside: [], isNew: true)
        #expect(missing.missing == 1 && missing.text == original && missing.files.isEmpty)
    }

    /// Two places that lay over each other ended the app, and again at every start.
    @Test func aLinkThatLooksLikeTheNextPictureDoesNoHarm() {
        let text = "[![](https://a.b/c.png)](x[![](https://a.b/d.png) end"
        #expect(PagePictures.references(in: text).map(\.address) == ["https://a.b/c.png"] && PagePictures.apart(text) == text)
    }

    @Test func onlyPicturesOfTheTextAreFound() {
        let text = """
        前 ![甲](<https://a.example/1.png>) 后

        [![乙](<https://a.example/2.png>)](<https://a.example/big>)

        `![码](https://a.example/3.png)` ![丙](https://a.example/4.png)

        ```
        ![码](<https://a.example/5.png>)
        ```

        ![自己的](attachments/图.png)
        """
        let found = PagePictures.references(in: text)
        #expect(found.map(\.address) == ["https://a.example/1.png", "https://a.example/2.png", "https://a.example/4.png"])
        #expect(text[found[1].range] == "[![乙](<https://a.example/2.png>)](<https://a.example/big>)")
    }

    @Test func aSavedPageKeepsItsPictures() async throws {
        let small = Self.picture(80, 60)
        let big = Self.picture(2400, 800, noisy: true)
        try #require(big.count > PagePictures.plain && big.count <= FeedSource.limit)
        await web.set(["https://a.example/1.png": small, "https://a.example/big.png": big, "https://a.example/dot.png": Self.picture(1, 1)])
        text = """
        开头

        ![甲](<https://a.example/1.png>)

        ![](<https://a.example/dot.png>)

        ![大](<https://a.example/big.png>)

        ![没有](<https://a.example/gone.png>)

        ![家里](<https://192.168.1.1/x.png>)

        ![甲](<https://a.example/1.png>)
        """
        let session = session(), inbox = Inbox(folder: InboxFolder(root.appending(path: "Inbox")))
        let id = try #require(inbox.store(title: "a.example", address: "https://a.example/story")), name = id.uuidString.lowercased()
        #expect(await session.collect(id, from: inbox))
        let clipper = try #require(session.local?.clipper)
        #expect(await until { clipper.notes[name] != nil })
        let whole = try #require(try await session.library?.whole(name))
        #expect(whole.body.components(separatedBy: "![甲](<图片-1.png>)").count == 3)
        #expect(whole.body.contains("![大](<图片-2.jpg>)") && whole.body.contains("![没有](<https://a.example/gone.png>)") && !whole.body.contains("dot.png"))
        #expect(whole.files.first { $0.name == "图片-1.png" }?.data == small && whole.files.count == 2)
        #expect(whole.files.map(\.name) == ["图片-1.png", "图片-2.jpg"])
        let largeFile = try #require(whole.files.first { $0.name == "图片-2.jpg" })
        let source = try #require(CGImageSourceCreateWithData(largeFile.data as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 2400)
        #expect(clipper.notes[name]?.contains("2张") == true)
        let asked = await web.asked
        // Nothing at home is asked, and nobody learns from where.
        #expect(asked.count == 4 && asked.allSatisfy { $0.url?.host() == "a.example" && $0.value(forHTTPHeaderField: "Referer") == nil && $0.value(forHTTPHeaderField: "Cookie") == nil })

        // Asked for once more, and only what is missing.
        await web.set(["https://a.example/gone.png": small])
        await clipper.fetchPictures(name)
        let again = try #require(try await session.library?.whole(name))
        #expect(again.body.contains("![没有](<图片-2.png>)") && again.files.count == 3)
        let page = try #require(session.local).page(kind: .doc, id: name, title: "", updated: 0)
        await page.open()
        await page.loadPictures()
        #expect(page.files["图片-1.png"] == small && page.hasWebPictures)
    }

    @Test func picturesTogetherStayBelowTheLimit() async throws {
        var files = [String: Data](), text = ""
        for number in 0..<30 {
            files["https://a.example/\(number).png"] = Self.picture(500, 280, noisy: true, seed: UInt32(number + 1))
            text += "![](<https://a.example/\(number).png>)\n\n"
        }
        await web.set(files)
        let taken = await PagePictures(load: web.load).take(text, beside: [.init(name: "图片-1.png", digest: "", size: 6_000_000)], isNew: true)
        #expect(taken.files.reduce(0) { $0 + $1.data.count } <= InboxFolder.maxBytes - 6_000_000)
        #expect(!taken.files.isEmpty && !taken.files.contains { $0.name == "图片-1.png" })
        #expect(taken.files.count + taken.missing == 30)
        #expect(await web.asked.count == PagePictures.most)
    }

    @Test func picturesInsideOtherTextGetAPlaceOfTheirOwn() async throws {
        await web.set(["https://a.example/1.png": Self.picture(80, 60)])
        let picture = "![图](<https://a.example/1.png>)", pictures = PagePictures(load: web.load)
        let taken = await pictures.take("- 一 \(picture)\n- 二\n\n后面\n\n> 引用 \(picture)\n> 下一行\n\n> \(picture)", beside: [], isNew: true)
        let own = "![图](<图片-1.png>)"
        #expect(taken.text == "- 一 \n- 二\n\n\(own)\n\n后面\n\n> 引用 \n> 下一行\n> \n> \(own)\n\n> \(own)")
        // There the notes count the paragraphs.
        let later = await pictures.take("- 一 \(picture)\n\n\(picture)", beside: [], isNew: false)
        #expect(later.text == "- 一 \(picture)\n\n\(own)")
    }

    @Test func marksWithoutWordsGoAndTheOrderStays() async {
        func apart(_ text: String) -> String { PagePictures.apart(text) }
        let a = "![A](<https://a.example/1.png>)", b = "![B](<https://a.example/2.png>)"
        #expect(apart("- \(a)\n- \(b)") == "\(a)\n\n\(b)")
        #expect(apart("## \(a)\n\n**\(a)**\n\n1. \(b)\n\n> *\(b)*") == "\(a)\n\n\(a)\n\n\(b)\n\n> \(b)")
        #expect(apart("| \(a) | 一 |\n|---|---|\n\n- 一 \(a)\n\n---\n\n```\n- \(a)\n```") == "| \(a) | 一 |\n|---|---|\n\n- 一 \(a)\n\n---\n\n```\n- \(a)\n```")
        await web.set(["https://a.example/1.png": Self.picture(80, 60), "https://a.example/2.png": Self.picture(60, 80)])
        let taken = await PagePictures(load: web.load).take("文 \(a)\r\n\(b)\r\n尾", beside: [], isNew: true)
        #expect(taken.text == "文 \n\n![A](<图片-1.png>)\n\n![B](<图片-2.png>)\n\n尾")
        // Nothing to store leaves the article as it is, and says so.
        await web.set(["https://a.example/1.png": Self.picture(16, 16)])
        let icon = await PagePictures(load: web.load).take("文\r\n\r\n\(a)", beside: [], isNew: false)
        #expect(icon.text == "文\r\n\r\n\(a)" && icon.note != nil)
    }

    @Test func onePageLoadsNoMoreThanItMay() async {
        let load: Subscriptions.Load = { [web] in _ = try? await web.load($0); throw URLError(.dataLengthExceedsMaximum) }
        let text = (0..<24).map { "![](<https://a.example/\($0).png>)" }.joined(separator: "\n\n")
        #expect(await PagePictures(load: load).take(text, beside: [], isNew: true).missing == 24)
        #expect(await web.asked.count == PagePictures.mostLoaded / FeedSource.limit)
    }

    @Test func aPictureInAQuoteIsLoadedToo() async throws {
        let small = Self.picture(80, 60)
        await web.set(["https://a.example/1.png": small])
        text = "正文\n\n> ![图](<https://a.example/1.png>)"
        let session = session(), inbox = Inbox(folder: InboxFolder(root.appending(path: "Inbox")))
        let id = try #require(inbox.store(title: "a.example", address: "https://a.example/story"))
        #expect(await session.collect(id, from: inbox))
        let page = try #require(session.local).page(kind: .doc, id: id.uuidString.lowercased(), title: "", updated: 0)
        for _ in 0..<200 where !page.showsPictures { await page.open(); try await Task.sleep(for: .milliseconds(20)) }
        await page.loadPictures()
        #expect(page.files["图片-1.png"] == small)
    }

    @Test func picturesOfAFeedKeepTheirAddress() {
        let html = #"<p>前<img src="/a.png" alt="一[张]图"></p><img src="https://t.example/x.gif" width="1" height="1"><p>笑<img class="wp-smiley" alt="😀" src="https://s.example/f.png"></p>"#
        #expect(FeedText.markdown(html, base: URL(string: "https://a.example/x")) == "前\n\n![一 张 图](<https://a.example/a.png>)\n\n笑😀")
        func text(_ html: String) -> String { FeedText.markdown(html, base: URL(string: "https://a.example/x")) }
        let picture = "![](<https://a.example/a.png>)"
        #expect(text(#"<p>前文 <a href="/b"><img src="/a.png">说明</a> 后文</p>"#) == "前文\n\n\(picture)\n\n[说明](<https://a.example/b>) 后文")
        #expect(text(#"<strong><img src="/a.png"></strong><h2><img src="/a.png">标题</h2>"#) == "\(picture)\n\n\(picture)\n\n## 标题")
        #expect(text(#"<ul><li><b><img src="/a.png"></b></li><li>二</li></ul>"#) == "\(picture)\n\n- 二")
    }

    @Test func aPageThatNeverAnswersDoesNotHoldTheText() async {
        let slow: Subscriptions.Load = { _ in try await Task.sleep(for: .seconds(60)); throw URLError(.timedOut) }
        let text = (0..<20).map { "![](<https://a.example/\($0).png>)" }.joined(separator: "\n\n")
        let taken = await PagePictures(load: slow, patience: .milliseconds(100)).take(text, beside: [], isNew: true)
        #expect(taken.missing == 20 && taken.text == text)
    }

    // MARK: Two languages

    private func shown(_ text: String, _ language: Bilingual.Language) -> [String]? {
        let blocks = ArticleBlock.parse(text)
        guard let both = Bilingual(blocks) else { return nil }
        return blocks.filter { both.shows($0.id, in: language) }.flatMap { language == .chinese ? both.body(of: $0) ?? [$0] : [$0] }.map {
            switch $0.kind {
            case .paragraph(let text): text
            case .heading(let level, let text): "\(level) \(text)"
            case .item(let text, let marker, _): marker + text
            case .quote: "quote"
            default: "other"
            }
        }
    }

    @Test func eitherLanguageStandsAlone() {
        let text = "## Title\n\n> 标题\n\nFirst one.\n\n> 第一段。\n\n- An item\n\n> 一项\n\n![图](a.png)\n\nNot translated."
        #expect(shown(text, .chinese) == ["2 标题", "第一段。", "•一项", "other", "Not translated."])
        #expect(shown(text, .original) == ["2 Title", "First one.", "•An item", "other", "Not translated."])
        #expect(shown(text, .both)?.count == 8)
        let blocks = ArticleBlock.parse(text), both = Bilingual(blocks)
        #expect(both?.visible(blocks[0].id, in: .chinese) == blocks[1].id && both?.visible(blocks[1].id, in: .original) == blocks[0].id)
        #expect(both?.visible(blocks[6].id, in: .chinese) == blocks[6].id)
    }

    @Test func whatHasNoTranslationStays() {
        let more = "\n\nA.\n\n> 甲。\n\nB.\n\n> 乙。\n\nC.\n\n> 丙。"
        #expect(shown("Before.\n\n> An English quote about 关系 and more words.\n\n> 一段译文。" + more, .chinese)?.prefix(2) == ["Before.", "quote"])
        #expect(shown("Before.\n\n> An English quote about 关系 and more words.\n\n> 一段译文。" + more, .original)?.prefix(2) == ["Before.", "quote"])
        #expect(shown("- One\n- Two\n\n> - 一\n> - 二" + more, .chinese)?.prefix(3) == ["•一", "•二", "甲。"])
        // Made on this phone: what stands above the text does not count.
        #expect(shown("原网页：https://a.example/x\n\n## 小结\n\n一段小结。\n\n## 整理稿\n\n*由 模型 整理。*\n\nHello.\n\n> 你好。", .chinese)?.last == "你好。")
    }

    @Test func addressesAndNamesDoNotHideATranslation() {
        let link = "(<https://www.example.com/articles/how-to-build-things>)"
        #expect(shown("See [this]\(link).\n\n> 见[这里]\(link)。\n\nClaude Code supports GitHub Actions.\n\n> Claude Code 支持 GitHub Actions。", .chinese)?.count == 2)
        #expect(shown((1...3).map { "第\($0)段，见[这里]\(link)。\n\n> 引用第\($0)句。" }.joined(separator: "\n\n"), .chinese) == nil)
    }

    @Test func quotesInAnOrdinaryArticleStay() {
        #expect(shown("他说过一句话。\n\n> 引用的话。\n\n又一句。\n\n> 再引用。\n\n第三句。\n\n> 三。", .chinese) == nil)
        #expect(shown("One.\n\n> 一句引文。\n\nTwo.\n\nThree.\n\nFour.", .chinese) == nil)
        #expect(shown("One.\n\n> Quoted.\n\nTwo.\n\n> Quoted.", .chinese) == nil)
        #expect(shown("他说过一句话。\n\nOne sentence only.\n\n> 只有一句。", .chinese) == nil)
        #expect(shown("短い記事です。\n\n> 一篇短文。", .chinese) == ["一篇短文。"])
    }
}

struct PicturesInTheTextTests {
    private func pictures(_ blocks: [ArticleBlock]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block.kind {
            case .image(_, let source): [source]
            case .quote(let inner): pictures(inner)
            default: []
            }
        }
    }

    @Test func aPictureDoesNotPartAParagraphFromItsTranslation() throws {
        let blocks = ArticleBlock.parse("The first paragraph is here ![](a.png) and goes on.\n\n> 第一段在这里，还在继续。")
        #expect(blocks.count == 3 && Bilingual(blocks) != nil)
    }

    @Test func linkedAndInlinePicturesAreDrawn() {
        let blocks = ArticleBlock.parse("[![标志](logo.png)](https://example.com)\n\n前面 ![图](<chart 1.png>) 后面。\n\n- 一项 ![[photo.jpg]]\n\n> 引文 [![x](https://example.com/x.png)](https://example.com)\n\n代码 `![no](no.png)` 不算。")
        #expect(pictures(blocks) == ["logo.png", "chart 1.png", "photo.jpg", "https://example.com/x.png"])
        // A line of nothing but pictures has no text left.
        if case .image = blocks[0].kind {} else { Issue.record("the linked picture stays a paragraph") }
        // Text keeps its words and its paragraph, so that marks stay where they are.
        #expect(blocks.contains { if case .paragraph(let text) = $0.kind { text == "前面 ![图](<chart 1.png>) 后面。" && $0.paragraph == 1 } else { false } })
        #expect(blocks.map(\.id) == Array(0..<blocks.count))
    }
}
