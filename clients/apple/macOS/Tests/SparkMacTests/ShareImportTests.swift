import Foundation
import SparkMobile
import Testing
@testable import SparkMac

@MainActor @Suite(.serialized)
struct ShareImportTests {
    private func setUp() async throws -> (Workspace, InboxFolder) {
        let location = try LibraryLocation(WorkflowTests().root())
        try LibraryWriter.write(location, path: "Spark/剪藏/旧.md", text: LibraryWriter.document("旧", kind: "剪藏", source: "example.com", body: "正文"))
        let inbox = InboxFolder(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Inbox"))
        inbox.prepare()
        return (Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)), defaults: nil), inbox)
    }

    @Test func whatWasSharedGoesIntoTheLibraryAndLeavesTheFolder() async throws {
        let (workspace, inbox) = try await setUp()
        let page = try inbox.add(title: "example.com", address: "https://example.com/a", remark: "回头看", later: true, shared: true)
        let words = try inbox.add(title: "一段话", address: "https://example.com/b", text: "第一行\n第二行", shared: true)
        _ = try inbox.add(title: "照片", files: [("图.png", Data([0x89, 0x50, 0x4E, 0x47]))], shared: true)
        await ShareImport.run(workspace, from: inbox, read: { .init(title: "网页的标题", markdown: "合成正文", url: $0) })
        #expect(inbox.load().items.isEmpty)
        #expect(workspace.articles.count == 4)
        let saved = try #require(workspace.articles.first { $0.sparkID == page.id.uuidString.lowercased() })
        #expect(saved.title == "网页的标题" && saved.kind == "剪藏" && saved.remark == "回头看" && workspace.later.contains(saved.id))
        let quoted = try #require(workspace.articles.first { $0.sparkID == words.id.uuidString.lowercased() })
        #expect(quoted.originals.values.first?.contains("> 第一行\n> 第二行") == true)
        #expect(workspace.articles.first { $0.title == "照片" }?.originals.values.first?.contains("![](") == true)
    }

    @Test func aPageThatCannotBeReadKeepsItsAddress() async throws {
        let (workspace, inbox) = try await setUp()
        _ = try inbox.add(title: "读不到的网页", address: "https://example.com/c", shared: true)
        await ShareImport.run(workspace, from: inbox, read: { _ in throw LibraryWriter.Failure("没有正文") })
        #expect(inbox.load().items.isEmpty)
        #expect(workspace.articles.first { $0.title == "读不到的网页" }?.originals.values.first?.contains("原网页：https://example.com/c") == true)
    }

    @Test func sharedArticleReopensWithLocalPicturesAndFailureNotice() async throws {
        let (workspace, inbox) = try await setUp()
        let location = try #require(workspace.local?.location)
        let item = try inbox.add(title: "未命名", address: "https://mp.weixin.qq.com/s/proof", remark: "备注", later: true, shared: true)
        let directory = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bytes = try Data(contentsOf: directory.appendingPathComponent("Sources/SparkMac/海边书房.png"))
        await ShareImport.run(workspace, from: inbox, pictureFetch: { url,_,_ in
            if url.path.contains("/two/") { throw URLError(.badServerResponse) }
            return .init(data: bytes, ext: "png")
        }, read: { url in
            .init(title:"分享测试", markdown:"![](<https://mmbiz.qpic.cn/article/one/0>)\n\n正文\n\n![](<https://mmbiz.qpic.cn/article/two/0>)",
                  url:url, author:"测试号", published:"2025-12-01T10:00:00Z")
        })
        #expect(inbox.load().items.isEmpty)
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(location))
        let row = try #require(fresh.articles.first { $0.sparkID == item.id.uuidString.lowercased() })
        let body = try #require(row.originals.values.first)
        #expect(row.remark == "备注" && body.contains("测试号") && body.contains("article/two/0"))
        #expect(!body.contains("article/one/0") && body.contains("attachments/image-"))
        #expect(workspace.jobs?.importSummary.contains("1 张") == true)
        let folder = location.folder.appendingPathComponent("Spark/剪藏/2025/attachments")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.count == 1)
        let name = try #require(names.first)
        #expect(try Data(contentsOf:folder.appendingPathComponent(name)) == bytes)
    }

    @Test func theExtensionNamesTheFolderOfItsApp() {
        let inbox = ShareFolder.inbox(app: "local.spark2.macos.demo.share")
        #expect(inbox?.path.hasSuffix("Library/Application Support/Spark2/Share/local.spark2.macos.demo/Inbox") == true)
        #expect(ShareFolder.keeps("a.PDF") && ShareFolder.keeps("b.heic") && !ShareFolder.keeps("c.docx"))
    }
}
