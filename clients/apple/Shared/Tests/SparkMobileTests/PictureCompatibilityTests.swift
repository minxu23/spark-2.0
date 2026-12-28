import CoreGraphics
import CoreText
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

    /// Black words on white, as in a table or a formula, and one line as in a chart.
    private static func drawing(_ words: [String], line: [CGFloat] = [], red: Bool = false, quality: Double? = nil,
                                width: CGFloat = 1080, height: CGFloat = 720) -> Data {
        let size = CGSize(width: width, height: height)
        let canvas = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        canvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        canvas.fill(CGRect(origin: .zero, size: size))
        for (i, text) in words.enumerated() {
            let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
            let string = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
            canvas.textPosition = CGPoint(x: 40, y: height - CGFloat(i + 1) * 48)
            CTLineDraw(CTLineCreateWithAttributedString(string), canvas)
        }
        if !line.isEmpty {
            canvas.setStrokeColor(red: red ? 0.8 : 0, green: red ? 0 : 0.2, blue: red ? 0 : 0.8, alpha: 1)
            canvas.setLineWidth(3)
            canvas.addLines(between: line.enumerated().map { CGPoint(x: 60 + CGFloat($0.offset) * 230, y: 40 + $0.element * 500) })
            canvas.strokePath()
        }
        let data = NSMutableData()
        let kind = quality == nil ? UTType.png : .jpeg
        let output = CGImageDestinationCreateWithData(data, kind.identifier as CFString, 1, nil)!
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(output, canvas.makeImage()!, options)
        precondition(CGImageDestinationFinalize(output))
        return data as Data
    }

    /// A screenshot of a large screen, full of small print. One line of it may be read as `digit`.
    private static func page(_ digit: String) -> Data {
        var words = (0..<28).map { "Revenue 20\(10 + $0)   \(1234 * ($0 + 3))   \(17 + $0)%" }
        words[7] = "Revenue 2017   1234\(digit)67   24%"
        return drawing(words.map { Array(repeating: $0, count: 4).joined(separator: "      ") }, width: 2160, height: 1440)
    }

    /// A smaller file of the same picture, as a site makes it.
    private static func resized(_ data: Data, _ scale: CGFloat, quality: Double) -> Data {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        let width = Int(CGFloat(image.width) * scale), height = Int(CGFloat(image.height) * scale)
        let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let copy = NSMutableData()
        let output = CGImageDestinationCreateWithData(copy, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(output, canvas.makeImage()!, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        precondition(CGImageDestinationFinalize(output))
        return copy as Data
    }

    private static let table = (0..<8).map { "Revenue 20\(10 + $0)   \(1234 * ($0 + 3))   \(17 + $0)%" }

    @Test func picturesThatOnlyLookAlikeStayApart() {
        var digit = Self.table
        digit[3] = digit[3].replacingOccurrences(of: "7404", with: "7464")
        let line: [CGFloat] = [0.1, 0.3, 0.2, 0.6, 0.9]
        let pairs: [(String, Data, Data)] = [
            ("tables", Self.drawing(Self.table), Self.drawing((0..<8).map { "Gross margin \($0)   \(8765 * ($0 + 1))  \(61 - $0)%" })),
            ("one digit", Self.drawing(Self.table), Self.drawing(digit)),
            ("one digit in a smaller file", Self.drawing(Self.table), Self.resized(Self.drawing(digit), 0.6, quality: 0.8)),
            ("one digit on a large page", Self.page("3"), Self.page("8")),
            ("lines", Self.drawing(["Fig A"], line: line), Self.drawing(["Fig A"], line: line.reversed())),
            ("captions", Self.drawing(["Fig A 2024"], line: line), Self.drawing(["Fig A 2025"], line: line)),
            ("colors", Self.drawing(["Fig A"], line: line), Self.drawing(["Fig A"], line: line, red: true)),
            ("formulas", Self.drawing(["E = mc2 + k"], height: 300), Self.drawing(["F = ma - 3b"], height: 300)),
            ("long pictures", Self.drawing(Self.table, height: 12_000), Self.drawing(digit, height: 12_000))
        ]
        for (name, one, two) in pairs {
            #expect(PagePictureSource.duplicates(keys: ["one", "two"], data: ["one": one, "two": two]).isEmpty, "\(name)")
        }
    }

    @Test func aCompressedOrSmallerCopyStillSharesOneFile() {
        let table = Self.drawing(Self.table), curve = Self.drawing([], line: [0.1, 0.9, 0.3, 0.7, 0.5])
        let photo = Self.shading(1080)
        for (name, original, copy) in [("compressed table", table, Self.resized(table, 1, quality: 0.8)),
                                       ("compressed chart", curve, Self.resized(curve, 1, quality: 0.9)),
                                       ("smaller photo", photo, Self.resized(photo, 0.6, quality: 0.8))] {
            // The larger file stays, and of two with one size the first.
            #expect(PagePictureSource.duplicates(keys: ["original", "copy"], data: ["copy": copy, "original": original])
                    == ["copy": "original"], "\(name)")
        }
    }

    /// Soft changes of light and color, as in a photograph.
    private static func shading(_ side: Int) -> Data {
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let at = (y * side + x) * 4, u = Double(x) / Double(side), v = Double(y) / Double(side)
                pixels[at] = UInt8(128 + 100 * sin(u * 7) * cos(v * 5))
                pixels[at + 1] = UInt8(128 + 100 * sin((u + v) * 4))
                pixels[at + 2] = UInt8(40 + 180 * u * v)
            }
        }
        let image = pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        }
        let data = NSMutableData()
        let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(output, image, nil)
        precondition(CGImageDestinationFinalize(output))
        return data as Data
    }

    @Test func aClipKeepsBothTablesAndTheirPlaces() async throws {
        let one = Self.drawing(Self.table), two = Self.drawing(Self.table.reversed())
        let pictures = PagePictures(load: { request in .init(request.url!.lastPathComponent == "one" ? one : two, request.url!) })
        let taken = await pictures.take("![](<https://pictures.example/one>)\n\n![](<https://pictures.example/two>)", beside: [], isNew: true)
        #expect(taken.files.map(\.data) == [one, two] && taken.missing == 0)
        #expect(taken.text == "![](<图片-1.png>)\n\n![](<图片-2.png>)")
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
