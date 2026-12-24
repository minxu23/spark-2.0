import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// A service that keeps articles of one member by the rules of `workspace.py`.
private actor DocumentService {
    struct Article { var title, body: String; var rev = 1, shared = false, archived = false }

    let base = FakeService()
    var articles = ["a": Article(title: "标题", body: "第一段\r\n\r\n第二段")]
    var receipts = [String: (String, Int)]()
    /// Replies of these operations get lost once, before or after the service acted.
    var losing = Set<String>(), dropping = Set<String>()
    private(set) var writes = 0
    var reports = Set<String>()

    func set(_ change: @Sendable (isolated DocumentService) -> Void) { change(self) }

    nonisolated var send: SparkTransport.Send { { request, certificate, limits in try await self.answer(request, certificate, limits) } }

    private func answer(_ request: URLRequest, _ certificate: String?, _ limits: SparkTransport.Limits) async throws -> (Data, HTTPURLResponse) {
        let operation = request.url!.lastPathComponent
        let input = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
        if dropping.remove(operation) != nil { throw ReadingProblem.lost }
        func reply(_ status: Int, _ value: [String: Any]) throws -> (Data, HTTPURLResponse) {
            if losing.remove(operation) != nil { throw ReadingProblem.lost }
            return (try JSONSerialization.data(withJSONObject: value), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func view(_ id: String, _ article: Article) -> [String: Any] {
            ["id": id, "title": article.title, "rev": article.rev, "owner": "owner", "archived": article.archived]
        }
        let id = input["id"] as? String ?? ""
        switch operation {
        case "read":
            guard let article = articles[id] else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, view(id, article).merging(["body": article.body, "shared": article.shared, "attachments": [[String: Any]]()]) { $1 })
        case "reader":
            guard let article = articles[id], !article.archived else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, ["kind": "doc", "id": id, "title": article.title, "rev": article.rev, "updated": 9, "body": article.body.replacing("\r\n", with: "\n"),
                                   "summary": "", "section": "body", "paragraph": 0, "marks": [[String: Any]](), "version": 0, "owner": "owner", "shared": article.shared])
        case "report_get":
            guard reports.contains(id), let article = articles[id] else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, ["id": id, "title": article.title, "rev": article.rev, "sources": [["state": "unavailable"]], "next": NSNull()])
        case "pull": return try reply(200, ["items": articles.sorted { $0.key < $1.key }.map { view($0.key, $0.value) }, "next": NSNull()])
        case "put":
            let name = input["request"] as! String, digest = (input["title"] as! String) + "|" + (input["body"] as! String)
            if let receipt = receipts[name] {
                return try receipt.0 == digest ? reply(200, ["id": id, "rev": receipt.1]) : reply(409, ["error": "request_changed"])
            }
            guard input["base"] as? Int == articles[id]?.rev ?? 0, articles[id]?.archived != true else { return try reply(409, ["error": "revision_conflict"]) }
            let rev = (articles[id]?.rev ?? 0) + 1
            articles[id] = Article(title: input["title"] as! String, body: input["body"] as! String, rev: rev)
            receipts[name] = (digest, rev)
            writes += 1
            return try reply(200, ["id": id, "rev": rev])
        case "archive", "restore":
            guard var article = articles[id], input["rev"] as? Int == article.rev, article.archived == (operation == "restore") else {
                return try reply(409, ["error": "revision_conflict"])
            }
            (article.rev, article.shared, article.archived) = (article.rev + 1, false, operation == "archive")
            articles[id] = article
            return try reply(200, ["id": id, "rev": article.rev, "archived": article.archived])
        default: return try await base.send(request, certificate, limits)
        }
    }
}

