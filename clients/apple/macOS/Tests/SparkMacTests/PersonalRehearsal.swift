import CryptoKit
import Foundation
import SparkCore
@testable import SparkMobile
import Testing
@testable import SparkMac

/// Runs the first sync between copies of a real library and a real phone, and writes down what it changed.
/// Only for the person whose library it is, before the real one. Everything it writes lies in the folder of the copies.
///
/// `SPARK_REHEARSAL` names a folder with `Mac` (a copy of the library), `Local` (a copy of the phone's library),
/// `phone-ledger.json`, `preferences.plist` and, if there is one, `bindings.json`. `SPARK_REHEARSAL_SOURCE` names the library itself, which is only looked at for its number.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SPARK_REHEARSAL"] != nil)) struct PersonalRehearsal {
    private final class Keeper: DeviceStore, @unchecked Sendable {
        private let lock = NSLock()
        private var device: SavedDevice?
        var isEmpty: Bool { load() == nil }
        func load() -> SavedDevice? { lock.withLock { device } }
        func save(_ device: SavedDevice) -> Bool { lock.withLock { self.device = device; return true } }
        func clear() -> Bool { lock.withLock { device = nil; return true } }
    }

    private struct OnPhone: Equatable {
        var title: String, text: String, isArchived: Bool, marks: [String], notes: [String], reflection: String, tags: Set<String>, starred: Bool, later: Bool
    }

    private struct OnMac: Equatable {
        var files = [String: String]()
        var marks = [String: Int]()
        var starred = Set<String>(), later = Set<String>()
    }

    private struct Report: Encodable {
        var seconds = 0
        var problem: String?
        var counts = [String: Int]()
        /// For the person alone.
        var titles = [String: [String]]()
        mutating func add(_ what: String, _ titles: [String]) { if !titles.isEmpty { (counts[what], self.titles[what]) = (titles.count, titles.sorted()) } }
    }

    private func wait(_ seconds: Int, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<(seconds * 5) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return condition()
    }

    private func phone(_ library: SparkMobile.LocalLibrary, _ store: ReadingStore) async throws -> [String: OnPhone] {
        var result = [String: OnPhone]()
        for entry in try await library.all() {
            let record = store.record(.init(kind: .doc, id: entry.id)), digests = try? await library.digests(entry.id)
            result[entry.id] = .init(title: entry.title, text: digests.map { $0.content + $0.files } ?? "?", isArchived: entry.archived, marks: record.highlights.map { $0.quote ?? "" }.sorted(),
                                     notes: record.highlights.map(\.note).filter { !$0.isEmpty }.sorted(), reflection: record.reflection, tags: Set(record.tags), starred: record.starred?.value ?? false, later: record.later?.value ?? false)
        }
        return result
    }

    private func mac(_ folder: URL, _ defaults: UserDefaults) async throws -> OnMac {
        let location = try LibraryLocation(folder), library = try await SparkMac.LocalLibrary.load(LocalLibrary.scan(location), replacing: nil, indexing: false, zeros: true)
        let journal = ReadingJournal(location, defaults: defaults)
        var result = OnMac()
        for name in try FileManager.default.subpathsOfDirectory(atPath: folder.path) where name.hasSuffix(".md") && !name.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            result.files[name] = try SparkTransport.fingerprint(Data(contentsOf: folder.appendingPathComponent(name)))
        }
        for article in library.articles {
            for document in article.documents { let count = journal.marks(document.path).count; if count > 0 { result.marks[document.path] = count } }
            guard let id = journal.identity(of: article) else { continue }
            if journal.flag("star", id) == true { result.starred.insert(article.title) }
            if journal.flag("later", id) == true { result.later.insert(article.title) }
        }
        return result
    }

    @Test func theFirstSyncBetweenCopies() async throws {
        let environment = ProcessInfo.processInfo.environment, manager = FileManager.default
        let root = URL(fileURLWithPath: try #require(environment["SPARK_REHEARSAL"])).resolvingSymlinksInPath(), source = URL(fileURLWithPath: try #require(environment["SPARK_REHEARSAL_SOURCE"])).resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("Mac"), copy = root.appendingPathComponent("Local")
        // Never the library itself.
        try #require(folder.path != source.path && !folder.path.hasPrefix(source.path + "/") && !source.path.hasPrefix(folder.path + "/"))
        let location = try LibraryLocation(folder), real = try LibraryLocation(source)
        try #require(location.readingStorageID != real.readingStorageID)

        // What the Spark of the person keeps beside the files, under the number of the copy.
        func key(_ location: LibraryLocation) -> String { "spark2.reading." + Data(SHA256.hash(data: Data(location.readingStorageID.utf8))).base64EncodedString() }
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-rehearsal"))), old = key(real), new = key(location)
        let kept = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("preferences.plist")), format: nil) as? [String: Any])
        for (name, value) in kept where name.hasPrefix(old) { defaults.set(value, forKey: new + name.dropFirst(old.count)) }
        if let bindings = try? Data(contentsOf: root.appendingPathComponent("bindings.json")) { defaults.set(bindings, forKey: new + ".bindings") }

        let store = PersonalStore(folder: root.appendingPathComponent("Personal")), bin = root.appendingPathComponent("Bin")
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        try store.write(Data(contentsOf: root.appendingPathComponent("phone-ledger.json")), PersonalCatalog.brought)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(copy), mac: Keeper(), send: SparkTransport.send, pause: { _ in try await Task.sleep(for: .seconds(1)) })
        session.openLibrary()
        let sync = try #require(session.mac), library = try #require(session.library), local = try #require(session.local)
        // The phone mends some summaries by itself when it opens.
        try await Task.sleep(for: .seconds(20))
        let phoneBefore = try await phone(library, local.store), macBefore = try await mac(folder, defaults), begun = Date()

        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, discard: {
            try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent(UUID().uuidString + "-" + $0.lastPathComponent))
        })
        defer { share.turnOff() }
        share.turnOn(location)
        try #require(await wait(60) { share.phase == .on })
        share.pair()
        let link = try #require(share.link)
        let near = try PairingLink(service: .personal, route: ServiceRoute(addresses: [try #require(URL(string: "https://127.0.0.1:\(share.openPort)"))], certificate: link.route.certificate), code: link.code)
        session.open(try near.text())
        session.confirmPairing(label: "演练", remember: false)
        try #require(await wait(60) { share.request != nil })
        share.answer(try #require(share.request), allow: true)
        try #require(await wait(60) { sync.isPaired })
        var rounds = 0
        while rounds < 3, Date().timeIntervalSince(begun) < 3000 {
            await sync.run()
            // Nothing new is only seen after a while.
            if sync.last != nil { rounds += 1; try await Task.sleep(for: .seconds(46)) } else { try await Task.sleep(for: .seconds(2)) }
        }
        sync.rest()
        _ = await wait(120) { !sync.isWorking }

        let phoneAfter = try await phone(library, local.store), macAfter = try await mac(folder, defaults)
        var report = Report()
        (report.seconds, report.problem) = (Int(Date().timeIntervalSince(begun)), sync.problem)
        report.counts = ["phone articles before": phoneBefore.count, "phone articles after": phoneAfter.count, "mac files before": macBefore.files.count, "mac files after": macAfter.files.count, "rounds": rounds, "asked on the mac": share.tally.asked]
        report.add("phone: new", phoneAfter.filter { phoneBefore[$0.key] == nil }.map(\.value.title))
        report.add("phone: gone", phoneBefore.filter { phoneAfter[$0.key] == nil }.map(\.value.title))
        func changed(_ what: (OnPhone, OnPhone) -> Bool) -> [String] { phoneAfter.compactMap { id, now in phoneBefore[id].flatMap { what($0, now) ? now.title : nil } } }
        report.add("phone: text changed", changed { $0.text != $1.text })
        report.add("phone: into the trash", changed { !$0.isArchived && $1.isArchived })
        report.add("phone: out of the trash", changed { $0.isArchived && !$1.isArchived })
        report.add("phone: marks added", changed { $0.marks.count < $1.marks.count })
        report.add("phone: marks removed", changed { $0.marks.count > $1.marks.count })
        report.add("phone: marks exchanged", changed { $0.marks.count == $1.marks.count && $0.marks != $1.marks })
        report.add("phone: notes changed", changed { $0.notes != $1.notes })
        report.add("phone: thoughts changed", changed { $0.reflection != $1.reflection })
        report.add("phone: tags changed", changed { $0.tags != $1.tags })
        report.add("phone: star or later changed", changed { ($0.starred, $0.later) != ($1.starred, $1.later) })
        report.add("phone: changed on both sides", sync.held.map(\.title))
        report.add("phone: files left on the mac", sync.left.map(\.title))
        report.add("phone: not taken by the mac", sync.unsent.map(\.title))
        report.add("mac: new files", macAfter.files.keys.filter { macBefore.files[$0] == nil })
        report.add("mac: files gone", macBefore.files.keys.filter { macAfter.files[$0] == nil })
        report.add("mac: files changed", macAfter.files.compactMap { name, digest in macBefore.files[name].flatMap { $0 != digest ? name : nil } })
        report.add("mac: marks changed", Set(macBefore.marks.keys).union(macAfter.marks.keys).filter { macBefore.marks[$0] != macAfter.marks[$0] })
        report.add("mac: star changed", Array(macBefore.starred.symmetricDifference(macAfter.starred)))
        report.add("mac: later changed", Array(macBefore.later.symmetricDifference(macAfter.later)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: root.appendingPathComponent("report.json"))
        // Only numbers go to the log.
        for (name, count) in report.counts.sorted(by: { $0.key < $1.key }) { print("REHEARSAL", name, count) }
        print("REHEARSAL seconds", report.seconds, "problem", report.problem ?? "-")
        #expect(sync.last != nil && sync.problem == nil)
    }
}
