import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// A service that keeps the personal state of one member by the rules of `continuity.py` and `exact_marks.py`.
private actor PersonalService {
    let base = FakeService()
    var body = "第一段，先列出两项**安排**。\n\n第二段\n\n第三段"
    var rev = 1, version = 0, readingVersion = 0, paragraph = 0
    var fields = [String: Any](), marks = [String: [String: Any]](), notes = [[String: Any]]()
    var receipts = [String: [String: Any]]()
    /// Replies of these operations get lost once.
    var losing = Set<String>(), away = false, refuseQuotes = Set<String>()
    var expired = false
    var restored: String?
    /// Saves arrive, but their replies wait.
    var holding = false
    /// Answers about the notes wait. The count tells how often somebody asked.
    var slow = false, asked = 0
    /// Only this one of them waits.
    var late = 0
    /// Counts how many questions are open at once, which takes a moment for each.
    var counts = false, flying = 0, flew = 0
    var gone = Set<String>(), most = 500
    /// The person has no room left.
    var full = false
    var earlier = [[String: Any]](), report: [[String: Any]]?
    /// The service cannot say whether an article is a report.
    var reportsFail = false
    /// Another device writes these just before the next save arrives.
    var rival: String?

    func set(_ change: @Sendable (isolated PersonalService) -> Void) { change(self) }

    /// Reads inside the actor, because its dictionaries may not leave it.
    func get<T: Sendable>(_ read: @Sendable (isolated PersonalService) -> T) -> T { read(self) }

    nonisolated var send: SparkTransport.Send { { request, certificate, limits in try await self.answer(request, certificate, limits) } }

    private func answer(_ request: URLRequest, _ certificate: String?, _ limits: SparkTransport.Limits) async throws -> (Data, HTTPURLResponse) {
        let operation = request.url!.lastPathComponent
        guard !away else { throw ReadingProblem.unreachable }
        if counts {
            flying += 1
            flew = max(flew, flying)
            defer { flying -= 1 }
            try await Task.sleep(for: .milliseconds(1))
        }
        let input = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
        func reply(_ status: Int, _ value: [String: Any]) throws -> (Data, HTTPURLResponse) {
            if losing.remove(operation) != nil { throw ReadingProblem.lost }
            return (try JSONSerialization.data(withJSONObject: value), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        if expired { return try reply(403, ["error": "access_denied", "expired": true]) }
        switch operation {
        case "reader" where gone.contains(input["id"] as! String): return try reply(404, ["error": "not_found"])
        case "reader":
            return try reply(200, ["kind": "doc", "id": input["id"]!, "title": "标题", "rev": rev, "updated": 9, "body": body, "summary": "", "section": "body",
                                   "paragraph": paragraph, "marks": notes, "version": readingVersion, "owner": "owner", "shared": false])
        case "reading_save":
            guard input["version"] as? Int == readingVersion, input["rev"] as? Int == rev else { return try reply(409, ["error": "revision_conflict"]) }
            let settled = input["settled"] as? [String] ?? []
            earlier.removeAll { settled.contains($0["id"] as! String) }
            (readingVersion, paragraph, notes) = (readingVersion + 1, input["paragraph"] as! Int, input["marks"] as! [[String: Any]])
            return try reply(200, ["version": readingVersion])
        case "reading_earlier": return try reply(200, ["rev": rev, "version": readingVersion, "more": false, "items": earlier])
        case "report_get":
            if reportsFail { return try reply(500, ["error": "unavailable"]) }
            guard let report else { return try reply(404, ["error": "not_found"]) }
            let after = input["after"] as? Int ?? 0, last = after + 1 == report.count
            return try reply(200, ["id": "a", "title": "标题", "rev": rev, "sources": [report[after]], "next": last ? NSNull() as Any : after + 1])
        case "versions": return try reply(200, Dictionary(uniqueKeysWithValues: (input["ids"] as! [String]).filter { !gone.contains($0) }.map { ($0, rev) }))
        case "handoff_issue":
            guard input["stateVersion"] as? Int == readingVersion, input["sourceRev"] as? Int == rev else { return try reply(409, ["error": "revision_conflict"]) }
            return try reply(200, ["workspace": "synthetic", "ref": "ref-1", "expires": 9])
        case "handoff_resolve":
            guard input["ref"] as? String == "ref-1" else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, ["type": "reading", "target": ["kind": "doc", "id": "a"], "stateVersion": 0, "sourceRev": rev, "expires": 9])
        case "personal_get":
            asked += 1
            let number = asked
            var all = fields
            if !marks.isEmpty { all["marksByID"] = marks }
            var state: [String: Any] = ["version": version, "sourceRev": 1, "rev": rev, "fields": all]
            if let restored { state["restored"] = restored }
            while slow || late == number { try await Task.sleep(for: .milliseconds(2)) }
            return try reply(200, state)
        case "personal_patch":
            let request = input["request"] as! String
            if let receipt = receipts[request] { return try reply(200, receipt) }
            if let words = rival {
                (rival, version, fields["remark"]) = (nil, version + 1, words)
                for name in marks.keys { marks[name]!["note"] = words }
            }
            guard input["baseVersion"] as? Int == version, input["sourceRev"] as? Int == rev else { return try reply(409, ["error": "revision_conflict"]) }
            var new = marks
            for (name, value) in input["set"] as? [String: Any] ?? [:] {
                guard name == "marksByID" else { fields[name] = value; continue }
                for (id, change) in value as! [String: [String: Any]] {
                    if change.count == 1 {
                        guard new[id] != nil else { return try reply(409, ["error": "revision_conflict"]) }
                        new[id]!["note"] = change["note"]
                        continue
                    }
                    let texts = SparkText.paragraphs(body), index = change["paragraph"] as! Int
                    let range = UnicodeScalarRange(start: change["start"] as! Int, end: change["end"] as! Int)
                    guard texts.indices.contains(index), range?.slice(in: texts[index]) == change["quote"] as? String,
                          !refuseQuotes.contains(change["quote"] as! String) else { return try reply(400, ["error": "invalid_request"]) }
                    new[id] = change.merging(["state": "current", "updatedAt": 5]) { $1 }
                }
            }
            for path in input["remove"] as? [String] ?? [] {
                if path.hasPrefix("marksByID.") { new[String(path.dropFirst(10))] = nil } else { fields[path] = nil }
            }
            if full { return try reply(413, ["error": "storage_limit"]) }
            if new.count > most { return try reply(413, ["error": "too_large"]) }
            marks = new
            version += 1
            receipts[request] = ["version": version, "confirmedAt": 9]
            while holding { try await Task.sleep(for: .milliseconds(2)) }
            return try reply(200, receipts[request]!)
        default: return try await base.send(request, certificate, limits)
        }
    }
}

@MainActor @Suite final class SyncTests {
    private var held = [MobileSession]()
    private let folder = FileManager.default.temporaryDirectory.appending(path: "spark-sync-" + UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Each phone keeps its own files.
    private func phone(_ service: PersonalService, _ name: String = "one", store: any DeviceStore = MemoryStore(), remember: Bool = false,
                       more: [String: any Sendable] = [:]) async throws -> Connection {
        await service.base.set {
            $0.state = "allowed"
            $0.abilities = ["continuity": ["version": 1, "recent": false, "personal": true, "exactMarks": true, "review": false, "handoff": true]].merging(more as [String: Any]) { $1 }
        }
        let session = MobileSession(store: store, notes: folder.appending(path: name), send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: remember)
        _ = await until { session.connection != nil }
        let connection = try #require(session.connection)
        connection.sync.pauses = (0.01, 0.01, 60, 0.02)
        return connection
    }

    /// Opens an article and waits for its round. When one was under way already, opening only asks for another one.
    private func open(_ page: ReaderPage) async {
        await page.open()
        #expect(await until { page.connection?.sync.isWorking != true })
    }

    @Test func highlightsReachTheOtherPhone() async throws {
        let service = PersonalService(), one = try await phone(service).page(.sample("a"))
        await open(one)
        let id = try #require(one.highlight(7..<11, at: [0]))
        one.setNote(id, "想法")
        one.setReflection("读后感")
        one.set(.starred, true)
        #expect(await until { !one.record.waits })
        #expect(await service.get { $0.marks[id.uuidString]?["quote"] as? String } == "两项**安排**")
        #expect(await service.get { $0.fields["remark"] as? String } == "读后感")

        let two = try await phone(service, "two").page(.sample("a"))
        await open(two)
        #expect(two.record.highlights.map(\.note) == ["想法"] && two.record.reflection == "读后感" && two.state.starred == true)
        #expect(two.spots[id] == Spot(path: [0], range: 7..<11, quote: "两项安排"))
        #expect(two.highlights(at: [0]).first?.range == 7..<11)

        two.removeHighlight(id)
        two.set(.starred, false)
        #expect(await until { !two.record.waits })
        #expect(await service.get { $0.marks.isEmpty })
        await open(one)
        #expect(one.record.highlights.isEmpty && one.spots.isEmpty && one.state.starred == false)
    }

    @Test func tagsReachTheOtherPhoneAndALostReplyChangesNothing() async throws {
        let service = PersonalService(), one = try await phone(service).page(.sample("a")), key = one.item.key
        await service.set { $0.fields["tags"] = ["网页的"] }
        await open(one)
        #expect(one.record.tags == ["网页的"] && !one.record.waits)
        await service.set { $0.losing = ["personal_patch"] }
        #expect(one.connection?.retag([key]) { $0 + ["手机的"] } == [key: ["网页的"]])
        #expect(await until { !one.record.waits })
        #expect(await service.get { $0.fields["tags"] as? [String] } == ["网页的", "手机的"])

        let two = try await phone(service, "two").page(.sample("a"))
        await open(two)
        two.connection?.retag([key]) { _ in [] }
        #expect(await until { !two.record.waits })
        #expect(await service.get { $0.fields["tags"] == nil })
        await open(one)
        #expect(one.record.tags.isEmpty)
    }

    @Test func manyChangesGoOutOneAfterTheOther() async throws {
        let service = PersonalService(), connection = try await phone(service)
        let items = (0..<30).map { ShelfItem.sample("m\($0)") }
        await service.set { $0.counts = true }
        connection.set(.read, true, of: items)
        #expect(items.allSatisfy { connection.store.record($0.key).read?.value == true })
        #expect(await until { !connection.store.all.values.contains(where: \.waits) && !connection.sync.isWorking })
        #expect(await service.flew <= 2)
    }

    @Test func bothNotesStayWhenTwoPhonesChangeOne() async throws {
        let service = PersonalService(), one = try await phone(service).page(.sample("a")), two = try await phone(service, "two").page(.sample("a"))
        await open(one)
        let id = try #require(one.highlight(0..<3, at: [1]))
        #expect(await until { !one.record.waits })
        await open(two)
        await service.set { $0.away = true }
        two.setNote(id, "平板写的")
        two.setReflection("平板")
        let sync = try #require(two.connection?.sync)
        // It has tried and waits for its next turn. On a busy computer it would otherwise send its notes first, and the texts would stand the other way round.
        #expect(await until { !sync.isWorking && sync.waiting == 1 && sync.cutOff })
        await service.set { $0.away = false }
        one.setNote(id, "手机写的")
        one.setReflection("手机")
        #expect(await until { !one.record.waits })
        await open(two)
        #expect(await until { !two.record.waits })
        #expect(Set(two.record.highlights.map(\.note)) == ["平板写的", "手机写的"] && two.record.highlights.allSatisfy { $0.doubled == true })
        #expect(two.record.reflection == "手机\n\n平板")
        await open(one)
        #expect(Set(one.record.highlights.map(\.note)) == ["平板写的", "手机写的"] && one.record.reflection == "手机\n\n平板")
    }

    /// Another device, by the words that the service has.
    private func elsewhere(_ service: PersonalService, _ words: String) async {
        await service.set {
            $0.version += 1
            $0.fields["remark"] = words
            for name in $0.marks.keys { $0.marks[name]!["note"] = words }
        }
    }

    @Test func anOpenArticleShowsWhatAnotherDeviceWrote() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a")), sync = try #require(page.connection?.sync)
        await open(page)
        let id = try #require(page.highlight(0..<3, at: [1]))
        #expect(await until { !page.record.waits })
        page.go(to: .body, block: page.current[1].id)
        // Its own place has arrived. Two devices that read on at the same moment are another matter: the later one counts.
        for _ in 0..<500 where await service.paragraph != 1 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await until { page.record.unsent != true })
        let place = page.placeID, spots = page.spots
        let watching = Task { await sync.watch(page) }
        // The other device also read on, which is no reason to move this one.
        await service.set { ($0.readingVersion, $0.paragraph) = ($0.readingVersion + 1, 2) }
        await elsewhere(service, "别处写的")
        #expect(await until { page.record.reflection == "别处写的" })
        #expect(page.record.highlights.map(\.note) == ["别处写的"] && page.record.highlights[0].id == id)
        #expect(page.placeID == place && page.spots == spots && !page.record.waits)

        // Nothing is asked once the article or the app left the screen.
        watching.cancel()
        await watching.value
        let asked = await service.asked
        try await Task.sleep(for: .milliseconds(100))
        #expect(await service.asked == asked)
    }

    @Test func aLookNeitherTouchesWhatIsTypedNorDropsWhatWaits() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a")), sync = try #require(page.connection?.sync)
        let editor = UUID(), other = UUID()
        await open(page)
        // One of them closes after the other opened.
        page.setWriting(true, in: other)
        page.setWriting(true, in: editor)
        page.setWriting(false, in: other)
        await elsewhere(service, "别处")
        await sync.glance(page)
        #expect(page.record.reflection.isEmpty)
        // The cursor came while the answer was on its way.
        page.setWriting(false, in: editor)
        await service.set { $0.slow = true }
        let asked = await service.asked, look = Task { await sync.glance(page) }
        while await service.asked == asked { try await Task.sleep(for: .milliseconds(2)) }
        page.setWriting(true, in: editor)
        await service.set { $0.slow = false }
        await look.value
        #expect(page.record.reflection.isEmpty)
        page.setWriting(false, in: editor)
        await sync.glance(page)
        #expect(page.record.reflection == "别处")

        // Both wrote, and this phone could not send. Both stay.
        await service.set { $0.away = true }
        page.setReflection("这里")
        #expect(await until { sync.cutOff && !sync.isWorking })
        await sync.glance(page)
        await elsewhere(service, "别处又写")
        await service.set { $0.away = false }
        await sync.glance(page)
        #expect(page.record.reflection == "别处又写\n\n这里" && !page.record.waits)
        #expect(await service.get { $0.fields["remark"] as? String } == "别处又写\n\n这里")
    }

    /// The answer to a look took so long that the person changed the words and sent them in between.
    @Test func aLookThatComesLateBringsNothingBack() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a")), sync = try #require(page.connection?.sync)
        await open(page)
        page.setReflection("旧")
        #expect(await until { !page.record.waits && !sync.isWorking })
        await service.set { $0.fields["other"] = 1; $0.version += 1; $0.late = $0.asked + 1 }
        let asked = await service.asked, look = Task { await sync.glance(page) }
        while await service.asked == asked { try await Task.sleep(for: .milliseconds(2)) }
        page.setReflection("新")
        #expect(await until { !page.record.waits && !sync.isWorking })
        #expect(await service.get { $0.fields["remark"] as? String } == "新")
        await service.set { $0.late = 0 }
        await look.value
        #expect(page.record.reflection == "新" && !page.record.waits)
        #expect(await service.get { $0.fields["remark"] as? String } == "新")
    }

    /// The screen closes while its look at the service is still under way.
    @Test func whatWasWrittenGoesOutAlthoughTheScreenCloses() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a")), sync = try #require(page.connection?.sync)
        await open(page)
        sync.pauses = (60, 60, 60, 60)
        await service.set { $0.slow = true }
        let asked = await service.asked, look = Task { await sync.settle(page.item.key, on: page) }
        #expect(await until { await service.asked > asked })
        page.setReflection("关闭前写的")
        let leaving = Task { await page.leave() }
        try await Task.sleep(for: .milliseconds(20))
        look.cancel()
        try await Task.sleep(for: .milliseconds(20))
        await service.set { $0.slow = false }
        await leaving.value
        #expect(await service.get { $0.fields["remark"] as? String } == "关闭前写的")
    }

    @Test func aLookLeavesAChangedTextForTheNextOpening() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        await service.set { ($0.rev, $0.body) = (2, "新的正文") }
        await elsewhere(service, "别处")
        await page.connection?.sync.glance(page)
        #expect(page.document?.rev == 1 && page.record.reflection.isEmpty)
        await open(page)
        #expect(page.document?.rev == 2 && page.record.reflection == "别处")
    }

    @Test func aLateAnswerAfterTheEndChangesNothing() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a")), connection = try #require(page.connection), session = try #require(connection.session)
        await open(page)
        await elsewhere(service, "别处")
        await service.set { $0.slow = true }
        let asked = await service.asked, look = Task { await connection.sync.glance(page) }
        while await service.asked == asked { try await Task.sleep(for: .milliseconds(2)) }
        await service.set { $0.expired = true }
        await session.check(ReadingProblem.refused(status: 403, reason: "access_denied"), from: connection)
        #expect(connection.ended && session.connection == nil)
        await service.set { $0.slow = false }
        await look.value
        #expect(page.record.reflection.isEmpty && connection.store.record(page.item.key).reflection.isEmpty)
    }

    @Test func aLookFindsThatTheAccessIsGone() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a")), connection = try #require(page.connection)
        await open(page)
        await service.set { $0.expired = true }
        await connection.sync.glance(page)
        #expect(connection.ended && connection.session?.connection == nil)
    }

    @Test func aRefusedSaveKeepsWhatWasWritten() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        let id = try #require(page.highlight(0..<3, at: [1]))
        #expect(await until { !page.record.waits })
        // Sent, but another device was faster.
        await service.set { $0.rival = "别处一" }
        page.setReflection("这里一")
        #expect(await until { !page.record.waits })
        #expect(page.record.reflection == "别处一\n\n这里一")
        await service.set { $0.rival = "别处二" }
        page.setNote(id, "这里二")
        #expect(await until { !page.record.waits })
        #expect(Set(page.record.highlights.map(\.note)) == ["别处二", "这里二"])
        #expect(await service.get { Set($0.marks.values.map { $0["note"] as? String }) } == ["别处二", "这里二"])
    }

    @Test func aLostReplyDoublesNothing() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        await service.set { $0.losing = ["personal_patch"] }
        page.set(.starred, true)
        _ = page.highlight(0..<3, at: [1])
        #expect(await until { !page.record.waits })
        await open(page)
        #expect(page.record.highlights.count == 1 && page.state.starred == true)
        #expect(await service.get { $0.marks.count } == 1)
        // The reply never came back at all, and the note was changed meanwhile.
        let id = page.record.highlights[0].id
        page.setNote(id, "一")
        #expect(await until { !page.record.waits })
        #expect(page.record.highlights.map(\.note) == ["一"] && page.record.highlights[0].doubled == nil)
    }

    @Test func whatWasWrittenWithoutANetworkFollows() async throws {
        let service = PersonalService(), connection = try await phone(service), page = connection.page(.sample("a"))
        await open(page)
        await service.set { $0.away = true }
        page.set(.later, true)
        _ = page.highlight(0..<3, at: [1])
        #expect(await until { !connection.sync.isWorking && connection.sync.waiting == 1 })
        try await Task.sleep(for: .milliseconds(50))
        connection.store.flush()
        connection.sync.stop()
        await service.set { $0.away = false }
        // The app was closed meanwhile, and the article is not opened again.
        let again = try await phone(service)
        #expect(await until { again.sync.waiting == 0 })
        #expect(await service.get { $0.marks.count } == 1)
        #expect(await service.get { $0.fields["later"] as? Bool } == true && again.pages.isEmpty)
    }

    @Test func oneRefusedHighlightDoesNotHoldTheOthers() async throws {
        let service = PersonalService()
        await service.set { $0.refuseQuotes = ["第二段"] }
        let page = try await phone(service).page(.sample("a"))
        await open(page)
        let bad = try #require(page.highlight(0..<3, at: [1])), good = try #require(page.highlight(0..<3, at: [2]))
        #expect(await until { await service.get { $0.marks.count } == 1 && page.stuck == [bad] })
        #expect(await service.get { $0.marks[good.uuidString] != nil })
        #expect(page.record.highlights.count == 2)
    }

    @Test func aMovedHighlightWaitsForThePerson() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        let id = try #require(page.highlight(0..<3, at: [1])), other = try #require(page.highlight(0..<3, at: [2]))
        #expect(await until { !page.record.waits })
        await service.set {
            ($0.body, $0.rev) = ("新开头\n\n第一段\n\n第二段", 2)
            $0.marks[id.uuidString]!.merge(["state": "moved", "paragraph": 2]) { $1 }
            $0.marks[other.uuidString] = ["section": "body", "state": "changed", "note": "", "quote": "第三段", "updatedAt": 5]
        }
        await open(page)
        #expect(page.moved == [id] && page.spots[id]?.path == [2] && page.spots[other] == nil)
        #expect(page.record.highlights.count == 2)
        page.confirmPlace(id)
        #expect(await until { await service.get { $0.marks[id.uuidString]?["state"] as? String } == "current" })
        #expect(page.moved.isEmpty)
    }

    @Test func thePlaceIsReportedWithEveryParagraphNote() async throws {
        let service = PersonalService()
        await service.set { $0.notes = [["section": "body", "paragraph": 1, "note": "网页批注"]] }
        let page = try await phone(service).page(.sample("a"))
        await open(page)
        page.place = 2
        #expect(await until { await service.paragraph == 2 })
        #expect(await service.get { $0.notes.count } == 1)
        let jumps = page.jumps
        await open(page)
        #expect(page.place == 2 && page.jumps == jumps)
        // The save arrived and the reply did not: this phone must not follow itself.
        await service.set { $0.losing = ["reading_save"] }
        page.place = 1
        #expect(await until { await service.paragraph == 1 })
        page.place = 2
        #expect(await until { await service.paragraph == 2 })
        #expect(page.place == 2 && page.jumps == jumps)
    }

    @Test func olderNotesWaitForAnAnswer() async throws {
        let service = PersonalService()
        let old = ReadingStore(folder: folder.appending(path: "one"), identity: .init(service: "team", workspace: "synthetic", member: "owner"))
        old.change(.init(kind: .doc, id: "a")) { $0.reflection = "以前写的" }
        old.flush()
        let connection = try await phone(service), page = connection.page(.sample("a"))
        await open(page)
        #expect(connection.sync.asks && !connection.sync.isOn)
        #expect(await service.version == 0)
        connection.sync.turn(true)
        #expect(await until { await service.get { $0.fields["remark"] as? String } == "以前写的" })
        #expect(!connection.sync.asks)
        connection.sync.turn(false)
        page.set(.starred, true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(await service.get { $0.fields["starred"] == nil })
    }

    @Test func anExpiredDeviceKeepsItsNotes() async throws {
        let service = PersonalService(), store = MemoryStore()
        let connection = try await phone(service, store: store, remember: true), page = connection.page(.sample("a")), session = held[0]
        await open(page)
        let id = try #require(page.highlight(0..<3, at: [1]))
        #expect(await until { !page.record.waits })
        await service.set { $0.expired = true }
        await open(page)
        #expect(await until { session.connection == nil })
        #expect(page.document == nil && session.notice?.contains("到期") == true && store.load() != nil)
        let files = try FileManager.default.contentsOfDirectory(at: folder.appending(path: "one"), includingPropertiesForKeys: nil)
        #expect(try files.contains { try String(contentsOf: $0, encoding: .utf8).contains(id.uuidString) && String(contentsOf: $0, encoding: .utf8).contains("第二段") })
    }

    private func earlierNote(_ id: String, places: [Int]) -> [String: Any] {
        ["id": id, "section": "body", "paragraph": 7, "note": "旧批注", "quote": "第二段", "places": places]
    }

    @Test func aNoteOfAFormerTextGoesBackOnce() async throws {
        let service = PersonalService(), former = earlierNote("one", places: [1]), other = earlierNote("two", places: [])
        nonisolated(unsafe) let items = [former, other]
        await service.set {
            $0.earlier = items
            $0.notes = [["section": "body", "paragraph": 1, "note": "网页批注"]]
        }
        let connection = try await phone(service, more: ["readingEarlier": true]), page = connection.page(.sample("a"))
        await open(page)
        let note = try #require(page.earlier?.items.first)
        // The service acts, but its reply is lost.
        await service.set { $0.losing = ["reading_save"] }
        #expect(await page.putBack(note, at: 1, in: .body))
        #expect(page.document?.marks.map(\.note) == ["网页批注\n\n旧批注"] && page.earlier?.items.map(\.id) == ["two"])
        #expect(await service.get { $0.notes.count } == 1)
        #expect(await page.discard(try #require(page.earlier?.items.first)))
        #expect(page.earlier?.items.isEmpty == true)
        #expect(await service.get { $0.earlier.isEmpty })
    }

    @Test func aParagraphNoteChangesOnlyAsItWasSeen() async throws {
        let service = PersonalService()
        await service.set { $0.notes = [["section": "body", "paragraph": 1, "note": "网页批注"], ["section": "body", "paragraph": 2, "note": "另一条"]] }
        let page = try await phone(service).page(.sample("a"))
        await open(page)
        let mark = try #require(page.document?.marks.first)
        #expect(await page.change(mark, to: "手机改过"))
        #expect(await service.get { $0.notes.compactMap { $0["note"] as? String } } == ["手机改过", "另一条"])
        // The web changed it since, so these words must not replace that.
        await service.set {
            $0.notes[0]["note"] = "网页又改了"
            $0.readingVersion += 1
        }
        let seen = try #require(page.document?.marks.first)
        #expect(await !page.change(seen, to: "覆盖"))
        #expect(page.markProblem != nil)
        #expect(await service.get { $0.notes[0]["note"] as? String } == "网页又改了")
        #expect(await page.change(try #require(page.document?.marks.last), to: ""))
        #expect(await service.get { $0.notes.count } == 1)
    }

    @Test func aReportNamesItsSources() async throws {
        let service = PersonalService()
        await service.set {
            $0.report = [["state": "current", "kind": "doc", "id": "b", "title": "来源", "rev": 3, "section": "body", "paragraph": 1, "quote": "原句"],
                         ["state": "unavailable"], ["state": "changed", "kind": "doc", "id": "c", "title": "改过", "rev": 4, "section": "body"]]
        }
        let page = try await phone(service, more: ["reports": ["version": 1, "save": true] as [String: any Sendable]]).page(.sample("a"))
        await open(page)
        let sources = try #require(page.origin?.sources)
        #expect(sources.map(\.state) == [.current, .unavailable, .changed])
        #expect(sources[0].passage?.paragraph == 1 && sources[1].passage == nil && sources[2].passage == nil)
        #expect(page.page(of: sources[0])?.item.id == "b" && page.page(of: sources[1]) == nil)
        // An article without sources is not a lost one.
        await service.set { $0.report = nil }
        await open(page)
        #expect(page.origin == nil && page.document != nil)
    }

    @Test func theOtherPhoneGoesOnAtThisPlace() async throws {
        let service = PersonalService(), one = try await phone(service).page(.sample("a")), two = try await phone(service, "two")
        await open(one)
        let other = two.page(.sample("a"))
        await open(other)
        other.place = 0
        // The place goes along at once, not only after the text has rested.
        one.connection?.sync.pauses.place = 60
        one.place = 2
        let handoff = try #require(await one.handOver())
        #expect(await service.paragraph == 2)
        held[1].take(handoff)
        #expect(await until { held[1].destination == .article(.init(kind: .doc, id: "a")) })
        #expect(await until { other.place == 2 })
        held[1].finishHandoff()
        held[1].take(SparkHandoffPayload(workspace: "synthetic", ref: "old"))
        #expect(await until { held[1].handoffProblem != nil })
        held[1].take(SparkHandoffPayload(workspace: "another", ref: "ref-1"))
        #expect(await until { held[1].handoffProblem?.contains("别的") == true })
        #expect(held[1].destination == nil)
    }

    /// The app starts again with the credential it kept.
    private func restart(_ service: PersonalService, _ store: any DeviceStore) async -> MobileSession {
        let session = MobileSession(store: store, notes: folder.appending(path: "one"), send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.restore()
        _ = await until { session.connection != nil || session.restoreProblem != nil || session.notice != nil }
        return session
    }

    @Test func offlineOverviewRemainsReadableOutsideTheAllTab() async throws {
        let service = PersonalService(), store = MemoryStore()
        let connection = try await phone(service, store: store, remember: true)
        connection.offline.turn(true)
        let summary = ShelfItem(kind: .doc, id: "a", title: "节目总结", rev: 1, updated: 1,
                                category: "播客", source: "测试节目")
        await connection.page(summary).open()
        let saved = try #require(connection.offline.document(summary.key))
        #expect(connection.shelf.visibleOffline(connection.offline.entries).isEmpty)
        #expect(connection.today.visibleOffline(connection.offline.entries).map(\.id) == ["a"])
        connection.offline.keep(saved.document)
        #expect(connection.shelf.visibleOffline(connection.offline.entries).isEmpty)
        await service.set { $0.away = true }
        let session = await restart(service, store)
        let offline = try #require(session.connection)
        #expect(offline.shelf.visibleOffline(offline.offline.entries).isEmpty)
        #expect(offline.offline.document(summary.key)?.document.id == "a")
    }

    @Test func ownArticlesOpenWithoutANetwork() async throws {
        let service = PersonalService(), store = MemoryStore()
        let connection = try await phone(service, store: store, remember: true)
        connection.offline.turn(true)
        await connection.page(.sample("a")).open()
        #expect(connection.offline.entries.map(\.id) == ["a"])
        connection.store.flush()

        await service.set { $0.away = true }
        let session = await restart(service, store), later = try #require(session.connection)
        #expect(later.unconfirmed)
        let page = try #require(later.page(.init(kind: .doc, id: "a")))
        await open(page)
        #expect(page.document?.body.hasPrefix("第一段") == true && page.offlineSince != nil && page.problem == nil)
        _ = page.highlight(0..<3, at: [1])
        #expect(page.record.highlights.count == 1)
        await later.today.reload()
        #expect(later.today.problem != nil)

        // Back on the network the page stays, and the note follows.
        await service.base.set { $0.shelfPages["|"] = ["items": [["kind": "doc", "id": "a", "title": "a", "rev": 1, "updated": 9]], "next": NSNull()] }
        await service.set { $0.away = false }
        await session.recheck()
        #expect(session.connection === later && !later.unconfirmed)
        #expect(later.today.problem == nil && later.today.items.map(\.id) == ["a"])
        await open(page)
        #expect(page.offlineSince == nil)
        #expect(await until { await service.get { $0.marks.count } == 1 })
    }

    @Test func offlineArticlesLeaveWithTheAccess() async throws {
        let service = PersonalService(), store = MemoryStore()
        let connection = try await phone(service, store: store, remember: true)
        connection.offline.turn(true)
        await connection.page(.sample("a")).open()
        let kept = folder.appending(path: "one").appending(path: "Offline")
        func files() -> Int { (try? FileManager.default.subpathsOfDirectory(atPath: kept.path).filter { $0.hasSuffix(".json") }.count) ?? 0 }
        #expect(files() == 2)
        // Expired: locked, but not gone.
        await service.set { $0.expired = true }
        let locked = await restart(service, store)
        #expect(locked.connection == nil && files() == 2)
        await service.set { $0.expired = false }
        await service.set { $0.away = true }
        let session = await restart(service, store)
        #expect(session.connection?.unconfirmed == true)
        // Taken away while there was no network.
        await service.set { $0.away = false }
        await service.base.set { $0.closed = "access_denied" }
        await session.recheck()
        #expect(session.connection == nil && files() == 0)
    }

    @Test func whatOthersShareIsNeverKept() async throws {
        let service = PersonalService(), connection = try await phone(service)
        connection.offline.turn(true)
        let theirs = try JSONDecoder().decode(ReaderDocument.self, from: Data(#"""
        {"kind":"doc","id":"b","title":"他人","rev":1,"updated":1,"body":"他人的正文","summary":"","section":"body","paragraph":0,"marks":[],"version":0,"owner":"someone","shared":true}
        """#.utf8))
        connection.offline.keep(theirs)
        #expect(connection.offline.entries.isEmpty)
        connection.offline.turn(false)
        #expect(!connection.offline.isOn)
    }

    @Test func oneArticleThatIsGoneDoesNotHoldTheOthers() async throws {
        let service = PersonalService(), connection = try await phone(service)
        let first = connection.page(.sample("a")), second = connection.page(.sample("b"))
        await open(first)
        await open(second)
        await service.set { $0.away = true }
        _ = first.highlight(0..<3, at: [1])
        _ = second.highlight(0..<3, at: [2])
        #expect(await until { !connection.sync.isWorking && connection.sync.waiting == 2 })
        try await Task.sleep(for: .milliseconds(50))
        connection.store.flush()
        connection.sync.stop()
        await service.set { $0.away = false; $0.gone = ["a"] }
        let again = try await phone(service)
        #expect(await until { again.sync.waiting == 1 })
        #expect(await service.get { $0.marks.count } == 1)
    }

    @Test func aFullArticleStillLosesWhatWasTakenAway() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        let old = try #require(page.highlight(0..<3, at: [0]))
        #expect(await until { !page.record.waits })
        await service.set { $0.most = 1; $0.away = true }
        page.removeHighlight(old)
        _ = page.highlight(0..<3, at: [1])
        _ = page.highlight(0..<3, at: [2])
        await service.set { $0.away = false }
        await open(page)
        #expect(await until { await service.get { $0.marks.count == 1 && $0.marks[old.uuidString] == nil } })
        #expect(await until { page.stuck.count == 1 })
        #expect(page.record.highlights.count == 2)
    }

    @Test func marksWaitWhileTheAccountIsFull() async throws {
        let service = PersonalService(), connection = try await phone(service), page = connection.page(.sample("a"))
        await open(page)
        await service.set { $0.full = true }
        _ = page.highlight(0..<3, at: [0])
        #expect(await until { connection.sync.problem?.contains("存储空间已满") == true })
        #expect(page.stuck.isEmpty && page.record.waits)
        await service.set { $0.full = false }
        await open(page)
        #expect(await until { await service.get { $0.marks.count } == 1 })
        #expect(await until { !page.record.waits })
    }

    @Test func erasingThisPhoneNeverDeletesOnTheService() async throws {
        let service = PersonalService(), connection = try await phone(service), page = connection.page(.sample("a"))
        await open(page)
        await service.set { $0.holding = true }
        _ = page.highlight(0..<3, at: [1])
        #expect(await until { await service.get { $0.marks.count } == 1 })
        // The reply arrives after the phone has forgotten the highlight.
        connection.store.erase()
        await service.set { $0.holding = false }
        #expect(await until { !connection.sync.isWorking })
        #expect(!page.record.waits)
        await open(page)
        #expect(await until { page.record.highlights.count == 1 && !page.record.waits })
        #expect(await service.get { $0.marks.count } == 1)
    }

    @Test func aServiceThatWasSetBackGetsEverythingAgain() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        page.setReflection("读后感")
        page.set(.starred, true)
        _ = page.highlight(0..<3, at: [1])
        #expect(await until { !page.record.waits })
        await service.set { $0.version = 0; $0.fields = [:]; $0.marks = [:] }
        await open(page)
        #expect(await until { !page.record.waits })
        #expect(page.record.reflection == "读后感" && page.state.starred == true)
        #expect(await service.get { $0.fields["remark"] as? String } == "读后感")
        #expect(await service.get { $0.marks.count } == 1)
    }

    @Test func wordsForAHighlightThatWasDeletedElsewhereAreKept() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        let id = try #require(page.highlight(0..<3, at: [1]))
        #expect(await until { !page.record.waits })
        page.beginNote(id)
        await service.set { $0.marks = [:]; $0.version += 1 }
        await open(page)
        #expect(page.record.highlights.isEmpty)
        page.setNote(id, "刚写的")
        #expect(await until { !page.record.waits })
        #expect(await service.get { $0.marks[id.uuidString]?["note"] as? String } == "刚写的")
    }

    @Test func aPlaceReadWithoutANetworkFollows() async throws {
        let service = PersonalService(), connection = try await phone(service), page = connection.page(.sample("a"))
        await open(page)
        await service.set { $0.away = true }
        page.place = 2
        await page.leave()
        #expect(await service.paragraph == 0)
        await service.set { $0.away = false }
        await connection.sync.resume()
        #expect(await service.paragraph == 2)
        #expect(page.record.unsent == nil)
    }

    @Test func offlineArticlesAreCheckedOnceThereIsANetwork() async throws {
        let service = PersonalService(), connection = try await phone(service, store: MemoryStore(), remember: true)
        connection.offline.turn(true)
        await connection.page(.sample("a")).open()
        #expect(connection.offline.entries.count == 1)
        await service.set { $0.gone = ["a"] }
        await connection.sync.resume()
        #expect(connection.offline.entries.isEmpty)
    }

    @Test func numbersOfAFormerTextDoNotCount() async throws {
        let service = PersonalService(), connection = try await phone(service), page = connection.page(.sample("a"))
        await open(page)
        for place in [1, 2, 1] {
            page.place = place
            await page.leave()
        }
        #expect(await service.readingVersion == 3)
        // The text was edited, which starts the count again, and another device read on.
        await service.set { $0.rev = 2; $0.body += "\n\n第四段"; $0.readingVersion = 1; $0.paragraph = 2 }
        await open(page)
        #expect(page.place == 2)
        // Sharing gives another revision to the same text, whose count goes on.
        page.place = 0
        await page.leave()
        await service.set { $0.rev = 3 }
        await open(page)
        #expect(page.place == 0 && page.record.own == 2)
    }

    @Test func anOfflineCopyStaysWhenTheServiceDoesNotSayWhatItIs() async throws {
        let service = PersonalService(), connection = try await phone(service, store: MemoryStore(), remember: true, more: ["reports": ["version": 1, "save": true] as [String: any Sendable]])
        connection.offline.turn(true)
        await connection.page(.sample("a")).open()
        #expect(connection.offline.entries.count == 1)
        await service.set { $0.rev = 2; $0.reportsFail = true }
        await connection.checkOffline()
        #expect(connection.offline.entries.map(\.rev) == [1])
        await service.set { $0.reportsFail = false }
        await connection.checkOffline()
        #expect(connection.offline.entries.map(\.rev) == [2])
    }

    @Test func reportsAreNotKeptOffline() async throws {
        let service = PersonalService(), connection = try await phone(service, more: ["reports": ["version": 1, "save": true] as [String: any Sendable]])
        try #require(connection.info.reports?.isSupported == true)
        connection.offline.turn(true)
        await service.set { $0.report = [["state": "unavailable"]] }
        await connection.page(.sample("a")).open()
        #expect(connection.offline.entries.isEmpty)
    }

    @Test func aRestoreIsNoticedAlthoughTheNumbersCaughtUp() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        page.setReflection("读后感")
        _ = page.highlight(0..<3, at: [1])
        #expect(await until { !page.record.waits })
        // Another device wrote until the service counted as far as before.
        await service.set { $0.restored = "r1"; $0.version += 5; $0.fields = ["starred": true]; $0.marks = [:] }
        await open(page)
        #expect(await until { !page.record.waits })
        #expect(page.record.reflection == "读后感" && page.record.highlights.count == 1)
        #expect(await service.get { $0.marks.count } == 1)
        #expect(await service.get { $0.fields["remark"] as? String } == "读后感")
    }

    @Test func marksOfANewerTextWaitForThatText() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        let id = try #require(page.highlight(0..<3, at: [1]))
        #expect(await until { !page.record.waits })
        await service.set {
            $0.rev = 2
            $0.body = "新的一段\n\n" + $0.body
            $0.marks[id.uuidString]!["paragraph"] = 2
            $0.marks[id.uuidString]!["state"] = "moved"
        }
        await page.leave()
        #expect(page.document?.rev == 2)
        #expect(page.record.highlights.first?.quote == "第二段" && page.spots[id]?.path == [2])
    }

    @Test func aHighlightTakenAwayBeforeItWasSentStaysAway() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        await service.set { $0.holding = true }
        page.setReflection("先发出的")
        #expect(await until { await service.get { $0.version } == 1 })
        let id = try #require(page.highlight(0..<3, at: [1]))
        page.removeHighlight(id)
        await service.set { $0.holding = false }
        await open(page)
        #expect(await until { !page.record.waits })
        #expect(await service.get { $0.marks.isEmpty })
    }

    @Test func aReportKeepsNoWordsOnThisPhone() async throws {
        let service = PersonalService(), connection = try await phone(service, more: ["reports": ["version": 1, "save": true] as [String: any Sendable]])
        let page = connection.page(.sample("a"))
        await open(page)
        _ = page.highlight(0..<3, at: [1])
        #expect(page.record.highlights.first?.quote == "第二段")
        await service.set { $0.report = [["state": "unavailable"]] }
        await open(page)
        #expect(await until { !page.record.waits })
        #expect(page.record.highlights.count == 1 && page.record.highlights.first?.quote == nil)
        #expect(page.spots.first?.value.quote == "第二段")
    }

    @Test func aHighlightPutBackIsOnTheServiceAgain() async throws {
        let service = PersonalService(), page = try await phone(service).page(.sample("a"))
        await open(page)
        let id = try #require(page.highlight(0..<3, at: [1]))
        page.setNote(id, "想法")
        #expect(await until { !page.record.waits })
        // At once, before the service heard of the removal.
        page.putBack(try #require(page.removeHighlight(id)))
        #expect(await until { !page.record.waits })
        #expect(page.record.removed == nil && page.spots[id]?.path == [1])
        // Later, when it is gone there.
        let old = try #require(page.removeHighlight(id))
        #expect(await until { await service.get { $0.marks.isEmpty } })
        page.putBack(old)
        #expect(await until { !page.record.waits })
        #expect(await service.get { $0.marks[id.uuidString]?["note"] as? String } == "想法")
    }
}
