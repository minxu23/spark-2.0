import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// A Mac that answers from memory. Everything in it is made up.
actor FakeMac {
    var library = "one"
    var supportsReading: Bool?
    var copies = [String: PhoneCopy.Article]()
    var states = [String: MacShare.State]()
    var known = [String: MacShare.Known]()
    var gone = [String]()
    var left = [String: [MacShare.Article.Left]]()
    var down = false, ended = false, preparing = 0
    /// So many parts of files arrive before the connection breaks.
    var parts = Int.max
    var unavailable: String?
    var damage = false
    private(set) var asked = [String]()
    /// The address for other networks that it gives, and whether it is asked from one.
    var far: String?
    var isElsewhere = false
    /// The logs of the research projects, by project. Nil for a Spark that does not know them yet.
    var studies: [String: [String]]?
    var studyTexts = [String: [String: Data]]()
    /// So many parts of projects are taken before the connection breaks.
    var puts = Int.max
    /// What came from the phone, once this Mac takes it.
    var takes = false, isLooking = false
    /// As the real one: a change is written, and one of another text than the present one is laid beside it.
    var keepsBoth = false
    private(set) var beside = [String]()
    /// The subscriptions. Nil for a Spark that does not know them yet.
    var feeds: [MacShare.Feed]?
    var feedsGone = [String]()
    /// As with a source that the Mac cannot read.
    var refusesFeeds = false
    private(set) var feedChanges = [MacShare.FeedChange]()
    private(set) var changes = [MacShare.Change](), notes = [MacShare.Note]()

    func set(_ change: @Sendable (isolated FakeMac) -> Void) { change(self) }
    func clear() { asked = [] }

    private func article(_ id: String) -> MacShare.Article? {
        copies[id].map { copy in
            var made = MacShare.Article(copy, id: id, text: "", left: left[id] ?? [])
            // PersonalLook also revises its text token when only the summary changes.
            let stamp = made.known.content + made.known.files + made.summary
            made.text = String(SparkTransport.fingerprint(Data(stamp.utf8)).prefix(32))
            return made
        }
    }

    nonisolated var send: SparkTransport.Send { { request, _, _ in try await self.answer(request) } }

    var beforeArticle: (@Sendable () async throws -> Void)?

    private func answer(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard !down, !isElsewhere || request.url?.host() == "100.101.102.103" else { throw ReadingProblem.unreachable }
        let operation = request.url!.lastPathComponent, input = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
        asked.append(operation)
        func reply(_ status: Int, _ data: Data) -> (Data, HTTPURLResponse) { (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!) }
        func refuse(_ status: Int, _ reason: String) -> (Data, HTTPURLResponse) { reply(status, Data(#"{"error":"\#(reason)"}"#.utf8)) }
        guard !ended else { return refuse(403, "access_denied") }
        switch operation {
        case "pair_status":
            let more = far.map { #","far":"\#($0)""# } ?? ""
            return reply(200, Data(#"{"id":"phone","state":"allowed","expires":4000000000,"service":"personal"\#(more)}"#.utf8))
        case "pair_leave": return reply(200, Data(#"{"revoked":true}"#.utf8))
        case "library":
            if preparing > 0 { preparing -= 1; return refuse(503, "preparing") }
            let rows = copies.keys.sorted().map { MacShare.Row(id: $0, text: article($0)!.text, state: states[$0]?.token ?? "", known: known[$0]) }
            let stamp = SparkTransport.fingerprint(Data((rows.map { $0.id + $0.text + $0.state } + gone + [library]).joined(separator: "|").utf8))
            let same = input["since"] as? String == stamp
            return reply(200, try JSONEncoder().encode(MacShare.Library(library: library, name: "合成 Mac", stamp: stamp, items: same ? nil : rows, gone: same ? nil : gone, supportsReading: supportsReading)))
        case "states":
            let ids = input["ids"] as! [String]
            return reply(200, try JSONEncoder().encode(MacShare.States(items: ids.reduce(into: [:]) { let state = states[$1] ?? .init(); $0[$1] = .init(token: state.token, state: state) })))
        case "article":
            try await beforeArticle?()
            guard (input["id"] as? String) != unavailable, let made = article(input["id"] as! String) else { return refuse(404, "not_found") }
            return reply(200, try JSONEncoder().encode(made))
        case "file":
            guard parts > 0 else { throw ReadingProblem.lost }
            parts -= 1
            let file = copies[input["id"] as! String]!.files.first { SparkTransport.fingerprint($0.data) == input["digest"] as? String }!
            let offset = input["offset"] as! Int
            // Smaller parts than the real ones.
            return reply(200, damage ? Data(repeating: 0, count: min(4, file.data.count - offset)) : file.data[offset..<min(offset + 4, file.data.count)])
        case "change" where takes && isLooking: return refuse(503, "preparing")
        case "change" where takes:
            let change = try JSONDecoder().decode(MacShare.Change.self, from: request.httpBody!)
            if let reading = change.reading {
                guard input["body"] == nil, change.base == article(change.id)?.text else { return refuse(409, "conflict") }
                states[change.id, default: .init()].reading = reading
            }
            changes.append(change)
            if keepsBoth {
                if let present = article(change.id), present.text != change.base {
                    if !change.isTrash { beside.append(change.body) }
                    return reply(200, try JSONEncoder().encode(MacShare.Done(change.isTrash ? .passed : .copied)))
                }
                if change.isTrash { copies[change.id] = nil } else {
                    gone.removeAll { $0 == change.id }
                    var copy = copies[change.id] ?? PhoneCopy.Article()
                    (copy.title, copy.category, copy.body) = (change.title, change.category, change.body)
                    copies[change.id] = copy
                }
            }
            return reply(200, try JSONEncoder().encode(MacShare.Done(.written)))
        case "note" where takes:
            notes.append(try JSONDecoder().decode(MacShare.Note.self, from: request.httpBody!))
            return reply(200, try JSONEncoder().encode(MacShare.Noted(missed: [])))
        case "feeds" where feeds != nil:
            let change = try JSONDecoder().decode(MacShare.FeedChange.self, from: request.httpBody!)
            if change != .init() { feedChanges.append(change) }
            for addresses in change.remove {
                let keys = Set(addresses.map(FeedKey.of))
                feedsGone += addresses
                feeds!.removeAll { !keys.isDisjoint(with: $0.addresses.map(FeedKey.of)) }
            }
            if !refusesFeeds { feeds! += change.add }
            return reply(200, try JSONEncoder().encode(MacShare.Feeds(feeds: feeds!, gone: feedsGone, secret: 1)))
        case "research" where studies != nil:
            let projects = studies!.map { id, lines in
                MacShare.Studies.Project(id: id, lines: Dictionary(uniqueKeysWithValues: ResearchLog.lines(Data(lines.joined(separator: "\n").utf8)).map { ($0.id, ResearchLog.mark($0.line)) }),
                                         texts: (studyTexts[id] ?? [:]).keys.sorted())
            }
            return reply(200, try JSONEncoder().encode(MacShare.Studies(projects: projects)))
        case "research_get" where studies != nil:
            let id = input["id"] as! String
            if let digest = input["text"] as? String { return reply(200, try JSONEncoder().encode(MacShare.StudyPart(lines: [], text: studyTexts[id]?[digest]))) }
            let wanted = Set(input["lines"] as! [String])
            return reply(200, try JSONEncoder().encode(MacShare.StudyPart(lines: (studies![id] ?? []).filter { wanted.contains(ResearchLog.id(of: Data($0.utf8)) ?? "") }, text: nil)))
        case "research_put" where studies != nil:
            guard puts > 0 else { throw ReadingProblem.lost }
            puts -= 1
            let id = input["id"] as! String
            if let text = (input["text"] as? String).flatMap({ Data(base64Encoded: $0) }) {
                studyTexts[id, default: [:]][InvestmentText.digest(String(decoding: text, as: UTF8.self))] = text
            } else {
                var lines = studies![id] ?? []
                let known = Set(lines.map { ResearchLog.id(of: Data($0.utf8)) })
                lines += (input["lines"] as! [String]).filter { !known.contains(ResearchLog.id(of: Data($0.utf8))) }
                studies![id] = lines
            }
            return reply(200, try JSONEncoder().encode(MacShare.StudyPart(lines: [], text: nil)))
        default: return refuse(404, "unknown_operation")
        }
    }
}

@MainActor struct MacSyncTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "SparkMacSync-" + UUID().uuidString)
    private let mac = FakeMac()

    private static func copy(_ key: String, _ body: String, title: String = "合成文章", files: [PhoneCopy.Article.File] = []) -> PhoneCopy.Article {
        var copy = PhoneCopy.Article()
        (copy.key, copy.title, copy.category, copy.body, copy.files) = (key, title, "剪藏", body, files)
        (copy.created, copy.updated) = (Date(timeIntervalSince1970: 1_790_000_000), Date(timeIntervalSince1970: 1_790_000_000))
        return copy
    }

    private static func state(_ marked: String, notes: [String] = [], _ change: (inout MacShare.State) -> Void = { _ in }) -> MacShare.State {
        var state = MacShare.State()
        state.marks = MarkedText.inline(marked, title: "合成文章", notes: notes).marks
        change(&state)
        return state
    }

    private func session() -> MobileSession {
        let route = try! ServiceRoute(addresses: [URL(string: "https://synthetic.local:18764")!], certificate: FakeService.certificate)
        let session = MobileSession(store: MemoryStore(), library: LocalLibrary(root), mac: MemoryStore(.init(service: .personal, route: route, token: "phone")), send: mac.send,
                                    pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.openLibrary()
        return session
    }

    private func put(_ copies: [PhoneCopy.Article]) async {
        await mac.set { mac in for copy in copies { mac.copies[PhoneCopy.name(copy.key)] = copy } }
    }

    @Test func fromAnotherNetworkOnlyWithWiFiOrAYes() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.far = "https://100.101.102.103:18764" }
        await put([Self.copy("一", "甲。")])
        let sync = try #require(session().mac)
        sync.isOnWiFi = true
        await sync.run()
        #expect(sync.hasFar && !sync.lastByFar && !sync.isLimited && sync.last != nil)

        // Away, without Wi-Fi: nothing of the library is asked for.
        sync.isOnWiFi = false
        await put([Self.copy("二", "乙。")])
        await mac.set { $0.isElsewhere = true }
        await mac.clear()
        await sync.run()
        #expect(sync.isLimited && !sync.isAway)
        #expect(await !mac.asked.contains("library"))

        // With Wi-Fi the library comes that way, and the address is known after Spark was closed.
        let again = try #require(session().mac)
        again.isOnWiFi = true
        await again.run()
        #expect(again.lastByFar && !again.isLimited)
        #expect(try await again.library.entry(PhoneCopy.name("二")) != nil)

        // Or when the person wants it without.
        again.isOnWiFi = false
        again.setFarMobile(true)
        await mac.clear()
        await again.run()
        #expect(await mac.asked.contains("library"))

        // The Mac takes it back.
        await mac.set { ($0.far, $0.isElsewhere) = (nil, false) }
        await again.run()
        #expect(!again.hasFar && !again.isAway)
        await mac.set { $0.isElsewhere = true }
        await again.run()
        #expect(again.isAway)
    }

    @Test func onlyAddressesOfTailscaleAreTaken() {
        #expect(FarAddress.url("https://100.64.0.1:18764") != nil && FarAddress.url("https://100.127.255.254:1") != nil)
        for text in [nil, "", "http://100.64.0.1:18764", "https://100.63.0.1:1", "https://100.128.0.1:1", "https://192.168.1.2:1", "https://100.64.0.1",
                     "https://100.64.0.1:1/a", "https://a@100.64.0.1:1", "https://100.064.0.1:1", "https://100.64.0.1.example.com:1"] {
            #expect(FarAddress.url(text) == nil, "\(text ?? "")")
        }
    }

    @Test func personalReadingRoundTrip() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("进度"), key = ShelfItem.Key(kind: .doc, id: id)
        await put([Self.copy("进度", "一。\n\n二。\n\n三。\n\n四。")])
        await mac.set {
            $0.takes = true
            $0.supportsReading = true
            $0.states[id, default: .init()].reading = .init(fraction: 0.75, updated: 1000)
        }
        let phone = session(), sync = try #require(phone.mac), local = try #require(phone.local)
        await sync.run()
        let page = local.page(kind: .doc, id: id, title: "", updated: 0)
        await page.open()
        #expect(page.place == 2)
        try #require(page.current.count == 4)
        page.stands(at: .init(.body, page.current[1].id))
        local.store.flush()
        let saved = try #require(local.store.record(key).personalReading)
        #expect(saved.fraction == 0.5 && saved.updated > 1000)
        await sync.run()
        await sync.run()
        #expect(await mac.changes.compactMap(\.reading) == [saved])
        let reopened = session()
        #expect(reopened.local?.store.record(key).personalReading == saved)
        await mac.set { $0.states[id]?.reading = .init(fraction: 1, updated: 999) }
        await sync.run()
        #expect(local.store.record(key).personalReading == saved)
        await mac.set { $0.states[id]?.reading = nil }
        await sync.run()
        #expect(local.store.record(key).personalReading == saved)
        await mac.set { $0.states[id]?.reading = .init(fraction: 0.25, updated: saved.updated + 100) }
        await sync.run()
        let next = local.page(kind: .doc, id: id, title: "", updated: 0)
        await next.open()
        #expect(next.place == 0 && local.store.record(key).part == 0.25)
    }

    @Test func personalReadingOffline() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("离线"), key = ShelfItem.Key(kind: .doc, id: id)
        let ahead = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
        await put([Self.copy("离线", String(repeating: "😀", count: 48) + "\n\n二。\n\n三。")])
        await mac.set {
            $0.takes = true
            $0.states[id, default: .init()].reading = .init(fraction: 0.6, updated: ahead)
        }
        let phone = session(), sync = try #require(phone.mac), local = try #require(phone.local)
        await sync.run()
        let page = local.page(kind: .doc, id: id, title: "", updated: 0)
        await page.open()
        #expect(page.place == 0)
        try #require(page.current.count == 3)
        page.stands(at: .init(.body, page.current[1].id))
        let saved = try #require(local.store.record(key).personalReading)
        #expect(saved.updated == ahead + 1 && saved.fraction == 120.0 / 144)
        await sync.run()
        await mac.set { $0.supportsReading = false }
        await sync.run()
        #expect(await mac.changes.isEmpty)
        await mac.set { $0.down = true }
        await sync.run()
        await mac.set {
            $0.down = false
            $0.supportsReading = true
            $0.states[id]?.reading = .init(fraction: 1, updated: ahead + 10)
        }
        await sync.run()
        await sync.run()
        #expect(await mac.changes.compactMap(\.reading) == [.init(fraction: saved.fraction, updated: ahead + 11)])
        #expect(local.store.record(key).pendingReading == nil)
    }

    @Test func personalReadingValidation() throws {
        for part in [Double.nan, .infinity, -0.01, 1.01] {
            #expect(!MacShare.Reading(fraction: part, updated: 1).isValid)
        }
        for stamp in [Int64.min, 0, .max] {
            #expect(!MacShare.Reading(fraction: 0, updated: stamp).isValid)
        }
        var legacy = ReadingRecord()
        legacy.moved = Date(timeIntervalSince1970: 123.456)
        legacy.part = 0.375
        #expect(legacy.readingForMac == .init(fraction: 0.375, updated: 123456))
        let invalid = Data(#"{"id":"a","request":"b","base":"c","reading":{"fraction":1.1,"updated":2}}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(MacShare.Change.self, from: invalid) }
        let old = MacShare.State()
        #expect(try JSONDecoder().decode(MacShare.State.self, from: JSONEncoder().encode(old)).reading == nil)
        var now = old
        now.reading = .init(fraction: 0, updated: 1)
        #expect(now.token != old.token)
    }

    @Test func aLibraryArrivesWithItsMarksAndIsAskedForOnlyOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let picture = Data("一张合成的图片".utf8), id = PhoneCopy.name("甲")
        await put([Self.copy("甲", "一段\u{F5A0}重要\u{F5A1}的话。\n\n又一次重要。", files: [.init(name: "图.png", data: picture)]), Self.copy("乙", "另一篇。")])
        let marked = Self.state("一段\u{F5A0}重要\u{F5A1}的话。\n\n又一次重要。", notes: ["批注"]) { ($0.reflection, $0.tags, $0.starred) = ("想法", ["标签"], true) }
        await mac.set { $0.states[id] = marked; $0.preparing = 2 }
        let session = session(), sync = try #require(session.mac)
        await sync.run()
        #expect(sync.problem == nil && sync.name == "合成 Mac" && sync.last != nil)
        let library = try #require(session.library), entry = try #require(try await library.entry(id))
        #expect(entry.origin == "mac" && entry.category == "剪藏" && entry.created == 1_790_000_000)
        #expect(try await library.whole(id)?.body == "一段重要的话。\n\n又一次重要。")
        #expect(try await library.data(of: "图.png", in: id) == picture)
        let record = try #require(session.local).store.record(.init(kind: .doc, id: id))
        #expect(record.highlights.map(\.quote) == ["重要"] && record.highlights.map(\.note) == ["批注"] && record.highlights[0].paragraph == 0)
        #expect(record.reflection == "想法" && record.tags == ["标签"] && record.starred?.value == true)
        // Nothing changed, so one question is enough.
        await mac.clear()
        await sync.run()
        #expect(await mac.asked == ["pair_status", "library", "research"])
    }

    @Test func cableImportChecksSummaryOnceAndKeepsLocalMarkDeletions() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var copy = Self.copy("甲", "有\u{F5A0}第一处\u{F5A1}和\u{F5A0}第二处\u{F5A1}。")
        copy.files = [.init(name: "图.png", data: Data([1, 2, 3]))]
        (copy.notes, copy.starred) = (["", "旧批注"], true)
        var phone = PhoneCopy(root: root)
        let written = try #require(try await phone.add(copy))
        try phone.finish()
        // A current small snapshot can come from another device after
        // only the Mac summary changed. Its body and file digests still match.
        copy.summary = "另一台设备已收到的新摘要"
        await put([copy])
        // Since then one more mark was made on the Mac, and the person took one away on the phone.
        let before = Self.state(copy.body, notes: copy.notes) { $0.starred = true }
        var now = before
        now.first = .init(before)
        now.marks.append(.init(key: "m:1", quote: "和", nth: 0, count: 1, note: "新的"))
        let state = now
        await mac.set { $0.states[written.id] = state; $0.known[written.id] = .init(content: written.content, files: written.files, isCurrent: true) }
        let session = session(), key = ShelfItem.Key(kind: .doc, id: written.id), store = try #require(session.local).store
        store.change(key) { $0.highlights.removeFirst(); $0.starred = nil }
        await session.mac?.run()
        #expect(try await session.library?.entry(written.id)?.summary == copy.summary)
        #expect(try await session.library?.entry(written.id)?.rev == 1)
        #expect(await !mac.asked.contains("file"))
        #expect(Set(store.record(key).highlights.compactMap(\.quote)) == ["第二处", "和"])
        #expect(store.record(key).starred == nil)
        // The note is changed on the Mac, and the mark that was gone here stays gone.
        await mac.set { $0.states[written.id]?.marks[1].note = "新批注" }
        await session.mac?.run()
        #expect(store.record(key).highlights.first { $0.quote == "第二处" }?.note == "新批注")
        #expect(await mac.asked.filter { $0 == "article" }.count == 1)
        #expect(store.record(key).highlights.count == 2)
    }

    @Test func firstSyncRetriesRepeatedQuoteAfterCountRecovers() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = Self.copy("甲", "电网和电网和电网。")
        var phone = PhoneCopy(root: root)
        let written = try #require(try await phone.add(copy))
        try phone.finish()
        await put([copy])
        var state = Self.state("电网和\u{F5A0}电网\u{F5A1}。", notes: ["第二处"])
        let mark = try #require(state.marks.first)
        #expect(mark.count == 2 && mark.nth == 1)
        state.first = .init(state)
        let now = state
        await mac.set {
            $0.states[written.id] = now
            $0.known[written.id] = .init(content: written.content, files: written.files, isCurrent: true)
            $0.takes = true
        }
        let session = session(), sync = try #require(session.mac)
        let store = try #require(session.local).store
        let key = ShelfItem.Key(kind: .doc, id: written.id)
        await sync.run()
        let pending = try #require(sync.contents.pairs[written.id])
        #expect(pending.misses == true)
        #expect(pending.marks[mark.key] == nil)
        #expect(pending.absent?.contains(mark.key) != true)
        #expect(store.record(key).highlights.isEmpty)

        // Only the article changes. The remote mark token stays the same.
        await put([Self.copy("甲", "电网和电网。")])
        await sync.run()
        await sync.run()
        let recovered = try #require(sync.contents.pairs[written.id])
        let highlights = store.record(key).highlights
        #expect(highlights.count == 1)
        let highlight = try #require(highlights.first)
        #expect(highlight.start == 3 && highlight.note == "第二处")
        #expect(recovered.misses == nil && recovered.marks[mark.key] == highlight.id)
        let sent = await mac.notes
        #expect(sent.allSatisfy { $0.removed.isEmpty })
    }

    @Test func whatWasMissingAtTheFirstMeetingIsNotTakenFromTheMac() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var copy = Self.copy("甲", "有\u{F5A0}第一处\u{F5A1}和\u{F5A0}第二处\u{F5A1}。")
        (copy.notes, copy.reflection, copy.tags) = (["", ""], "想法", ["一", "二"])
        var phone = PhoneCopy(root: root)
        let written = try #require(try await phone.add(copy))
        try phone.finish()
        await put([copy])
        var state = Self.state(copy.body, notes: copy.notes) { ($0.reflection, $0.tags) = ("想法", ["一", "二"]) }
        state.first = .init(state)
        let now = state
        await mac.set { ($0.states[written.id], $0.known[written.id], $0.takes) = (now, .init(content: written.content, files: written.files, isCurrent: true), true) }
        let session = session(), key = ShelfItem.Key(kind: .doc, id: written.id), store = try #require(session.local).store
        // Before the first meeting. Nobody can tell whether a person did this.
        store.change(key) { $0.highlights.removeFirst(); $0.reflection = ""; $0.setTags(["一"]) }
        await session.mac?.run()
        await session.mac?.run()
        let (noted, changed) = (await mac.notes, await mac.changes)
        #expect(noted.isEmpty && changed.isEmpty)
        #expect(store.record(key).highlights.map(\.quote) == ["第二处"] && store.record(key).tags == ["一"] && store.record(key).reflection.isEmpty)
        // After it, everybody can.
        store.change(key) { $0.highlights = []; $0.setTags([]) }
        await session.mac?.run()
        let sent = await mac.notes
        #expect(sent.count == 1 && sent.first?.removed.count == 1 && sent.first?.untagged == ["一"] && sent.first?.reflection == nil)
    }

    /// A new app on a phone, with a Mac that once filled another one by cable. Spark ends before it noted what had arrived.
    @Test(arguments: [true, false]) func aSuddenEndOfTheFirstSyncTakesNothingFromTheMac(isKnown: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = Self.copy("甲", "有\u{F5A0}第一处\u{F5A1}和第二处。"), id = PhoneCopy.name("甲")
        await put([copy])
        var state = Self.state(copy.body, notes: ["批注"]) { ($0.reflection, $0.tags, $0.starred, $0.later) = ("想法", ["标签"], true, true) }
        state.first = .init(state)
        let now = state
        await mac.set { ($0.states[id], $0.takes) = (now, true) }
        let first = session(), file = root.appending(path: "Mac/pairs.json")
        await first.mac?.run()
        #expect(first.mac?.contents.beganEmpty == true)
        // As it was on the disk between the article and the next note about it, before its marks were there.
        var lost = try #require(first.mac?.contents)
        (lost.pairs, lost.stamp) = ([:], nil)
        first.local?.store.change(.init(kind: .doc, id: id)) { record in
            (record.highlights, record.reflection, record.starred, record.later) = ([], "", nil, nil)
            record.setTags([])
        }
        first.local?.store.flush()
        try JSONEncoder().encode(lost).write(to: file)
        let whole = try #require(try await first.library?.whole(id))
        if isKnown { await mac.set { $0.known[id] = .init(content: whole.digest, files: whole.fileDigest, isCurrent: true) } }

        let second = session(), sync = try #require(second.mac)
        await sync.run()
        await sync.run()
        let (noted, changed) = (await mac.notes, await mac.changes)
        #expect(noted.isEmpty && changed.isEmpty)
        let record = try #require(second.local).store.record(.init(kind: .doc, id: id))
        #expect(record.highlights.map(\.quote) == ["第一处"] && record.highlights.map(\.note) == ["批注"])
        #expect(record.reflection == "想法" && record.tags == ["标签"] && record.starred?.value == true && record.later?.value == true)
    }

    @Test func aNewTextOfTheMacIsTakenWhenOnlyThePlaceOnTheShelfChanged() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await put([Self.copy("甲", "原来的。")])
        await mac.set { $0.takes = true }
        let session = session(), sync = try #require(session.mac), library = try #require(session.library), id = PhoneCopy.name("甲")
        await sync.run()
        // Into the trash and out of it again, while the Mac was away.
        try await library.setArchived(id, true)
        try await library.setArchived(id, false)
        await put([Self.copy("甲", "Mac 上改过的。")])
        await sync.run()
        #expect(try await library.whole(id)?.body == "Mac 上改过的。" && sync.held.isEmpty)
        #expect(await mac.changes.isEmpty)
    }

    @Test(arguments: [true, false])
    func lostPairCannotUseAnotherDevicesCurrentSnapshotAsUploadBase(edited: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("断配")
        await put([Self.copy("断配", "旧稿")])
        let first = session(), library = try #require(first.library)
        await first.mac?.run()
        if edited { _ = try await library.rewrite(id, "旧稿", to: "手机稿") }
        var lost = try #require(first.mac?.contents)
        (lost.pairs, lost.stamp) = ([:], nil)
        try JSONEncoder().encode(lost).write(to: root.appending(path: "Mac/pairs.json"))

        let remote = Self.copy("断配", "Mac 新稿")
        let current = MacShare.Article(remote, id: id, text: "", left: []).known
        await put([remote])
        await mac.set { $0.known[id] = current; $0.takes = true }
        await mac.clear()
        for _ in 0..<2 {
            let reopened = session(), sync = try #require(reopened.mac)
            await sync.run()
            #expect(sync.problem == nil)
            #expect(sync.held.map(\.id) == [id])
            #expect(sync.contents.pairs[id]?.text == "")
            #expect(try await reopened.library?.whole(id)?.body == (edited ? "手机稿" : "旧稿"))
        }
        #expect(await !mac.asked.contains("change"))
        #expect(await mac.changes.isEmpty)
    }

    @Test(arguments: [true, false, nil] as [Bool?])
    func missingPairRefreshesSummary(current: Bool?) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var copy = Self.copy("恢复摘要", "正文")
        copy.summary = "旧摘要"
        await put([copy])
        let first = session(), id = PhoneCopy.name(copy.key)
        await first.mac?.run()
        var lost = try #require(first.mac?.contents)
        (lost.pairs, lost.stamp) = ([:], nil)
        try JSONEncoder().encode(lost).write(to: root.appending(path: "Mac/pairs.json"))
        let whole = try #require(try await first.library?.whole(id))
        if let current {
            await mac.set { $0.known[id] = .init(content: whole.digest, files: whole.fileDigest, isCurrent: current) }
        }
        copy.summary = "新摘要"
        await put([copy])
        await mac.clear()
        let second = session()
        await second.mac?.run()
        await second.mac?.run()
        #expect(try await second.library?.entry(id)?.summary == "新摘要")
        #expect(try await second.library?.entry(id)?.rev == 1)
        #expect(await mac.asked.filter { $0 == "article" }.count == 1)
    }

    @Test(arguments: [true, false])
    func historicalDeliveryDoesNotAuthorizeReplacingPhoneEdit(edited: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = Self.copy("历史快照", "原文")
        var cable = PhoneCopy(root: root)
        let written = try #require(try await cable.add(copy))
        try cable.finish()
        let phone = session(), library = try #require(phone.library), id = written.id
        if edited { _ = try await library.rewrite(id, "原文", to: "手机稿") }
        let snapshot = try #require(try await library.whole(id))
        await mac.set {
            $0.known[id] = .init(content: snapshot.digest, files: snapshot.fileDigest, isCurrent: false)
            $0.takes = true
        }
        await put([Self.copy(copy.key, "Mac 新稿")])
        await phone.mac?.run()
        await phone.mac?.run()
        #expect(try await library.whole(id)?.body == (edited ? "手机稿" : "Mac 新稿"))
        #expect(phone.mac?.held.map(\.id) == (edited ? [id] : []))
        #expect(await mac.changes.isEmpty)
    }

    @Test func revisedSummaryKeepsTwoBodyNotesAndReadingAfterReopen() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("摘要修订"), key = ShelfItem.Key(kind: .doc, id: id)
        let state = Self.state("一。\n\n\u{F5A0}引文甲\u{F5A1}。\n\n\u{F5A0}引文乙\u{F5A1}。\n\n四。", notes: ["甲注", "乙注"]) {
            $0.reading = .init(fraction: 0.75, updated: 1000)
        }
        await mac.set { $0.supportsReading = true; $0.states[id] = state }
        let phone = session(), sync = try #require(phone.mac), store = try #require(phone.local).store
        for summary in ["初稿。", "新摘要也提到引文乙和引文甲。", "恢复后收到的摘要。"] {
            if summary == "恢复后收到的摘要。" {
                let library = try #require(phone.library)
                _ = try await library.rewrite(id, "引文甲", to: "暂改甲")
                _ = try await library.rewrite(id, "暂改甲", to: "引文甲")
                let whole = try #require(try await library.whole(id))
                await mac.set { $0.known[id] = .init(content: whole.digest, files: whole.fileDigest, isCurrent: true) }
            }
            var copy = Self.copy("摘要修订", "一。\n\n引文甲。\n\n引文乙。\n\n四。")
            copy.summary = summary
            await put([copy])
            await sync.run()
            await sync.run()
            #expect(try await phone.library?.entry(id)?.summary == summary)
            #expect(sync.problem == nil)
        }
        store.flush()
        let reopened = session()
        let record = try #require(reopened.local).store.record(key)
        #expect(record.personalReading?.fraction == 0.75)
        #expect(record.highlights.count == 2)
        #expect(record.highlights.allSatisfy { $0.section == .body })
        #expect(record.highlights.first { $0.note == "甲注" }?.paragraph == 1)
        #expect(record.highlights.first { $0.note == "乙注" }?.paragraph == 2)
    }

    @Test func staleSummaryRequestCannotOverwriteLocalMetadata() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("摘要并发")
        let copy = Self.copy("摘要并发", "正文。")
        await put([copy])
        let phone = session(), sync = try #require(phone.mac), library = try #require(phone.library)
        await sync.run()
        let baseline = try #require(try await library.entry(id))
        var local = baseline
        local.summary = "手动整理的摘要"
        local.writer = "手机模型"
        try await library.save(local)
        var change = MacShare.Article(copy, id: id, text: "new", left: [])
        change.summary = "迟到的摘要"
        #expect(try await !library.receiveSummary(change, over: baseline))
        #expect(try await library.receiveSummary(change, over: local))
        #expect(try await library.entry(id) == local)
        // Another kind of text is taken over, and the summary that was written here stays.
        (change.role, change.track, change.number) = ("overview", "甲组", 0)
        #expect(try await library.receiveSummary(change, over: local))
        let now = try #require(try await library.entry(id))
        #expect(now.role == "overview" && now.track == "甲组" && now.number == 0 && now.summary == local.summary && now.rev == local.rev)
    }

    @Test func aDayWithoutATimeIsTheSameDay() {
        let day = Int(Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000)).timeIntervalSince1970)
        #expect(LocalLibrary.isSameDay(day, day + 30_000) && !LocalLibrary.isSameDay(day, day - 30_000))
        #expect(!LocalLibrary.isSameDay(day + 30_000, day + 30_060))
    }

    @Test func theSummaryOfTheMacStaysWhenOnlyTheTextChanged() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        func article(_ body: String) -> PhoneCopy.Article {
            var copy = Self.copy("甲", body)
            copy.summary = "一句话的摘要。"
            return copy
        }
        await put([article("一句话的摘要。后面还有很长的正文。")])
        let session = session(), sync = try #require(session.mac), library = try #require(session.library), id = PhoneCopy.name("甲")
        await sync.run()
        // The beginning of the new text goes on where the summary ends.
        await put([article("一句话的摘要。后面的正文改过了。")])
        await sync.run()
        #expect(try await library.entry(id)?.summary == "一句话的摘要。")
    }

    @Test func aMacThatIsStillLookingGetsTheChangeLater() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await put([Self.copy("甲", "原来的。")])
        await mac.set { ($0.takes, $0.isLooking) = (true, true) }
        let session = session(), sync = try #require(session.mac), library = try #require(session.library)
        await sync.run()
        _ = try await library.rewrite(PhoneCopy.name("甲"), "原来的", to: "手机上改过的")
        await sync.run()
        #expect(sync.problem == nil && sync.unsent.isEmpty)
        await mac.set { $0.isLooking = false }
        await sync.run()
        let bodies = await mac.changes.map(\.body)
        #expect(bodies == ["手机上改过的。"])
    }

    @Test func editingWhileTheMacRespondsDoesNotLoseThePhoneRevision() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("甲")
        await put([Self.copy("甲", "基线")])
        let session = session(), sync = try #require(session.mac), library = try #require(session.library)
        await sync.run()
        await put([Self.copy("甲", "Mac 改稿")])
        await mac.set { mac in
            mac.beforeArticle = { _ = try await library.rewrite(id, "基线", to: "手机改稿") }
        }
        await sync.run()
        #expect(try await library.whole(id)?.body == "手机改稿")
        #expect(sync.contents.stamp == nil)
        await mac.set { $0.beforeArticle = nil }
        await sync.run()
        #expect(sync.held.map(\.id) == [id])
        #expect(try await library.whole(id)?.body == "手机改稿")
    }

    @Test func aTextThatWasChangedOnThePhoneStays() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await put([Self.copy("甲", "原来的。"), Self.copy("乙", "原来的。")])
        let session = session(), sync = try #require(session.mac), library = try #require(session.library), one = PhoneCopy.name("甲"), other = PhoneCopy.name("乙")
        await sync.run()
        _ = try await library.rewrite(one, "原来的", to: "手机上改过的")
        await put([Self.copy("甲", "Mac 上改过的。"), Self.copy("乙", "Mac 上改过的。")])
        await sync.run()
        #expect(try await library.whole(one)?.body == "手机上改过的。" && sync.held.map(\.id) == [one])
        #expect(try await library.whole(other)?.body == "Mac 上改过的。")
        // Deleted on the Mac: the changed one stays, the other goes into the trash, and comes back when the file does.
        await mac.set { ($0.copies, $0.gone) = ([:], [one, other]) }
        await sync.run()
        #expect(try await library.entry(one)?.archived == false)
        #expect(try await library.entry(other)?.archived == true)
        await put([Self.copy("乙", "Mac 上改过的。")])
        await mac.set { $0.gone = [one] }
        await sync.run()
        #expect(try await library.entry(other)?.archived == false)
        // What the person threw away here stays there.
        try await library.setArchived(other, true)
        await put([Self.copy("乙", "又改了。")])
        await sync.run()
        #expect(try await library.entry(other)?.archived == true)
        #expect(try await library.delete(other))
        await put([Self.copy("乙", "再改。")])
        await sync.run()
        #expect(try await library.entry(other) == nil)
    }

    @Test func changedQuoteCountWaitsForUnambiguousRevision() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("引文"), key = ShelfItem.Key(kind: .doc, id: id)
        let marked = Self.state("同文。\n\n\u{F5A0}同文\u{F5A1}。", notes: ["第二处"])
        await mac.set { $0.states[id] = marked }
        let session = session(), sync = try #require(session.mac), store = try #require(session.local).store
        for body in ["同文。", "同文。\n\n同文。\n\n同文。", "无原句。"] {
            await put([Self.copy("引文", body)])
            await sync.run()
            #expect(store.record(key).highlights.isEmpty)
        }
        await put([Self.copy("引文", "同文。\n\n同文。")])
        await sync.run()
        await sync.run()
        #expect(store.record(key).highlights.map(\.note) == ["第二处"])
        #expect(store.record(key).highlights.first?.paragraph == 1)
    }

    @Test func editedPhoneArticleSurvivesRemoteDeletion() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("离线")
        await put([Self.copy("离线", "原稿。")])
        let session = session(), sync = try #require(session.mac), library = try #require(session.library)
        await sync.run()
        _ = try await library.rewrite(id, "原稿", to: "本机改稿")
        await mac.set { $0.copies = [:]; $0.gone = [id] }
        await sync.run()
        #expect(try await library.entry(id)?.archived == false)
        #expect(try await library.whole(id)?.body == "本机改稿。")
    }

    @Test func incompleteBatchRetriesOnlyMissingArticle() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("迟到")
        await put([Self.copy("迟到", "甲"), Self.copy("先到", "乙")])
        await mac.set { $0.unavailable = id }
        let session = session(), sync = try #require(session.mac), library = try #require(session.library)
        await sync.run()
        #expect(try await library.entry(id) == nil)
        #expect(try await library.entry(PhoneCopy.name("先到")) != nil)
        #expect(sync.contents.stamp == nil)
        await mac.set { $0.unavailable = nil }
        await mac.clear()
        await sync.run()
        #expect(try await library.entry(id) != nil)
        #expect(await mac.asked.filter { $0 == "article" }.count == 1)
        #expect(sync.contents.stamp != nil)
    }

    @Test func duplicateAttachmentNameCannotAdvanceRevision() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("附件")
        await put([Self.copy("附件", "旧稿")])
        let session = session(), sync = try #require(session.mac), library = try #require(session.library)
        await sync.run()
        let rev = try #require(try await library.entry(id)?.rev)
        await put([Self.copy("附件", "新稿", files: [.init(name: "图.png", data: Data([1])),
                                                   .init(name: "图.png", data: Data([2]))])])
        await sync.run()
        #expect(try await library.entry(id)?.rev == rev)
        #expect(try await library.whole(id)?.body == "旧稿")
        #expect(sync.problem != nil)
    }

    @Test func aFileGoesOnWhereItStoppedAndAWrongOneIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("一份比几段都长的合成附件".utf8), id = PhoneCopy.name("甲")
        await put([Self.copy("甲", "正文。", files: [.init(name: "文件.pdf", data: data)])])
        await mac.set { $0.parts = 2 }
        let session = session(), sync = try #require(session.mac), library = try #require(session.library)
        await sync.run()
        #expect(try await library.entry(id) == nil && sync.isAway)
        await mac.set { $0.parts = .max }
        await mac.clear()
        await sync.run()
        #expect(try await library.data(of: "文件.pdf", in: id) == data)
        #expect(await mac.asked.filter { $0 == "file" }.count == (data.count - 8 + 3) / 4)
        await put([Self.copy("乙", "正文。", files: [.init(name: "文件.pdf", data: Data("另一份".utf8))])])
        await mac.set { $0.damage = true }
        await sync.run()
        // The article that cannot be loaded keeps none of the others away.
        await put([Self.copy("丙", "没有附件。")])
        await sync.run()
        #expect(try await library.entry(PhoneCopy.name("乙")) == nil && sync.problem != nil)
        #expect(try await library.entry(PhoneCopy.name("丙")) != nil)
        await mac.set { $0.damage = false }
        await sync.run()
        #expect(try await library.entry(PhoneCopy.name("乙")) != nil && sync.problem == nil)
    }

    @Test func aRemovedDeviceKeepsItsArticles() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await put([Self.copy("甲", "正文。")])
        let session = session(), sync = try #require(session.mac)
        await sync.run()
        await mac.set { $0.ended = true }
        await sync.run()
        #expect(!sync.isPaired && sync.problem != nil)
        #expect(try await session.library?.all().count == 1)
    }

    @Test func anotherLibraryOnTheMacTakesNothingAway() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await put([Self.copy("甲", "正文。")])
        let session = session(), sync = try #require(session.mac)
        await sync.run()
        await mac.set { ($0.library, $0.copies, $0.gone) = ("two", [:], [PhoneCopy.name("甲")]) }
        await put([Self.copy("乙", "另一个库。")])
        await sync.run()
        #expect(try await session.library?.all().filter { !$0.archived }.count == 2)
    }

    @Test func whatAServiceHasStaysAwayFromTheMacAlsoWhenTheServiceIsNotThere() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.takes = true }
        let session = session(), sync = try #require(session.mac), library = try #require(session.library)
        let there = UUID().uuidString.lowercased(), new = UUID().uuidString.lowercased()
        for (id, title) in [(there, "服务上有的"), (new, "新收的")] {
            try await library.create(.init(id: id, title: title, rev: 1, created: 1_790_000_000, updated: 1_790_000_000, category: "随手记"), body: "正文。", files: [])
        }
        let folder = library.root.appending(path: "Sync")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"pairs":{"\#(there)":{}}}"#.utf8).write(to: folder.appending(path: "someone.json"))
        await sync.run()
        #expect(await mac.changes.map(\.id) == [new])
    }

    @Test func anArticleRestoredAfterTheMacDeletedItGoesBack() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await put([Self.copy("甲", "合成的一篇。")])
        await mac.set { $0.takes = true }
        let session = session(), sync = try #require(session.mac), library = try #require(session.library), id = PhoneCopy.name("甲")
        await sync.run()
        await mac.set { ($0.copies, $0.gone) = ([:], [id]) }
        await sync.run()
        #expect(try await library.entry(id)?.archived == true)
        await mac.set { $0.gone = [] }
        try await library.setArchived(id, false)
        await sync.run()
        #expect(await mac.changes.map(\.id) == [id])
        // The Mac lists it again, and the two have something in common once more.
        await put([Self.copy("甲", "合成的一篇。")])
        await sync.run()
        // And it can be thrown away again.
        try await library.setArchived(id, true)
        await sync.run()
        #expect(await mac.changes.last?.isTrash == true)
    }

    @Test func marksStayOnAnArticleThatIsRestoredAfterTheMacDeletedIt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = PhoneCopy.name("甲")
        await put([Self.copy("甲", "一段\u{F5A0}重要\u{F5A1}的话。")])
        let marked = Self.state("一段\u{F5A0}重要\u{F5A1}的话。", notes: ["批注"]) { ($0.reflection, $0.tags, $0.starred) = ("想法", ["标签"], true) }
        await mac.set { $0.states[id] = marked; $0.takes = true }
        let session = session(), sync = try #require(session.mac), library = try #require(session.library)
        await sync.run()
        await mac.set { ($0.copies, $0.states, $0.gone) = ([:], [:], [id]) }
        await sync.run()
        await mac.set { $0.gone = [] }
        try await library.setArchived(id, false)
        await sync.run()
        // The Mac has the article again, without anything of the old one.
        await put([Self.copy("甲", "一段重要的话。")])
        await sync.run()
        let record = try #require(session.local).store.record(.init(kind: .doc, id: id))
        #expect(record.highlights.map(\.note) == ["批注"] && record.reflection == "想法" && record.tags == ["标签"] && record.starred?.value == true)
    }

    @Test func notesOfBothSidesAreKept() {
        #expect(MacSync.words("手机", "旧", "旧") == "手机")
        #expect(MacSync.words("旧", "Mac", "旧") == "Mac" && MacSync.words("旧", "", "旧") == "")
        #expect(MacSync.words("手机", "Mac", "旧") == "Mac\n\n手机" && MacSync.words("手机", "", "旧") == "手机")
        #expect(MacSync.words("", "Mac", "") == "Mac")
    }

    @Test func theLastSyncIsSaidInFewWords() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date { try #require(calendar.date(from: .init(year: year, month: month, day: day, hour: hour, minute: minute))) }
        let now = try date(2027, 1, 1, 9, 0)
        #expect(try date(2027, 1, 1, 8, 5).syncWords(now: now, calendar: calendar) == "今天08:05")
        #expect(try date(2026, 12, 31, 20, 45).syncWords(now: now, calendar: calendar) == "昨天20:45")
        #expect(try date(2026, 12, 3, 20, 45).syncWords(now: now, calendar: calendar) == "2026年12月3日")
        #expect(try date(2026, 12, 3, 20, 45).syncWords(now: date(2026, 12, 26, 9, 0), calendar: calendar) == "12月3日")
    }

    @Test func aMarkIsFoundByWhatStandsAroundIt() {
        let text = MarkedText("第一次提到电网。\n\n后来又说电网很重要。", title: "")
        #expect(text.find("电网", before: "后来又说", after: "很重要")?.nth == 1)
        #expect(text.find("电网", before: "", after: "") == nil && text.find("没有", before: "", after: "") == nil)
    }

    @Test func pairingWithTheMacLeavesTheServiceAlone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let service = FakeService(), device = MemoryStore()
        await service.set { $0.kind = "personal" }
        let session = MobileSession(store: MemoryStore(), library: LocalLibrary(root), mac: device, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.open(FakeService.link(service: .personal))
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { if case .waiting(let status) = session.pairing { status.digits == "4821" } else { false } })
        await service.set { $0.state = "allowed" }
        #expect(await until { session.pairing == nil && session.mac?.isPaired == true })
        #expect(device.load()?.service == .personal && session.connection == nil && session.showsLocal)
        session.mac?.rest()
    }
}
