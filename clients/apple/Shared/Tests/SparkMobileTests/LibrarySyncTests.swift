import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// A service that keeps the articles of one member by the rules of `workspace.py`.
private actor ArticleService {
    struct Article: Sendable {
        var title, body: String
        var rev = 1, archived = false, shared = false
        var category = "", source = ""
        var files = [[String: String]]()
        var version = 0, read = false, starred = false
    }

    let base = FakeService()
    var articles = [String: Article]()
    var away = false, refusesPut: Int?
    /// Replies of these operations get lost once.
    var losing = Set<String>()
    private(set) var operations = [String]()

    func set(_ change: @Sendable (isolated ArticleService) -> Void) { change(self) }
    func forgetOperations() { operations = [] }

    nonisolated var send: SparkTransport.Send { { request, certificate, limits in try await self.answer(request, certificate, limits) } }

    private func answer(_ request: URLRequest, _ certificate: String?, _ limits: SparkTransport.Limits) async throws -> (Data, HTTPURLResponse) {
        guard !away else { throw ReadingProblem.unreachable }
        let operation = request.url!.lastPathComponent
        let input = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
        operations.append(operation)
        func reply(_ status: Int, _ value: [String: Any]) throws -> (Data, HTTPURLResponse) {
            if losing.remove(operation) != nil { throw ReadingProblem.lost }
            return (try JSONSerialization.data(withJSONObject: value), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func conflict() throws -> (Data, HTTPURLResponse) { try reply(409, ["error": "revision_conflict"]) }
        let id = input["id"] as? String ?? (input["target"] as? [String: Any])?["id"] as? String ?? "", article = articles[id]
        switch operation {
        case "shelf":
            return try reply(200, ["items": articles.filter { !$0.value.archived }.sorted { $0.key < $1.key }.map { id, article in
                ["kind": "doc", "id": id, "title": article.title, "rev": article.rev, "updated": 100, "owner": "owner", "shared": article.shared, "category": article.category,
                 "source": article.source, "summary": "", "read": article.read, "starred": article.starred, "later": false, "notes": 0] as [String: Any]
            }])
        case "versions":
            return try reply(200, Dictionary(uniqueKeysWithValues: (input["ids"] as! [String]).compactMap { id in
                articles[id].flatMap { $0.archived ? nil : (id, $0.rev as Any) }
            }))
        case "pull":
            return try reply(200, ["items": articles.sorted { $0.key < $1.key }.map { id, article in
                ["id": id, "title": article.title, "rev": article.rev, "owner": "owner", "archived": article.archived] as [String: Any]
            }])
        case "read":
            guard let article else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, ["id": id, "title": article.title, "rev": article.rev, "owner": "owner", "archived": article.archived, "shared": article.shared,
                                   "body": article.body, "attachments": article.files])
        case "reader":
            guard let article, !article.archived else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, ["kind": "doc", "id": id, "title": article.title, "rev": article.rev, "updated": 100, "body": article.body, "summary": "", "section": "body",
                                   "paragraph": 0, "marks": [Any](), "version": 0, "owner": "owner", "shared": article.shared])
        case "put":
            if let refusesPut { return try reply(refusesPut, ["error": "too_large"]) }
            guard input["base"] as? Int == article?.rev ?? 0, article?.archived != true else { return try conflict() }
            var new = article ?? Article(title: "", body: "", rev: 0)
            (new.title, new.body, new.rev, new.shared) = (input["title"] as! String, input["body"] as! String, new.rev + 1, false)
            if let category = input["category"] as? String { new.category = category }
            if let source = input["source"] as? String { new.source = source }
            if let files = input["attachments"] as? [[String: String]] { new.files = files }
            articles[id] = new
            return try reply(200, ["id": id, "rev": new.rev])
        case "archive", "restore":
            guard var new = article, input["rev"] as? Int == new.rev, new.archived == (operation == "restore") else { return try conflict() }
            (new.archived, new.rev, new.shared) = (!new.archived, new.rev + 1, false)
            articles[id] = new
            return try reply(200, ["id": id, "rev": new.rev, "archived": new.archived])
        case "personal_get":
            guard let article else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, ["version": article.version, "sourceRev": article.rev, "rev": article.rev, "fields": ["read": article.read, "starred": article.starred]])
        case "personal_patch":
            guard var new = article, input["baseVersion"] as? Int == new.version, input["sourceRev"] as? Int == new.rev else { return try conflict() }
            let fields = input["set"] as? [String: Any] ?? [:]
            if let read = fields["read"] as? Bool { new.read = read }
            if let starred = fields["starred"] as? Bool { new.starred = starred }
            new.version += 1
            articles[id] = new
            return try reply(200, ["version": new.version, "confirmedAt": 9])
        default: return try await base.send(request, certificate, limits)
        }
    }
}

