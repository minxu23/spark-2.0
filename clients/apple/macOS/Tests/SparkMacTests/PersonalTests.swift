import Foundation
import SparkCore
import Testing
@testable import SparkMac
@testable import SparkMobile

/// Everything here is made up: the library, the devices and what they are called.
struct PersonalDeviceTests {
    private let next = String(repeating: "n", count: 43)

    @Test func aCodeIsGoodOnceAndOnlyTheOwnerLetsADeviceIn() throws {
        var devices = PersonalDevices()
        let first = try devices.issue(1000), code = try devices.issue(1000).code
        #expect(throws: PersonalDevices.Refusal(status: 403, reason: "invalid_pairing")) { try devices.redeem(first.code, label: "合成手机", next: next, now: 1001) }
        let request = try devices.redeem(code, label: "合成\u{202E}手机\n", next: next, now: 1001)
        #expect(request.label == "合成手机" && request.digits.count == 4 && devices.waiting(1002)?.id == request.id)
        #expect(throws: PersonalDevices.Refusal(status: 403, reason: "pairing_used")) { try devices.redeem(code, label: "另一台", next: String(repeating: "m", count: 43), now: 1002) }
        #expect(throws: PersonalDevices.Refusal(status: 403, reason: "pairing_pending")) { try devices.admit(next, now: 1002) }
        let answered = devices.answer(request.id, allow: true, now: 1003)
        #expect(answered)
        let again = devices.answer(request.id, allow: true, now: 1003)
        #expect(!again)
        #expect(try devices.admit(next, now: 1004).expires == 1004 + PersonalDevices.lifetime)
        // The file holds nothing that lets anybody in.
        let file = String(decoding: try JSONEncoder().encode(devices), as: UTF8.self)
        #expect(!file.contains(next) && !file.contains(code))
        let late = 1004 + PersonalDevices.lifetime
        #expect(throws: PersonalDevices.Refusal(status: 403, reason: "access_denied", isExpired: true)) { try devices.admit(next, now: late) }
        #expect(devices.leave(next) && devices.devices.isEmpty)
    }

    @Test func aRefusedOrLateRequestStaysOutside() throws {
        var devices = PersonalDevices()
        let request = try devices.redeem(devices.issue(0).code, label: "甲", next: next, now: 1)
        #expect(devices.answer(request.id, allow: false, now: 2) && devices.request(next, now: 3)?.state == .denied)
        #expect(throws: PersonalDevices.Refusal.self) { try devices.admit(next, now: 3) }
        let late = try devices.issue(10)
        #expect(throws: PersonalDevices.Refusal(status: 403, reason: "invalid_pairing")) { try devices.redeem(late.code, label: "乙", next: next, now: 10 + PersonalDevices.window) }
    }
}

struct PersonalLedgerTests {
    private func source(_ path: String, _ digest: String, inode: UInt64 = 0, number: String? = nil) -> PersonalLedger.Source {
        .init(id: "local:" + path, sparkID: number, documents: [.init(path: path, digest: digest, inode: inode)])
    }

    @Test func aRenamedFileKeepsItsNameOnThePhone() {
        var ledger = PersonalLedger()
        _ = ledger.match([source("甲.md", "1", inode: 5), source("乙.md", "2", inode: 6), source("丙.md", "3", number: "N3")])
        let ids = ledger.rows.map(\.id)
        #expect(ids[0] == PhoneCopy.name("local:甲.md") && ids[2] == PhoneCopy.name("N3"))
        // Moved, saved by an editor that makes a new file, and moved with its number.
        let found = ledger.match([source("新/甲.md", "9", inode: 5), source("新/乙.md", "2", inode: 60), source("新/丙.md", "30", number: "N3")])
        #expect(ledger.rows.map(\.id) == ids && Set(found.values) == [0, 1, 2])
        // A new file where an old one was gets a name of its own only when it says so itself.
        _ = ledger.match([source("新/丙.md", "31", number: "N4")])
        #expect(ledger.rows.count == 4 && ledger.rows[3].id == PhoneCopy.name("N4"))
        // Two copies with the same words are not guessed at.
        var other = PersonalLedger()
        _ = other.match([source("一.md", "same"), source("二.md", "same")])
        _ = other.match([source("三.md", "same")])
        #expect(other.rows.count == 3)
    }

