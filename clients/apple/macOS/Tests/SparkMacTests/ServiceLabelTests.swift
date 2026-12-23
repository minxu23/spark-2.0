import Foundation
import Testing
@testable import SparkMac

/// The category and source that travel with an article. Replies are synthetic and no address is contacted.
@MainActor struct ServiceLabelTests {
    private actor Space {
        private(set) var calls = [(name: String, fields: [String: String])]()
        private var doc = [String: Any]()

        func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
            let url = try #require(request.url), name = url.lastPathComponent
            let fields = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            calls.append((name, fields.compactMapValues { $0 as? String }))
            let json: [String: Any]
            switch name {
            case "put":
                let rev = (fields["base"] as? Int ?? 0) + 1
                doc = ["id": fields["id"] ?? "", "owner": "m", "title": fields["title"] ?? "", "body": fields["body"] ?? "",
                       "rev": rev, "archived": false, "attachments": [Any]()]
                json = ["id": fields["id"] ?? "", "rev": rev]
            case "read": json = doc
            case "label": json = fields
            default: throw URLError(.unsupportedURL)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: json), response)
        }
        func sent(_ name: String) -> [[String: String]] { calls.filter { $0.name == name }.map(\.fields) }
    }

    private func sync(_ space: Space, labels: Bool, book: SyncReceipts, library: LocalLibrary) throws -> ServiceSync {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) {
            try await space.answer($0)
        }
        let info = #"{"version":1,"workspace":"w","service":"team","member":"m","role":"member","paired":false,"episode":false,"#
            + (labels ? #""library":{"version":1,"labels":true},"# : "") + #""remaining":0}"#
        return ServiceSync(link: ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8))),
                           library: library, book: book)
    }

    private func library(source: String = "合成周刊") async throws -> LocalLibrary {
        let location = try LibraryLocation(WorkflowTests().root())
        try LibraryWriter.write(location, path: "Spark/论文/甲.md",
                                text: "---\ntitle: 甲\n" + (source.isEmpty ? "" : "source: \(source)\n") + "---\n\n合成正文。")
        return try await LocalLibrary.load(LocalLibrary.scan(location))
    }

    @Test func newArticleCarriesItsLabel() async throws {
        let space = Space(), local = try await library(), article = try #require(local.articles.first)
        let service = try sync(space, labels: true, book: SyncReceipts(nil), library: local)
        _ = try await service.send(article)
        let put = try #require(await space.sent("put").first)
        #expect(put["category"] == "论文")
        #expect(put["source"] == "合成周刊")
        _ = try await service.send(article)
        #expect(await space.sent("put").count == 1)
        #expect(await space.sent("label").isEmpty)
    }

    /// An older service refuses the fields. After its update the article gets its label without a new revision.
    @Test func articleSentEarlierGetsOnlyTheLabel() async throws {
        let space = Space(), book = SyncReceipts(nil), local = try await library(), article = try #require(local.articles.first)
        let first = try await sync(space, labels: false, book: book, library: local).send(article)
        #expect(await space.sent("put").first?.keys.contains("category") == false)
        let updated = try sync(space, labels: true, book: book, library: local)
        for _ in 0..<2 { #expect(try await updated.send(article).rev == first.rev) }
        #expect(await space.sent("put").count == 1)
        let labels = await space.sent("label")
        #expect(labels.count == 1)
        #expect(labels.first?["category"] == "论文")
        #expect(labels.first?["source"] == "合成周刊")
    }

    @Test func folderNamesStayOnThisMac() async throws {
        let article = try #require(try await library(source: "").articles.first)
        #expect(article.source == "Spark/论文")
        #expect(ShelfLabel(article).source.isEmpty)
        #expect(ShelfLabel(article).category == "论文")
    }

    @Test func labelFitsWhatTheServiceAccepts() {
        func label(_ kind: String, _ source: String) -> ShelfLabel {
            ShelfLabel(Article(id: "a", kind: kind, source: source, title: "甲", summary: "", sections: []))
        }
        #expect(label("自定义", "甲\n乙　丙 ") == label("别的", "甲 乙　丙"))
        #expect(label("自定义", "甲").category.isEmpty)
        #expect(label("信息", String(repeating: "👩‍👩‍👧", count: 100)).source.unicodeScalars.count <= 200)
        #expect(label("信息", "本机").source.isEmpty)
    }
}
