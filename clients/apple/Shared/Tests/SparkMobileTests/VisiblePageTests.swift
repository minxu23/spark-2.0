import Foundation
import Testing
import UniformTypeIdentifiers
@testable import SparkMobile

@Suite(.serialized) struct VisiblePageTests {
    private let url = "https://example.org/read?id=42"
    private func page(_ kind: String, body: String) throws -> VisiblePage {
        let bytes = try JSONSerialization.data(withJSONObject: ["title":"已存文章", "address":url, "kind":kind, "text":body])
        return try #require(VisiblePage(json: String(decoding: bytes, as: UTF8.self)))
    }

    @Test func keepsOnlySafeIdentifiers() throws {
        #expect(VisiblePage.source(url + "&apiKey=demo&return=%2Ffoo%3Ftoken%3Ddemo") == url)
        #expect(VisiblePage.source("file:///tmp/private") == nil)
        #expect(VisiblePage(json: #"{"address":"https://example.org/a","kind":"article","text":"<input type=password>"}"#) == nil)
        #expect(VisiblePage(json: #"{"address":"https://example.org/a","kind":"article","text":"https://example.org/img?signature=demo"}"#) == nil)
    }

    @MainActor @Test func safariResultDoesNotReimportUnsafeCompanionText() async throws {
        let json = #"{"address":"https://example.org/read?id=42&token=demo","title":"","kind":"link","text":""}"#
        let envelope = [NSExtensionJavaScriptPreprocessingResultsKey: ["spark": json]] as NSDictionary
        let property = NSItemProvider(item: envelope, typeIdentifier: UTType.propertyList.identifier)
        let companion = NSItemProvider(object: "password=discard" as NSString)
        let original = NSItemProvider(object: URL(string: url + "&token=demo")! as NSURL)
        for providers in [[property, companion, original], [original, companion, property]] {
            let item = NSExtensionItem()
            item.attributedTitle = NSAttributedString(string: "password=discard")
            item.attachments = providers
            let shared = await ShareIntake.read([item], readsVisiblePage: true)
            #expect(shared.visiblePage?.kind == .link)
            #expect(shared.address == url && shared.text.isEmpty && shared.remark.isEmpty)
            #expect(!shared.title.contains("discard"))
        }
        let bad = [NSExtensionJavaScriptPreprocessingResultsKey: ["spark": "unreadable"]] as NSDictionary
        let item = NSExtensionItem()
        item.attributedTitle = NSAttributedString(string: "password=discard")
        item.attachments = [NSItemProvider(item: bad, typeIdentifier: UTType.propertyList.identifier), original, companion]
        let fallback = await ShareIntake.read([item], readsVisiblePage: true)
        #expect(fallback.visiblePage == nil && fallback.address == url)
        #expect(fallback.text.isEmpty && fallback.remark.isEmpty && !fallback.title.contains("discard"))
    }

    @Test func cachedVersionsAndPartialPages() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = InboxFolder(root.appending(path: "Inbox"))
        let library = LocalLibrary(root.appending(path: "Library"))
        let oldSelection = InboxItem(title: "旧选文", address: url, text: "选段", remark: "这是备注")
        _ = try await library.collect(oldSelection, files: [])
        #expect(try await library.savedArticle(url) == nil)
        for kind in ["selection", "partial"] {
            let item = try inbox.add(title: "片段", visiblePage: page(kind, body: "不能当成全文"))
            _ = try await library.collect(item, files: [])
            #expect(try await library.savedArticle(url) == nil)
        }
        let full = try page("article", body: "原网页：https://example.org/other\n\n原始正文")
        let saved = try inbox.add(title: "已存文章", visiblePage: full)
        #expect(saved.body.hasPrefix("原网页：" + url))
        let id = try await library.collect(saved, files: [])
        let again = try inbox.add(title: "已存文章", visiblePage: full)
        #expect(try await library.collect(again, files: []) == id)
        let link = try inbox.add(title: "已存文章", shared: true, visiblePage: page("link", body: ""))
        #expect(try await library.collect(link, files: []) == id)
        #expect(try await library.waiting().isEmpty)
        #expect(try await library.savedArticle(url + "#another") == nil)
        let new = try inbox.add(title: "已存文章", visiblePage: page("article", body: "另一个更新版本"))
        #expect(try await library.collect(new, files: []) != id)
        let old = try #require(try await library.entry(id))
        #expect(try await library.text(old).contains("原始正文"))
    }

    @Test func picturesNeverRedirectToTheArticle() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let image = URL(string: "https://example.org/example.png")!
        let task = session.dataTask(with: image)
        let way = FeedSource.Redirects(excluding: URL(string: url))
        for status in [301,302,307,308] {
            let response = HTTPURLResponse(url: image, statusCode: status, httpVersion: nil, headerFields: nil)!
            let request = URLRequest(url: URL(string: url + "&utm_source=gallery")!)
            let next = await withCheckedContinuation { continuation in
                way.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
                    continuation.resume(returning: $0)
                }
            }
            #expect(next == nil)
        }
    }
}