@MainActor @Suite final class EditorTests {
    private var held = [MobileSession]()
    private let folder = FileManager.default.temporaryDirectory.appending(path: "spark-editor-" + UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func phone(_ service: DocumentService, reports: Bool = false) async throws -> Connection {
        await service.base.set {
            $0.state = "allowed"
            if reports { $0.abilities = ["reports": ["version": 1, "save": true] as [String: any Sendable]] }
        }
        let session = MobileSession(store: MemoryStore(), notes: folder, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        _ = await until { session.connection != nil }
        return try #require(session.connection)
    }

    @Test func aSavedArticleIsReadAgain() async throws {
        let service = DocumentService(), connection = try await phone(service), page = connection.page(.sample("a"))
        await page.open()
        let editor = connection.editor("a")
        await editor.open()
        #expect(editor.body == "第一段\r\n\r\n第二段" && !editor.isChanged && editor.plan == .directSave)
        editor.title = "新标题"
        await editor.save()
        #expect(editor.saved?.id == "a" && connection.drafts.drafts.isEmpty)
        #expect(page.document?.title == "新标题")
        // What was not changed stays as it was, down to the line ends.
        #expect(await service.articles["a"]?.body == "第一段\r\n\r\n第二段")
    }

    @Test func aLostReplySavesOnce() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        editor.body = "改过"
        await service.set { $0.losing = ["put"] }
        await editor.save()
        #expect(editor.uncertain && editor.saved == nil && connection.drafts.drafts.count == 1)
        await editor.save()
        #expect(editor.saved != nil)
        #expect(await service.writes == 1)

        // The words went on after a lost reply, and the first ones had arrived.
        let next = connection.editor("a")
        await next.open()
        next.body = "一"
        await service.set { $0.losing = ["put"] }
        await next.save()
        next.body = "二"
        await next.save()
        #expect(next.saved != nil && next.conflict == nil)
        #expect(await service.articles["a"]?.body == "二")
    }

    @Test func aDraftOutlivesTheApp() async throws {
        let service = DocumentService(), editor = try await phone(service).editor("a")
        await editor.open()
        editor.body = "没存完"
        await service.set { $0.losing = ["put"] }
        await editor.save()
        // The app ended here. The save had arrived.
        let again = try await phone(service)
        #expect(again.drafts.drafts.map(\.id) == ["a"])
        let later = again.editor("a")
        await later.open()
        #expect(!later.isChanged && later.conflict == nil && again.drafts.drafts.isEmpty)
        #expect(await service.writes == 1)
    }

    @Test func anotherWindowDoesNotDropTheDraft() async throws {
        let service = DocumentService(), connection = try await phone(service), one = connection.editor("a"), two = connection.editor("a")
        await one.open()
        await two.open()
        one.body = "没存完"
        one.keep()
        two.keep()
        #expect(connection.drafts.drafts.map(\.text.body) == ["没存完"])
        // Its own words may go when they are taken back.
        one.body = "第一段\r\n\r\n第二段"
        one.keep()
        #expect(connection.drafts.drafts.isEmpty)
    }

    @Test func aDraftOfTheFirstPairingDoesNotComeBack() throws {
        let identity = ReadingStore.Identity(service: "team", workspace: "w", member: "m")
        func store(_ isKnown: Bool) -> DraftStore { DraftStore(folder: folder, identity: identity, place: "one", isKnown: isKnown) }
        store(false).keep(Draft(id: "a", base: 1, text: .init(title: "甲", body: "旧"), updated: Date(timeIntervalSince1970: 1)))
        let later = store(true)
        later.keep(Draft(id: "a", base: 1, text: .init(title: "甲", body: "新"), updated: Date()))
        #expect(store(true).drafts.map(\.text.body) == ["新"])
        later.remove("a")
        later.load()
        #expect(later.drafts.isEmpty && store(true).drafts.isEmpty)
    }

    @Test func draftsStayAwayFromAServiceThatOnlyHasTheSameNames() throws {
        let identity = ReadingStore.Identity(service: "team", workspace: "w", member: "m")
        let first = DraftStore(folder: folder, identity: identity, place: "one", isKnown: false)
        first.keep(Draft(id: "a", base: 1, text: .init(title: "甲", body: "自己的"), updated: Date()))
        #expect(DraftStore(folder: folder, identity: identity, place: "two", isKnown: true).drafts.isEmpty)
        #expect(DraftStore(folder: folder, identity: identity, place: "one", isKnown: true).drafts.count == 1)
    }

    @Test func aDraftWithoutRoomIsWrittenLater() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        // Something stands where the drafts belong.
        let place = folder.appending(path: "Drafts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: place)
        try Data().write(to: place)
        editor.body = "没存完"
        #expect(!editor.keep() && editor.draftProblem != nil)
        try FileManager.default.removeItem(at: place)
        connection.drafts.load()
        #expect(connection.drafts.problem == nil)
        #expect(DraftStore(folder: folder, identity: connection.identity, place: connection.route.place).drafts.map(\.text.body) == ["没存完"])
    }

    @Test func theLastWordsAreKeptWhenTheDaysAreOver() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        editor.body = "刚写的"
        await service.base.set { $0.closed = "device_expired" }
        await held[0].recheck()
        #expect(held[0].connection == nil)
        #expect(DraftStore(folder: folder, identity: connection.identity, place: connection.route.place).drafts.map(\.text.body) == ["刚写的"])
        // Nothing can be handed over to a phone that connects to nothing.
        #expect(!held[0].isConnecting)
    }

