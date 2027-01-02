import AppKit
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

    @Test func aMigratedLibraryKeepsTheNamesOnThePhone() {
        var ledger = PersonalLedger()
        _ = ledger.match([source("甲.md", "1"), source("乙一.md", "2"), source("乙二.md", "3"), source("丙.md", "4")])
        let ids = ledger.rows.map(\.id)
        var moved = ledger.moved(["甲.md": "N1", "乙一.md": "N2", "乙二.md": "N2"], primary: ["N1": "甲.md", "N2": "乙二.md"])
        // Two that became one: the other copy goes away. What has no article stays as it is.
        #expect(moved.rows.map(\.isGone) == [nil, true, nil, nil])
        let found = moved.match([source("新/甲.md", "10", number: "N1"), source("新/乙.md", "20", number: "N2")])
        #expect(moved.rows.map(\.id) == ids && Set(found.values) == [0, 2])
        moved.bury(but: Set(found.values), now: 0) { _ in false }
        moved.bury(but: Set(found.values), now: 10_000) { _ in false }
        #expect(moved.rows.map(\.isGone) == [nil, true, nil, nil] && moved.held == nil)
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

struct PersonalTrashTests {
    @Test func manyAtOnceAreAskedAbout() {
        var ledger = PersonalLedger()
        for count in 0..<PersonalLedger.most {
            let may = ledger.mayTrash(of: 100 - count, now: 1000)
            #expect(may)
        }
        let over = ledger.mayTrash(of: 80, now: 1001)
        #expect(!over && ledger.asked == 1)
        let later = ledger.mayTrash(of: 80, now: 1000 + 3601)
        #expect(later)
        // A large library may lose twenty without a question.
        var large = PersonalLedger()
        for _ in 0..<30 {
            let may = large.mayTrash(of: 3000, now: 1000)
            #expect(may)
        }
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
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("SparkPersonal-" + UUID().uuidString)
    private let clock = Clock(), asked = Asked()
    nonisolated static let offline: Subscriptions.Load = { _ in throw URLError(.notConnectedToInternet) }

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

    final class Keeper: DeviceStore, @unchecked Sendable {
        private let lock = NSLock()
        private var device: SavedDevice?
        var isEmpty: Bool { load() == nil }
        func load() -> SavedDevice? { lock.withLock { device } }
        func save(_ device: SavedDevice) -> Bool { lock.withLock { self.device = device; return true } }
        func clear() -> Bool { lock.withLock { device = nil; return true } }
    }

    var folder: URL { root.appendingPathComponent("Spark") }
    private var phone: URL { root.appendingPathComponent("Local") }
    var store: PersonalStore { PersonalStore(folder: root.appendingPathComponent("Personal")) }

    func put(_ name: String, _ text: String) throws {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<600 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    func pair(_ share: PersonalShare, _ session: MobileSession) async throws {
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

    func settle(_ sync: MacSync) async {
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
        // The Mac knows that the phone has everything when the phone asks again with the stamp of the whole list.
        // The first round may have been the one above, so this takes one more.
        await settle(sync)
        #expect(share.active.first?.label == "合成手机" && share.active.first?.synced != nil)
        // The new one was loaded. The two that came by cable were asked for once as well: equal digests say nothing
        // about the summary, so the phone compares with the article itself. The second round asked for none again.
        #expect(await asked.take().filter { $0 == "article" }.count == 3)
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
        let shelf = Workspace(local: try await SparkMac.LocalLibrary.load(SparkMac.LocalLibrary.scan(location)), defaults: nil)
        try shelf.trash(#require(shelf.articles.first { $0.title == "丙" })) { [root] in try FileManager.default.moveItem(at: $0, to: root.appendingPathComponent("trashed.md")) }
        clock.pass(60)
        await settle(sync)
        #expect(try await entry("丙").archived == false)
        clock.pass(700)
        await settle(sync)
        #expect(try await entry("丙").archived)
        // Nothing brings it back.
        clock.pass(60)
        await settle(sync)
        #expect(try await entry("丙").archived && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("剪藏/丙.md").path))

        // Removed on the Mac: the phone keeps what it has.
        share.remove(try #require(share.active.first))
        await settle(sync)
        #expect(!sync.isPaired)
        #expect(try await library.all().count == 3)
    }

    /// The address for other networks is told only while the person allows it, and is kept while Tailscale is off.
    @Test func theAddressForOtherNetworksIsAskedFor() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", "# 甲\n\n甲的正文。\n")
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-far"))), location = try LibraryLocation(folder), clock = clock
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now },
                                  findFar: { "100.101.102.103" })
        defer { share.turnOff() }
        share.turnOn(location)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: SparkTransport.send, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac)
        await settle(sync)
        #expect(!share.allowsFar && !sync.hasFar)
        share.allowFar(true)
        await settle(sync)
        #expect(share.farHost == "100.101.102.103" && sync.hasFar && !sync.lastByFar)
        let later = PersonalShare(store: store, caches: root.appendingPathComponent("Caches2"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now }, findFar: { nil })
        later.restore()
        #expect(later.allowsFar && later.farHost == nil)
        share.allowFar(false)
        await settle(sync)
        #expect(!sync.hasFar)
    }

    /// The app was deleted on the phone and another one, with nothing in it, takes its place. The old pairing is still there.
    @Test func anEmptyAppTakesNothingFromTheMac() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for number in 1...30 {
            try put("剪藏/第\(number)篇.md", "---\ntitle: \"第\(number)篇\"\ntags: [\"标签\", \"两 词\"]\nstarred: true\n---\n\n# 第\(number)篇\n\n第一段有==重要==[^note-1]的话。\n\n第\(number)段说到电网。\n\n## 读后感\n\n读完了。\n\n[^note-1]: 批注\n")
        }
        // A cable filled the old app, so the record of the Mac tells of a phone that has everything.
        let old = root.appendingPathComponent("Local")
        _ = try await PhoneExport.copy(folder, to: old, load: Self.offline)
        try store.write(Data(contentsOf: root.appendingPathComponent("phone-ledger.json")), PersonalCatalog.brought)
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-empty"))), location = try LibraryLocation(folder), clock = clock, bin = root.appendingPathComponent("Bin")
        var journal = ReadingJournal(location, defaults: defaults)
        journal.setFlag("later", "local:剪藏/第1篇.md", value: true)
        try journal.save(.init(id: "m", block: 0, start: 4, quote: "电网", comment: "想一想", total: 10, before: "说到", after: "。"), path: "剪藏/第1篇.md")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now }, discard: {
            try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent))
        })
        defer { share.turnOff() }
        share.turnOn(location)
        func app(_ place: URL) -> MobileSession {
            let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(place), mac: Keeper(), send: SparkTransport.send, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
            session.openLibrary()
            return session
        }
        func files() throws -> [String: Data] {
            try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }.reduce(into: [:]) { $0[$1] = try Data(contentsOf: folder.appendingPathComponent($1)) }
        }
        let first = app(old)
        try await pair(share, first)
        await settle(try #require(first.mac))
        let before = try files()
        #expect(before.count == 30)
        first.mac?.rest()
        try FileManager.default.removeItem(at: old)

        let second = app(root.appendingPathComponent("New/Local"))
        #expect(second.mac?.isPaired == false)
        try await pair(share, second)
        let sync = try #require(second.mac), library = try #require(second.library)
        for _ in 0..<3 {
            clock.pass(700)
            await settle(sync)
        }
        #expect(share.active.count == 2)
        #expect(try files() == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path).isEmpty)
        #expect(share.tally.articles == 30 && share.tally.asked == 0 && share.tally.held == 0)
        let after = ReadingJournal(location, defaults: defaults)
        #expect(after.flag("later", "local:剪藏/第1篇.md") == true && after.marks("剪藏/第1篇.md").map(\.quote) == ["电网"])
        let all = try await library.all()
        #expect(all.count == 30 && all.allSatisfy { !$0.archived } && sync.unsent.isEmpty && sync.held.isEmpty && sync.problem == nil)
        let one = try #require(all.first { $0.title == "第1篇" }), record = try #require(second.local).store.record(.init(kind: .doc, id: one.id))
        #expect(Set(record.highlights.compactMap(\.quote)) == ["重要", "电网"] && Set(record.tags) == ["标签", "两 词"] && record.reflection == "读完了。" && record.later?.value == true)
        // What is thrown away in the new app goes, and only that.
        try await library.setArchived(one.id, true)
        clock.pass(60)
        await settle(sync)
        #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path) == ["第1篇.md"])
        #expect(try files().count == 29)
    }

    /// An open window holds its own copy of the reading state, taken before the phone wrote.
    @Test func anOpenWindowSeesWhatThePhoneWrote() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("甲.md", "# 甲\n\n正文。\n")
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-reread"))), location = try LibraryLocation(folder)
        var window = ReadingJournal(location, defaults: defaults), phone = ReadingJournal(location, defaults: defaults)
        phone.setFlag("star", "local:甲.md", value: true)
        try phone.save(.init(id: "m", block: ReadingJournal.anywhere, start: 0, quote: "正文", comment: "想一想", total: 1, before: "", after: ""), path: "甲.md")
        window.reread()
        #expect(window.flag("star", "local:甲.md") == true && window.annotated("甲.md"))
    }

    @Test func whatIsDoneOnThePhoneComesBack() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = "---\ntitle: \"甲\"\ntags: [\"旧\"]\n---\n\n# 甲\n\n- 来源：示例\n\n第一段有==重要==的话。\n\n第二段说到电网。\n"
        try put("剪藏/甲.md", first)
        try put("剪藏/乙.md", "# 乙\n\n乙的正文。\n")
        try put("剪藏/丙.md", "# 丙\n\n丙的正文。\n")
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-back"))), location = try LibraryLocation(folder), clock = clock, root = root
        // Never into the trash of whoever runs the tests.
        let bin = root.appendingPathComponent("Bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now }, discard: {
            try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent))
        })
        defer { share.turnOff() }
        share.turnOn(location)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: SparkTransport.send, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac), library = try #require(session.library), store = try #require(session.local).store
        await settle(sync)
        func file(_ name: String) throws -> String { try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        func entry(_ title: String) async throws -> SparkMobile.LocalLibrary.Entry { try #require(try await library.all().first { $0.title == title }) }
        func next() async { clock.pass(60); await settle(sync) }
        // Meeting changes no file.
        #expect(try file("剪藏/甲.md") == first && file("剪藏/乙.md") == "# 乙\n\n乙的正文。\n")

        // The subscriptions, over the real connection.
        let jobs = LibraryJobs(location, defaults: defaults), own = try #require(session.subscriptions)
        jobs.subscriptions = [Subscription(title: "合成来源", kind: "信息", url: URL(string: "https://a.example/feed")!)]
        own.isAutomatic = false
        await next()
        #expect(own.feeds.isEmpty)
        sync.setSyncsFeeds(true)
        await next()
        #expect(own.feeds.map(\.title) == ["合成来源"] && sync.feedState.shared == 1 && sync.feedState.problem == nil)
        // Programmes skip short videos by themselves, and what a person said goes both ways. The default goes nowhere.
        jobs.subscriptions[0].kind = "播客"
        let shared = try #require(own.feeds.first)
        await own.change(shared.id, title: shared.title, kind: "播客", group: shared.group, skipsShorts: shared.leavesShorts)
        await next()
        #expect(own.feeds.first?.leavesShorts == true && jobs.subscriptions.first?.skipShorts == nil)
        await own.change(shared.id, title: shared.title, kind: "播客", group: shared.group, skipsShorts: false)
        await next()
        #expect(jobs.subscriptions.first?.skipShorts == false && own.feeds.first?.leavesShorts == false)
        jobs.subscriptions[0].skipShorts = true
        await next()
        #expect(own.feeds.first?.leavesShorts == true)
        jobs.subscriptions[0].skipShorts = false
        await next()
        await next()
        #expect(own.feeds.first?.leavesShorts == false && jobs.subscriptions.first?.skipShorts == false)
        await own.change(shared.id, title: shared.title, kind: "播客", group: shared.group, skipsShorts: true)
        await next()
        #expect(jobs.subscriptions.first?.skipShorts == true && own.feeds.first?.leavesShorts == true)

        own.remove(try #require(own.feeds.first).id)
        await next()
        #expect(jobs.subscriptions.isEmpty && own.feeds.isEmpty)

        // A text: only its line changes, and the mark stays.
        let id = try await entry("甲").id, key = ShelfItem.Key(kind: .doc, id: id)
        _ = try await library.rewrite(id, "第二段说到电网。", to: "第二段说到新的电网。")
        await next()
        #expect(try file("剪藏/甲.md") == first.replacing("说到电网", with: "说到新的电网"))

        // Tags, thoughts, a star, the note of an old mark and a new mark.
        let body = try #require(try await library.whole(id)?.body), text = MarkedText(body, title: "甲")
        let new = try #require(text.highlight(.init(key: "", quote: "电网", nth: 0, count: 1, note: "想一想"), at: Date()))
        store.change(key) {
            $0.highlights[0].note = "旧划线的批注"
            $0.highlights.append(new)
            $0.reflection = "读完了。"
            $0.setTags(["新"])
            $0.starred = LocalFlag(value: true, was: false)
        }
        await next()
        let written = try file("剪藏/甲.md")
        #expect(written.contains("tags: [\"新\"]") && written.contains("==重要==[^note-1]") && written.contains("[^note-1]: 旧划线的批注") && written.contains("## 读后感\n\n读完了。"))
        let journal = ReadingJournal(location, defaults: defaults)
        #expect(journal.flag("star", "local:剪藏/甲.md") == true)
        let mark = try #require(journal.marks("剪藏/甲.md").first)
        #expect(mark.quote == "电网" && mark.comment == "想一想" && mark.block == ReadingJournal.anywhere && mark.before.hasSuffix("新的"))
        // It comes back as the same thing, and nothing goes round in circles.
        await next()
        await next()
        #expect(try file("剪藏/甲.md") == written && store.record(key).highlights.count == 2 && store.record(key).reflection == "读完了。" && store.record(key).tags == ["新"])
        #expect(sync.unsent.isEmpty && sync.problem == nil)

        // Something new on the phone, with a file.
        let made = SparkMobile.LocalLibrary.Entry(id: UUID().uuidString.lowercased(), title: "手机上写的", rev: 1, created: 1_790_000_000, updated: 1_790_000_000, category: "随手记",
                                                  files: [.init(name: "图.png", digest: SparkTransport.fingerprint(Data("图".utf8)), size: 3)])
        try await library.create(made, body: "一条合成的笔记。\n\n![](attachments/图.png)", files: [Data("图".utf8)])
        await next()
        await next()
        let notes = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.contains("随手记") && $0.hasSuffix(".md") }
        #expect(notes.count == 1)
        #expect(try file(#require(notes.first)).contains("一条合成的笔记。"))
        let count = try await library.all().count, back = try await library.entry(made.id)
        #expect(count == 4 && back?.origin == "mac")
        let picture = try await library.data(of: back?.files.first?.name ?? "", in: made.id)
        #expect(picture == Data("图".utf8))

        // What a phone takes in as a file is embedded by its name alone. It must not get lost on the way around.
        let photo = SparkMobile.LocalLibrary.Entry(id: UUID().uuidString.lowercased(), title: "手机上的照片", rev: 1, created: 1_790_000_000, updated: 1_790_000_000, category: "随手记",
                                                   files: [.init(name: "照片.png", digest: SparkTransport.fingerprint(Data("照".utf8)), size: 3)])
        try await library.create(photo, body: "![[照片.png]]", files: [Data("照".utf8)])
        await next()
        await next()
        let came = try #require(try await library.entry(photo.id))
        #expect(came.origin == "mac" && came.files.count == 1)
        #expect(try await library.data(of: came.files.first?.name ?? "", in: photo.id) == Data("照".utf8))

        // What is known about a clip stays the same on its way around.
        var clip = SparkMobile.LocalLibrary.Entry(id: UUID().uuidString.lowercased(), title: "他说\"好\"的那篇", rev: 1, created: 1_790_000_000, updated: 1_790_000_000, category: "剪藏")
        (clip.source, clip.author, clip.published, clip.summary) = ("示例网站", "合成作者", 1_789_990_000, String(repeating: "一句话说完的摘要，", count: 17))
        (clip.link, clip.writer) = ("https://example.com/clip", "合成模型")
        let words = "发表于：2026-09-21 · 作者：合成作者\n\n原网页：https://example.com/clip\n\n## 摘要\n\n一句话说完的摘要。\n\n## 原文\n\n合成的原文。"
        try await library.create(clip, body: words, files: [])
        await next()
        await next()
        let round = try #require(try await library.entry(clip.id))
        #expect(round.origin == "mac" && round.title == clip.title && round.author == clip.author && round.published == clip.published && round.summary == clip.summary && round.link == clip.link && round.writer == clip.writer)
        let whole = try await library.whole(clip.id)?.body ?? ""
        #expect(whole.contains("合成的原文。") && whole.ranges(of: "作者：合成作者").count == 1 && whole.ranges(of: "原网页：").count == 1 && whole.ranges(of: "发表于：").count == 1)
        try await library.setArchived(clip.id, true)
        await next()
        try FileManager.default.removeItem(at: bin)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)

        // Changed on both sides: both texts stay.
        let other = try await entry("乙").id
        _ = try await library.rewrite(other, "乙的正文", to: "手机上的乙")
        try put("剪藏/乙.md", "# 乙\n\nMac 上的乙。\n")
        await next()
        await next()
        #expect(try await library.whole(other)?.body == "Mac 上的乙。" && file("剪藏/乙.md").contains("Mac 上的乙。"))
        #expect(try await library.whole(entry("乙（手机上的改动）").id)?.body == "手机上的乙。")

        // Into the trash, and nothing else with it.
        try await library.setArchived(entry("丙").id, true)
        await next()
        #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path) == ["丙.md"])
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("剪藏/丙.md").path))
    }

    @Test func aPictureTakenOutOnThePhoneLeavesTheMacToo() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", "---\ntitle: \"甲\"\n---\n\n# 甲\n\n第一段有==重要==的话。\n\n![](<attachments/ad.png>)\n\n![](<attachments/chart.png>)\n\n第二段。\n")
        try put("剪藏/attachments/ad.png", "广告")
        try put("剪藏/attachments/chart.png", "图表")
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-picture"))), location = try LibraryLocation(folder), clock = clock, root = root
        let bin = root.appendingPathComponent("Bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now }, discard: {
            try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent))
        })
        defer { share.turnOff() }
        share.turnOn(location)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: SparkTransport.send, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac), library = try #require(session.library)
        await settle(sync)
        func next() async { clock.pass(60); await settle(sync) }
        let id = try #require(try await library.all().first { $0.title == "甲" }).id
        let body = try #require(try await library.whole(id)?.body)
        let name = try #require(PictureRemoval.references(in: body).first).target
        _ = try #require(try await library.removePicture(id, name, holding: .zero))
        await next()
        await next()
        let written = try String(contentsOf: folder.appendingPathComponent("剪藏/甲.md"), encoding: .utf8)
        #expect(!written.contains("ad.png") && written.contains("chart.png") && written.contains("==重要=="))
        #expect(try FileManager.default.contentsOfDirectory(atPath: bin.path) == ["ad.png"])
        // No second copy, and the picture does not come back.
        #expect(try await library.all().filter { !$0.archived }.count == 1)
        #expect(try await library.entry(id)?.files.count == 1)
    }

    private nonisolated static func drawn(_ side: Int) -> Data {
        let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return map.representation(using: .png, properties: [:])!
    }

    /// The phone has fewer pictures than the file names, because a mark that counts visitors does not go there.
    @Test func aWebPictureTakenOutOnThePhoneIsFoundOnTheMac() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", "---\ntitle: \"甲\"\n---\n\n# 甲\n\n第一段。\n\n![](https://example.com/dot.png)\n\n![](https://example.com/ad.png)\n\n![](https://example.com/chart.png)\n\n第二段。\n")
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-web-picture"))), location = try LibraryLocation(folder), clock = clock
        let sizes = ["/dot.png": 1, "/ad.png": 60, "/chart.png": 90]
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0,
                                  load: { .init(Self.drawn(sizes[$0.url!.path] ?? 1), $0.url!) }, now: { clock.now })
        defer { share.turnOff() }
        share.turnOn(location)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: SparkTransport.send, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac), library = try #require(session.library)
        await settle(sync)
        func next() async { clock.pass(60); await settle(sync) }
        let id = try #require(try await library.all().first { $0.title == "甲" }).id
        let body = try #require(try await library.whole(id)?.body)
        let shown = PictureRemoval.references(in: body)
        #expect(shown.count == 2)
        let ad = try #require(shown.first).target
        _ = try #require(try await library.removePicture(id, ad, holding: .zero))
        await next()
        await next()
        let written = try String(contentsOf: folder.appendingPathComponent("剪藏/甲.md"), encoding: .utf8)
        #expect(!written.contains("ad.png") && written.contains("chart.png") && written.contains("dot.png"))
        #expect(try await library.all().filter { !$0.archived }.count == 1)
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

    private func writeScaleLibrary() throws {
        let words = String(repeating: "这是一段合成的正文，用来量时间。==重点==在这里。\n\n", count: 120)
        for index in 0..<3400 { try put("剪藏/\(index).md", "---\ntitle: \"第\(index)篇\"\n---\n\n# 第\(index)篇\n\n" + words) }
    }

    // Measure the work on the opening path separately from the optional phone service.
    // Use the same corpus, with no previously saved library and no real user preferences.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_OPEN_SCALE"] != nil))
    func largeLibraryOpeningStages() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try writeScaleLibrary()
        let location = try LibraryLocation(folder)
        let start = ContinuousClock.now
        let preview = try await LocalLibrary.scan(location)
        let scanned = ContinuousClock.now
        let library = try await LocalLibrary.load(preview, indexing: false)
        let ready = ContinuousClock.now
        #expect(library.articles.count == 3400)
        #expect(library.index == nil)
        let articles = library.articles
        let index = try await Task.detached(priority: .utility) { try TextIndex(articles) }.value
        let indexed = ContinuousClock.now
        #expect(index.reused == 0)
        print("OPEN scan", scanned - start, "load", ready - scanned, "search", indexed - ready)
    }

    // This partial preview is for flat synthetic clips only. Never publish it to sync.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_OPEN_SCALE"] != nil))
    func largeLibraryFirstPage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try writeScaleLibrary()
        let location = try LibraryLocation(folder)
        let start = ContinuousClock.now
        let preview = try await LocalLibrary.scan(location)
        let scanned = ContinuousClock.now
        var page = preview
        page.files = Array(preview.files.prefix(40))
        let first = try await LocalLibrary.load(page, indexing: false)
        let readable = ContinuousClock.now
        #expect(first.articles.count == 40)
        let all = try await LocalLibrary.load(preview, replacing: first, indexing: false)
        let ready = ContinuousClock.now
        #expect(all.reused == 40)
        #expect(all.articles.count == 3400)
        print("PAGE scan", scanned - start, "first", readable - scanned, "rest", ready - readable)
    }

    /// Only when asked for: how long a library of the usual size takes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_PERSONAL_SCALE"] != nil)) func aLargeLibraryIsLookedThrough() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try writeScaleLibrary()
        let catalog = PersonalCatalog(try LibraryLocation(folder), store: store, caches: root.appendingPathComponent("Caches"), load: Self.offline) { PersonalNotes.all($0, in: ReadingJournal(try! LibraryLocation(self.folder), defaults: nil)) }
        for name in ["第一次", "没有变化"] {
            let begun = ContinuousClock.now
            try await catalog.refresh(always: true)
            print("SCALE", name, ContinuousClock.now - begun)
        }
        #expect(await catalog.tally.articles == 3400)
    }

    @Test func aRequestThatCameTwiceMakesOneFile() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", "# 甲\n\n甲的正文。\n")
        let catalog = PersonalCatalog(try LibraryLocation(folder), store: store, caches: root.appendingPathComponent("Caches"), load: Self.offline) { PersonalNotes.all($0, in: ReadingJournal(try! LibraryLocation(self.folder), defaults: nil)) }
        try await catalog.refresh(always: true)
        let id = UUID().uuidString.lowercased(), old = await catalog.ledger
        var change = MacShare.Change(id: id, request: UUID().uuidString, base: "")
        (change.title, change.body, change.category) = ("手机上写的", "一条合成的笔记。", "随手记")
        #expect(try await catalog.take(change).outcome == .written)
        // The Mac ended after the file was there and before anything was written down.
        await catalog.forget(old)
        #expect(try await catalog.take(change).outcome == .written)
        #expect(try await catalog.take(change).outcome == .written)
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }
        #expect(files.count == 2)
        try await catalog.refresh(always: true)
        let rows = await catalog.ledger?.rows ?? []
        #expect(rows.count == 2 && rows.contains { $0.id == id && $0.sparkID == change.request.lowercased() })
        // A name that would lead out of the folder is not taken.
        change = MacShare.Change(id: "../" + id, request: UUID().uuidString, base: "")
        await #expect(throws: PersonalCatalog.Problem.self) { try await catalog.take(change) }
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

