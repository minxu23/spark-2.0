import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SparkMac

/// Sharing starts from an open article. Replies are synthetic and no address is contacted.
@MainActor
struct ArticleShareTests {
    private actor Log {
        private(set) var calls: [String] = []
        private var stored: [String: Any] = [:]

        func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
            let url = try #require(request.url), name = url.lastPathComponent
            calls.append(name)
            let payload = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            let json: [String: Any]
            switch name {
            case "put":
                stored = ["id": payload["id"] ?? "", "owner": "m", "title": payload["title"] ?? "",
                          "body": payload["body"] ?? "", "rev": 1, "archived": false, "attachments": [Any]()]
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

    @Test func openArticleShowsTheShareButton() async throws {
        let workspace = try await workspace()
        let article = try #require(workspace.articles.first { $0.title == "想分享的文章" })
        workspace.open(article)
        for width in [1260.0, 1024.0, 800.0] {
            let page = PublicSceneWindow(WorkspaceView(workspace: workspace), size: CGSize(width: width, height: 760))
            defer { page.close() }
            try await page.wait("分享按钮") { page.anchor("reader.share") != nil }
            let button = try #require(page.anchor("reader.share"))
            let frame = button.convert(button.bounds, to: nil)
            #expect(frame.minX >= 0 && frame.maxX <= width && frame.width > 20)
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

        try await page.press("service.send.confirm")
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
        try await page.press("service.send.confirm")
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
            try await page.press("service.send.confirm")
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