    @Test func aVersionInBetweenIsNeverReplacedSilently() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        editor.body = "手机"
        await service.set { $0.articles["a"] = .init(title: "标题", body: "Mac", rev: 2) }
        await editor.save()
        #expect(editor.conflict?.body == "Mac" && editor.body == "手机" && editor.saved == nil)
        await editor.save()
        #expect(await service.articles["a"]?.body == "Mac")
        editor.keep()
        // The conflict is still one after a restart.
        let later = connection.editor("a")
        await later.open()
        #expect(later.conflict?.body == "Mac" && later.body == "手机")
        later.keepMine()
        await later.save()
        #expect(later.saved != nil)
        #expect(await service.articles["a"]?.body == "手机")
    }

    @Test func sharingIsAskedAboutAgainWhenItChanged() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        editor.body = "手机"
        // Shared on the Mac meanwhile. The text is the same, the revision is not.
        await service.set { $0.articles["a"]!.rev = 2; $0.articles["a"]!.shared = true }
        await editor.save()
        #expect(editor.saved == nil && editor.conflict == nil && editor.problem != nil && editor.plan != .directSave)
        #expect(await service.articles["a"]?.shared == true)
        await service.set { $0.losing = ["put"] }
        await editor.saveCopy()
        #expect(editor.saved == nil)
        await editor.saveCopy()
        let key = try #require(editor.saved)
        #expect(key.id != "a")
        #expect(await service.articles[key.id]?.body == "手机")
        #expect(await service.articles["a"]?.shared == true)
        #expect(await service.articles.count == 2)
    }

    @Test func theTrashGivesBack() async throws {
        let service = DocumentService(), connection = try await phone(service), page = connection.page(.sample("a"))
        await page.open()
        #expect(page.canEdit)
        await service.set { $0.losing = ["archive"] }
        #expect(await page.archive() == nil)
        await connection.loadTrash()
        let item = try #require(connection.trash.value?.first)
        #expect(item.id == "a" && connection.pages.isEmpty)
        // The request itself was lost, so nothing happened.
        await service.set { $0.dropping = ["restore"] }
        #expect(await connection.setArchived(false, id: "a", rev: item.rev) != nil)
        #expect(await connection.setArchived(false, id: "a", rev: item.rev) == nil)
        #expect(connection.trash.value?.isEmpty == true)
        #expect(await service.articles["a"]?.archived == false)
    }

    @Test func draftsLeaveWithTheAccess() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        editor.body = "没存"
        editor.keep()
        let drafts = folder.appending(path: "Drafts").path
        #expect(try FileManager.default.contentsOfDirectory(atPath: drafts).count == 1)
        await service.base.set { $0.closed = "access_denied" }
        await held[0].recheck()
        #expect(held[0].connection == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: drafts).isEmpty)
    }

    @Test func changesOfAnArticleInTheTrashBecomeTheirOwn() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        editor.body = "没存"
        editor.keep()
        await service.set { $0.articles["a"]!.archived = true }
        let later = connection.editor("a")
        await later.open()
        #expect(later.isOrphan && later.body == "没存")
        await later.save()
        #expect(await service.writes == 0)
        await later.saveCopy()
        let key = try #require(later.saved)
        #expect(await service.articles[key.id]?.body == "没存")
        #expect(connection.drafts.drafts.isEmpty)
    }

    @Test func aReportIsNeverCopied() async throws {
        let service = DocumentService(), connection = try await phone(service, reports: true)
        let plain = connection.editor("a")
        await plain.open()
        #expect(plain.ready && !plain.isReport)
        await service.set { $0.reports = ["a"] }
        let editor = connection.editor("a")
        await editor.open()
        #expect(editor.ready && editor.isReport)
        editor.body = "没存"
        editor.keep()
        await editor.saveCopy()
        #expect(editor.saved == nil)
        // Its owner took back what it quotes, so the draft stays closed as well.
        await service.set { $0.articles["a"] = nil }
        let later = connection.editor("a")
        await later.open()
        #expect(!later.ready && later.body.isEmpty && later.problem != nil)
        #expect(connection.drafts.drafts.count == 1)
        #expect(await service.writes == 0)
    }

    @Test func anotherTextWithTheSameNumberIsAConflict() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        editor.body = "手机"
        editor.keep()
        // The service was set back and counted up again.
        await service.set { $0.articles["a"]!.body = "别的正文" }
        let later = connection.editor("a")
        await later.open()
        #expect(later.conflict?.body == "别的正文" && later.body == "手机")
        later.keepMine()
        await later.save()
        #expect(await service.articles["a"]?.body == "手机")
    }

    @Test func aCopyIsNotMadeTwiceAfterARestart() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        editor.body = "手机"
        await service.set { $0.losing = ["put"] }
        await editor.saveCopy()
        #expect(editor.saved == nil)
        let later = connection.editor("a")
        await later.open()
        await later.saveCopy()
        #expect(later.saved != nil)
        #expect(await service.articles.count == 2)
    }

    @Test func earlierChangesAreNamedAndCanBeDropped() async throws {
        let service = DocumentService(), connection = try await phone(service), editor = connection.editor("a")
        await editor.open()
        #expect(!editor.isResumed)
        editor.body = "没存"
        editor.keep()
        let later = connection.editor("a")
        await later.open()
        #expect(later.isResumed && later.body == "没存")
        later.dropDraft()
        #expect(!later.isResumed && !later.isChanged && later.body == "第一段\r\n\r\n第二段")
        #expect(connection.drafts.drafts.isEmpty)
    }
}