/// The library of the phone and the articles on a service.
@MainActor @Suite final class LibrarySyncTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-both-" + UUID().uuidString)
    private let service = ArticleService()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private var inbox: Inbox { Inbox(folder: InboxFolder(root.appending(path: "Inbox"))) }

    private func connected(_ place: String = "Local") async throws -> (MobileSession, LibrarySync) {
        await service.base.set {
            $0.state = "allowed"
            $0.abilities = ["library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": false] as [String: Any],
                            "continuity": ["version": 1, "personal": true] as [String: Any]]
        }
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: place + "-Reading"), library: LocalLibrary(root.appending(path: place)),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { session.connection != nil })
        return (session, try #require(session.librarySync))
    }

    private func start(_ sync: LibrarySync) async {
        sync.turn(true)
        #expect(await until { sync.last != nil && !sync.isWorking })
    }

    private func collect(_ session: MobileSession, _ title: String, _ text: String, files: [(String, Data)] = []) async throws -> String {
        let inbox = inbox, id = try #require(inbox.store(title: title, text: text, files: files.map { (name: $0.0, data: $0.1) }))
        #expect(await session.collect(id, from: inbox))
        return id.uuidString.lowercased()
    }

    private func edit(_ session: MobileSession, _ id: String, _ body: String) async throws {
        let library = try #require(session.library), entry = try #require(try await library.entry(id))
        let new = LocalLibrary.Brought(title: entry.title, body: body, category: "", source: "", updated: nil, link: nil, files: [], origin: "")
        #expect(try await library.bring(new, as: id, over: entry.rev) != nil)
    }

    @Test func nothingMovesBeforeThePersonAgrees() async throws {
        await service.set { $0.articles["far"] = .init(title: "服务上的", body: "正文") }
        let (session, sync) = try await connected()
        _ = try await collect(session, "手机上的", "正文")
        await sync.run(whole: true)
        #expect(sync.asks && !sync.isOn)
        #expect(await service.articles.count == 1)
        #expect(try await session.library?.all().count == 1)
        sync.turn(false)
        #expect(!sync.asks)
    }

    @Test func bothSidesGetWhatTheOtherHas() async throws {
        let picture = Data("图".utf8)
        await service.set {
            $0.articles["far"] = .init(title: "服务上的", body: "正文 ![图](<attachments/a.png>)", category: "论文", source: "某刊",
                                       files: [["name": "a.png", "data": picture.base64EncodedString(), "sha256": SparkTransport.fingerprint(picture)]])
            $0.articles["report"] = .init(title: "报告", body: "引文", category: "报告")
        }
        let (session, sync) = try await connected(), library = try #require(session.library)
        let id = try await collect(session, "手机上的", "想法", files: [("图.png", picture)])
        await start(sync)
        let there = await service.articles
        #expect(there[id]?.title == "手机上的" && there[id]?.category == "随手记" && there[id]?.files.first?["name"] == "图.png")
        let entry = try #require(try await library.entry("far"))
        #expect(entry.category == "论文" && entry.source == "某刊" && entry.updated == 100)
        #expect(try await library.whole("far")?.files.first?.data == picture)
        #expect(try await library.entry("report") == nil)

        // A second round has nothing to do.
        await service.forgetOperations()
        await sync.run(whole: true)
        #expect(await !service.operations.contains { ["put", "read", "archive"].contains($0) })
        #expect(sync.problem == nil && sync.held.isEmpty)
    }

    @Test func theSideThatChangedCounts() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧"); $0.articles["b"] = .init(title: "乙", body: "旧") }
        let (session, sync) = try await connected()
        await start(sync)
        await service.set { $0.articles["a"]?.body = "服务改的"; $0.articles["a"]?.rev = 2 }
        try await edit(session, "b", "手机改的")
        await sync.run(whole: true)
        #expect(try await session.library?.whole("a")?.body == "服务改的")
        #expect(await service.articles["b"]?.body == "手机改的")
        #expect(try await session.library?.all().count == 2)
    }

    @Test func twoChangesAreBothKept() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧") }
        let (session, sync) = try await connected()
        await start(sync)
        await service.set { $0.articles["a"]?.body = "服务改的"; $0.articles["a"]?.rev = 2 }
        try await edit(session, "a", "手机改的")
        await sync.run(whole: true)
        let library = try #require(session.library), entries = try await library.all()
        let copy = try #require(entries.first { $0.id != "a" })
        #expect(try await library.whole("a")?.body == "服务改的")
        #expect(try await library.whole(copy.id)?.body == "手机改的" && copy.title == "甲（手机上的改动）")
        #expect(await service.articles[copy.id]?.body == "手机改的")
        #expect(await service.articles["a"]?.body == "服务改的")
    }

    @Test func sharedArticlesWaitForThePerson() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧", shared: true) }
        let (session, sync) = try await connected()
        await start(sync)
        try await edit(session, "a", "新")
        await sync.run(whole: false)
        #expect(sync.held.map(\.reason) == [.shared])
        #expect(await service.articles["a"]?.body == "旧")
        #expect(await service.articles["a"]?.shared == true)
        await sync.allow("a")
        #expect(sync.held.isEmpty)
        #expect(await service.articles["a"]?.body == "新")
    }

    /// Sharing gives the article a new number while its text stays.
    @Test func anArticleSharedMeanwhileIsNotOverwritten() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧") }
        let (session, sync) = try await connected()
        await start(sync)
        await service.set { $0.articles["a"]?.shared = true; $0.articles["a"]?.rev = 2 }
        try await edit(session, "a", "新")
        await sync.run(whole: false)
        #expect(sync.held.map(\.reason) == [.shared])
        #expect(await service.articles["a"]?.body == "旧")
    }

    @Test func theTrashIsSharedBothWays() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一"); $0.articles["b"] = .init(title: "乙", body: "二") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        await service.set { $0.articles["b"]?.archived = true; $0.articles["b"]?.rev = 2 }
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.archived == true)
        #expect(try await library.entry("b")?.archived == true)

        // One comes back on the service, the other is deleted here for good and stays away.
        await service.set { $0.articles["b"]?.archived = false; $0.articles["b"]?.rev = 3 }
        try await library.delete("a")
        await sync.run(whole: true)
        await sync.run(whole: true)
        #expect(try await library.entry("b")?.archived == false)
        #expect(try await library.entry("a") == nil)
        #expect(await service.articles["a"]?.archived == true)
    }

    @Test func aLostReplyDoesNotStoreTwice() async throws {
        let (session, sync) = try await connected()
        let id = try await collect(session, "手机上的", "想法")
        await service.set { $0.losing = ["put"] }
        await start(sync)
        #expect(await service.articles.count == 1)
        #expect(await service.articles[id]?.rev == 1)
        #expect(try await session.library?.all().count == 1 && sync.problem == nil)
    }

    @Test func aRefusedArticleDoesNotStopTheOthers() async throws {
        await service.set { $0.refusesPut = 413; $0.articles["far"] = .init(title: "服务上的", body: "正文") }
        let (session, sync) = try await connected()
        let id = try await collect(session, "太大", "想法")
        await start(sync)
        #expect(sync.held.map(\.id) == [id])
        #expect(try await session.library?.entry("far") != nil && sync.problem == nil)
    }

    @Test func withoutANetworkEverythingWaits() async throws {
        let (session, sync) = try await connected()
        await start(sync)
        let id = try await collect(session, "手机上的", "想法")
        await service.set { $0.away = true }
        await sync.run(whole: true)
        #expect(sync.problem != nil)
        await service.set { $0.away = false }
        await sync.run(whole: true)
        #expect(await service.articles[id] != nil)
        #expect(sync.problem == nil)
    }

    @Test func choicesGoBothWays() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", starred: true); $0.articles["b"] = .init(title: "乙", body: "二") }
        let (session, sync) = try await connected()
        await start(sync)
        let local = try #require(session.local), a = ShelfItem.Key(kind: .doc, id: "a"), b = ShelfItem.Key(kind: .doc, id: "b")
        #expect(local.store.record(a).starred?.value == true)
        local.store.set(.starred, true, of: ShelfItem(kind: .doc, id: "b", title: "", rev: 0, updated: 0))
        await sync.run(whole: false)
        #expect(await service.articles["b"]?.starred == true)
        local.store.set(.starred, false, of: ShelfItem(kind: .doc, id: "a", title: "", rev: 0, updated: 0))
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.starred == false)
        // Erasing the notes of this phone is no wish to erase them on the service.
        local.store.erase()
        await sync.run(whole: true)
        #expect(await service.articles["b"]?.starred == true)
        #expect(local.store.record(b).starred?.value == true)
    }

    @Test func untouchedSubscriptionsStayHere() async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        let feed = Feed(id: UUID(), title: "某刊", kind: "信息", address: "https://example.org/feed", added: Date(), start: 1)
        let item = FeedItem(title: "新文", link: "https://example.org/1", text: "正文", key: "1")
        let id = try #require(try await library.take(item, of: feed, at: Date()))
        await start(sync)
        #expect(await service.articles.isEmpty)
        try #require(session.local).store.set(.starred, true, of: ShelfItem(kind: .doc, id: id, title: "", rev: 0, updated: 0))
        await sync.run(whole: false)
        #expect(await service.articles[id]?.starred == true)
    }

    @Test func articlesOfOneAccountDoNotGoToAnother() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一") }
        let (session, sync) = try await connected()
        await start(sync)
        #expect(try await session.library?.entry("a")?.origin != nil)
        await session.disconnect()
        #expect(session.librarySync == nil)
        #expect(try await session.library?.entry("a") != nil)
    }
}
