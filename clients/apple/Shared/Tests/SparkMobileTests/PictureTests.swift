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
        func set(_ files: [String: Data]) { self.files = files }
        nonisolated var load: Subscriptions.Load { { try await self.answer($0) } }
        private func answer(_ request: URLRequest) throws -> (data: Data, address: URL) {
            asked.append(request)
            guard let data = files[request.url!.absoluteString] else { throw URLError(.fileDoesNotExist) }
            return (data, request.url!)
        }
    }

    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-pictures-" + UUID().uuidString)
    private let web = Web()
    private var text = ""
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private nonisolated static func picture(_ width: Int, _ height: Int, noisy: Bool = false) -> Data {
        let page = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if noisy {
            let bytes = page.data!.assumingMemoryBound(to: UInt8.self)
            var value: UInt32 = 7
            for index in 0..<(width * height * 4) { value = value &* 1_664_525 &+ 1_013_904_223; bytes[index] = index % 4 == 3 ? 255 : UInt8(value >> 24) }
        } else { page.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); page.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
        let data = NSMutableData(), target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, page.makeImage()!, nil)
        _ = CGImageDestinationFinalize(target)
        return data as Data
    }

    private func session(_ send: @escaping SparkTransport.Send = FakeService().send) -> MobileSession {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { [weak self] _ in ("题目", self?.text ?? "") }, loadFeed: web.load, send: send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.showLibrary()
        return session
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
        await web.set(["https://a.example/1.png": small, "https://a.example/big.png": Self.picture(2400, 1200, noisy: true), "https://a.example/dot.png": Self.picture(1, 1)])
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
        let source = try #require(CGImageSourceCreateWithData(whole.files.first { $0.name == "图片-2.jpg" }!.data as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 2400)
        #expect(clipper.notes[name]?.contains("2 张") == true)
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
            files["https://a.example/\(number).png"] = Self.picture(500, 280, noisy: true)
            text += "![](<https://a.example/\(number).png>)\n\n"
        }
        await web.set(files)
        let taken = await PagePictures(load: web.load).take(text, beside: [.init(name: "图片-1.png", digest: "", size: 6_000_000)], isNew: true)
        #expect(taken.files.reduce(0) { $0 + $1.data.count } <= InboxFolder.maxBytes - 6_000_000)
        #expect(!taken.files.isEmpty && !taken.files.contains { $0.name == "图片-1.png" })
        #expect(taken.files.count + taken.missing == 30)
        #expect(await web.asked.count == PagePictures.most)
    }

    @Test func aPageThatNeverAnswersDoesNotHoldTheText() async {
        let slow: Subscriptions.Load = { _ in try await Task.sleep(for: .milliseconds(80)); throw URLError(.timedOut) }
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

    @Test func quotesInAnOrdinaryArticleStay() {
        #expect(shown("他说过一句话。\n\n> 引用的话。\n\n又一句。\n\n> 再引用。\n\n第三句。\n\n> 三。", .chinese) == nil)
        #expect(shown("One.\n\n> 一句引文。\n\nTwo.\n\nThree.\n\nFour.", .chinese) == nil)
        #expect(shown("One.\n\n> Quoted.\n\nTwo.\n\n> Quoted.", .chinese) == nil)
        #expect(shown("短い記事です。\n\n> 一篇短文。", .chinese) == ["一篇短文。"])
    }
}
