import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor @Suite final class InboxTests {
    private var held = [MobileSession]()
    private let folder = InboxFolder(FileManager.default.temporaryDirectory.appending(path: "spark-inbox-" + UUID().uuidString))

    deinit { try? FileManager.default.removeItem(at: folder.root) }

    private func connection(_ service: FakeService) async throws -> Connection {
        await service.set {
            $0.abilities = ["taskExecution": true, "library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": true]]
        }
        let session = await connect(service)
        held.append(session)
        return try #require(session.connection)
    }

    private func sent(_ service: FakeService, _ operation: String) async -> [NSDictionary] {
        await service.calls.filter { $0.operation == operation }.map { (try! JSONSerialization.jsonObject(with: $0.body)) as! NSDictionary }
    }

    @Test func collectingWritesAWholeItemOrNothing() throws {
        let item = try folder.add(title: "图", text: "", files: [("a/%b.png", Data("一".utf8)), ("A b.png", Data("二".utf8)), ("ab.png", Data("三".utf8))])
        #expect(item.files.map(\.name) == ["ab.png", "A b.png", "ab 2.png"])
        let inbox = Inbox(folder: folder)
        #expect(inbox.items == [item] && inbox.waiting == 1 && inbox.damaged == 0)
        #expect(folder.data(item.files[2], of: item.id) == Data("三".utf8))
        #expect(throws: InboxFolder.Problem.empty) { try folder.add(title: "空", text: " \n") }
        #expect(throws: InboxFolder.Problem.tooLarge) { try folder.add(title: "大", files: [("a", Data(count: InboxFolder.maxBytes + 1))]) }
        // An item that was never finished is not shown, and one that cannot be read is counted.
        try FileManager.default.createDirectory(at: folder.root.appending(path: "." + UUID().uuidString), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.root.appending(path: UUID().uuidString), withIntermediateDirectories: true)
        inbox.reload()
        #expect(inbox.items == [item] && inbox.damaged == 1)
        inbox.remove(item.id)
        #expect(inbox.items.isEmpty && Inbox(folder: folder).items.isEmpty)
    }

    @Test func aLostReplyIsAskedAgainWithTheSameRequest() async throws {
        let service = FakeService()
        let connection = try await self.connection(service), inbox = Inbox(folder: folder)
        #expect(inbox.add(title: "一座城市", address: "https://citynotes.example/a", text: "摘下的一句", remark: "备注", files: [("图.png", Data("图".utf8))]))
        let id = inbox.items[0].id
        inbox.edit(id) { $0.staysHere = true }
        #expect(inbox.items[0].place == .here && inbox.waiting == 0)
        await service.set { $0.lost = ["put"] }
        #expect(await inbox.submit(id, to: connection) == false)
        #expect(inbox.items[0].place == .waiting && inbox.waiting == 1 && inbox.problem?.contains("不会重复提交") == true)
        #expect(!inbox.edit(id) { $0.title = "改掉" })
        inbox.forgetProblem()
        #expect(inbox.problem == nil && inbox.items[0].submission?.state == .asked)
        // The app was closed in between.
        let again = Inbox(folder: folder)
        #expect(again.items[0].submission?.state == .asked)
        await service.set { $0.lost = []; $0.refusals["put"] = (403, "read_only") }
        #expect(await again.submit(id, to: connection) == false)
        #expect(again.items[0].submission?.state == .asked && again.problem?.contains("拒绝了这次核对") == true)
        // A slow upload is refused like this before the service looks for the first one.
        await service.set { $0.refusals["put"] = (400, "invalid_request") }
        #expect(await again.submit(id, to: connection) == false)
        #expect(again.items[0].submission?.state == .asked)
        await service.set { $0.refusals["put"] = (429, "slow_down") }
        #expect(await again.submit(id, to: connection) == false)
        #expect(again.items[0].submission?.state == .asked)
        await service.set { $0.refusals = [:]; $0.answers["put"] = ["id": id.uuidString.lowercased(), "rev": 1] }
        #expect(await again.submit(id, to: connection))
        #expect(again.items[0].submission?.state == .sent && again.waiting == 0)
        #expect(await again.submit(id, to: connection) == false)
        let puts = await sent(service, "put")
        #expect(puts.count == 5 && Set(puts).count == 1)
        #expect(puts[0]["base"] as? Int == 0 && puts[0]["category"] as? String == "剪藏" && puts[0]["source"] as? String == "citynotes.example")
        #expect(puts[0]["body"] as? String == "备注\n\n> 摘下的一句\n\n原网页：https://citynotes.example/a\n\n![[图.png]]")
        #expect(folder.data(again.items[0].files[0], of: id) == nil)
    }

    @Test func aReceiptKeepsNoWords() async throws {
        let service = FakeService(), connection = try await self.connection(service), inbox = Inbox(folder: folder)
        inbox.add(title: "随手记", text: "只给自己看", remark: "也是")
        let id = inbox.items[0].id
        await service.set { $0.answers["put"] = ["id": id.uuidString.lowercased(), "rev": 1] }
        #expect(await inbox.submit(id, to: connection))
        #expect(Inbox(folder: folder).items.first?.place == .sent)
        let file = try String(contentsOf: folder.root.appending(path: id.uuidString).appending(path: ".item.json"), encoding: .utf8)
        #expect(file.contains("随手记") && !file.contains("只给自己看") && !file.contains("也是"))
    }

    @Test func anUnfinishedNoteLeavesTheSettings() throws {
        let name = "spark-draft-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("没写完", forKey: "inbox.draft")
        let inbox = Inbox(folder: folder, defaults: defaults)
        #expect(inbox.draft == "没写完" && defaults.string(forKey: "inbox.draft") == nil)
        inbox.draft = "接着写"
        #expect(Inbox(folder: folder, defaults: defaults).draft == "接着写")
        inbox.draft = ""
        #expect(Inbox(folder: folder, defaults: defaults).draft == "" && inbox.items.isEmpty)
    }

    @Test func aRefusedItemCanBeChanged() async throws {
        let service = FakeService()
        let connection = try await self.connection(service), inbox = Inbox(folder: folder)
        inbox.add(title: "随手记", text: "潮汐")
        let id = inbox.items[0].id
        await service.set { $0.refusals["put"] = (413, "attachment_limit") }
        #expect(await inbox.submit(id, to: connection) == false)
        #expect(inbox.items[0].submission == nil && inbox.edit(id) { $0.title = "新标题" })
        #expect(Inbox(folder: folder).items[0].title == "新标题" && !connection.ended)
    }

    @Test func aFullAccountIsNamedAsTheReason() async throws {
        let service = FakeService()
        let connection = try await self.connection(service), inbox = Inbox(folder: folder)
        inbox.add(title: "随手记", text: "潮汐")
        let id = inbox.items[0].id
        await service.set { $0.refusals["put"] = (413, "storage_limit") }
        #expect(await inbox.submit(id, to: connection) == false)
        #expect(inbox.items[0].submission == nil && inbox.problem?.contains("存储空间已满") == true)
    }

    @Test func anotherPersonNeverReceivesWhatWasAsked() async throws {
        let service = FakeService(), other = FakeService()
        let first = try await connection(service)
        await other.set { $0.kind = "team" }
        let inbox = Inbox(folder: folder)
        inbox.add(title: "随手记", text: "潮汐")
        let id = inbox.items[0].id
        await service.set { $0.lost = ["put"] }
        _ = await inbox.submit(id, to: first)
        await other.set { $0.abilities = ["member": "someone"] }
        let session = await connect(other)
        held.append(session)
        let second = try #require(session.connection)
        #expect(!inbox.belongs(inbox.items[0], to: second))
        #expect(await inbox.submit(id, to: second) == false)
        #expect(await sent(other, "put").isEmpty)
    }

    @Test func episodesAreSubmittedOnlyAsSuch() async throws {
        let service = FakeService()
        let connection = try await self.connection(service), inbox = Inbox(folder: folder)
        inbox.add(title: "访谈", address: "https://youtu.be/abcdefghijk?t=3")
        let id = inbox.items[0].id
        #expect(inbox.items[0].video == "abcdefghijk" && inbox.items[0].kindTitle == "YouTube 链接")
        await service.set {
            $0.answers["preview"] = ["video": "abcdefghijk", "allowAudio": false, "result": "private", "paidModel": false, "modelCost": 0,
                                     "audioUploadBytes": 0, "remaining": 3, "policy": "captions_only", "service": "team"]
            $0.answers["submit"] = ["id": "job1", "state": "queued"]
        }
        #expect(try await connection.offer("abcdefghijk", allowAudio: false).isAcceptable)
        #expect(await inbox.submit(id, to: connection, asEpisode: true))
        #expect(inbox.items[0].submission?.task == "job1")
        #expect(await sent(service, "submit").map { $0["video"] as? String } == ["abcdefghijk"])
        #expect(await sent(service, "put").isEmpty)
        // The person's own model is named, and a price of the service itself is not accepted.
        inbox.add(title: "另一期", address: "https://youtu.be/bbcdefghijk")
        let other = inbox.items[0].id
        await service.set {
            $0.answers["preview"] = ["video": "bbcdefghijk", "allowAudio": false, "result": "private", "paidModel": true, "modelCost": 0,
                                     "audioUploadBytes": 0, "remaining": 3, "payer": "member", "model": "some/model"]
        }
        let offer = try await connection.offer("bbcdefghijk", allowAudio: false)
        #expect(offer.isAcceptable && offer.ownModel == "some/model")
        #expect(await inbox.submit(other, to: connection, asEpisode: true, model: offer.ownModel))
        #expect(await sent(service, "submit").last?["model"] as? String == "some/model")
        await service.set {
            $0.answers["preview"] = ["video": "bbcdefghijk", "allowAudio": false, "result": "private", "paidModel": true, "modelCost": 0,
                                     "audioUploadBytes": 0, "remaining": 3]
        }
        #expect(try await !connection.offer("bbcdefghijk", allowAudio: false).isAcceptable)
        // The same kind of address sent as a link is a page from then on.
        inbox.add(title: "链接", address: "https://youtu.be/abcdefghijk")
        let link = inbox.items[0].id
        await service.set { $0.answers["put"] = ["id": link.uuidString.lowercased(), "rev": 1] }
        #expect(await inbox.submit(link, to: connection))
        #expect(inbox.items.first { $0.id == link }?.kindTitle == "网页" && inbox.items.first { $0.id == id }?.kindTitle == "节目")
    }

    @Test func onlyRealVideoAddressesCount() {
        for address in ["https://www.youtube.com/watch?v=abcdefghijk&t=1", "https://m.youtube.com/shorts/abcdefghijk", "https://youtube.com/live/abcdefghijk"] {
            #expect(InboxItem.video(in: address) == "abcdefghijk")
        }
        for address in ["https://youtube.com.example/watch?v=abcdefghijk", "https://www.youtube.com/watch?v=short", "https://www.youtube.com/@name", "file:///abcdefghijk"] {
            #expect(InboxItem.video(in: address) == nil)
        }
    }

    @Test func taskActionsFollowTheService() async throws {
        let service = FakeService()
        await service.set {
            $0.answers["jobs"] = ["items": [["id": "j", "state": "queued", "stage": "collect", "created": 1,
                                             "execution": ["location": "team", "waitReason": "queued", "actions": ["status", "cancel", "pause"]]]]]
            $0.answers["pause"] = ["id": "j", "state": "paused"]
        }
        let connection = try await self.connection(service)
        await connection.tasks.load()
        let task = try #require(connection.tasks.value?.first)
        #expect(connection.actions(on: task) == [.pause, .cancel])
        #expect(await connection.act(.pause, on: task) == nil)
        await service.set { $0.lost = ["cancel"] }
        #expect(await connection.act(.cancel, on: task)?.contains("没有收到答复") == true)
        #expect(await service.operations.filter { $0 == "cancel" }.count == 1)
        // It ended just before.
        await service.set {
            $0.lost = []
            $0.answers["cancel"] = ["id": "j", "state": "done"]
            $0.answers["jobs"] = ["items": [["id": "j", "state": "done", "stage": "summarize", "created": 1]]]
        }
        #expect(await connection.act(.cancel, on: task)?.contains("没有取消") == true)
    }
}
