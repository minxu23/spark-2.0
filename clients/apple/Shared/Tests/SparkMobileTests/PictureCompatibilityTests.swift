import CoreGraphics
import Foundation
import ImageIO
import SparkCapture
import Testing
import UniformTypeIdentifiers
@testable import SparkMobile

@MainActor
struct PictureCompatibilityTests {
    private actor Requests {
        var seen = [URLRequest]()
        func add(_ value: URLRequest) { seen.append(value) }
    }

    /// A sharp pattern which gives the same luminance sample at different scales.
    private static func image(_ side: Int, horizontal: Bool = false) -> Data {
        let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        canvas.setFillColor(gray: 0.2, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: side, height: side))
        canvas.setFillColor(gray: 0.8, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: horizontal ? side : side / 2, height: horizontal ? side / 2 : side))
        let data = NSMutableData()
        let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(output, canvas.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(output))
        return data as Data
    }

    @Test func signedRedNotePicturesRefreshByFileIDAndKeepOneAttachment() async throws {
        let page = "https://www.xiaohongshu.com/explore/6b032d72000000001803883f?note=private"
        let old = "https://ci.xhscdn.com/1234567890abcdefghijkl!old?s=expired"
        let new = "https://cdn.rednotecdn.com/p/1234567890abcdefghijkl!new?s=valid"
        let different = "https://cdn.rednotecdn.com/p/abcdef1234567890abcdef!new?s=valid"
        let html = """
        <script>window.__INITIAL_STATE__={"noteData":{"data":{"noteData":{"imageList":[{"url":"\(different)"},{"urlDefault":"\(new)"}]}}}}</script>
        """
        let image = Self.image(128), asks = Requests()
        let pictures = PagePictures(load: { request in
            await asks.add(request)
            switch request.url!.absoluteString {
            case page: return .init(Data(html.utf8), request.url!)
            case new: return .init(image, request.url!)
            default: throw FeedSource.Refused(status: 403)
            }
        })
        let taken = await pictures.take("![](<\(old)>)\n\n说明\n\n![](<\(old)>)", of: page, beside: [], isNew: false)
        #expect(taken.files.map(\.data) == [image])
        #expect(taken.text == "![](<图片-1.png>)\n\n说明\n\n![](<图片-1.png>)")
        let requests = await asks.seen
        #expect(requests.map { $0.url?.absoluteString ?? "" } == [old, old, page, new])
        try #require(requests.count == 4)
        #expect(requests[1].value(forHTTPHeaderField: "Referer") == "https://www.xiaohongshu.com/")
        #expect(requests[2].value(forHTTPHeaderField: "User-Agent")?.contains("iPhone") == true)
    }

    @Test func weChatPrefersOriginalAndFallsBackOnlyForItsOwnCDN() async throws {
        let one = "https://mmbiz.qpic.cn/mmbiz_png/one"
        let two = "https://mmbiz.qlogo.cn/mmbiz_png/two"
        let ordinary = "https://pictures.example/mmbiz_png/three/0"
        let first = Self.image(128), second = Self.image(128, horizontal: true), asks = Requests()
        let loader: Subscriptions.Load = { request in
            await asks.add(request)
            switch request.url!.absoluteString {
            case one + "/0": throw FeedSource.Refused(status: 404)
            case two + "/0": throw URLError(.dataLengthExceedsMaximum)
            case one + "/640": return .init(first, request.url!)
            case two + "/640": return .init(second, request.url!)
            default: throw FeedSource.Refused(status: 404)
            }
        }
        let input = [one + "/640?tp=webp", one + "/640", one + "/0", two + "/0", ordinary]
            .map { "![](<\($0)>)" }.joined(separator: "\n\n")
        let taken = await PagePictures(load: loader).take(input, beside: [], isNew: true)
        let urls = await asks.seen.compactMap { $0.url?.absoluteString }
        #expect(taken.files.map(\.data) == [first, second] && taken.missing == 1)
        #expect(taken.text.contains(ordinary))
        for base in [one, two] {
            let original = try #require(urls.firstIndex(of: base + "/0"))
            let thumbnail = try #require(urls.firstIndex(of: base + "/640"))
            #expect(original < thumbnail)
        }
        #expect(Set(urls) == [one + "/0", one + "/640", two + "/0", two + "/640", ordinary])
    }

    @Test func exactAndScaledImagesShareTheLargestFileAcrossParagraphs() async throws {
        let small = Self.image(128), large = Self.image(256), other = Self.image(128, horizontal: true)
        let fixtures = ["small": small, "copy": small, "third": small, "large": large, "other": other]
        let pictures = PagePictures(load: { request in
            guard let url = request.url, let data = fixtures[url.lastPathComponent] else { throw URLError(.badURL) }
            return .init(data, url)
        })
        let input = ["small", "copy", "third", "large", "other", "再看这一张。", "small"].map {
            $0 == "再看这一张。" ? $0 : "![\($0)](<https://pictures.example/\($0)>)"
        }.joined(separator: "\n\n")
        let taken = await pictures.take(input, beside: [], isNew: true)
        #expect(taken.files.map(\.data) == [large, other])
        let blocks = taken.text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        #expect(blocks == ["![small](<图片-1.png>)", "![other](<图片-2.png>)", "再看这一张。", "![small](<图片-1.png>)"])

        try #require(large.count > small.count)
        let existing = LocalLibrary.Entry.File(name: "existing.pdf", digest: "", size: InboxFolder.maxBytes - small.count)
        let fallback = await pictures.take(input, beside: [existing], isNew: true)
        #expect(fallback.files.map(\.data) == [small] && fallback.missing == 1)
        #expect(fallback.text.components(separatedBy: "![small](<图片-1.png>)").count == 3)
        #expect(fallback.text.contains("![other](<https://pictures.example/other>)"))
    }

    private static let html = """
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
    <article><p>前面的正文。</p>
    <img src="data:image/gif;base64,AA" srcset="/small.png 320w, /resize,w_900,fit_cover/large.png 900w" alt="头图">
    <img src="data:image/gif;base64,AA" data-srcset="/small.png 1x, /double.png 2x">
    <div class="post-photo" data-src="https://images.example/lazy.png"></div>
    <p>后面的正文。</p></article>
    """

    @Test func feedChoosesSrcsetAndRendersLazyContainers() {
        let markdown = FeedText.markdown(Self.html, base: URL(string: "https://news.example/story"))
        #expect(markdown == """
        前面的正文。

        ![头图](<https://news.example/resize,w_900,fit_cover/large.png>)

        ![](<https://news.example/double.png>)

        ![](<https://images.example/lazy.png>)

        后面的正文。
        """)
    }

    @Test func captureChoosesSrcsetAndRendersLazyContainersInAFixture() async throws {
        let page = try await WebCapture().capture(URL(string: "https://news.example/story")!, fixture: Self.html)
        for address in ["https://news.example/resize,w_900,fit_cover/large.png", "https://news.example/double.png",
                        "https://images.example/lazy.png"] {
            #expect(page.markdown.contains("](<\(address)>)"))
        }
        #expect(!page.markdown.contains("/small.png") && !page.markdown.contains("data:image"))
        #expect(page.markdown.hasPrefix("前面的正文。\n\n![头图]") && page.markdown.hasSuffix("\n\n后面的正文。"))
        #expect(page.markdown == FeedText.markdown(Self.html, base: URL(string: "https://news.example/story")))
    }
}
