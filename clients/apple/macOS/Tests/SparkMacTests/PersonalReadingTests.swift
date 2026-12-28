import Foundation
import Testing
import SparkMobile
@testable import SparkMac

@MainActor struct PersonalReadingTests {
    @Test func roundTrip() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Spark")
        let file = folder.appendingPathComponent("剪藏/测试.md")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = "# 测试\n\n阅读进度测试"
        try source.write(to: file, atomically: true, encoding: .utf8)
        let location = try LibraryLocation(folder)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal: PersonalCatalog.Journal = { ReadingJournal(location, defaults: defaults) }
        let catalog = PersonalCatalog(location, store: PersonalStore(folder: root.appendingPathComponent("store")),
                                      caches: root.appendingPathComponent("cache"), load: { _ in throw URLError(.notConnectedToInternet) }) {
            PersonalNotes.all($0, in: journal())
        }
        try await catalog.refresh()
        let list = try await catalog.list(large: false, since: "", name: "")
        #expect(list.supportsReading == true)
        let unchanged = try await catalog.list(large: false, since: list.stamp, name: "")
        #expect(unchanged.items == nil && unchanged.supportsReading == true)
        let row = try #require(list.items?.first)
        let library = await catalog.library
        let article = try #require(library?.articles.first)
        var local = journal()
        local.record(article.id, .init(part: 0, block: 2, percent: 64))
        try await catalog.refresh(always: true)
        let states = try await catalog.states([row.id])
        let mac = try #require(states.items[row.id]?.state.reading)
        #expect(mac.fraction == 0.64)
        #expect(states.items[row.id]?.token != row.state)
        let incoming = MacShare.Reading(fraction: 0.2234, updated: mac.updated + 1)
        let payload = ["id": row.id, "request": UUID().uuidString, "base": row.text,
                       "reading": ["fraction": incoming.fraction, "updated": incoming.updated]] as [String: Any]
        var change = try JSONDecoder().decode(MacShare.Change.self, from: JSONSerialization.data(withJSONObject: payload))
        await #expect(throws: PersonalCatalog.Problem.self) {
            try await catalog.takeReading(change) { throw PersonalCatalog.Problem.unknown }
        }
        #expect(journal().saved([article]).first?.1?.percent == 64)
        for _ in 0..<2 {
            let done = try await catalog.takeReading(change, journal: journal)
            #expect(done.outcome == .written)
        }
        let reconnected = PersonalCatalog(location, store: PersonalStore(folder: root.appendingPathComponent("store")),
                                          caches: root.appendingPathComponent("cache"), load: { _ in throw URLError(.notConnectedToInternet) }) {
            PersonalNotes.all($0, in: journal())
        }
        let retry = try await reconnected.takeReading(change) { throw PersonalCatalog.Problem.unknown }
        #expect(retry.outcome == .written)
        let saved = journal().saved([article]).first?.1
        #expect(saved?.percent == 22)
        #expect(saved?.remoteFraction == incoming.fraction)
        for stamp in [mac.updated, incoming.updated, incoming.updated + 1] {
            change.request = UUID().uuidString
            change.reading = .init(fraction: 0.8, updated: stamp)
            if stamp > incoming.updated { change.base = "wrong" }
            let done = try await catalog.takeReading(change, journal: journal)
            #expect(done.outcome == .passed)
        }
        let result = try await catalog.states([row.id])
        #expect(result.items[row.id]?.state.reading == incoming)
        #expect(try String(contentsOf: file, encoding: .utf8) == source)
        change.base = row.text
        change.reading = .init(fraction: 1.1, updated: incoming.updated)
        await #expect(throws: PersonalCatalog.Problem.self) { try await catalog.takeReading(change, journal: journal) }
        try (source + "已修改").write(to: file, atomically: true, encoding: .utf8)
        change.request = UUID().uuidString
        change.reading = .init(fraction: 0.9, updated: incoming.updated + 1)
        let revised = try await catalog.takeReading(change, journal: journal)
        #expect(revised.outcome == .passed)
        #expect(journal().saved([article]).first?.1?.remoteFraction == incoming.fraction)
    }

    @Test func overflowAndClockSkew() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try LibraryLocation(root)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var journal = ReadingJournal(location, defaults: defaults)
        let remote = MacShare.Reading(fraction: 0.34567, updated: Int64(Date().timeIntervalSince1970 * 1000) + 120_000)
        let accepted = try journal.accept(remote, for: "first")
        #expect(accepted)
        for i in 0..<301 { journal.record("item-\(i)", .init(part: 0, block: 2, percent: 55)) }
        var reopened = ReadingJournal(location, defaults: defaults)
        let recent = reopened.personalReadings()
        #expect(recent.count == 300)
        #expect(reopened.personalReading("first", recent: recent) == remote)
        #expect(reopened.personalReading("item-0", recent: recent)?.fraction == 0.55)
        let stale = try reopened.accept(.init(fraction: 0.1, updated: remote.updated - 1), for: "first")
        #expect(!stale)
        reopened.record("first", .init(part: 0, block: 1, percent: 12))
        reopened.record("first", .init(part: 0, block: 2, percent: 13))
        let last = reopened.personalReading("first", recent: reopened.personalReadings())
        #expect(last?.updated == remote.updated + 2)
        #expect(last?.fraction == 0.13)
    }
}
