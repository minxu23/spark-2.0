import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// Everything here is made up.
struct PictureRemovalTests {
    @Test func onlyThePictureGoes() {
        let text = "# 题\n\n第一段==划线==[^note-1]。\n\n![广告](<attachments/a b.png>)\n\n第二段 ![](attachments/%E5%9B%BE.png) 后面。\n\n[![](https://example.com/ad.gif)](https://example.com/buy)\n\n![[照片.png|300]]\n<img src=\"x.jpg?a=1&amp;b=2\">\n\n[^note-1]: 记一笔"
        #expect(PictureRemoval.removing("attachments/a%20b.png", from: text) == text.replacingOccurrences(of: "![广告](<attachments/a b.png>)\n\n", with: ""))
        #expect(PictureRemoval.removing("attachments/图.png", from: text) == text.replacingOccurrences(of: "![](attachments/%E5%9B%BE.png)", with: ""))
        #expect(PictureRemoval.removing("https://example.com/ad.gif", from: text) == text.replacingOccurrences(of: "[![](https://example.com/ad.gif)](https://example.com/buy)\n\n", with: ""))
        #expect(PictureRemoval.removing("照片.png", from: text) == text.replacingOccurrences(of: "![[照片.png|300]]\n", with: ""))
        #expect(PictureRemoval.removing("x.jpg?a=1&b=2", from: text) != nil)
        #expect(PictureRemoval.removing("没有.png", from: text) == nil)
    }

    @Test func codeOnlySpeaksOfPictures() {
        let text = "```\n![](a.png)\n```\n\n写法是 `![](a.png)`。"
        #expect(PictureRemoval.references(in: text).isEmpty)
    }

    @Test func aPictureInAQuoteOrListLeavesNoEmptySign() {
        #expect(PictureRemoval.removing("a.png", from: "> 引用\n> ![](a.png)\n> 继续") == "> 引用\n> 继续")
        #expect(PictureRemoval.removing("a.png", from: "- 一\n- ![](a.png)\n- 二") == "- 一\n- 二")
        #expect(PictureRemoval.removing("a.png", from: "正文\n\n![](a.png)") == "正文\n")
        #expect(PictureRemoval.removing("a.png", from: "![](a.png)\n\n正文") == "正文")
    }

    @Test func linesThatEndAsOnWindowsStayLines() {
        #expect(PictureRemoval.removing("a.png", from: "前面\r\n\r\n![](a.png)\r\n\r\n后面") == "前面\r\n\r\n后面")
        #expect(PictureRemoval.references(in: "```\r\n![](a.png)\r\n```\r\n![](b.png)").map(\.target) == ["b.png"])
    }

    @Test func aFileThatALinkOpensStaysAndTheMacWaitsWhileItCanComeBack() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "spark-picture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root), data = Data("图".utf8)
        let entry = LocalLibrary.Entry(id: "picture", title: "题", rev: 1, created: 100, updated: 200, category: "剪藏",
                                       files: [.init(name: "a.png", digest: SparkTransport.fingerprint(data), size: data.count)])
        try await library.create(entry, body: "![](attachments/a.png)\n\n[原图](attachments/a.png)", files: [data])
        let removed = try #require(try await library.removePicture("picture", "attachments/a.png"))
        #expect(try await library.entry("picture")?.files.count == 1)
        #expect(await library.isHeldBack("picture"))
        _ = try await library.restorePicture(removed)
        #expect(await library.isHeldBack("picture") == false)
    }

    @Test func aPictureThatWasTakenOutDoesNotComeInAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "spark-picture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root), data = Data("图".utf8), digest = SparkTransport.fingerprint(data)
        let entry = LocalLibrary.Entry(id: "picture", title: "题", rev: 1, created: 100, updated: 200, category: "剪藏",
                                       files: [.init(name: "a.png", digest: digest, size: data.count)])
        try await library.create(entry, body: "![](attachments/a.png)\n\n正文", files: [data])
        let removed = try #require(try await library.removePicture("picture", "attachments/a.png"))
        #expect(RemovedPictures.known(in: root) == [digest])

        var item = InboxItem(title: "另一篇", address: "https://news.example.com/b", text: "![](图片-1.png)\n\n正文",
                             files: [.init(name: "图片-1.png", size: data.count, digest: digest)])
        item.placedPictures = ["图片-1.png"]
        let id = try await library.collect(item, files: [data])
        #expect(try await library.entry(id)?.files.isEmpty == true)
        #expect(try await library.whole(id)?.body.contains("图片-1.png") == false)

        _ = try await library.restorePicture(removed)
        #expect(RemovedPictures.known(in: root).isEmpty)
        RemovedPictures.keepMac([digest], in: root)
        #expect(RemovedPictures.known(in: root) == [digest])
    }

    @Test func aSubscriptionArticleComesWithoutAdvertisementsAndRemovedAddresses() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "spark-picture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = LocalLibrary(root)
        RemovedPictures.add(["https://example.com/banner.png?a=1&b=2"], in: root)
        let text = "开头。\n\n![](https://example.com/banner.png?a=1&amp;b=2)\n\n[![](https://ad.doubleclick.net/x.gif)](https://example.com/buy)\n\n![](https://example.com/chart.png)"
        #expect(await library.unwelcome(text) == "开头。\n\n![](https://example.com/chart.png)")
    }

    @Test func theLibraryOfThePhoneTakesItAndGivesItBack() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "spark-picture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root), data = Data("图".utf8)
        let entry = LocalLibrary.Entry(id: "picture", title: "题", rev: 1, created: 100, updated: 200, category: "剪藏",
                                       files: [.init(name: "图.png", digest: SparkTransport.fingerprint(data), size: data.count)])
        let body = "前面。\n\n![](attachments/%E5%9B%BE.png)\n\n后面。"
        try await library.create(entry, body: body, files: [data])
        let removed = try #require(try await library.removePicture("picture", "attachments/%E5%9B%BE.png"))
        #expect(try await library.whole("picture")?.body == "前面。\n\n后面。")
        let changed = try #require(try await library.entry("picture"))
        #expect(changed.files.isEmpty && changed.rev == 2 && changed.updated == 200)
        let restored = try await library.restorePicture(removed)
        #expect(restored?.rev == 3)
        #expect(try await library.whole("picture")?.body == body)
        #expect(try await library.data(of: "图.png", in: "picture") == data)
    }
}