    @Test func aDeletionWaitsAndManyAreAskedAbout() {
        var ledger = PersonalLedger()
        _ = ledger.match((0..<100).map { source("\($0).md", "\($0)") })
        ledger.bury(but: Set(1..<100), now: 0) { _ in false }
        #expect(ledger.rows[0].isGone == nil)
        // It came back in time.
        ledger.bury(but: Set(0..<100), now: 300) { _ in false }
        ledger.bury(but: Set(1..<100), now: 500) { _ in false }
        ledger.bury(but: Set(1..<100), now: 900) { _ in false }
        #expect(ledger.rows[0].isGone == nil)
        ledger.bury(but: Set(1..<100), now: 1100) { _ in false }
        #expect(ledger.rows[0].isGone == true && ledger.held == nil)
        // A file that is there and cannot be read is not deleted.
        ledger.bury(but: Set(2..<100), now: 2000) { _ in true }
        ledger.bury(but: Set(2..<100), now: 9000) { _ in true }
        #expect(ledger.rows[1].isGone == nil)
        ledger.bury(but: Set(50..<100), now: 10000) { _ in false }
        ledger.bury(but: Set(50..<100), now: 11000) { _ in false }
        #expect(ledger.held?.count == 49 && ledger.rows[2].isGone == nil)
        ledger.confirm()
        #expect(ledger.held == nil && ledger.rows.filter { $0.isGone == true }.count == 50)
    }
}

struct PersonalServerTests {
    private func parse(_ text: String) -> String {
        switch PersonalServer.parse(Data(text.utf8)) {
        case .incomplete: "more"
        case .refused(let status): "\(status)"
        case .request(let request): "\(request.operation) \(request.bearer) \(String(decoding: request.body, as: UTF8.self))"
        }
    }

    @Test func onlyWhatADeviceSendsIsRead() {
        let token = String(repeating: "t", count: 43), key = "Authorization: Bearer \(token)\r\n"
        #expect(parse("POST /v1/library HTTP/1.1\r\nHost: a\r\n\(key)content-length: 2\r\n\r\n{}") == "library \(token) {}")
        #expect(parse("POST /v1/library HTTP/1.1\r\n\(key)Content-Length: 2\r\n\r\n{") == "more" && parse("POST /v1/lib") == "more")
        #expect(parse("GET /v1/library HTTP/1.1\r\n\r\n") == "404" && parse("POST /../x HTTP/1.1\r\n\r\n") == "404")
        #expect(parse("POST /v1/library HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}") == "401")
        #expect(parse("POST /v1/library HTTP/1.1\r\n\(key)\r\n") == "411" && parse("POST /v1/library HTTP/1.1\r\n\(key)Transfer-Encoding: chunked\r\nContent-Length: 2\r\n\r\n{}") == "411")
        #expect(parse("POST /v1/library HTTP/1.1\r\n\(key)Content-Length: 2\r\nContent-Length: 9\r\n\r\n{}") == "400")
        #expect(parse("POST /v1/library HTTP/1.1\r\n\(key)Content-Length: 99999999\r\n\r\n") == "413" && parse("POST /v1/library HTTP/1.1\r\n\(key)Content-Length: -1\r\n\r\n") == "411")
        #expect(parse("POST /v1/x HTTP/1.1\r\n" + String(repeating: "a", count: PersonalServer.longestHead)) == "431")
    }
}

