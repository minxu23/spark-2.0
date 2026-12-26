import AppKit
import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import SparkMac

/// Sharing starts from an open article. Replies are synthetic and no address is contacted.
/// One window at a time, because simulated clicks can get lost while many windows open together.
@Suite(.serialized)
@MainActor
struct ArticleShareTests {
    private actor Log {
        private(set) var calls: [String] = []
        private var stored: [String: Any] = [:]
        private(set) var sent: [String] = []

        func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
            let url = try #require(request.url), name = url.lastPathComponent
            calls.append(name)
            let payload = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            let json: [String: Any]
            switch name {
            case "put":
                stored = ["id": payload["id"] ?? "", "owner": "m", "title": payload["title"] ?? "",
                          "body": payload["body"] ?? "", "rev": 1, "archived": false, "attachments": payload["attachments"] ?? [Any]()]
                sent = (payload["attachments"] as? [[String: String]] ?? []).compactMap { $0["name"] }
                json = ["id": payload["id"] ?? "", "rev": 1]
            case "read": json = stored
            case "publication_prepare":
                json = ["title": stored["title"] ?? "", "text": stored["body"] ?? "", "url": "", "notes": 0,
                        "images": 0, "localPaths": false, "rev": 1, "pictures": [Any]()]
            case "versions": json = [stored["id"] as? String ?? "": 1]
            default: throw URLError(.unsupportedURL)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: json), response)
        }
        func count(_ name: String) -> Int { calls.filter { $0 == name }.count }
    }

    private func link(_ log: Log, service: String = "cloud") throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) {
            try await log.answer($0)
        }
        let info = #"{"version":1,"workspace":"w","service":"\#(service)","member":"m","role":"member","paired":false,"#
            + #""episode":false,"publicationHistory":true,"publicSources":true,"publicationPictures":true,"remaining":3}"#
        return ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8)))
    }

    private func workspace() async throws -> Workspace {
        let location = try LibraryLocation(WorkflowTests().root())
        for (title, body) in [("想分享的文章", "合成正文第一段。\n\n==私人划线==[^note-1]\n\n[^note-1]: 私人批注"), ("另一篇", "其他正文。")] {
            try LibraryWriter.write(location, path: "Spark/剪藏/\(title).md",
                                    text: LibraryWriter.document(title, kind: "剪藏", source: "合成来源", body: body))
        }
        return Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)))
    }

    /// Three pictures in the text, one of them shown twice, one only in a private note, one missing and one in code.
    private func illustrated(body extra: String = "", width: Int = 300) async throws -> Workspace {
        let root = try WorkflowTests().root(), location = try LibraryLocation(root)
        let folder = root.appendingPathComponent("Spark/剪藏")
        for name in ["a/图.png", "b/图.png", "a/c d.jpg", "私人.png", "code.png"] {
            let file = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try ServicePhotosTests().picture(file.lastPathComponent, name.hasSuffix("jpg") ? .jpeg : .png, width, 200,
                                                 in: file.deletingLastPathComponent())
        }
        let body = """
            第一段。

            ![一](a/图.png) ![[b/图.png|二]] ![重复](<a/图.png>)

            <img alt="三" src="a/c%20d.jpg"> ![没有](missing.png) `![代码](code.png)`
            \(extra)

            ## 读后感

            ![私人](私人.png)
            """
        try LibraryWriter.write(location, path: "Spark/剪藏/带图文章.md",
                                text: LibraryWriter.document("带图文章", kind: "剪藏", source: "合成来源", body: body))
        return Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)))
    }

    @Test func articlePicturesAreFoundInTheSentTextOnly() async throws {
        let workspace = try await illustrated()
        let library = try #require(workspace.local), article = try #require(workspace.articles.first)
        let pictures = ArticlePicture.shown(in: article, library: library)
        #expect(pictures.map { $0.url.pathComponents.suffix(2).joined(separator: "/") } == ["a/图.png", "b/图.png", "a/c d.jpg"])
        let parcel = try ArticleParcel.pack(pictures, adding: [], converts: true)
        let body = ArticlePicture.placed(ServiceSync.Outgoing(article).body, pictures: pictures, names: parcel.names)
        let names = Set(parcel.photos.attachments.items.map(\.name))
        let parts = AttachmentText.parts(body, names: names)
        #expect(parts.filter { if case .picture = $0 { true } else { false } }.count == 4)
        #expect(body.contains("missing.png") && body.contains("`![代码](code.png)`") && !body.contains("<img"))
        let without = ArticlePicture.placed(ServiceSync.Outgoing(article).body, pictures: pictures, names: [:])
        #expect(!without.contains("图.png") && !without.contains("c%20d.jpg") && without.contains("第一段。"))
        #expect(parcel.pictures == pictures && parcel.thumbnails.count == 3)
        #expect(Set(parcel.photos.attachments.items.map(\.name)).count == 3)
        // The place in the photos is not sent along with pictures that the app picked by itself.
        #expect(parcel.photos.attachments.items.allSatisfy { ServicePhotosTests.location($0.bytes) == nil })
    }

    @Test func unusablePicturesNeverHoldUpTheText() throws {
        let root = try WorkflowTests().root()
        let bad = root.appendingPathComponent("bad.png"), huge = root.appendingPathComponent("huge.gif")
        try Data("not a picture".utf8).write(to: bad)
        let good = try ServicePhotosTests().picture("good.png", .png, 1400, 1100, noise: true, in: root)
        var animation = try Data(contentsOf: ServicePhotosTests().picture("small.gif", .gif, 20, 20, in: root))
        animation.append(Data(repeating: 0, count: ServiceAttachments.maximumBytes))
        try animation.write(to: huge)
        let parcel = try ArticleParcel.pack([bad, good, huge].map { ArticlePicture(url: $0) }, adding: [], converts: true)
        #expect(parcel.pictures.map(\.name) == ["good.png"])
        #expect(parcel.photos.attachments.items.map(\.name) == ["good.jpg"] && parcel.photos.converted == 1)
        // A file that the person added is reported instead of dropped.
        #expect(throws: ServiceAttachments.Rejection.capacity) { try ArticleParcel.pack([], adding: [huge], converts: true) }
    }

    /// A wide picture overflows its thumbnail and must not cover the button of the one before it.
    @Test(arguments: [300, 1200]) func picturesTravelWithTheArticleAndCanBeRemoved(width: Int) async throws {
        let log = Log(), workspace = try await illustrated(width: width)
        workspace.services = [try link(log)]
        let article = try #require(workspace.articles.first)
        let page = PublicSceneWindow(ServicePanel(workspace: workspace, sharedArticle: article), size: CGSize(width: 800, height: 600))
        defer { page.close() }
        try await page.wait("三张图片") { page.anchor("service.send.picture.2.remove") != nil }
        try await page.wait("可以发送") { page.anchor("service.send.confirm")?.isEnabled == true }
        #expect(await log.calls.isEmpty)
        try await snapshot(page, "带图预览")
        func left(_ index: Int) -> CGFloat? { page.anchor("service.send.picture.\(index).remove").map { $0.convert($0.bounds, to: nil).minX } }
        let second = try #require(left(1))
        try await page.press("service.send.picture.1.remove") { page.anchor("service.send.pictures.restore") != nil }
        // The lazy grid may keep the removed view, so the third picture moving up shows the removal.
        try await page.wait("去掉一张") { left(2) == second && page.anchor("service.send.pictures.restore") != nil }
        try await snapshot(page, "去掉一张")
        try await page.press("service.send.confirm") { await log.count("put") > 0 }
        try await page.wait("已发送") { page.anchor("service.share.square") != nil }
        #expect(await log.sent.count == 2)
    }

    @Test func aVeryLongArticleCanBeSentAndPreparedForTheSquare() async throws {
        let line = String(repeating: "长", count: 99) + "\n"
        let log = Log(), workspace = try await illustrated(body: String(repeating: line, count: 1200))
        workspace.services = [try link(log)]
        let article = try #require(workspace.articles.first)
        let clock = ContinuousClock(), start = clock.now
        let page = PublicSceneWindow(ServicePanel(workspace: workspace, sharedArticle: article, sharedAudience: .square),
                                     size: CGSize(width: 800, height: 600))
        defer { page.close() }
        try await page.press("service.send.confirm") { await log.count("put") > 0 }
        let composer = workspace.publicDrafts.composer(for: workspace.services[0])
        try await page.wait("公开副本") { composer.step == .editing }
        #expect(clock.now - start < .seconds(10))
        #expect(composer.draft.text.count > 100_000)
        composer.draft.nickname = "合成昵称"
        composer.draft.confirmsRights = true
        #expect(composer.draft.canPreview)
    }

    @Test func longTextKeepsEveryLine() {
        let text = "甲\n\n" + String(repeating: "乙", count: 4500) + "\n\n" + String(repeating: "丙丁\n", count: 3000)
        let pieces = LongText.pieces(text)
        #expect(pieces.allSatisfy { $0.count <= LongText.piece && !$0.isEmpty })
        #expect(pieces.joined().filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace })
    }

    /// Dots in the colour of a highlight, over all pages.
    private static func yellow(_ file: URL) throws -> Int {
        let document = try #require(PDFDocument(url: file))
        return try (0..<document.pageCount).reduce(0) { sum, index in
            let image = try #require(document.page(at: index)).thumbnail(of: NSSize(width: 1190, height: 1684), for: .mediaBox)
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init))
            var found = 0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 3) { for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent - c.blueComponent > 0.12 { found += 1 }
            } }
            return sum + found
        }
    }

    /// The PDF carries the pictures and the text, and nothing private.
    @Test func articleBecomesAPDFWithoutPrivateNotes() async throws {
        let workspace = try await illustrated(
            body: "\n\n| 名称 | 数值 |\n|---|---|\n" + String(repeating: "| 甲项 | 这一格的文字比较长，用来核对换页时一行是否完整 |\n", count: 60)
                + "\n" + String(repeating: "很长的一段正文。\n\n", count: 300))
        let library = try #require(workspace.local), article = try #require(workspace.articles.first)
        let file = try await ArticlePDF.make(article, library: library)
        let document = try #require(PDFDocument(url: file)), text = Self.plain(document)
        #expect(file.lastPathComponent.wholeMatch(of: /[0-9]{8}_带图文章\.pdf/) != nil && document.pageCount > 2)
        #expect(text.contains("第一段") && text.contains("很长的一段正文") && !text.contains("读后感"))
        #expect(!text.contains("<img") && !text.contains("未找到"))
        let marked = try await self.workspace()
        let other = try #require(marked.articles.first { $0.title == "想分享的文章" })
        let clean = try await ArticlePDF.make(other, library: try #require(marked.local))
        let cleanText = Self.plain(try #require(PDFDocument(url: clean)))
        #expect(try Self.yellow(clean) == 0)
        #expect(cleanText.contains("私人划线") && !cleanText.contains("私人批注"))
        if let folder = ProcessInfo.processInfo.environment["SPARK_SHARE_SNAPSHOTS"] {
            try Data(contentsOf: file).write(to: URL(fileURLWithPath: folder).appendingPathComponent("带图文章.pdf"))
        }
        let day = try #require(Article.contentDate(["published": "2026-12-26"], ""))
        #expect(ArticlePDF.name("../a/b: c", date: day) == "20261226_a b c" && ArticlePDF.name("", date: day) == "20261226_未命名")
    }

    /// Narrowing and widening the page swaps the button row, and the buttons must keep working.
    @Test func sendButtonsKeepTheirWindowAfterResizing() async throws {
        let anchor = PickerAnchor()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ViewThatFits(in: .horizontal) {
            HStack { Color.clear.frame(width: 500, height: 20).background(anchor) }
            VStack { Color.clear.frame(width: 50, height: 20).background(anchor) }
        })
        for width in [800.0, 300, 800, 300, 800] {
            window.setContentSize(NSSize(width: width, height: 200))
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            #expect(anchor.view.window === window)
        }
    }

    @Test func missingShareExtensionFallsBackAndCancellingDoesNot() {
        #expect(DirectShare("invalid.fixture.share", items: [URL(fileURLWithPath: "/tmp/a.pdf")], window: nil, ended: { _, _ in }) == nil)
        #expect(DirectShare.isCancellation(NSError(domain: NSOSStatusErrorDomain, code: -128)))
        #expect(DirectShare.isCancellation(CocoaError(.userCancelled)))
        #expect(!DirectShare.isCancellation(CocoaError(.fileNoSuchFile)))
    }

    /// PDFKit gives some characters back as radicals that look the same, such as ⼈ for 人.
    private static func plain(_ document: PDFDocument) -> String {
        (document.string ?? "").precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "\u{2ED3}", with: "长")
    }

    /// Files are offered with a question, start unticked and travel only when ticked.
    @Test func filesOfTheArticleAreOffered() async throws {
        let root = try WorkflowTests().root(), location = try LibraryLocation(root)
        let folder = root.appendingPathComponent("Spark/剪藏")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("%PDF-1.4 synthetic".utf8).write(to: folder.appendingPathComponent("论文.pdf"))
        try Data(repeating: 1, count: 5 * 1024 * 1024).write(to: folder.appendingPathComponent("录音.mp3"))
        try LibraryWriter.write(location, path: "Spark/剪藏/带附件.md", text: LibraryWriter.document(
            "带附件", kind: "剪藏", source: "合成来源", body: "正文 [论文](论文.pdf) 和 ![[录音.mp3]]"))
        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)))
        let article = try #require(workspace.articles.first), log = Log()
        let files = ArticleFile.attached(to: article, library: try #require(workspace.local))
        #expect(files.map(\.name) == ["论文.pdf", "录音.mp3"] && files.map(\.kind) == ["PDF", "音频"])
        workspace.services = [try link(log)]
        let page = PublicSceneWindow(ServicePanel(workspace: workspace, sharedArticle: article), size: CGSize(width: 800, height: 700))
        defer { page.close() }
        try await page.wait("询问附件") { page.anchor("article.file.1") != nil }
        try await snapshot(page, "询问附件")
        try await page.press("article.file.0")
        try await page.press("article.file.1")
        try await Task.sleep(for: .milliseconds(500))
        try await page.press("service.send.confirm") { await log.count("put") > 0 }
        // This service states no limit, so 4 MiB applies and the recording stays here.
        #expect(await log.sent == ["论文.pdf"])
    }

    private func snapshot(_ page: PublicSceneWindow, _ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["SPARK_SHARE_SNAPSHOTS"] else { return }
        try await page.capture(URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    @Test func onlyReadableLocalArticlesCanBeShared() async throws {
        let workspace = try await workspace()
        let article = try #require(workspace.articles.first { $0.title == "想分享的文章" })
        #expect(workspace.canShare(article) && workspace.sharing == nil)
        workspace.share(article)
        #expect(workspace.sharing?.id == article.id)
        #expect(!workspace.canShare(Article.samples[1]))
        workspace.sharing = nil
        workspace.share(Article.samples[1])
        #expect(workspace.sharing == nil)
        #expect(!Workspace().canShare(Article.samples[1]))
    }

    @Test func openArticleShowsTheMenuWithSharing() async throws {
        let workspace = try await workspace()
        let article = try #require(workspace.articles.first { $0.title == "想分享的文章" })
        workspace.open(article)
        for width in [1260.0, 1024.0, 800.0] {
            let page = PublicSceneWindow(WorkspaceView(workspace: workspace), size: CGSize(width: width, height: 760))
            defer { page.close() }
            try await page.wait("更多和右栏按钮") { page.anchor("reader.more") != nil && page.anchor("reader.column") != nil }
            for name in ["reader.more", "reader.column"] {
                let button = try #require(page.anchor(name))
                let frame = button.convert(button.bounds, to: nil)
                #expect(frame.minX >= 0 && frame.maxX <= width && frame.width > 20)
            }
            try await Task.sleep(for: .seconds(1))
            try await snapshot(page, "文章页-\(Int(width))")
        }
    }

    @Test func sharingWithoutAServiceOffersTheConnection() async throws {
        let workspace = try await workspace()
        let article = try #require(workspace.articles.first { $0.title == "想分享的文章" })
        let page = PublicSceneWindow(ServicePanel(workspace: workspace, sharedArticle: article), size: CGSize(width: 800, height: 600))
        defer { page.close() }
        try await page.wait("服务地址") { page.field("HTTPS 服务地址") != nil }
        #expect(page.anchor("article.send.airdrop") != nil && page.anchor("article.send.more") != nil)
        try await snapshot(page, "未连接")
    }

    @Test func previewSendsNothingUntilConfirmed() async throws {
        let log = Log(), workspace = try await workspace()
        workspace.services = [try link(log)]
        let article = try #require(workspace.articles.first { $0.title == "想分享的文章" })
        let page = PublicSceneWindow(ServicePanel(workspace: workspace, sharedArticle: article), size: CGSize(width: 800, height: 600))
        defer { page.close() }
        try await page.wait("确认发送") { page.anchor("service.send.confirm")?.isEnabled == true }
        try await Task.sleep(for: .milliseconds(400))
        #expect(await log.calls.isEmpty)
        try await snapshot(page, "发送预览")

        try await page.press("service.send.confirm") { await log.count("put") > 0 }
        try await page.wait("已发送") { page.anchor("service.share.square") != nil }
        #expect(await log.count("put") == 1)
        #expect(await log.count("share") == 0)
        #expect(await log.count("publication_publish") == 0)
        try await snapshot(page, "已发送")

        // The square opens on this article's public copy. It is still unpublished.
        try await page.press("service.share.square")
        try await page.wait("公开副本") { await log.count("publication_prepare") == 1 }
        #expect(await log.count("publication_publish") == 0)
        let composer = workspace.publicDrafts.composer(for: workspace.services[0])
        try await page.wait("编辑公开副本") { composer.step == .editing }
        #expect(composer.draft.title == "想分享的文章" && !composer.draft.confirmsRights)
        #expect(!composer.draft.text.contains("私人批注"))
    }

    @Test func sentCopyOpensMemberSharingWithoutSharing() async throws {
        let log = Log(), workspace = try await workspace()
        workspace.services = [try link(log, service: "team")]
        let article = try #require(workspace.articles.first { $0.title == "想分享的文章" })
        let page = PublicSceneWindow(ServicePanel(workspace: workspace, sharedArticle: article), size: CGSize(width: 800, height: 600))
        defer { page.close() }
        try await page.press("service.send.confirm") { await log.count("put") > 0 }
        try await page.press("service.share.members")
        try await page.wait("成员编号") { page.field("成员编号，留空共享给整个团队") != nil }
        #expect(await log.count("put") == 1)
        #expect(await log.count("share") == 0)
        try await snapshot(page, "共享给成员")
    }

    /// Choosing an audience up front continues to its confirmation, and stops there.
    @Test func chosenAudienceContinuesToItsOwnConfirmation() async throws {
        for audience in [ServicePanel.Audience.members, .square] {
            let log = Log(), workspace = try await workspace()
            workspace.services = [try link(log)]
            let article = try #require(workspace.articles.first { $0.title == "想分享的文章" })
            let page = PublicSceneWindow(ServicePanel(workspace: workspace, sharedArticle: article, sharedAudience: audience),
                                         size: CGSize(width: 800, height: 600))
            defer { page.close() }
            try await page.press("service.send.confirm") { await log.count("put") > 0 }
            if audience == .members {
                try await page.wait("成员编号") { page.field("成员编号") != nil }
            } else {
                let composer = workspace.publicDrafts.composer(for: workspace.services[0])
                try await page.wait("公开副本") { composer.step == .editing }
                #expect(composer.draft.title == "想分享的文章")
            }
            #expect(await log.count("put") == 1)
            #expect(await log.count("share") == 0)
            #expect(await log.count("publication_publish") == 0)
            try await snapshot(page, "发送后继续-" + audience.rawValue)
        }
    }

    @Test func contextMenuButtonOpensSharing() async throws {
        let workspace = try await workspace()
        let article = try #require(workspace.articles.first { $0.title == "想分享的文章" })
        let page = PublicSceneWindow(VStack { ShelfFlags(ws: workspace, x: article) }, size: CGSize(width: 240, height: 140))
        defer { page.close() }
        try await page.press("article.share")
        try await page.wait("分享页") { workspace.sharing?.id == article.id }
    }
}