private extension PersonalCatalog {
    func forget(_ old: PersonalLedger?) { (ledger, checked) = (old, nil) }
}

extension PersonalShareTests {
    @Test func aBatchGoesFromThePhoneToTheMacAndOnlyOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", "# 甲\n\n甲的正文。\n")
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-batch"))), location = try LibraryLocation(folder), clock = clock, asked = asked
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now })
        defer { share.turnOff() }
        let done = Done()
        share.performsBatch = { item, _, _ in
            done.ids.append(item.id)
            return .done
        }
        share.turnOn(location)
        let mac = Reach()
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: { request, certificate, patience in
            let operation = request.url?.lastPathComponent ?? ""
            await asked.add(operation)
            if mac.isOld, operation.hasPrefix("task_") {
                return (Data(#"{"error":"unknown_operation"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            let answer = try await SparkTransport.send(request, certificate, patience)
            // The Mac took it, and the phone never hears.
            if mac.losesAnswer, operation == "task_submit" { mac.losesAnswer = false; throw ReadingProblem.lost }
            return answer
        }, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac)
        await settle(sync)
        let items = (0..<11).map { BatchTask.Item(link: "https://example.com/\($0)", title: "合成 \($0)", kind: "信息", source: "合成来源") }
        let seen = try #require(await sync.batchConditions())
        #expect(seen.isCurrent && !seen.conditions.library.isEmpty)

        mac.isOld = true
        try sync.handToMac(items, .collect, seeing: seen.conditions)
        await settle(sync)
        #expect(sync.batches.outbox.entries.map(\.state) == [.queued] && sync.batches.problem?.contains("版本较旧") == true && done.ids.isEmpty)

        (mac.isOld, mac.losesAnswer) = (false, true)
        await settle(sync)
        await settle(sync)
        await settle(sync)
        let entry = try #require(sync.batches.outbox.entries.first)
        #expect(entry.state == .done && entry.done == 11 && sync.batches.problem == nil)
        #expect(done.ids == items.map(\.id))
        #expect(share.batches?.ledger.tasks.count == 1)
    }

    /// Stopped from the phone, and left behind by a new pairing: either way the Mac goes no further.
    @Test func aStoppedOrForsakenBatchGoesNoFurtherOnTheMac() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", "# 甲\n\n甲的正文。\n")
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-stop"))), location = try LibraryLocation(folder), clock = clock
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now })
        defer { share.turnOff() }
        let done = Done()
        // The first item takes until it is stopped.
        share.performsBatch = { item, _, _ in
            done.ids.append(item.id)
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            return .done
        }
        share.turnOn(location)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: SparkTransport.send, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac)
        await settle(sync)
        let seen = try #require(await sync.batchConditions())
        func hand(_ name: String) async throws -> String {
            try sync.handToMac((0..<3).map { .init(link: "https://example.com/\(name)\($0)", title: "合成", kind: "信息", source: "合成来源") }, .collect, seeing: seen.conditions)
            await settle(sync)
            return try #require(sync.batches.outbox.entries.last?.id)
        }
        let first = try await hand("a")
        try sync.removeBatch(first)
        await settle(sync)
        #expect(sync.batches.outbox.entries.isEmpty && share.batches?.ledger.tasks.map(\.isCancelled) == [true])
        let calls = done.ids.count
        _ = try await hand("b")
        // Paired again with the same Mac.
        try await pair(share, session)
        let again = try #require(session.mac)
        // The new pairing takes a moment to arrive.
        for _ in 0..<50 where again.batches.outbox.entries.first?.state != .held {
            try await Task.sleep(for: .milliseconds(100))
            await settle(again)
        }
        await share.batches?.settled()
        #expect(share.batches?.ledger.tasks.allSatisfy(\.isCancelled) == true)
        #expect(done.ids.count <= calls + 1)
        #expect(again.batches.outbox.entries.map(\.state) == [.held])
    }

    @MainActor final class Done { var ids = [String]() }
    final class Reach: @unchecked Sendable { var isOld = false, losesAnswer = false }
}