/// A real Mac side and a real phone side that talk over the network of this computer.
@MainActor @Suite(.serialized) struct PersonalShareTests {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("SparkPersonal-" + UUID().uuidString)
    private let clock = Clock(), asked = Asked()
    private nonisolated static let offline: Subscriptions.Load = { _ in throw URLError(.notConnectedToInternet) }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var ahead: TimeInterval = 0
        func pass(_ seconds: TimeInterval) { lock.withLock { ahead += seconds } }
        var now: Date { lock.withLock { Date().addingTimeInterval(ahead) } }
    }

    private actor Asked {
        var operations = [String]()
        func add(_ name: String) { operations.append(name) }
        func take() -> [String] { defer { operations = [] }; return operations }
    }

    private final class Keeper: DeviceStore, @unchecked Sendable {
        private let lock = NSLock()
        private var device: SavedDevice?
        var isEmpty: Bool { load() == nil }
        func load() -> SavedDevice? { lock.withLock { device } }
        func save(_ device: SavedDevice) -> Bool { lock.withLock { self.device = device; return true } }
        func clear() -> Bool { lock.withLock { device = nil; return true } }
    }

    private var folder: URL { root.appendingPathComponent("Spark") }
    private var phone: URL { root.appendingPathComponent("Local") }
    private var store: PersonalStore { PersonalStore(folder: root.appendingPathComponent("Personal")) }

    private func put(_ name: String, _ text: String) throws {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<600 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func pair(_ share: PersonalShare, _ session: MobileSession) async throws {
        #expect(await wait { share.phase == .on })
        share.pair()
        let link = try #require(share.link, "这台 Mac 没有连着网络")
        // Over this computer itself, so that the test does not depend on a Wi-Fi.
        let near = try PairingLink(service: .personal, route: ServiceRoute(addresses: [try #require(URL(string: "https://127.0.0.1:\(share.openPort)"))], certificate: link.route.certificate), code: link.code)
        session.open(try near.text())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await wait { share.request != nil })
        let request = try #require(share.request)
        #expect(await wait { if case .waiting(let status) = session.pairing { status.digits == request.digits } else { false } })
        share.answer(request, allow: true)
        #expect(await wait { session.mac?.isPaired == true })
    }

    private func settle(_ sync: MacSync) async {
        _ = await wait { !sync.isWorking }
        await sync.run()
        _ = await wait { !sync.isWorking }
    }

    @Test func thePhoneFollowsTheMac() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", "---\ntitle: \"甲\"\ntags: [\"标签\"]\n---\n\n# 甲\n\n第一段有==重要==的话。\n\n![](attachments/图.png)\n")
        try put("剪藏/attachments/图.png", "图")
        try put("剪藏/乙.md", "# 乙\n\n乙的正文，说到电网。\n")
        try put("剪藏/丙.md", "# 丙\n\n丙的正文。\n")
        // Two came by cable, the third is new.
        try FileManager.default.moveItem(at: folder.appendingPathComponent("剪藏/丙.md"), to: root.appendingPathComponent("丙.md"))
        _ = try await PhoneExport.copy(folder, to: phone, load: Self.offline)
        try store.write(Data(contentsOf: root.appendingPathComponent("phone-ledger.json")), PersonalCatalog.brought)
        try FileManager.default.moveItem(at: root.appendingPathComponent("丙.md"), to: folder.appendingPathComponent("剪藏/丙.md"))
        #expect(phone.path.hasPrefix(root.path))

        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-share"))), location = try LibraryLocation(folder), clock = clock, asked = asked
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now })
        defer { share.turnOff() }
        share.turnOn(location)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: { request, certificate, patience in
            await asked.add(request.url?.lastPathComponent ?? "")
            return try await SparkTransport.send(request, certificate, patience)
        }, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac), library = try #require(session.library), local = try #require(session.local)
        await settle(sync)
        #expect(sync.problem == nil && sync.last != nil && share.tally.articles == 3)
        #expect(share.active.first?.label == "合成手机" && share.active.first?.synced != nil)
        // Only the new one was loaded.
        #expect(await asked.take().filter { $0 == "article" }.count == 1)
        func entry(_ title: String) async throws -> SparkMobile.LocalLibrary.Entry { try #require(try await library.all().first { $0.title == title }) }
        #expect(try await library.all().count == 3)

        // A text is changed, another article gets a mark and a star in this Spark.
        try put("剪藏/丙.md", "# 丙\n\n丙的新正文。\n")
        var journal = ReadingJournal(location, defaults: defaults)
        journal.setFlag("star", "local:剪藏/乙.md", value: true)
        try journal.save(.init(id: "m", block: 0, start: 7, quote: "电网", comment: "想一想", total: 10, before: "说到", after: "。"), path: "剪藏/乙.md")
        clock.pass(60)
        await settle(sync)
        #expect(try await library.whole(entry("丙").id)?.body.contains("丙的新正文。") == true)
        let other = try await entry("乙").id, record = local.store.record(.init(kind: .doc, id: other))
        #expect(record.starred?.value == true && record.highlights.map(\.quote) == ["电网"] && record.highlights.first?.note == "想一想")

        // Deleted on the Mac: after ten minutes it is in the trash of the phone.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("剪藏/丙.md"))
        clock.pass(60)
        await settle(sync)
        #expect(try await entry("丙").archived == false)
        clock.pass(700)
        await settle(sync)
        #expect(try await entry("丙").archived)

        // Removed on the Mac: the phone keeps what it has.
        share.remove(try #require(share.active.first))
        await settle(sync)
        #expect(!sync.isPaired)
        #expect(try await library.all().count == 3)
    }

    @Test func twoCopiesOfSparkDoNotShareAPort() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try PersonalIdentity.load(store)
        let (states, tell) = AsyncStream.makeStream(of: PersonalServer.State.self), (others, tellOther) = AsyncStream.makeStream(of: PersonalServer.State.self)
        let first = try PersonalServer(identity, port: 0, tell: { tell.yield($0) }, answer: { _ in .refusal(404, "") })
        defer { first.stop() }
        var heard = states.makeAsyncIterator(), heardOther = others.makeAsyncIterator()
        guard case .ready(let port)? = await heard.next() else { Issue.record("没有开启"); return }
        let second = try PersonalServer(identity, port: port, tell: { tellOther.yield($0) }, answer: { _ in .refusal(404, "") })
        defer { second.stop() }
        let said = await heardOther.next()
        #expect(said == .failed(isTaken: true))
    }

    @Test func devicesThatCannotBeReadAreNotForgotten() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("甲.md", "# 甲\n\n正文。\n")
        let broken = Data("不是名单".utf8)
        try store.write(broken, "devices.json")
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: nil, port: 0, load: Self.offline)
        share.turnOn(try LibraryLocation(folder))
        guard case .failed = share.phase else { Issue.record("不该开启"); return }
        share.turnOff()
        #expect(try Data(contentsOf: store.folder.appendingPathComponent("devices.json")) == broken)
    }

    /// Only when asked for: how long a library of the usual size takes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_PERSONAL_SCALE"] != nil)) func aLargeLibraryIsLookedThrough() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let words = String(repeating: "这是一段合成的正文，用来量时间。==重点==在这里。\n\n", count: 120)
        for index in 0..<3400 { try put("剪藏/\(index).md", "---\ntitle: \"第\(index)篇\"\n---\n\n# 第\(index)篇\n\n" + words) }
        let catalog = PersonalCatalog(try LibraryLocation(folder), store: store, caches: root.appendingPathComponent("Caches"), load: Self.offline) { PersonalNotes.all($0, in: ReadingJournal(try! LibraryLocation(self.folder), defaults: nil)) }
        for name in ["第一次", "没有变化"] {
            let begun = ContinuousClock.now
            try await catalog.refresh(always: true)
            print("SCALE", name, ContinuousClock.now - begun)
        }
        #expect(await catalog.tally.articles == 3400)
    }

    @Test func theCertificateStaysTheSameAndTheFolderIsClosed() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try PersonalIdentity.load(store).fingerprint
        #expect(try PersonalIdentity.load(store).fingerprint == first)
        let file = try FileManager.default.attributesOfItem(atPath: store.folder.appendingPathComponent("identity.p12").path)
        let folder = try FileManager.default.attributesOfItem(atPath: store.folder.path)
        #expect(file[.posixPermissions] as? Int == 0o600 && folder[.posixPermissions] as? Int == 0o700)
    }
}
