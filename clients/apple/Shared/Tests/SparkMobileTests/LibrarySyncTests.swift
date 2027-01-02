import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// A service that keeps the articles of one member by the rules of `workspace.py`.
actor ArticleService {
    struct Article: Sendable {
        var title, body: String
        var rev = 1, archived = false, shared = false
        var category = "", source = ""
        var files = [[String: String]]()
        var version = 0, read = false, starred = false, remark = "", tags = [String]()
        /// Somebody else's, and what newer services say about an article.
        var owner: String?, link: String?, textRev: Int?, updated = 100, summary = ""
        var overview = false
        /// What only the library of a phone may say.
        var away: String?
        /// It is an episode of that video, or of a page.
        var isEpisode = false, video: String?, page: String?, notes = "", size: Int?, track: String?, number: Int?, seconds: Int?, published: Int?
    }

    let base = FakeService()
    var articles = [String: Article]()
    var away = false, refusesPut: Int?, isFull = false
    /// Changes when the service was set back to a backup.
    var restored: String?
    /// Reading these fails.
    var corrupt = Set<String>()
    /// What the service says a summary is about.
    var digests = [String: [String: String]]()
    /// Put away and written anew after the list was read, while the numbers are asked for.
    var replacing: (old: String, new: String, article: Article)?
    /// Replies of these operations get lost once.
    var losing = Set<String>()
    /// After such a loss nothing answers any more.
    var breaksOff = false
    /// Nothing answers any more once this one was done.
    var endsAfter: String?
    /// Another member of the workspace has these.
    var taken = Set<String>()
    /// Texts do not get through, and everything small does.
    var isWeak = false, uploads = 0
    /// These are too long for the network.
    var endless = Set<String>()
    /// The service answers with an error to everything about these, or to these operations.
    var failing = Set<String>(), broken = [String: Int]()
    /// The list says how often the reading state of an article changed. Older services only count highlights and notes of passages.
    var tellsNumbers = false
    /// Whose articles they are.
    var owner = "owner"
    /// Runs before a text is stored.
    var gate: (@Sendable () async -> Void)?
    /// The list never ends.
    var isEndless = false
    /// When the phone was here before.
    var since: Int?
    /// Runs before an article or an episode is given out.
    var reading: (@Sendable () async -> Void)?
    private(set) var operations = [String]()

    func set(_ change: @Sendable (isolated ArticleService) -> Void) { change(self) }
    func forgetOperations() { operations = [] }
    func rewrite(_ id: String, _ body: String) {
        articles[id]!.body = body
        articles[id]!.rev += 1
    }

    nonisolated var send: SparkTransport.Send { { request, certificate, limits in try await self.answer(request, certificate, limits) } }

    private func answer(_ request: URLRequest, _ certificate: String?, _ limits: SparkTransport.Limits) async throws -> (Data, HTTPURLResponse) {
        guard !away else { throw ReadingProblem.unreachable }
        let operation = request.url!.lastPathComponent
        let input = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
        operations.append(operation)
        func reply(_ status: Int, _ value: [String: Any]) throws -> (Data, HTTPURLResponse) {
            if losing.remove(operation) != nil { away = breaksOff; throw ReadingProblem.lost }
            if endsAfter == operation { (endsAfter, away) = (nil, true) }
            return (try JSONSerialization.data(withJSONObject: value), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func conflict() throws -> (Data, HTTPURLResponse) { try reply(409, ["error": "revision_conflict"]) }
        let id = input["id"] as? String ?? (input["target"] as? [String: Any])?["id"] as? String ?? "", article = articles[id]
        if let status = broken[operation] ?? (failing.contains(id) ? 503 : nil) { return try reply(status, ["error": status == 507 ? "storage_full" : "unavailable"]) }
        switch operation {
        case "shelf" where isEndless: return try reply(200, ["items": [Any](), "next": "page-\(operations.count)"])
        case "shelf":
            let words = input["query"] as? String ?? ""
            return try reply(200, ["items": articles.filter { !$0.value.archived && (words.isEmpty || ($0.value.title + $0.value.body).contains(words)) }.sorted { $0.key < $1.key }.map { id, article in
                (["kind": article.isEpisode ? "job" : "doc", "id": id, "title": article.title, "rev": article.rev, "updated": article.updated, "owner": article.owner ?? owner, "shared": article.shared, "category": article.category,
                 "source": article.source, "summary": article.summary, "read": article.read, "starred": article.starred, "later": false, "notes": 0].merging(article.overview ? ["overview": true] : [:]) { $1 } as [String: Any])
                    .merging(tellsNumbers ? ["personal": article.version] : [:]) { $1 }
                    .merging((["link": article.link, "textRev": article.textRev, "away": article.away, "size": article.size, "track": article.track, "number": article.number, "seconds": article.seconds, "published": article.published] as [String: Any?]).compactMapValues { $0 }) { $1 }
            }])
        case "visit": return try reply(200, ["since": since as Any? ?? NSNull(), "count": 0])
        case "versions":
            if let change = replacing {
                replacing = nil
                articles[change.old]?.archived = true
                articles[change.old]?.rev += 1
                articles[change.new] = change.article
            }
            return try reply(200, Dictionary(uniqueKeysWithValues: (input["ids"] as! [String]).compactMap { id in
                articles[id].flatMap { $0.archived ? nil : (id, $0.rev as Any) }
            }))
        case "pull":
            return try reply(200, ["items": articles.sorted { $0.key < $1.key }.map { id, article in
                ["id": id, "title": article.title, "rev": article.rev, "owner": "owner", "archived": article.archived]
                    .merging(digests[id].map { ["digest": $0] } ?? [:]) { $1 } as [String: Any]
            }])
        case "read":
            if let reading { await reading() }
            guard let article, !article.isEpisode else { return try reply(404, ["error": "not_found"]) }
            if endless.contains(id) { throw ReadingProblem.lost }
            if corrupt.contains(id) { return try reply(500, ["error": "attachment_corrupt"]) }
            return try reply(200, ["id": id, "title": article.title, "rev": article.rev, "owner": article.owner ?? "owner", "archived": article.archived, "shared": article.shared,
                                   "body": article.body, "attachments": article.files])
        case "reader":
            guard let article, !article.archived else { return try reply(404, ["error": "not_found"]) }
            if article.isEpisode {
                return try reply(200, (["kind": "job", "id": id, "title": article.title, "rev": article.rev, "updated": article.updated, "body": article.body, "summary": article.notes,
                                        "section": "body", "paragraph": 0, "marks": [Any](), "version": 0, "owner": owner, "video": article.video, "page": article.page, "published": article.published, "seconds": article.seconds] as [String: Any?]).compactMapValues { $0 })
            }
            return try reply(200, ["kind": "doc", "id": id, "title": article.title, "rev": article.rev, "updated": 100, "body": article.body, "summary": "", "section": "body",
                                   "paragraph": 0, "marks": [Any](), "version": 0, "owner": article.owner ?? "owner", "shared": article.shared])
        case "put":
            if let gate { await gate() }
            if isFull { return try reply(413, ["error": "storage_limit"]) }
            if let refusesPut { return try reply(refusesPut, ["error": "too_large"]) }
            if isWeak { uploads += 1; throw ReadingProblem.lost }
            if taken.contains(id) { return try reply(403, ["error": "not_owner"]) }
            guard input["base"] as? Int == article?.rev ?? 0, article?.archived != true else { return try conflict() }
            var new = article ?? Article(title: "", body: "", rev: 0)
            (new.title, new.body, new.rev, new.shared) = (input["title"] as! String, input["body"] as! String, new.rev + 1, false)
            if let category = input["category"] as? String { new.category = category }
            if let source = input["source"] as? String { new.source = source }
            if let files = input["attachments"] as? [[String: String]] { new.files = files }
            articles[id] = new
            return try reply(200, ["id": id, "rev": new.rev])
        case "archive", "restore":
            guard var new = article else { return try reply(404, ["error": "not_found"]) }
            guard input["rev"] as? Int == new.rev, new.archived == (operation == "restore") else { return try conflict() }
            (new.archived, new.rev, new.shared) = (!new.archived, new.rev + 1, false)
            articles[id] = new
            return try reply(200, ["id": id, "rev": new.rev, "archived": new.archived])
        case "personal_get":
            guard let article else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, ["version": article.version, "sourceRev": article.rev, "rev": article.rev, "fields": ["read": article.read, "starred": article.starred, "remark": article.remark, "tags": article.tags] as [String: Any]]
                .merging(restored.map { ["restored": $0] } ?? [:]) { $1 })
        case "personal_patch":
            guard var new = article, input["baseVersion"] as? Int == new.version, input["sourceRev"] as? Int == new.rev else { return try conflict() }
            let fields = input["set"] as? [String: Any] ?? [:]
            if let read = fields["read"] as? Bool { new.read = read }
            if let starred = fields["starred"] as? Bool { new.starred = starred }
            if let remark = fields["remark"] as? String { new.remark = remark }
            if (input["remove"] as? [String])?.contains("remark") == true { new.remark = "" }
            if let tags = fields["tags"] as? [String] {
                // The rule of `continuity.py`. One bad tag refuses the whole patch.
                guard tags.count <= 50, Set(tags).count == tags.count, tags.allSatisfy({ (1...64).contains($0.unicodeScalars.count) && !$0.allSatisfy(\.isWhitespace) }) else { return try reply(400, ["error": "invalid_request"]) }
                new.tags = tags
            }
            if (input["remove"] as? [String])?.contains("tags") == true { new.tags = [] }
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

    private func connected(_ place: String = "Local", certificate: String = FakeService.certificate, member: String? = nil) async throws -> (MobileSession, LibrarySync) {
        await service.base.set {
            $0.state = "allowed"
            $0.abilities = ["library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": false] as [String: Any],
                            "continuity": ["version": 1, "personal": true] as [String: Any]]
            if let member { $0.abilities["member"] = member }
        }
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: place + "-Reading"), library: LocalLibrary(root.appending(path: place)),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.open(FakeService.link(certificate: certificate))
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
        let new = LocalLibrary.Brought(title: entry.title, body: body, category: "", source: "", updated: nil, link: nil, files: [], origin: entry.origin)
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

    /// A report of this phone goes to the service once. One with the words of another account does not.
    @Test func reportsOfThisPhoneGoThere() async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        _ = try await library.report("report-own", title: "综合小结", body: "正文", summary: "", writer: "m", sources: ["x"], accounts: [])
        _ = try await library.report("report-other", title: "别人的", body: "正文", summary: "", writer: "m", sources: ["x"], accounts: ["other"])
        _ = try await library.report("report-both", title: "两边的", body: "正文", summary: "", writer: "m", sources: ["x"], accounts: ["other", "third"])
        await sync.run(whole: true)
        #expect(await service.articles["report-own"]?.category == "报告")
        #expect(await service.articles.count == 1)
        await service.forgetOperations()
        await sync.run(whole: true)
        #expect(await !service.operations.contains { ["put", "read", "archive"].contains($0) })
        #expect(sync.problem == nil && sync.held.isEmpty)
        #expect(try await library.entry("report-own")?.sources == ["x"])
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
        await sync.allow(try #require(sync.held.first))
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

    // A summary that the service wrote anew: the one before it stays on the phone until the new one is there.
    @Test func aReplacedSummaryStaysUntilTheNewOneHasArrived() async throws {
        await service.set { $0.articles["old"] = .init(title: "示例节目", body: "旧总结", source: "示例节目", overview: true) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set {
            $0.articles["old"]?.archived = true
            $0.articles["old"]?.rev = 2
            $0.articles["new"] = .init(title: "示例节目", body: "新总结", source: "示例节目", overview: true)
            $0.corrupt = ["new"]
        }
        await sync.run(whole: true)
        #expect(try await library.entry("old")?.archived == false)
        await service.set { $0.corrupt = [] }
        await sync.run(whole: true)
        await sync.run(whole: true)
        #expect(try await library.entry("old")?.archived == true)
        #expect(try await library.entry("new")?.archived == false)
    }

    // A summary with something of the person in it stays, whatever has not reached the service yet.
    @Test(arguments: ["star", "highlight", "reflection", "online star", "edited", "linked", "nothing"])
    func aReplacedSummaryWithSomethingInItStays(_ what: String) async throws {
        await service.set {
            $0.articles["old"] = .init(title: "示例节目", body: "旧总结", source: "示例节目", overview: true)
            $0.articles["other"] = .init(title: "另一篇", body: what == "linked" ? "见[[示例节目]]" : "无关")
        }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        let item = ShelfItem(kind: .doc, id: "old", title: "示例节目", rev: 1, updated: 0)
        let local = try #require(session.local).store
        switch what {
        case "star": local.set(.starred, true, of: item)
        case "highlight": local.change(item.key) { $0.highlights = [Highlight(id: UUID(), section: .body, paragraph: 0, leaf: 0, start: 0,
            seal: PassageSeal(Substring("旧总结").unicodeScalars[...]), quote: "旧总结", note: "", created: .now, updated: .now)] }
        case "reflection": local.change(item.key) { $0.reflection = "读后感" }
        case "online star": try #require(session.connection).store.set(.starred, true, of: item)
        case "edited": try await edit(session, "old", "手机改的")
        default: break
        }
        await service.set {
            $0.articles["old"]?.archived = true
            $0.articles["old"]?.rev = 2
            $0.articles["new"] = .init(title: "示例节目", body: "新总结", source: "示例节目", overview: true)
        }
        await sync.run(whole: true)
        await sync.run(whole: true)
        let stays = what != "nothing"
        #expect(try await library.entry("old")?.archived == !stays)
        #expect(try await library.entry("new")?.archived == false)
        #expect(sync.held.filter { $0.id == "old" }.count == (stays ? 1 : 0))
        #expect(await service.articles["old"]?.archived == true)
    }

    // The summary of a meeting is not named like the meeting, and a new one may be written in the middle of a round.
    @Test(arguments: ["meeting", "in the middle"]) func theOldSummaryNeverLeavesBeforeTheNewOneIsHere(_ what: String) async throws {
        let title = what == "meeting" ? "大会总结：示例大会" : "示例大会"
        let next = ArticleService.Article(title: title, body: "新总结", source: "示例大会", overview: true)
        await service.set { $0.articles["old"] = .init(title: title, body: "旧总结", source: "示例大会", overview: true) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set {
            $0.corrupt = ["new"]
            if what == "meeting" {
                $0.articles["old"]?.archived = true
                $0.articles["old"]?.rev = 2
                $0.articles["new"] = next
            } else {
                $0.replacing = ("old", "new", next)
            }
        }
        await sync.run(whole: true)
        #expect(try await library.entry("old")?.archived == false)
        await service.set { $0.corrupt = [] }
        await sync.run(whole: true)
        #expect(try await library.entry("old")?.archived == true)
        #expect(try await library.entry("new")?.archived == false)
    }

    // A summary that an earlier Spark synced says nothing of what it is, and the service has already replaced it.
    // Also an edit here, on a short round: it stays under its own name and nothing of it is sent.
    @Test(arguments: ["saved without kind", "edited, short round"]) func aMarkedSummaryOfAnEarlierSparkStays(_ what: String) async throws {
        await service.set { $0.articles["old"] = .init(title: "示例节目", body: "旧总结", source: "示例节目", overview: what != "saved without kind") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        if what == "saved without kind" {
            try #require(session.local).store.set(.starred, true, of: ShelfItem(kind: .doc, id: "old", title: "示例节目", rev: 1, updated: 0))
        } else {
            try await edit(session, "old", "手机改的")
        }
        await service.set {
            $0.digests["old"] = ["kind": "show", "category": "播客", "source": "示例节目"]
            $0.articles["old"]?.archived = true
            $0.articles["old"]?.rev = 2
            $0.articles["new"] = .init(title: "示例节目", body: "新总结", source: "示例节目", overview: true)
        }
        await sync.run(whole: what == "saved without kind")
        await sync.run(whole: true)
        #expect(try await library.entry("old")?.archived == false)
        #expect(sync.held.filter { $0.id == "old" }.count == 1)
        #expect(try await library.all().filter { !$0.archived }.map(\.id).sorted() == ["new", "old"])
        #expect(await service.articles.count == 2)
        #expect(await service.articles["old"]?.body == "旧总结")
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
        let feed = Feed(title: "某刊", kind: "信息", address: "https://example.org/feed", start: 1)
        let item = FeedItem(title: "新文", link: "https://example.org/1", text: "正文", key: "1")
        let id = try #require(try await library.take(item, of: feed, at: Date()))
        await start(sync)
        #expect(await service.articles.isEmpty)
        try #require(session.local).store.set(.starred, true, of: ShelfItem(kind: .doc, id: id, title: "", rev: 0, updated: 0))
        await sync.run(whole: false)
        #expect(await service.articles[id]?.starred == true)
    }

    /// Whoever had one translated or kept answers in it worked on it.
    @Test func subscriptionsWithATranslationOrAnswersGoThere() async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        let feed = Feed(title: "某刊", kind: "信息", address: "https://example.org/feed", start: 1)
        var ids = [String]()
        for key in ["1", "2"] { ids.append(try #require(try await library.take(FeedItem(title: "新文 " + key, link: "https://example.org/" + key, text: "正文", key: key), of: feed, at: Date()))) }
        await start(sync)
        #expect(await service.articles.isEmpty)
        #expect(try await library.rewrite(ids[0], "正文", to: "正文\n\n> 译文") != .gone)
        _ = try await library.append([.init(q: "问", a: "答")], to: ids[1], accounts: [])
        await sync.run(whole: true)
        #expect(await Set(service.articles.keys) == Set(ids))
        #expect(sync.held.isEmpty)
        // An answer made of another account's words stays here, and the person is told.
        _ = try await library.append([.init(q: "再问", a: "别处的话")], to: ids[1], accounts: ["other"])
        await sync.run(whole: true)
        #expect(await service.articles[ids[1]]?.body.contains("别处的话") == false)
        #expect(sync.held.map(\.id) == [ids[1]] && sync.held.first?.reason == .refused("里面有另一个账号的内容，不再同步到这里。"))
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

    /// The names of a workspace and a member are only what a service says about itself.
    @Test func aServiceThatOnlyCallsItselfTheSameIsAskedAboutAgain() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", starred: true, remark: "读后感") }
        let (session, sync) = try await connected()
        await start(sync)
        session.connection?.sync.turn(true)
        session.connection?.store.change(.init(kind: .doc, id: "a")) { $0.reflection = "只给自己看" }
        session.saveNotes()
        await session.disconnect()

        await service.set { $0.articles = [:]; $0.forgetOperations() }
        let (again, other) = try await connected(certificate: String(repeating: "ab", count: 32))
        #expect(other.asks && !other.isOn && again.connection?.store.syncs == nil)
        await other.resume()
        await again.connection?.sync.drain()
        #expect(await !service.operations.contains { ["put", "personal_patch", "read"].contains($0) })
        // Nor can it take anything away, once the person agreed.
        other.turn(true)
        #expect(await until { other.last != nil && !other.isWorking })
        #expect(try await again.library?.entry("a")?.archived == false)
        #expect(again.connection?.store.record(.init(kind: .doc, id: "a")).reflection == "只给自己看")

        // The one that was agreed with needs no question.
        await again.disconnect()
        let (_, third) = try await connected(certificate: String(repeating: "ab", count: 32))
        #expect(!third.asks && third.isOn)
    }

    /// The notes of one account must not reach another through an article that belongs to the phone.
    @Test func notesOfOneAccountDoNotGoToAnother() async throws {
        let (session, sync) = try await connected()
        let id = try await collect(session, "甲", "自己的正文"), key = ShelfItem.Key(kind: .doc, id: id)
        await start(sync)
        await service.set { $0.articles[id]?.remark = "只给公司看"; $0.articles[id]?.version += 1 }
        await sync.run(whole: true)
        #expect(session.local?.store.record(key).reflection == "只给公司看")
        await session.disconnect()

        await service.set { $0.articles = [:]; $0.forgetOperations() }
        let (again, other) = try await connected(member: "someone")
        await start(other)
        await other.run(whole: true)
        #expect(await service.articles[id]?.body == "自己的正文")
        #expect(await service.articles[id]?.remark == "")
        #expect(again.local?.store.record(key).reflection == "只给公司看")
    }

    /// Tags go both ways, and every side counts with what it added and what it took away.
    @Test func tagsAreJoinedOneByOne() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", tags: ["旧的", "共同"]) }
        let (session, sync) = try await connected(), key = ShelfItem.Key(kind: .doc, id: "a")
        await start(sync)
        let local = try #require(session.local)
        #expect(Set(local.store.record(key).tags) == ["旧的", "共同"])
        local.retag([key]) { $0.filter { $0 != "旧的" } + ["手机加的", "  手机加的 ", String(repeating: "长", count: 90)] }
        await service.set { $0.articles["a"]?.tags = ["旧的", "共同", "网页加的"]; $0.articles["a"]?.version += 1 }
        await sync.run(whole: true)
        let long = String(repeating: "长", count: 64), all = Set(["共同", "手机加的", "网页加的", long])
        #expect(await Set(service.articles["a"]?.tags ?? []) == all)
        #expect(Set(local.store.record(key).tags) == all)
        // Nothing is left to say.
        await service.forgetOperations()
        await sync.run(whole: true)
        #expect(await !service.operations.contains("personal_patch"))
        // All of them away.
        local.retag([key]) { _ in [] }
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.tags == [])
        #expect(local.store.record(key).tags.isEmpty)
    }

    /// Tags of an article that nobody touched here. The number of its state tells when they change.
    @Test(arguments: [true, false]) func tagsWrittenElsewhereArrive(tellsNumbers: Bool) async throws {
        await service.set { $0.tellsNumbers = tellsNumbers; for index in 0..<60 { $0.articles["a\(index)"] = .init(title: "甲\(index)", body: "一", version: 1, tags: ["网页"]) } }
        let (session, sync) = try await connected(), local = try #require(session.local)
        session.connection?.sync.turn(true)
        sync.pauses.retry = 0.02
        await start(sync)
        #expect(await until { local.store.all.values.count { $0.tags == ["网页"] } == 60 })
        #expect(await until { !sync.isWorking })
        await service.forgetOperations()
        await sync.run(whole: true)
        // One of them tells whether the service was set back, before and after.
        #expect(await service.operations.filter { $0 == "personal_get" }.count <= 1)
        #expect(await !service.operations.contains("reader"))
        await service.set { $0.articles["a3"]?.tags = ["网页", "后来的"]; $0.articles["a3"]?.version += 1 }
        await sync.run(whole: true)
        #expect(local.store.record(.init(kind: .doc, id: "a3")).tags == (tellsNumbers ? ["网页", "后来的"] : ["网页"]))
    }

    /// The Spark before this one joined everything except the tags, and nothing changed since.
    @Test func tagsArriveAfterAnUpdateOfSpark() async throws {
        await service.set { $0.tellsNumbers = true; $0.articles["a"] = .init(title: "甲", body: "一", version: 1, remark: "想法", tags: ["网页"]) }
        let key = ShelfItem.Key(kind: .doc, id: "a")
        do {
            let (session, sync) = try await connected()
            session.connection?.sync.turn(true)
            await start(sync)
            for store in [session.local?.store, session.connection?.store] { store?.change(key, tells: false) { $0.tagged = nil }; store?.flush() }
            sync.stop()
        }
        for file in try FileManager.default.subpathsOfDirectory(atPath: root.path) where file.contains("/Sync/") && file.hasSuffix(".json") {
            let url = root.appending(path: file), text = try String(contentsOf: url, encoding: .utf8)
            try text.replacingOccurrences(of: "\"tagged\":true", with: "\"tagged\":false").replacingOccurrences(of: "\"tags\":[\"网页\"]", with: "\"later\":false").write(to: url, atomically: true, encoding: .utf8)
        }
        let (session, sync) = try await connected()
        await sync.run(whole: true)
        #expect(session.local?.store.record(key).tags == ["网页"])
    }

    @Test func tooManyTagsDoNotHoldBackTheStar() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", tags: (0..<30).map { "网页\($0)" }) }
        let (session, sync) = try await connected(), key = ShelfItem.Key(kind: .doc, id: "a"), local = try #require(session.local)
        local.store.change(key) { $0.setTags((0..<30).map { "手机\($0)" }) }
        await start(sync)
        local.set(.starred, true, of: ShelfItem(kind: .doc, id: "a", title: "", rev: 1, updated: 0))
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.starred == true)
        #expect(await service.articles["a"]?.tags.count == 50)
        #expect(local.store.record(key).tags.count == 50)
    }

    @Test func tagsOfOneAccountDoNotGoToAnother() async throws {
        let (session, sync) = try await connected()
        let id = try await collect(session, "甲", "自己的正文"), key = ShelfItem.Key(kind: .doc, id: id)
        await start(sync)
        await service.set { $0.articles[id]?.tags = ["公司的项目"]; $0.articles[id]?.version += 1; $0.articles[id]?.starred = true }
        await sync.run(whole: true)
        session.local?.retag([key]) { $0 + ["自己的"] }
        await sync.run(whole: true)
        #expect(await service.articles[id]?.tags == ["公司的项目", "自己的"])
        #expect(session.local?.store.states[id]?.accounts.count == 1)
        #expect(try await session.episodes?.ownTags() == ["自己的"])
        // Taken away and put back, it is still theirs.
        session.local?.retag([key]) { _ in ["自己的"] }
        session.local?.retag([key]) { ["公司的项目"] + $0 }
        #expect(try await session.episodes?.ownTags() == ["自己的"])
        await sync.run(whole: true)
        // What a model said about an article of that account is about that account, too.
        await service.set { $0.articles["theirs"] = .init(title: "乙", body: "一") }
        await sync.run(whole: true)
        session.local?.retag([.init(kind: .doc, id: "theirs")]) { _ in ["并购项目"] }
        #expect(try await session.episodes?.ownTags() == ["自己的"])
        await session.disconnect()

        await service.set { $0.articles = [:]; $0.forgetOperations() }
        let (again, other) = try await connected(member: "someone")
        await start(other)
        await other.run(whole: true)
        #expect(await service.articles[id]?.tags == ["自己的"])
        #expect(again.local?.store.record(key).tags == ["公司的项目", "自己的"])
    }

    @Test func tagsWithoutRoomHereStayOnTheService() async throws {
        let (session, sync) = try await connected()
        let id = try await collect(session, "甲", "自己的正文"), key = ShelfItem.Key(kind: .doc, id: id)
        await start(sync)
        await service.set { $0.articles[id]?.tags = (0..<10).map { "甲方\($0)" }; $0.articles[id]?.version += 1; $0.articles[id]?.starred = true }
        await sync.run(whole: true)
        #expect(session.local?.store.record(key).tags.count == 10)
        await session.disconnect()

        await service.set { $0.articles = [:]; $0.forgetOperations(); $0.tellsNumbers = true; $0.owner = "someone" }
        let (again, other) = try await connected(member: "someone"), all = (0..<50).map { "乙方\($0)" }
        await start(other)
        await other.run(whole: true)
        await service.set { $0.articles[id]?.tags = all; $0.articles[id]?.version += 1 }
        for _ in 0..<3 {
            await other.run(whole: true)
            await service.set { $0.articles[id]?.version += 1 }
        }
        #expect(again.local?.store.record(key).tags.count == 50, "\(again.local?.store.record(key).tags ?? [])")
        #expect(await Set(service.articles[id]?.tags ?? []) == Set(all))
    }

    @Test func takingTheLastTagAwayStartsASync() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", tags: ["旧的"]) }
        let (session, sync) = try await connected(), key = ShelfItem.Key(kind: .doc, id: "a"), local = try #require(session.local)
        await start(sync)
        #expect(local.store.record(key).tags == ["旧的"])
        var told = 0
        let earlier = local.store.changed
        local.store.changed = { told += 1; earlier?($0) }
        local.retag([key]) { _ in [] }
        #expect(told == 1)
    }

    /// Deleting for good while the notes are being compared must not take them from the service.
    @Test func notesOfAnArticleThatIsBackAreNotErased() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", version: 1, remark: "读后感") }
        let (session, sync) = try await connected()
        await start(sync)
        let local = try #require(session.local), library = try #require(session.library)
        #expect(await local.setArchived(true, id: "a", rev: 1) == nil)
        // Another part of Spark took it out again, and the trash on the screen does not know.
        try await library.setArchived("a", false)
        #expect(await local.deleteForever("a") != nil)
        #expect(try await library.entry("a")?.archived == false)
        #expect(local.store.record(.init(kind: .doc, id: "a")).reflection == "读后感")
    }

    private func rewrite(_ id: String, _ body: String, rev: Int) async {
        await service.set { $0.articles[id]?.body = body; $0.articles[id]?.rev = rev }
    }

    // MARK: Nothing gets lost

    @Test func aDeletedArticleThatComesBackKeepsItsNotes() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", starred: true, remark: "读后感") }
        let (session, sync) = try await connected(), library = try #require(session.library), local = try #require(session.local)
        await start(sync)
        #expect(local.store.record(.init(kind: .doc, id: "a")).reflection == "读后感")
        try await library.setArchived("a", true)
        #expect(await local.deleteForever("a") == nil)
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.archived == true)
        await service.set { $0.articles["a"]?.archived = false; $0.articles["a"]?.rev = 3 }
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.remark == "读后感")
        #expect(await service.articles["a"]?.starred == true)
        await rewrite("a", "二", rev: 4)
        await sync.run(whole: true)
        #expect(try await library.whole("a")?.body == "二")
        #expect(await service.articles["a"]?.remark == "读后感")
        #expect(local.store.record(.init(kind: .doc, id: "a")).reflection == "读后感")
    }

    @Test func anArticleThatCannotBeReadIsNotDeletedElsewhere() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一"); $0.articles["b"] = .init(title: "乙", body: "二") }
        let (session, sync) = try await connected()
        await start(sync)
        await session.disconnect()
        try Data("坏".utf8).write(to: root.appending(path: "Local/Documents/a/entry.json"))
        let (again, next) = try await connected()
        await next.run(whole: true)
        #expect(await service.articles["a"]?.archived == false)
        // Changed there, it still cannot be put here, and the other one goes on.
        await rewrite("a", "新", rev: 2)
        await rewrite("b", "新", rev: 2)
        await next.run(whole: true)
        #expect(next.held.map(\.id) == ["a"] && next.problem == nil)
        #expect(try await again.library?.whole("b")?.body == "新")
    }

    @Test func deletingASharedArticleHereDoesNotEndTheSharing() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", shared: true) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        try await library.delete("a")
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.shared == true)
        #expect(sync.held.map(\.title) == ["甲"])
        await sync.allow(try #require(sync.held.first))
        #expect(await service.articles["a"]?.archived == true)
        #expect(sync.held.isEmpty)
    }

    /// The consent was for the sharing of that time.
    @Test func anOldConsentDoesNotEndALaterSharing() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧", shared: true) }
        let (session, sync) = try await connected()
        await start(sync)
        try await edit(session, "a", "新")
        await sync.run(whole: false)
        await service.set { $0.away = true }
        await sync.allow(try #require(sync.held.first))
        await service.set { $0.away = false; $0.articles["a"]?.rev = 2 }
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.shared == true)
        #expect(sync.held.map(\.reason) == [.shared])
    }

    @Test func aChangeInTheTrashIsKept() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await edit(session, "a", "手机改的")
        try await library.setArchived("a", true)
        await rewrite("a", "服务改的", rev: 2)
        await sync.run(whole: true)
        var bodies = Set<String>()
        for entry in try await library.all() { bodies.insert(try #require(try await library.whole(entry.id)).body) }
        #expect(bodies == ["手机改的", "服务改的"])
    }

    /// The same on a short round as on a full one.
    @Test(arguments: [false, true]) func aChangeToWhatWentIntoTheTrashThereIsKept(whole: Bool) async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await edit(session, "a", "手机改的")
        await service.set { $0.articles["a"]?.archived = true; $0.articles["a"]?.rev = 2 }
        await sync.run(whole: whole)
        #expect(await service.articles["a"]?.archived == true)
        #expect(try await library.entry("a")?.archived == true)
        let copy = try #require(try await library.all().first { !$0.archived })
        #expect(await service.articles[copy.id]?.body == "手机改的")
    }

    @Test func attachmentsThatChangedThereComeHere() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一") }
        let (session, sync) = try await connected()
        await start(sync)
        let picture = Data("图".utf8)
        await service.set {
            $0.articles["a"]?.files = [["name": "a.png", "data": picture.base64EncodedString(), "sha256": SparkTransport.fingerprint(picture)]]
            $0.articles["a"]?.rev = 2
        }
        await sync.run(whole: true)
        #expect(try await session.library?.whole("a")?.files.map(\.data) == [picture])
        #expect(try await session.library?.all().count == 1)
    }

    @Test func picturesThatCameLaterGoThere() async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        let id = try await collect(session, "网页", "![图](<https://a.example/1.png>)", files: [("附件.txt", Data("一".utf8))])
        await start(sync)
        let entry = try #require(try await library.entry(id)), picture = Data("图".utf8)
        #expect(try await library.illustrate(id, over: entry.rev, text: "![图](<图片-1.png>)", files: [("图片-1.png", picture)]) != nil)
        await sync.run(whole: true)
        let there = try #require(await service.articles[id])
        #expect(there.body == "![图](<图片-1.png>)" && Set(there.files.compactMap { $0["name"] }) == ["附件.txt", "图片-1.png"])
        // Both sides agree, so nothing more goes there and no copy appears.
        await service.forgetOperations()
        await sync.run(whole: true)
        #expect(await !service.operations.contains("put"))
        #expect(try await library.all().count == 1)
        // A new text alone leaves the files there as they are.
        #expect(try await library.whole(id)?.files.count == 2)
    }

    /// The numbers go on from the backup, so the same one may stand for another text.
    @Test func afterABackupBothTextsAreKept() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "新的", rev: 5, version: 1, remark: "新的感想") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await sync.run(whole: true)
        await service.set { $0.restored = "one"; $0.articles["a"] = .init(title: "甲", body: "备份里的", rev: 5) }
        await sync.run(whole: false)
        var bodies = Set<String>()
        for entry in try await library.all() { bodies.insert(try #require(try await library.whole(entry.id)).body) }
        #expect(bodies == ["新的", "备份里的"])
        #expect(session.local?.store.record(.init(kind: .doc, id: "a")).reflection == "新的感想")
        await sync.run(whole: true)
        #expect(try await library.all().count == 2)
    }

    // MARK: One article does not stop the others

    @Test func aDamagedArticleOnTheServiceDoesNotStopTheOthers() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一"); $0.articles["b"] = .init(title: "乙", body: "二"); $0.corrupt = ["a"] }
        let (session, sync) = try await connected()
        let id = try await collect(session, "手机上的", "想法")
        await start(sync)
        #expect(try await session.library?.entry("b") != nil)
        #expect(await service.articles[id] != nil)
        #expect(sync.held.map(\.id) == ["a"] && sync.problem == nil)
    }

    @Test func aMissingFileHereDoesNotStopTheOthers() async throws {
        let (session, sync) = try await connected()
        let bad = try await collect(session, "缺图", "想法", files: [("图.png", Data("图".utf8))]), good = try await collect(session, "完整", "想法")
        try FileManager.default.removeItem(at: root.appending(path: "Local/Documents/\(bad)/files"))
        await start(sync)
        #expect(await service.articles[good] != nil)
        #expect(await service.articles[bad] == nil)
        #expect(sync.held.map(\.id) == [bad])
    }

    @Test func aFullAccountStopsTheSendingAlone() async throws {
        await service.set { $0.isFull = true; $0.articles["far"] = .init(title: "服务上的", body: "正文") }
        let (session, sync) = try await connected()
        let first = try await collect(session, "一", "想法"), second = try await collect(session, "二", "想法")
        await start(sync)
        #expect(try await session.library?.entry("far") != nil)
        #expect(await service.operations.filter { $0 == "put" }.count == 1)
        #expect(sync.problem == "你的存储空间已满，请联系管理员提高上限。" && sync.held.isEmpty)
        await service.forgetOperations()
        await sync.run(whole: false)
        #expect(await !service.operations.contains("shelf"))
        await service.set { $0.isFull = false }
        await sync.run(whole: false)
        #expect(await service.articles[first] != nil)
        #expect(await service.articles[second] != nil)
        #expect(sync.problem == nil)
    }

    @Test func whatLiesInTheTrashThereIsNotSentAgainAndAgain() async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        let id = try await collect(session, "手机上的", "想法")
        await service.set { $0.articles[id] = .init(title: "手机上的", body: "别的", rev: 2, archived: true) }
        await start(sync)
        #expect(try await library.entry(id)?.archived == true)
        let copy = try #require(try await library.all().first { !$0.archived })
        #expect(await service.articles[copy.id] != nil)
        await service.forgetOperations()
        await sync.run(whole: true)
        #expect(await !service.operations.contains("put"))
    }

    @Test func aTextOfOneAccountIsMarkedAsSuch() async throws {
        let (session, sync) = try await connected()
        let id = try await collect(session, "手机上的", "想法")
        await start(sync)
        #expect(try await session.library?.entry(id)?.origin == nil)
        await rewrite(id, "在别处改的", rev: 2)
        await sync.run(whole: true)
        #expect(try await session.library?.entry(id)?.origin != nil)
    }

    @Test func aTextChangedBeforeItWentIntoTheTrashComesBackWithIt() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set { $0.articles["a"]?.body = "服务改的"; $0.articles["a"]?.archived = true; $0.articles["a"]?.rev = 3 }
        await sync.run(whole: true)
        try await library.setArchived("a", false)
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.archived == false)
        #expect(try await library.whole("a")?.body == "服务改的")
        #expect(await service.articles["a"]?.body == "服务改的")
    }

    @Test func aTextOfAnotherAccountStaysAwayFromAPairedArticle() async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        let id = try await collect(session, "手机上的", "想法")
        await start(sync)
        // Another account was connected meanwhile and brought its own text.
        let new = LocalLibrary.Brought(title: "手机上的", body: "另一个账号的", category: "", source: "", updated: nil, link: nil, files: [], origin: "other")
        _ = try await library.bring(new, as: id, over: 1)
        try #require(session.local).store.set(.starred, true, of: ShelfItem(kind: .doc, id: id, title: "", rev: 0, updated: 0))
        await sync.run(whole: true)
        #expect(await service.articles[id]?.body == "想法")
        #expect(await service.articles[id]?.starred == false)
        try await library.setArchived(id, true)
        await sync.run(whole: true)
        #expect(await service.articles[id]?.archived == false)
    }

    @Test func afterABackupTheAttachmentsHereAreKept() async throws {
        let picture = Data("图".utf8)
        await service.set {
            $0.articles["a"] = .init(title: "甲", body: "一", files: [["name": "a.png", "data": picture.base64EncodedString(), "sha256": SparkTransport.fingerprint(picture)]])
        }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set { $0.restored = "one"; $0.articles["a"]?.files = [] }
        await sync.run(whole: false)
        let copy = try #require(try await library.all().first { $0.id != "a" })
        #expect(try await library.whole(copy.id)?.files.map(\.data) == [picture])
        #expect(await service.articles[copy.id]?.files.count == 1)
    }

    /// An article that could not be compared after the restore is compared later, not overwritten.
    @Test func anArticleMissedAfterABackupIsStillCompared() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧", rev: 5); $0.articles["b"] = .init(title: "乙", body: "二") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set { $0.restored = "one"; $0.corrupt = ["a"]; $0.articles["a"]?.body = "备份里的" }
        await sync.run(whole: false)
        await service.set { $0.corrupt = [] }
        try await edit(session, "a", "手机改的")
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.body == "备份里的")
        var bodies = Set<String>()
        for entry in try await library.all() { bodies.insert(try #require(try await library.whole(entry.id)).body) }
        #expect(bodies == ["手机改的", "备份里的", "二"])
    }

    /// The worst that the second review found: nobody was connected when the notes were erased.
    @Test func erasingWithoutAServiceDoesNotEraseThere() async throws {
        /// Nothing here may hold the synchronisation of the first connection, which ends with it.
        func before() async throws -> (MobileSession, String) {
            let (session, sync) = try await connected(), id = try await collect(session, "甲", "正文")
            await start(sync)
            await service.set { $0.articles[id]?.remark = "想法"; $0.articles[id]?.starred = true; $0.articles[id]?.version += 1 }
            await sync.run(whole: true)
            #expect(session.local?.store.record(.init(kind: .doc, id: id)).reflection == "想法")
            await session.disconnect()
            return (session, id)
        }
        let (session, id) = try await before(), key = ShelfItem.Key(kind: .doc, id: id)
        #expect(session.librarySync == nil)
        session.local?.store.erase()
        #expect(session.local?.store.record(key).reflection == "")

        let (again, other) = try await connected()
        #expect(await until { other.last != nil && !other.isWorking })
        await other.run(whole: true)
        #expect(await service.articles[id]?.remark == "想法")
        #expect(await service.articles[id]?.starred == true)
        #expect(again.local?.store.record(key).reflection == "想法")
    }

    @Test func aCopyOfAnotherAccountsTextStaysWithIt() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "公司的") }
        let (session, sync) = try await connected(), library = try #require(session.library), local = try #require(session.local)
        await start(sync)
        let editor = local.editor("a")
        await editor.open()
        editor.body = "公司的，我改过"
        await editor.saveCopy()
        let copy = try #require(try await library.all().first { $0.id != "a" })
        #expect(copy.origin != nil)
        await session.disconnect()
        await service.set { $0.articles = [:]; $0.forgetOperations() }
        let (_, other) = try await connected(member: "someone")
        await start(other)
        await other.run(whole: true)
        #expect(await service.articles.isEmpty)
    }

    @Test(arguments: [true, false]) func anEditAfterALostReplyIsNoConflict(isNew: Bool) async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        var id = ""
        if !isNew { id = try await collect(session, "甲", "零"); await start(sync); try await edit(session, id, "一") }
        else { await start(sync); id = try await collect(session, "甲", "一") }
        await service.set { $0.losing = ["put"]; $0.breaksOff = true }
        await sync.run(whole: false)
        #expect(await service.articles[id]?.body == "一")
        try await edit(session, id, "二")
        await service.set { $0.away = false }
        await sync.run(whole: true)
        await sync.run(whole: false)
        #expect(await service.articles[id]?.body == "二")
        #expect(await service.articles.count == 1)
        #expect(try await library.all().count == 1)
        #expect(try await library.whole(id)?.body == "二")
    }

    /// The Mac takes back its change, and by chance has the text again that this phone sent long ago.
    @Test func anOldLostReplyDoesNotUndoALaterChange() async throws {
        let (session, sync) = try await connected(), library = try #require(session.library), id = try await collect(session, "甲", "零")
        await start(sync)
        try await edit(session, id, "一")
        await service.set { $0.losing = ["put"] }
        await sync.run(whole: true)
        for text in ["二", "一"] {
            await service.set { $0.articles[id]?.body = text; $0.articles[id]?.rev += 1 }
            await sync.run(whole: true)
            await sync.run(whole: true)
            #expect(await service.articles[id]?.body == text)
            #expect(try await library.whole(id)?.body == text)
        }
        #expect(try await library.all().count == 1)
    }

    @Test func aLongChangeOnAWeakNetworkIsSentOnceInARound() async throws {
        let (session, sync) = try await connected(), id = try await collect(session, "甲", "零")
        await start(sync)
        try await edit(session, id, "一")
        #expect(await until { !sync.isWorking })
        await service.set { $0.isWeak = true; $0.uploads = 0 }
        await sync.run(whole: true)
        #expect(await service.uploads == 1)
        #expect(sync.problem != nil)
        await service.set { $0.isWeak = false }
        await sync.run(whole: true)
        #expect(await service.articles[id]?.body == "一" && sync.problem == nil)
        // A new one beside it is sent once too.
        await service.set { $0.isWeak = true }
        try await edit(session, id, "二")
        let new = try await collect(session, "乙", "正文")
        #expect(await until { !sync.isWorking })
        await service.set { $0.uploads = 0 }
        await sync.run(whole: true)
        #expect(await service.uploads == 2)
        await service.set { $0.isWeak = false }
        await sync.run(whole: true)
        #expect(await service.articles[id]?.body == "二")
        #expect(await service.articles[new] != nil)
    }

    @Test func aStarFromElsewhereStaysWithoutAList() async throws {
        let (session, sync) = try await connected()
        let id = try await collect(session, "甲", "正文"), key = ShelfItem.Key(kind: .doc, id: id)
        await start(sync)
        await service.set { $0.articles[id]?.starred = true; $0.articles[id]?.version += 1 }
        await sync.run(whole: true)
        #expect(session.local?.store.record(key).starred?.value == true)
        await session.disconnect()
        let (again, other) = try await connected()
        #expect(await until { again.librarySync != nil })
        await again.connection?.shelf.reload()
        await other.run(whole: false)
        #expect(again.local?.store.record(key).starred?.value == true)
    }

    @Test func anArticleThatTheBackupDoesNotHaveGoesThereAgain() async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        let id = try await collect(session, "甲", "正文")
        await start(sync)
        try await library.setArchived(id, true)
        await sync.run(whole: false)
        #expect(await service.articles[id]?.archived == true)
        await service.set { $0.articles[id] = nil; $0.restored = "one" }
        await sync.run(whole: true)
        try await library.setArchived(id, false)
        await sync.run(whole: false)
        #expect(await service.articles[id]?.body == "正文")
    }

    @Test func anArticleThatAnotherMemberHasGetsItsOwnName() async throws {
        let (session, sync) = try await connected()
        await start(sync)
        let id = try await collect(session, "甲", "一")
        await service.set { $0.taken = [id]; $0.losing = ["put"] }
        await sync.run(whole: false)
        await sync.run(whole: false)
        let there = await service.articles
        #expect(there.count == 1 && there[id] == nil)
        #expect(sync.held.isEmpty)
        try await edit(session, id, "二")
        await sync.run(whole: true)
        #expect(await service.articles.values.map(\.body) == ["二"])
        #expect(try await session.library?.all().count == 1)
    }

    @Test func theTrashOfABackupTakesNothingAway() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "新的", rev: 6); $0.articles["b"] = .init(title: "乙", body: "二") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set { $0.restored = "one"; $0.articles["a"]?.body = "旧的"; $0.articles["a"]?.rev = 4; $0.articles["a"]?.archived = true }
        await sync.run(whole: true)
        await sync.run(whole: true)
        var bodies = Set<String>()
        for entry in try await library.all() where !entry.archived { bodies.insert(try #require(try await library.whole(entry.id)).body) }
        #expect(bodies.contains("新的"))
    }

    @Test func aLongArticleOnAWeakNetworkDoesNotStopTheOthers() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "长"); $0.articles["b"] = .init(title: "乙", body: "二"); $0.endless = ["a"] }
        let (session, sync) = try await connected(), library = try #require(session.library), id = try await collect(session, "丙", "三")
        await start(sync)
        #expect(try await library.entry("b") != nil)
        #expect(await service.articles[id]?.body == "三")
        #expect(sync.problem != nil)
        await service.set { $0.endless = [] }
        await sync.run(whole: true)
        #expect(try await library.entry("a") != nil && sync.problem == nil)
    }

    @Test func aDeletionIsNotUndoneByABackup() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", rev: 3) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        try await library.delete("a")
        await service.set { $0.restored = "one" }
        await sync.run(whole: false)
        #expect(try await library.entry("a") == nil)
        #expect(await service.articles["a"]?.archived == true)
    }

    @Test func aNumberFromBeforeABackupDoesNotDeleteAnotherText() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一", rev: 3) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        try await library.delete("a")
        await service.set { $0.restored = "one"; $0.articles["a"]?.body = "另一篇"; $0.corrupt = ["a"] }
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.archived == false)
    }

    @Test func ownThoughtsAfterThoseOfAnotherAccountGoOut() async throws {
        let (session, sync) = try await connected()
        let id = try await collect(session, "甲", "自己的正文"), key = ShelfItem.Key(kind: .doc, id: id)
        await start(sync)
        await service.set { $0.articles[id]?.remark = "只给公司看"; $0.articles[id]?.version += 1 }
        await sync.run(whole: true)
        await session.disconnect()
        await service.set { $0.articles = [:]; $0.forgetOperations() }
        let (again, other) = try await connected(member: "someone"), page = try #require(again.local).page(kind: .doc, id: id, title: "甲", updated: 0)
        page.setReflection("")
        page.setReflection("我自己的")
        await start(other)
        await other.run(whole: true)
        #expect(await service.articles[id]?.remark == "我自己的")
        _ = key
    }

    @Test func aDeletionIsNotUndoneBySharing() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "一") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        try await library.delete("a")
        await service.set { $0.articles["a"]?.shared = true; $0.articles["a"]?.rev = 2 }
        await sync.run(whole: true)
        #expect(try await library.entry("a") == nil)
        #expect(sync.held.map(\.reason) == [.sharedAndDeleted])
        #expect(await service.articles["a"]?.shared == true)
    }

    /// The consent was for what the person saw.
    @Test func aConsentToAnEarlierSharingIsNotEnough() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧", shared: true) }
        let (session, sync) = try await connected()
        await start(sync)
        try await edit(session, "a", "新")
        await sync.run(whole: false)
        let seen = try #require(sync.held.first)
        await service.set { $0.articles["a"]?.rev = 2 }
        await sync.run(whole: true)
        await sync.allow(seen)
        #expect(await service.articles["a"]?.shared == true)
        await sync.allow(try #require(sync.held.first))
        #expect(await service.articles["a"]?.body == "新")
    }

    @Test func aMissingFileInTheTrashDoesNotStopTheOthers() async throws {
        let picture = Data("图".utf8)
        await service.set {
            $0.articles["a"] = .init(title: "甲", body: "一", files: [["name": "a.png", "data": picture.base64EncodedString(), "sha256": SparkTransport.fingerprint(picture)]])
        }
        let (session, sync) = try await connected()
        await start(sync)
        try FileManager.default.removeItem(at: root.appending(path: "Local/Documents/a/files"))
        await service.set { $0.articles["a"]?.archived = true; $0.articles["a"]?.rev = 2; $0.articles["b"] = .init(title: "乙", body: "二") }
        await sync.run(whole: true)
        #expect(try await session.library?.entry("b") != nil)
        #expect(sync.held.map(\.id) == ["a"] && sync.problem == nil)
    }

    /// Not compared since the restore, changed here and in the trash there. This must come to an end.
    @Test(.timeLimit(.minutes(1))) func anUncomparedArticleInTheTrashEndsTheRound() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧", rev: 5) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set { $0.restored = "one"; $0.corrupt = ["a"] }
        await sync.run(whole: false)
        await service.set { $0.corrupt = []; $0.articles["a"]?.archived = true; $0.articles["a"]?.rev = 6 }
        try await edit(session, "a", "手机改的")
        await service.forgetOperations()
        let round = Task { await sync.run(whole: false) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(!sync.isWorking)
        #expect(await service.operations.count < 40)
        sync.stop()
        await round.value
        #expect(try await library.entry("a")?.archived == true)
        #expect(try await library.all().contains { !$0.archived && $0.title == "甲（手机上的改动）" })
    }

    // MARK: Words that must not get lost

    /// Changed on the service, put into the trash there, and taken out again here while the network ends.
    @Test func aTextTakenOutOfTheTrashIsComparedBeforeItIsOverwritten() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set { $0.articles["a"]?.body = "电脑改的"; $0.articles["a"]?.archived = true; $0.articles["a"]?.rev = 3 }
        await sync.run(whole: true)
        #expect(try await library.entry("a")?.archived == true)
        try await library.setArchived("a", false)
        await service.set { $0.endsAfter = "restore" }
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.archived == false)
        await service.set { $0.away = false }
        try await edit(session, "a", "手机改的")
        await sync.run(whole: false)
        await sync.run(whole: true)
        let texts = await service.articles.values.map(\.body)
        #expect(texts.contains("电脑改的") && texts.contains("手机改的"), "\(texts)")
        #expect(try await library.whole("a")?.body == service.articles["a"]?.body)
    }

    /// Changed here, and put into the trash on the service before that arrived.
    @Test func aTextThatFollowedIntoTheTrashIsTheSameOnBothSidesAfterwards() async throws {
        for isTakenOutHere in [true, false] {
            let id = isTakenOutHere ? "a" : "b"
            await service.set { $0.articles[id] = .init(title: "甲", body: "旧") }
            let (session, sync) = try await connected(isTakenOutHere ? "One" : "Two"), library = try #require(session.library)
            await start(sync)
            try await edit(session, id, "手机改的")
            await service.set { $0.articles[id]?.archived = true; $0.articles[id]?.rev = 2 }
            await sync.run(whole: true)
            #expect(try await library.entry(id)?.archived == true)
            if isTakenOutHere { try await library.setArchived(id, false) } else { await service.set { $0.articles[id]?.archived = false; $0.articles[id]?.rev = 3 } }
            await sync.run(whole: true)
            let texts = await service.articles.values.map(\.body)
            #expect(texts.contains("手机改的"), "\(texts)")
            #expect(try await library.entry(id)?.archived == false)
            #expect(try await library.whole(id)?.body == service.articles[id]?.body)
            await session.disconnect()
        }
    }

    @Test(arguments: ["a", "z"]) func notesOfTheOthersArriveWhenTheServiceFailsForOne(bad: String) async throws {
        for id in ["a", "m", "z"] { await service.set { $0.articles[id] = .init(title: id, body: "正文" + id) } }
        let (session, sync) = try await connected(), store = try #require(session.local?.store)
        await start(sync)
        session.connection?.sync.turn(true)
        for id in ["a", "m", "z"] { store.change(.init(kind: .doc, id: id)) { $0.reflection = "手机写的" + id } }
        await service.set { $0.failing = [bad] }
        await sync.run(whole: false)
        #expect(await service.articles["m"]?.remark == "手机写的m")
        #expect(await service.articles[bad]?.remark == "")
        #expect(sync.problem != nil)
        await service.set { $0.failing = [] }
        await session.connection?.sync.resume()
        await sync.run(whole: true)
        #expect(await service.articles[bad]?.remark == "手机写的" + bad)
        #expect(sync.problem == nil)
    }

    /// More articles fail than a round puts up with. The healthy ones come first in the next one.
    @Test func manyFailingArticlesDoNotHideTheRest() async throws {
        let bad = ["a", "b", "c", "d"]
        for id in bad + ["y", "z"] { await service.set { $0.articles[id] = .init(title: id, body: "旧" + id) } }
        let (session, sync) = try await connected(), store = try #require(session.local?.store)
        await start(sync)
        session.connection?.sync.turn(true)
        await service.set {
            $0.failing = Set(bad)
            for id in bad + ["z"] { $0.rewrite(id, "新") }
        }
        for id in bad { store.change(.init(kind: .doc, id: id)) { $0.reflection = "想法" + id } }
        try await edit(session, "y", "手机改的")
        store.change(.init(kind: .doc, id: "y")) { $0.reflection = "想法y" }
        for _ in 0..<6 {
            await session.connection?.sync.resume()
            await sync.run(whole: true)
        }
        #expect(try await session.library?.whole("z")?.body == "新")
        #expect(await service.articles["y"]?.body == "手机改的")
        #expect(await service.articles["y"]?.remark == "想法y")
        #expect(try await session.library?.whole("a")?.body == "旧a")
    }

    @Test func aServiceInTroubleIsAskedAgainLessAndLess() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧") }
        let (session, sync) = try await connected()
        await start(sync)
        sync.pauses.retry = 0.02
        await service.set { $0.broken = ["shelf": 503]; $0.rewrite("a", "新") }
        await sync.run(whole: true)
        #expect(sync.problem != nil)
        #expect(await until { await service.operations.filter { $0 == "shelf" }.count > 4 })
        await service.set { $0.broken = [:] }
        #expect(await until { try! await session.library?.whole("a")?.body == "新" })
        #expect(await until { sync.problem == nil })
    }

    @Test func aFullDiskIsNotSentTheSameAgainAndAgain() async throws {
        let (session, sync) = try await connected()
        await start(sync)
        sync.pauses.retry = 0.01
        for title in ["甲", "乙"] { _ = try await collect(session, title, "正文" + title) }
        await service.set { $0.broken = ["put": 507] }
        await service.forgetOperations()
        await sync.run(whole: false)
        #expect(sync.problem?.contains("存储空间已满") == true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await service.operations.filter { $0 == "put" }.count == 1)
        await service.set { $0.broken = [:] }
        await sync.run(whole: false)
        #expect(await service.articles.count == 2)
    }

    @Test(.timeLimit(.minutes(1))) func aListWithoutAnEndEndsTheRound() async throws {
        let (_, sync) = try await connected()
        await service.set { $0.isEndless = true }
        await start(sync)
        #expect(sync.problem == nil)
    }

    // MARK: Choices and notes

    @Test(arguments: [true, false]) func thoughtsWrittenElsewhereArrive(tellsNumbers: Bool) async throws {
        await service.set { $0.tellsNumbers = tellsNumbers; $0.articles["a"] = .init(title: "甲", body: "正文", version: 1, remark: "别处写的") }
        let (session, sync) = try await connected(), store = try #require(session.local?.store), key = ShelfItem.Key(kind: .doc, id: "a")
        session.connection?.sync.turn(true)
        await start(sync)
        #expect(store.record(key).reflection == "别处写的")

        await service.set { $0.articles["a"]?.remark = "别处又写的"; $0.articles["a"]?.version = 2 }
        await sync.run(whole: true)
        // An older service gives no sign of it. The article shows it when it is opened.
        #expect(store.record(key).reflection == (tellsNumbers ? "别处又写的" : "别处写的"))
        await service.forgetOperations()
        await sync.run(whole: true)
        #expect(await !service.operations.contains("reader"))
    }

    @Test(arguments: [true, false]) func whatWasTakenAwayElsewhereRightAfterTheUploadLeaves(tellsNumbers: Bool) async throws {
        await service.set { $0.tellsNumbers = tellsNumbers }
        let (session, sync) = try await connected(), store = try #require(session.local?.store)
        session.connection?.sync.turn(true)
        let id = try await collect(session, "手机上的", "正文"), key = ShelfItem.Key(kind: .doc, id: id)
        store.change(key) { $0.reflection = "手机写的" }
        await start(sync)
        #expect(await service.articles[id]?.remark == "手机写的")
        await service.set { $0.articles[id]?.remark = ""; $0.articles[id]?.version += 1 }
        await sync.run(whole: true)
        #expect(store.record(key).reflection == "")
        #expect(await service.articles[id]?.remark == "")
    }

    /// After a start, or for an article beyond the list, nothing tells what the service had.
    @Test func aStarTakenAwayWithoutAListGoesThere() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", version: 1, starred: true) }
        let key = ShelfItem.Key(kind: .doc, id: "a")
        do {
            let (session, sync) = try await connected()
            session.connection?.sync.turn(true)
            await start(sync)
            #expect(session.local?.store.record(key).starred?.value == true)
            session.local?.store.flush()
            session.connection?.store.flush()
            sync.stop()
        }
        let (session, sync) = try await connected(), store = try #require(session.local?.store)
        #expect(sync.isOn)
        let item = ShelfItem(kind: .doc, id: "a", title: "甲", rev: 1, updated: 0, starred: true)
        // A screen has shown it, and the sync has not read the list yet.
        session.connection?.remember([item], asked: Date())
        store.set(.starred, false, of: item)
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.starred == false)
        await sync.run(whole: true)
        #expect(store.record(key).starred?.value != true)
    }

    // MARK: Backups and deletions

    @Test(arguments: [true, false]) func aDeletionAfterALostReplyStays(isNew: Bool) async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        let id = try await collect(session, "甲", "正文")
        if !isNew {
            await sync.run(whole: true)
            try await edit(session, id, "改过")
        }
        await service.set { $0.losing = ["put"]; $0.breaksOff = true }
        await sync.run(whole: false)
        #expect(await service.articles[id]?.body == (isNew ? "正文" : "改过"))
        try await library.setArchived(id, true)
        try await library.delete(id)
        await service.set { $0.away = false }
        await sync.run(whole: true)
        #expect(try await library.entry(id) == nil)
        #expect(await service.articles[id]?.archived == true)
        await sync.run(whole: true)
        #expect(try await library.entry(id) == nil)
    }

    /// The only article lay in the trash when the backup was made.
    @Test func aBackupWithTheOnlyArticleInTheTrashIsNoticed() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", rev: 5) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set { $0.restored = "r1"; $0.articles["a"]?.rev = 2; $0.articles["a"]?.archived = true }
        await sync.run(whole: true)
        #expect(try await library.entry("a")?.archived == false)
        #expect(await service.articles["a"]?.archived == false)
        #expect(try await library.all().count == 1)
    }

    /// The same when a change of this phone goes there first.
    @Test func aChangeGoesToABackupThatHasTheArticleInTheTrash() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", rev: 5) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        await service.set { $0.restored = "r1"; $0.articles["a"]?.rev = 2; $0.articles["a"]?.archived = true }
        try await edit(session, "a", "手机改的")
        await sync.run(whole: false)
        await sync.run(whole: true)
        #expect(try await library.entry("a")?.archived == false)
        #expect(await service.articles["a"]?.archived == false)
        let texts = await service.articles.values.map(\.body)
        #expect(texts.contains("手机改的"), "\(texts)")
    }

    /// The backup still has the article outside the trash, where it went on both sides later.
    @Test func theTrashHereIsNotEmptiedByABackup() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", rev: 5) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.archived == true)
        await service.set { $0.restored = "r1"; $0.articles["a"]?.rev = 5; $0.articles["a"]?.archived = false }
        for _ in 0..<2 { await sync.run(whole: true) }
        #expect(try await library.entry("a")?.archived == true)
        #expect(await service.articles["a"]?.archived == true)
    }

    @Test func whatWasDeletedForGoodIsNotReadAgainAfterABackup() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", rev: 5); $0.articles["b"] = .init(title: "乙", body: "正文") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        try await library.delete("a")
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.archived == true)
        await service.set { $0.restored = "r1"; $0.articles["a"]?.rev = 5; $0.articles["a"]?.archived = false }
        for _ in 0..<2 { await sync.run(whole: true) }
        await service.forgetOperations()
        await sync.run(whole: true)
        #expect(await !service.operations.contains("read"))
        #expect(try await library.entry("a") == nil)
        // Sharing it there moves its number on, and nothing else.
        await service.set { $0.articles["a"]?.rev = 6; $0.articles["a"]?.shared = true }
        for _ in 0..<2 { await sync.run(whole: true) }
        #expect(try await library.entry("a") == nil)
    }

    @Test func whatTheServiceRefusedGoesThereAfterABackupWithoutIt() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文"); $0.articles["b"] = .init(title: "乙", body: "正文") }
        let (session, sync) = try await connected()
        await start(sync)
        try await edit(session, "a", "手机改的")
        await service.set { $0.refusesPut = 400 }
        await sync.run(whole: false)
        #expect(sync.held.count == 1)
        await service.set { $0.refusesPut = nil; $0.restored = "r1"; $0.articles["a"] = nil }
        for _ in 0..<2 { await sync.run(whole: true) }
        #expect(await service.articles["a"]?.body == "手机改的")
        #expect(sync.held.isEmpty)
    }

    // MARK: The switch and sharing

    @Test func turningItOffIsRememberedAlthoughTheNotesCannotBeWritten() async throws {
        do {
            let (session, sync) = try await connected()
            _ = try await collect(session, "甲", "正文")
            await start(sync)
            // A folder stands where the file of the notes belongs.
            let store = try #require(session.connection?.store), folder = root.appending(path: "Local-Reading")
            store.change(.init(kind: .doc, id: "x")) { $0.reflection = "想法" }
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" { try FileManager.default.removeItem(at: file) }
            try FileManager.default.createDirectory(at: folder.appending(path: store.identity.file).appending(path: "x"), withIntermediateDirectories: true)
            store.flush()
            #expect(store.problem != nil)
            sync.turn(false)
            sync.stop()
            try FileManager.default.removeItem(at: folder.appending(path: store.identity.file))
        }
        let (_, sync) = try await connected()
        #expect(!sync.isOn && !sync.asks)
    }

    @Test func noSecondNameAfterTheSwitchIsOff() async throws {
        let (session, sync) = try await connected()
        await start(sync)
        let id = try await collect(session, "甲", "正文")
        await service.set {
            $0.taken = [id]
            $0.gate = { await MainActor.run { sync.turn(false) } }
        }
        await service.forgetOperations()
        await sync.run(whole: false)
        #expect(await service.operations.filter { $0 == "put" }.count == 1)
        #expect(await service.articles.isEmpty)
    }

    @Test func aSharingThatEndedByItsDateHoldsNothingBack() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", shared: true) }
        let (session, sync) = try await connected()
        await start(sync)
        try await edit(session, "a", "手机改的")
        await sync.run(whole: true)
        #expect(sync.held.map(\.reason) == [.shared])
        await service.set { $0.articles["a"]?.shared = false }
        await sync.run(whole: true)
        #expect(sync.held.isEmpty)
        #expect(await service.articles["a"]?.body == "手机改的")
    }

    // MARK: What the review found

    /// A backup made every number doubtful while the article lay in the trash on both sides.
    @Test func whatIsTakenOutOfTheTrashThereAfterABackupStaysOut() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", rev: 5); $0.articles["b"] = .init(title: "乙", body: "正文") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        await sync.run(whole: true)
        await service.set { $0.restored = "r1" }
        await sync.run(whole: true)
        await service.set { $0.articles["a"]?.archived = false; $0.articles["a"]?.rev += 1 }
        for _ in 0..<2 { await sync.run(whole: true) }
        #expect(await service.articles["a"]?.archived == false)
        #expect(try await library.entry("a")?.archived == false)
        #expect(try await library.all().count == 2)
    }

    /// The number is the one this phone knows, and stands for another text since the backup.
    @Test func nothingIsSentWhileNobodyKnowsWhetherTheServiceWasSetBack() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧", rev: 6) }
        let (session, sync) = try await connected()
        await start(sync)
        await service.set { $0.restored = "r1"; $0.articles["a"]?.body = "电脑改的"; $0.broken = ["personal_get": 503] }
        try await edit(session, "a", "手机改的")
        await sync.run(whole: true)
        #expect(await service.articles["a"]?.body == "电脑改的")
        await service.set { $0.broken = [:] }
        for _ in 0..<2 { await sync.run(whole: true) }
        let texts = await service.articles.values.map(\.body)
        #expect(Set(texts) == ["电脑改的", "手机改的"], "\(texts)")
    }

    /// Changed after the backup was made and deleted here since. The old text does not come back.
    @Test(arguments: [true, false], [true, false]) func anOlderTextOfABackupDoesNotUndoADeletion(isGone: Bool, liesInTheTrash: Bool) async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "第二稿", rev: 5); $0.articles["b"] = .init(title: "乙", body: "正文") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        if isGone { try await library.delete("a") }
        await service.set { $0.restored = "r1"; $0.articles["a"]?.body = "第一稿"; $0.articles["a"]?.rev = 2; $0.articles["a"]?.archived = liesInTheTrash }
        for _ in 0..<3 { await sync.run(whole: true) }
        #expect(await service.articles["a"]?.archived == true)
        #expect(await service.articles.count == 2)
        #expect(try await library.entry("a")?.archived != false)
        #expect(try await library.all().filter { !$0.archived }.map(\.id) == ["b"])
        if !isGone { #expect(try await library.whole("a")?.body == "第二稿") }
    }

    @Test func aNoteDoesNotSendTheArticleToAFullDiskAgain() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文") }
        let (session, sync) = try await connected(), store = try #require(session.local?.store)
        session.connection?.sync.turn(true)
        await start(sync)
        sync.pauses.retry = 0.01
        store.change(.init(kind: .doc, id: "a")) { $0.reflection = "想法" }
        await service.set { $0.broken = ["put": 507, "personal_patch": 507] }
        // The note already waits when the article comes.
        await sync.run(whole: false)
        _ = try await collect(session, "新的", "正文")
        await service.forgetOperations()
        await sync.run(whole: true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await service.operations.filter { $0 == "put" }.count == 1)
        #expect(sync.problem?.contains("存储空间已满") == true)
        await service.set { $0.broken = [:] }
        await session.connection?.sync.resume()
        await sync.run(whole: true)
        #expect(await service.articles.count == 2)
        #expect(await service.articles["a"]?.remark == "想法")
    }

    /// One that failed once is not kept waiting by those that always fail. Nobody brings the app to the front in between.
    @Test func anArticleThatWorksAgainGetsItsTurn() async throws {
        let bad = ["a", "b", "c"]
        for id in bad + ["d"] { await service.set { $0.articles[id] = .init(title: id, body: "旧" + id) } }
        let (session, sync) = try await connected(), store = try #require(session.local?.store)
        await start(sync)
        session.connection?.sync.turn(true)
        await service.set { $0.failing = Set(bad + ["d"]); $0.rewrite("d", "新") }
        for id in bad + ["d"] { store.change(.init(kind: .doc, id: id)) { $0.reflection = "想法" + id } }
        for id in bad { await service.set { $0.rewrite(id, "新") } }
        for _ in 0..<3 { await sync.run(whole: true) }
        await service.set { $0.failing = Set(bad) }
        for _ in 0..<4 { await sync.run(whole: true) }
        #expect(try await session.library?.whole("d")?.body == "新")
        #expect(await service.articles["d"]?.remark == "想法d")
    }

    /// The service takes no more notes of this person, and still has those of the other devices.
    @Test func notesArriveAlthoughThoseOfThisPhoneAreRefused() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文") }
        let (session, sync) = try await connected(), store = try #require(session.local?.store), key = ShelfItem.Key(kind: .doc, id: "a")
        session.connection?.sync.turn(true)
        await start(sync)
        await service.set { $0.tellsNumbers = true; $0.broken = ["personal_patch": 413] }
        store.set(.starred, true, of: ShelfItem(kind: .doc, id: "a", title: "甲", rev: 1, updated: 0))
        await sync.run(whole: true)
        await service.set { $0.articles["a"]?.remark = "别处写的"; $0.articles["a"]?.version += 1 }
        await sync.run(whole: true)
        #expect(store.record(key).reflection == "别处写的")
    }

    /// A round that only sends does not read the list first.
    @Test(arguments: [true, false]) func theNextTextAfterALostReplyIsNoConflict(isNew: Bool) async throws {
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        let id = try await collect(session, "甲", "第一稿")
        if !isNew {
            await sync.run(whole: true)
            try await edit(session, id, "第二稿")
        }
        await service.set { $0.losing = ["put"]; $0.breaksOff = true }
        await sync.run(whole: false)
        try await edit(session, id, "最新的")
        await service.set { $0.away = false }
        await sync.run(whole: false)
        #expect(await service.articles.count == 1)
        #expect(await service.articles[id]?.body == "最新的")
        #expect(try await library.whole(id)?.body == "最新的")
    }

    /// The article was deleted here, and the service fails for it. The notes of the others still go out.
    @Test func aDeletionThatFailsDoesNotHoldBackTheNotes() async throws {
        for id in ["a", "b"] { await service.set { $0.articles[id] = .init(title: id, body: "正文" + id) } }
        let (session, sync) = try await connected(), library = try #require(session.library), store = try #require(session.local?.store)
        session.connection?.sync.turn(true)
        await start(sync)
        try await library.setArchived("a", true)
        try await library.delete("a")
        store.change(.init(kind: .doc, id: "b")) { $0.reflection = "想法" }
        await service.set { $0.restored = "r1"; $0.failing = ["a"] }
        await sync.run(whole: false)
        #expect(await service.articles["b"]?.remark == "想法")
        await service.set { $0.failing = [] }
        for _ in 0..<2 { await sync.run(whole: true) }
        #expect(await service.articles["a"]?.archived == true)
    }

    /// An edit sends what changed here, and the list that could not be read is still read later.
    @Test func anEditDoesNotEndTheWaitForTheList() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧"); $0.articles["b"] = .init(title: "乙", body: "旧") }
        let (session, sync) = try await connected()
        await start(sync)
        sync.pauses = (change: 0.01, whole: 60, retry: 0.15)
        await service.set { $0.broken = ["shelf": 503]; $0.rewrite("a", "电脑改的") }
        await sync.run(whole: true)
        await service.set { $0.broken = [:] }
        try await edit(session, "b", "手机改的")
        sync.soon()
        #expect(await until { await service.articles["b"]?.body == "手机改的" })
        #expect(await until { try! await session.library?.whole("a")?.body == "电脑改的" })
    }

    /// Older services do not say which articles have thoughts, so all are read, some at a time.
    @Test func allArticlesAreAskedInTheEnd() async throws {
        for number in 0..<60 { await service.set { $0.articles["n\(number)"] = .init(title: "\(number)", body: "正文\(number)", version: 1, remark: "想法") } }
        let (session, sync) = try await connected(), store = try #require(session.local?.store)
        session.connection?.sync.turn(true)
        sync.pauses.retry = 0.02
        await start(sync)
        #expect(await until { store.all.values.filter { $0.reflection == "想法" }.count == 60 })
    }

    @Test func aSharingThatEndedIsNoticedWithoutTheList() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", shared: true) }
        do {
            let (_, sync) = try await connected()
            await start(sync)
            sync.stop()
        }
        let (session, sync) = try await connected()
        try await edit(session, "a", "手机改的")
        await service.set { $0.articles["a"]?.shared = false }
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.body == "手机改的")
    }

    // MARK: What the second review found

    /// The app comes to the front while a change is on its way.
    @Test func aFullRoundAskedForDuringAShortOneFollows() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧"); $0.articles["b"] = .init(title: "乙", body: "旧") }
        let (session, sync) = try await connected()
        await start(sync)
        try await edit(session, "b", "手机改的")
        await service.set {
            $0.rewrite("a", "电脑改的")
            $0.gate = { await sync.run(whole: true) }
        }
        await sync.run(whole: false)
        #expect(try await session.library?.whole("a")?.body == "电脑改的")
        #expect(await service.articles["b"]?.body == "手机改的")
    }

    /// The list fails when its turn comes. Nobody asks again, and it is read later all the same.
    @Test(arguments: [true, false]) func aFullRoundThatFailedIsStillOwed(isBackup: Bool) async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧", rev: 3); $0.articles["b"] = .init(title: "乙", body: "旧") }
        let (session, sync) = try await connected()
        await start(sync)
        sync.pauses.retry = 0.05
        await service.set { $0.rewrite("a", "电脑改的"); $0.broken = ["shelf": 503] }
        if isBackup {
            await service.set { $0.restored = "r1" }
        } else {
            try await edit(session, "b", "手机改的")
            await service.set { $0.gate = { await sync.run(whole: true) } }
        }
        await sync.run(whole: false)
        #expect(sync.problem != nil)
        await service.set { $0.gate = nil; $0.broken = [:] }
        #expect(await until { try! await session.library?.whole("a")?.body == "电脑改的" })
        #expect(await until { sync.problem == nil })
    }

    /// The backup has the first text. The one in the trash of this phone is newer and is taken out again before the service knows of the trash.
    @Test func aTextTakenOutOfTheTrashAfterABackupGoesThere() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "第二稿", rev: 5) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        await service.set { $0.restored = "r1"; $0.articles["a"]?.body = "第一稿"; $0.articles["a"]?.rev = 2; $0.broken = ["archive": 503] }
        await sync.run(whole: true)
        try await library.setArchived("a", false)
        await service.set { $0.broken = [:] }
        await sync.run(whole: false)
        await service.set { $0.articles["a"]?.body += "，电脑又改"; $0.articles["a"]?.rev += 1 }
        await sync.run(whole: true)
        var texts = await service.articles.values.map(\.body)
        for entry in try await library.all() { texts.append(try await library.whole(entry.id)?.body ?? "") }
        #expect(texts.contains { $0.contains("第二稿") }, "\(texts)")
    }

    @Test func theTrashIsLeftAgainAlthoughTheReplyWasLost() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文") }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await library.setArchived("a", true)
        await service.set { $0.losing = ["archive"] }
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.archived == true)
        try await library.setArchived("a", false)
        for _ in 0..<2 { await sync.run(whole: true) }
        #expect(try await library.entry("a")?.archived == false)
        #expect(await service.articles["a"]?.archived == false)
    }

    /// The service was set back and still has the text that both sides knew.
    @Test func onlyAChangeOfThisPhoneMakesNoCopyAfterABackup() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧", rev: 3) }
        let (session, sync) = try await connected(), library = try #require(session.library)
        await start(sync)
        try await edit(session, "a", "手机改的")
        await service.set { $0.restored = "r1" }
        for _ in 0..<2 { await sync.run(whole: true) }
        #expect(await service.articles["a"]?.body == "手机改的")
        #expect(try await library.all().count == 1)
    }

    /// The next round finds everything in order and says so, although it did not read the list.
    @Test func oneFaultIsForgottenOnceItWorks() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧"); $0.articles["b"] = .init(title: "乙", body: "旧") }
        let (session, sync) = try await connected()
        await start(sync)
        try await edit(session, "a", "手机改的")
        await service.set { $0.failing = ["a"] }
        await sync.run(whole: false)
        #expect(sync.problem != nil)
        await service.set { $0.failing = [] }
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.body == "手机改的")
        #expect(sync.problem == nil)
    }

    /// The disk of the service is full, or it fails for what this phone sends. What others wrote still comes.
    @Test(arguments: [507, 500]) func notesArriveAlthoughNothingCanGoThere(status: Int) async throws {
        await service.set { $0.tellsNumbers = true }
        for id in ["a", "b"] { await service.set { $0.articles[id] = .init(title: id, body: "正文" + id) } }
        let (session, sync) = try await connected(), store = try #require(session.local?.store)
        session.connection?.sync.turn(true)
        await start(sync)
        store.change(.init(kind: .doc, id: "a")) { $0.reflection = "手机写的" }
        await service.set { $0.broken = ["personal_patch": status] }
        await sync.run(whole: true)
        for id in ["a", "b"] { await service.set { $0.articles[id]?.remark = "别处写的"; $0.articles[id]?.version += 1 } }
        await sync.run(whole: true)
        #expect(store.record(.init(kind: .doc, id: "b")).reflection == "别处写的")
        let both = store.record(.init(kind: .doc, id: "a")).reflection
        #expect(both.contains("别处写的") && both.contains("手机写的"), "\(both)")
        if status == 507 { #expect(sync.problem?.contains("存储空间已满") == true) }
    }

    /// The place of a highlight is unknown on the side of the service.
    @Test func aHighlightWithoutAPlaceKeepsBothNotesAndCanBeDeleted() async throws {
        let (session, _) = try await connected(), here = try #require(session.local?.store), there = try #require(session.connection?.store)
        let key = ShelfItem.Key(kind: .doc, id: "a"), id = UUID(), now = Date()
        func mark(_ words: String, _ note: String) -> Highlight {
            Highlight(id: id, section: .body, paragraph: 0, leaf: 0, start: 0, seal: PassageSeal(words), quote: nil, note: note, created: now, updated: now, agreed: note)
        }
        here.change(key) { $0.highlights = [mark("正文", "手机上的")] }
        there.change(key) { $0.highlights = [mark("", "电脑改的")] }
        guard case .joined(let both) = LibrarySync.join(here, key, there, key, nil, nil, "x") else { return #expect(Bool(false)) }
        for store in [here, there] {
            let note = try #require(store.record(key).highlights.first).note
            #expect(note.contains("手机上的") && note.contains("电脑改的"), "\(note)")
        }
        // Deleted here since, it leaves the service as well.
        here.change(key) { $0.highlights = [] }
        _ = LibrarySync.join(here, key, there, key, nil, both, "x")
        #expect(there.record(key).highlights.isEmpty && there.record(key).removed?[id.uuidString] != nil)
        #expect(here.record(key).highlights.isEmpty)
    }

    // MARK: While the person writes

    /// The cursor stays in the note, perhaps for hours. Nothing changes under it, so its words may go.
    @Test func ownWordsGoOutWhileThePersonWrites() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文") }
        let (session, sync) = try await connected(), local = try #require(session.local)
        session.connection?.sync.turn(true)
        await start(sync)
        let page = local.page(kind: .doc, id: "a", title: "甲", updated: 0)
        page.setWriting(true, in: UUID())
        page.setReflection("正在写的")
        await sync.run(whole: false)
        #expect(await service.articles["a"]?.remark == "正在写的")
    }

    /// The same in an article of the service.
    @Test func wordsBeingWrittenThereAreNotReplaced() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", version: 1, remark: "先前的") }
        let (session, _) = try await connected(), connection = try #require(session.connection), editor = UUID()
        connection.sync.turn(true)
        let page = connection.page(ShelfItem(kind: .doc, id: "a", title: "甲", rev: 1, updated: 0))
        await page.open()
        #expect(await until { page.record.reflection == "先前的" })
        page.setWriting(true, in: editor)
        page.setReflection("先前的，手机接着写")
        await service.set { $0.articles["a"]?.remark = "别处改的"; $0.articles["a"]?.version = 2 }
        await connection.sync.settle(page.item.key, on: page)
        #expect(page.record.reflection == "先前的，手机接着写")
        #expect(await service.articles["a"]?.remark == "别处改的")
        page.setWriting(false, in: editor)
        #expect(await until { await service.articles["a"]?.remark.contains("手机接着写") == true })
        #expect(page.record.reflection.contains("别处改的"))
    }

    /// The words of the other device wait until the person has finished.
    @Test func wordsBeingWrittenAreNotReplaced() async throws {
        await service.set { $0.tellsNumbers = true; $0.articles["a"] = .init(title: "甲", body: "正文", version: 1, remark: "先前的") }
        let (session, sync) = try await connected(), local = try #require(session.local), key = ShelfItem.Key(kind: .doc, id: "a"), editor = UUID()
        session.connection?.sync.turn(true)
        await start(sync)
        sync.pauses.change = 0.01
        let page = local.page(kind: .doc, id: "a", title: "甲", updated: 0)
        page.setWriting(true, in: editor)
        await service.set { $0.articles["a"]?.remark = "别处改的"; $0.articles["a"]?.version = 2 }
        await sync.run(whole: true)
        #expect(local.store.record(key).reflection == "先前的")
        page.setReflection("先前的，手机接着写")
        page.setWriting(false, in: editor)
        #expect(await until { local.store.record(key).reflection.contains("别处改的") })
        #expect(local.store.record(key).reflection.contains("手机接着写"))
        #expect(await until { await service.articles["a"]?.remark.contains("手机接着写") == true })
    }

    /// Back in the app after a minute, what other devices changed arrives.
    @Test func aMinuteLaterTheListIsReadAgain() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "旧") }
        let (_, sync) = try await connected()
        #expect(sync.pauses.whole == 60)
    }
}