extension PersonalShareTests {
    /// An article that a subscription brought to the phone is not sent to the Mac. What the Mac fetches for a batch comes back.
    @Test func whatTheMacFetchesDoesNotDoubleAnArticleOfThePhone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", "# 甲\n\n甲的正文。\n")
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-double"))), location = try LibraryLocation(folder), clock = clock, shared = folder
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline, now: { clock.now })
        defer { share.turnOff() }
        share.performsBatch = { item, _, _ in
            let text = "---\nspark_id: \(UUID().uuidString.lowercased())\ntitle: \"合成一期\"\nkind: \"信息\"\nsource: \"合成来源\"\nurl: \"\(item.link)\"\n---\n\n# 合成一期\n\nMac 读到的全文。\n"
            try? text.write(to: shared.appendingPathComponent("剪藏/一期.md"), atomically: true, encoding: .utf8)
            return .done
        }
        share.turnOn(location)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: SparkTransport.send, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac), library = try #require(session.library)
        let feed = Feed(title: "合成来源", kind: "信息", address: "https://example.com/feed", start: 0)
        let brought = try #require(try await library.take(FeedItem(title: "合成一期", link: "https://example.com/one", text: "开头。"), of: feed, at: .now))
        await settle(sync)
        let seen = try #require(await sync.batchConditions())
        try sync.handToMac([.init(link: "https://example.com/one", title: "合成一期", kind: "信息", source: "合成来源")], .collect, seeing: seen.conditions, of: [brought])
        for _ in 0..<3 {
            clock.pass(60)
            await settle(sync)
        }
        let same = try await library.all().filter { $0.title == "合成一期" && !$0.archived }
        #expect(same.count == 1 && same.first?.id != brought)
        #expect(try await library.entry(brought)?.archived == true)
    }
}
