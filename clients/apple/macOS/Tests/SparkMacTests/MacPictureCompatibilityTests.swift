import CoreGraphics
import Foundation
import SparkCore
import enum SparkMobile.RemovedPictures
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import SparkMac

@MainActor
struct MacPictureCompatibilityTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private static let name = "a123456789012345.png"
    private static let folder = "Spark/剪藏"

    private static func library(_ root: URL, imageURL: String, page: String? = nil) async throws -> LocalLibrary {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let location = try LibraryLocation(root)
        let front = page.map { "---\nurl: \($0)\n---\n" } ?? ""
        try LibraryWriter.write(location, path: folder + "/图文.md", text: front + "# 图文\n\n![](attachments/\(name))\n")
        let table = root.appendingPathComponent(folder).appendingPathComponent(".image-sources.json")
        try JSONEncoder().encode(["images": [name: imageURL]]).write(to: table)
        return try await LocalLibrary.load(LocalLibrary.scan(location))
    }

    @Test func refreshedRedNoteBackfillPublishesUnderTheLegacyName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("spark-picture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let page = "https://www.xiaohongshu.com/explore/6b032d72000000001803883f"
        let old = "https://a.xhscdn.com/1234567890abcdefghijkl!old?sign=expired"
        let fresh = "https://b.rednotecdn.com/1234567890abcdefghijkl!new?sign=valid"
        let other = "https://b.rednotecdn.com/abcdef1234567890abcdef!new?sign=valid"
        let html = """
        <script>window.__INITIAL_STATE__={"noteData":{"data":{"noteData":{"imageList":[{"url":"\(other)"},{"url":"\(fresh)"}]}}}}</script>
        """
        let library = try await Self.library(root, imageURL: old, page: page)
        let article = root.appendingPathComponent(Self.folder + "/图文.md")
        let before = try Data(contentsOf: article), png = Self.png
        let missing = PictureBackfill.scan(library)
        let report = await PictureBackfill.run(missing, load: { url in
            switch url.absoluteString {
            case old: throw URLError(.badServerResponse)
            case page: return Data(html.utf8)
            case fresh: return png
            default: Issue.record("Unrelated image requested: \(url)"); throw URLError(.badURL)
            }
        }, permits: { true }) { _, _ in }
        #expect(report.found == 1 && report.fetched == 1)
        let attachments = root.appendingPathComponent(Self.folder + "/attachments")
        #expect(try FileManager.default.contentsOfDirectory(atPath: attachments.path) == [Self.name])
        #expect(try Data(contentsOf: attachments.appendingPathComponent(Self.name)) == png)
        #expect(try Data(contentsOf: article) == before)
    }

    @Test func aWeChatThumbnailBackfillsTheOriginalMacPathAfterSizeOrStatusFailure() async throws {
        for error in [URLError.Code.dataLengthExceedsMaximum, .badServerResponse] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("spark-picture-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let original = "https://mmbiz.qpic.cn/mmbiz_png/one/0?wx_fmt=png"
            let thumbnail = "https://mmbiz.qpic.cn/mmbiz_png/one/640?wx_fmt=png"
            let library = try await Self.library(root, imageURL: original)
            let picture = try #require(PictureBackfill.scan(library).first?.picture), png = Self.png
            let bytes = try await picture.bytes(load: { url in
                if url.absoluteString == original { throw URLError(error) }
                if url.absoluteString == thumbnail { return png }
                throw URLError(.badURL)
            }, permits: { true })
            #expect(bytes == png)
            #expect(try Data(contentsOf: root.appendingPathComponent(picture.path)) == png)
        }
    }

    @Test func newMacClipUsesAllowedCDNAndPreservesDistantRepeats() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let source = URL(string: "https://mp.weixin.qq.com/s/news")!
        let image = "https://mmbiz.qpic.cn/article/image/0"
        let link = "![图](<"+image+">)"
        let other = "![乙](<https://mmbiz.qpic.cn/article/other/640>)"
        let outside = "![丙](<https://mmbiz.qpic.cn.example.org/article/image/0>)"
        let text = [link, other, "段落", link, outside].joined(separator:"\n\n")
        let bytes = try Self.makePNG(1)
        let saved = try await OfflineCapture.images(in:text,origin:source,path:"Spark/剪藏/文.md",library:library, fetch: { url,_,_ in
            #expect(url.host == "mmbiz.qpic.cn")
            if url.lastPathComponent == "0" { throw URLError(.badServerResponse) }
            #expect(url.lastPathComponent == "640")
            return OfflineCapture.Asset(data:bytes,ext:"png")
        })
        let name = OfflineCapture.Asset(data:bytes,ext:"png").name
        #expect(saved.text.components(separatedBy:name).count == 3)
        #expect(saved.text.contains(outside) && saved.text.contains("段落") && !saved.text.contains("![乙]"))
        #expect(try Data(contentsOf:root.appendingPathComponent("Spark/剪藏/"+name)) == bytes)
    }
    @Test func longWeChatClipStoresAllPicturesInYearAttachments() async throws {
        let root = try WorkflowTests().root()
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let url = URL(string: "https://mp.weixin.qq.com/s/test")!
        var filing = LinkFiling()
        #expect(filing.savesPictures(url))
        #expect(!filing.savesPictures(URL(string:"https://example.org")!))
        filing.weChatPictures = false
        #expect(!filing.savesPictures(url))
        let text = (1...27).map { "![](<https://mmbiz.qpic.cn/article/pic\($0)/0>)" }.joined(separator:"\n\n")
        let saved = try await OfflineCapture.images(in:text, origin:url, path:"Spark/剪藏/2026/文.md",library:library, fetch: { link,_,_ in
            let number = try #require(Int(link.path.split(separator: "/")[1].dropFirst(3)))
            return OfflineCapture.Asset(data: try Self.makePNG(number), ext: "png")
        })
        #expect(!saved.text.contains("https://") && saved.missing == 0)
        #expect(saved.text.components(separatedBy:"attachments/image-").count == 28)
        #expect(try FileManager.default.contentsOfDirectory(atPath:root.appendingPathComponent("Spark/剪藏/2026/attachments").path).count == 27)
    }
    @Test func aPictureThatWasTakenOutIsNotSavedAgain() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let logo = try Self.makePNG(3), chart = try Self.makePNG(4)
        RemovedPictures.add([SparkTransport.fingerprint(logo)], in: location.folder)
        let saved = try await OfflineCapture.images(in: "![](https://example.com/logo.png)\n\n![](https://example.com/chart.png)",
                                                    origin: URL(string: "https://example.com/a")!, path: "Spark/剪藏/文.md",
                                                    library: library, fetch: { url, _, _ in
            OfflineCapture.Asset(data: url.lastPathComponent == "logo.png" ? logo : chart, ext: "png")
        })
        #expect(!saved.text.contains("logo") && saved.missing == 0)
        #expect(saved.text.contains(OfflineCapture.Asset(data: chart, ext: "png").name))
    }
    @Test func anAddressThatWasTakenOutIsNotFetched() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        RemovedPictures.add(["https://example.com/logo.png"], in: location.folder)
        let chart = try Self.makePNG(5)
        let saved = try await OfflineCapture.images(in: "![](https://example.com/logo.png)\n\n![](https://example.com/chart.png)",
                                                    origin: URL(string: "https://example.com/a")!, path: "Spark/剪藏/文.md",
                                                    library: library, fetch: { url, _, _ in
            #expect(url.lastPathComponent == "chart.png")
            return OfflineCapture.Asset(data: chart, ext: "png")
        })
        #expect(!saved.text.contains("logo") && saved.missing == 0)
    }
    private nonisolated static func makePNG(_ number: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: Double(number) / 32, green: 0.5, blue: 0.75, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        let data = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(encoder))
        return data as Data
    }

    @Test func aNewRedNoteClipRefreshesAnExpiredImageByIdentity() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let site = URL(string: "https://www.xiaohongshu.com/explore/6b032d72000000001803883f")!
        let expired = "https://a.xhscdn.com/1234567890abcdefghijkl!old?sign=expired"
        let renewed = "https://b.rednotecdn.com/1234567890abcdefghijkl!new?sign=valid"
        let unrelated = "https://b.rednotecdn.com/abcdef1234567890abcdef!new?sign=valid"
        let png = try Self.makePNG(3)
        let saved = try await OfflineCapture.images(in: "![](<\(expired)>)", origin: site,
            path: "Spark/剪藏/rednote.md", library: library, refresh: { url in
                #expect(url == site)
                return Data("""
                    <script>window.__INITIAL_STATE__={"noteData":{"data":{"noteData":{"imageList":[{"url":"\(unrelated)"},{"url":"\(renewed)"}]}}}}</script>
                    """.utf8)
            }, fetch: { url, _, _ in
                if url.absoluteString == expired { throw URLError(.badServerResponse) }
                #expect(url.absoluteString == renewed)
                return .init(data: png, ext: "png")
            })
        let asset = OfflineCapture.Asset(data: png, ext: "png")
        #expect(saved.missing == 0 && saved.text == "![](<\(asset.name)>)")
        #expect(try Data(contentsOf: root.appendingPathComponent("Spark/剪藏/" + asset.name)) == png)
    }

    private actor PictureRequests {
        private(set) var addresses = [String]()
        func record(_ url: URL) { addresses.append(url.absoluteString) }
    }

    @Test func redNoteRefreshBudgetRecoversAllTwelveExpiredPictures() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let site = URL(string: "https://www.xiaohongshu.com/explore/6b032d72000000001803883f")!
        let ids = (1...13).map { "picture0123456789abcd" + String($0) }
        let expired = ids.map { "https://a.xhscdn.com/\($0)!old?sign=expired" }
        let renewed = ids.map { "https://b.rednotecdn.com/\($0)!new?sign=valid" }
        let images = renewed.reversed().map { #"{"url":"\#($0)"}"# }.joined(separator: ",")
        let html = Data("""
            <script>window.__INITIAL_STATE__={"noteData":{"data":{"noteData":{"imageList":[\(images)]}}}}</script>
            """.utf8)
        let pictures = try (1...12).map(Self.makePNG)
        let requests = PictureRequests()
        let text = expired.map { "![](<\($0)>)" }.joined(separator: "\n\n")
        let saved = try await OfflineCapture.images(in: text, origin: site, path: "Spark/剪藏/rednote.md", library: library,
            refresh: { url in
                await requests.record(url)
                #expect(url == site)
                return html
            }, fetch: { url, _, _ in
                await requests.record(url)
                if expired.contains(url.absoluteString) { throw URLError(.badServerResponse) }
                let index = try #require(renewed.prefix(12).firstIndex(of: url.absoluteString))
                return .init(data: pictures[index], ext: "png")
            })
        let addresses = await requests.addresses
        #expect(addresses == Array(expired.prefix(12)) + [site.absoluteString] + Array(renewed.prefix(12)))
        #expect(saved.missing == 1 && saved.text.contains(expired[12]))
        for (url, bytes) in zip(expired, pictures) {
            let asset = OfflineCapture.Asset(data: bytes, ext: "png")
            #expect(!saved.text.contains(url) && saved.text.contains(asset.name))
            #expect(try Data(contentsOf: root.appendingPathComponent("Spark/剪藏/" + asset.name)) == bytes)
        }
    }

    @Test func inlineCodeKeepsExampleImagesAndStillSavesAdjacentImages() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let site = URL(string: "https://mp.weixin.qq.com/s/pictures")!
        let cdn = "https://mmbiz.qpic.cn/pictures/"
        let text = """
            `![例1](<\(cdn)example-one/640>)`![图一](<\(cdn)one/640>)
            ![图二](<\(cdn)two/640>)``例 ` ![例2](<\(cdn)example-two/640>)``

            `跨行例
            ![例3](<\(cdn)example-three/640>)`![图三](<\(cdn)three/640>)

            ```![例5](<\(cdn)example-five/640>)```![图四](<\(cdn)four/640>)

            ~~~
            ![例4](<\(cdn)example-four/640>)
            ~~~
            """
        let expected = ["one", "two", "three", "four"].map { cdn + $0 + "/640" }
        let pictures = try (1...4).map(Self.makePNG)
        let requests = PictureRequests()
        let saved = try await OfflineCapture.images(in: text, origin: site, path: "Spark/剪藏/wechat.md", library: library,
            fetch: { url, _, _ in
                await requests.record(url)
                let index = try #require(expected.firstIndex(of: url.absoluteString))
                return .init(data: pictures[index], ext: "png")
            })
        let addresses = await requests.addresses
        #expect(addresses == expected)
        #expect(saved.missing == 0)
        var wanted = text
        for (url, bytes) in zip(expected, pictures) {
            let asset = OfflineCapture.Asset(data: bytes, ext: "png")
            wanted = wanted.replacingOccurrences(of: "<" + url + ">", with: "<" + asset.name + ">")
            #expect(try Data(contentsOf: root.appendingPathComponent("Spark/剪藏/" + asset.name)) == bytes)
        }
        #expect(saved.text == wanted)
    }

    @Test func collectedWeChatClipReportsUnreadableImagesAndReaderGetsTheValidAttachment() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try LibraryLocation(root)
        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)), defaults: nil)
        let jobs = try #require(workspace.jobs)
        let url = try #require(URL(string: "https://mp.weixin.qq.com/s/pictures"))
        let valid = "https://mmbiz.qpic.cn/article/working"
        let broken = "https://mmbiz.qpic.cn/article/broken"
        let png = try Self.makePNG(2)
        let links = LinkIntake(url.absoluteString + "。\n" + url.absoluteString)
        #expect(links.pages == [url])
        jobs.collect(links, LinkFiling(), workspace: workspace, approval: nil, read: { address in
            #expect(address == url)
            return .init(title: "合成图片剪藏", markdown: "正文。\n\n![好图](\(valid)/0)\n\n![坏图](<\(broken)/0>)", url: address)
        }, pictureFetch: { address, mime, _ in
            #expect(mime == "image/")
            if address.absoluteString == valid + "/640" { return .init(data: png, ext: "png") }
            // A server can say image/png while returning a blocked or incomplete response.
            return .init(data: Data("<html>refused</html>".utf8), ext: "png")
        })
        await jobs.waitUntilIdle()

        #expect(jobs.importSummary.contains("1 张图片未存到本地"))
        #expect(jobs.log.contains { $0.contains("合成图片剪藏") && $0.contains("已保留原地址") })
        #expect(jobs.linkDraft.isEmpty)
        let article = try #require(workspace.articles.first { $0.title == "合成图片剪藏" })
        let document = try #require(article.documents.first)
        #expect(document.markdown.contains("正文。") && document.markdown.contains(broken))
        #expect(!document.markdown.contains(valid))
        let reference = try #require(ArticlePicture.references(in: document.markdown).first { $0.label == "好图" })
        let path = try #require(LibraryAsset.resolve(reference.link, from: document.path))
        let asset = try #require(workspace.local?.asset(path))
        let bytes = try await asset.read()
        #expect(bytes == png)
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
    }

}
