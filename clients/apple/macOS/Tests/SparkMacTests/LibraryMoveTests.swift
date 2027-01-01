import Foundation
import Testing
@testable import SparkMac
@testable import SparkMobile

/// An old and a new library, both made up. The new one is as the migration tool would make it.
@MainActor @Suite(.serialized) struct LibraryMoveTests {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Move-" + UUID().uuidString)
    private let suite = testSuite("SparkMove-" + UUID().uuidString)
    private var old: URL { root.appendingPathComponent("旧/Spark", isDirectory: true) }
    private var new: URL { root.appendingPathComponent("新", isDirectory: true) }
    private var store: PersonalStore { .init(folder: root.appendingPathComponent("Store", isDirectory: true)) }
    private let a = "11111111-1111-4111-8111-111111111111", b = "22222222-2222-4222-8222-222222222222", c = "33333333-3333-4333-8333-333333333333"

    private func put(_ path: String, _ text: String, in folder: URL) throws {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func load(_ folder: URL) async throws -> SparkMac.LocalLibrary {
        try await SparkMac.LocalLibrary.load(SparkMac.LocalLibrary.scan(LibraryLocation(folder)), replacing: nil, indexing: false)
    }

    private func catalog(_ folder: URL, _ defaults: UserDefaults) throws -> PersonalCatalog {
        let location = try LibraryLocation(folder)
        return PersonalCatalog(location, store: store, caches: root.appendingPathComponent("Caches"), load: { _ in throw URLError(.notConnectedToInternet) }) {
            PersonalNotes.all($0, in: ReadingJournal(location, defaults: defaults))
        }
    }

    private func write(_ numbers: [String: String], skipped: [String] = []) throws {
        try store.write(LibraryMove(version: 1, from: old.deletingLastPathComponent().path, to: new.path, numbers: numbers, files: ["Spark/论文/甲.pdf": ["论文/2026/甲.pdf"]], skipped: skipped), LibraryMove.file)
    }

    /// One clipping, and one episode with a note and a transcript that became one file.
    private func makeBoth() throws -> [String: String] {
        try put("剪藏/甲.md", "# 甲\n\n这是合成的第一段话，用来划线。\n", in: old)
        try put("剪藏/乙.md", "# 乙\n\n乙的合成正文。\n", in: old)
        try put("播客/合成节目/notes/20260101_丙.md", "# 丙\n\n丙的合成摘要，一句话。\n", in: old)
        try put("播客/合成节目/transcripts/20260101_丙.md", "# 丙\n\n丙的合成文字稿，另一句话。\n", in: old)
        try put("播客/合成节目/.manifest.json", #"{"content_type":"series","entries":{"x1":{"ok":false,"no_content":true,"entry":{"id":"x1","title":"合成预告","url":"https://example.com/x1"}}}}"#, in: old)
        func file(_ id: String, _ title: String, _ kind: String, _ body: String) -> String {
            "---\nspark_id: \(id)\ntitle: \(title)\nkind: \(kind)\n资料分类: \(kind == "播客" ? "播客节目" : kind)\nsource: 合成\n---\n\n# \(title)\n\n\(body)\n"
        }
        try put("剪藏/2026/甲.md", file(a, "甲", "剪藏", "这是合成的第一段话，用来划线。"), in: new)
        try put("剪藏/2026/乙.md", file(b, "乙", "剪藏", "乙的合成正文。"), in: new)
        try put("播客/合成节目/20260101 丙.md", file(c, "丙", "播客", "## 摘要\n\n丙的合成摘要，一句话。\n\n## 字幕\n\n丙的合成文字稿，另一句话。"), in: new)
        return ["Spark/剪藏/甲.md": a, "Spark/剪藏/乙.md": b, "Spark/播客/合成节目/notes/20260101_丙.md": c, "Spark/播客/合成节目/transcripts/20260101_丙.md": c]
    }

    @Test func everythingGoesAlongAndNoPhoneGetsAnythingTwice() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let numbers = try makeBoth()
        let before = try await load(old).bound(defaults)
        var journal = ReadingJournal(before.location, defaults: defaults)
        let first = try #require(before.articles.first { $0.title == "甲" }), episode = try #require(before.articles.first { $0.title == "丙" })
        let id = try #require(journal.identity(of: first)), episodeID = try #require(journal.identity(of: episode))
        journal.setFlag("star", id, value: true)
        journal.record(id, .init(part: 0, block: 0, percent: 40, remoteFraction: nil))
        journal.record(episodeID, .init(part: 0, block: 0, percent: 70, remoteFraction: nil))
        try journal.save(.init(id: "m1", block: 1, start: 0, quote: "合成的第一段话", comment: "一条合成批注", total: 1, before: "这是", after: "，用来"), path: "剪藏/甲.md")
        try journal.save(.init(id: "m2", block: 1, start: 0, quote: "另一句话", comment: "", total: 1, before: "文字稿，", after: "。"), path: "播客/合成节目/transcripts/20260101_丙.md")
        journal.savePage("论文/甲.pdf", 7)
        let shelf = "spark2.subscriptions." + LibraryWriter.hash(before.location.storageID)
        defaults.set(Data("[]".utf8), forKey: shelf)
        let phones = try catalog(old, defaults)
        try await phones.refresh(always: true)
        let had = try #require(try await phones.list(large: false, since: "", name: "").items)
        let snapshot = defaults.persistentDomain(forName: suite)

        try write(numbers)
        let library = try await load(new)
        let report = try #require(try LibraryMove.carry(to: library, from: before.location, defaults: defaults, store: store))
        #expect(report.articles == 3 && report.left.isEmpty)
        // Nothing that belongs to the old library changed, so it can be opened again as it was.
        for (key, value) in snapshot ?? [:] { #expect((value as? NSObject) == (defaults.object(forKey: key) as? NSObject), "\(key)") }

        let after = library.bound(defaults)
        journal = ReadingJournal(after.location, defaults: defaults)
        let moved = try #require(after.articles.first { $0.title == "甲" }), joined = try #require(after.articles.first { $0.title == "丙" })
        #expect(journal.identity(of: moved) == id && journal.identity(of: joined) == episodeID)
        #expect(journal.flag("star", id) == true)
        #expect(journal.marks("剪藏/2026/甲.md").map(\.comment) == ["一条合成批注"])
        #expect(journal.marks("播客/合成节目/20260101 丙.md").map(\.quote) == ["另一句话"])
        #expect(journal.saved([moved]).first?.1?.percent == 40 && journal.saved([joined]).first?.1?.percent == 70)
        #expect(journal.page("论文/2026/甲.pdf") == 7)
        #expect(defaults.data(forKey: "spark2.subscriptions." + LibraryWriter.hash(after.location.storageID)) != nil)
        let feed = Subscription(title: "合成节目", kind: "播客", url: try #require(URL(string: "https://example.com/feed")))
        #expect(SubscriptionHistory(feed, library: after, brought: store).records["x1"]?.noContent == true)

        let again = try catalog(new, defaults)
        try await again.refresh(always: true)
        let has = try #require(try await again.list(large: false, since: "", name: "").items)
        // No new name. The draft that became part of another article goes away, and nothing else does.
        #expect(had.count == 4 && has.count == 3 && Set(has.map(\.id)).isSubset(of: had.map(\.id)))
        let gone = try #require(await again.ledger?.rows.filter { $0.isGone == true })
        #expect(Set(gone.map(\.id)) == Set(had.map(\.id)).subtracting(has.map(\.id)) && gone.count == 1)
        #expect(await again.ledger?.rows.contains { $0.missing != nil } == false)
        // The list is used up. Opening the library again does nothing.
        #expect(try LibraryMove.carry(to: library, from: before.location, defaults: defaults, store: store) == nil)
    }

    /// The whole way, as the person goes it, and back again.
    @Test func theWindowGoesToTheNewLibraryAndBack() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let numbers = try makeBoth(), session = LibrarySession(defaults: defaults, moves: store)
        func open(_ folder: URL) async throws {
            session.inspect(folder)
            let start = ContinuousClock.now
            while session.busy, start.duration(to: .now) < .seconds(15) {
                if case .confirm = session.phase { session.confirm() }
                if case .failure = session.phase { return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await open(old)
        let first = try #require(session.workspace.local?.articles.first { $0.title == "甲" })
        var journal = ReadingJournal(try LibraryLocation(old), defaults: defaults)
        let id = try #require(journal.identity(of: first))
        journal.setFlag("star", id, value: true)

        // Without an article for most texts nothing happens, and the old library stays open.
        try write(numbers.mapValues { _ in "none" })
        try await open(new)
        #expect(session.workspace.local?.location.folder.path == (try LibraryLocation(old)).folder.path)
        guard case .failure = session.phase else { Issue.record("没有说明原因"); return }
        session.cancel()

        try write(numbers)
        try await open(new)
        #expect(session.workspace.local?.location.folder.path == (try LibraryLocation(new)).folder.path && session.workspace.local?.articles.count == 3)
        #expect(ReadingJournal(try LibraryLocation(new), defaults: defaults).flag("star", id) == true)
        try await open(old)
        #expect(session.workspace.local?.location.folder.path == (try LibraryLocation(old)).folder.path)
        #expect(ReadingJournal(try LibraryLocation(old), defaults: defaults).flag("star", id) == true)
    }

    @Test func aListThatDoesNotFitChangesNothing() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let numbers = try makeBoth()
        for number in 0...LibraryMove.most { try put("剪藏/新\(number).md", "# 新\(number)\n\n还没有迁移。\n", in: old) }
        let before = try await load(old).bound(defaults), library = try await load(new)
        func refuses(_ from: LibraryLocation?) throws {
            let keys = Set(defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? [])
            #expect(throws: LibraryMove.Failure.self) { try LibraryMove.carry(to: library, from: from, defaults: defaults, store: store) }
            #expect(Set(defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? []) == keys)
            #expect(FileManager.default.fileExists(atPath: store.folder.appendingPathComponent(LibraryMove.file).path))
        }
        // Too many articles are only in the old library.
        try write(numbers)
        try refuses(before.location)
        // Spark begins with the library that it had last, whatever the list says.
        defaults.set(try JSONEncoder().encode(library.location), forKey: LibrarySession.key)
        #expect(try LibraryMove.carry(to: library, from: nil, defaults: defaults, store: store) == nil)
        defaults.removeObject(forKey: LibrarySession.key)
        for number in 0...LibraryMove.most { try FileManager.default.removeItem(at: old.appendingPathComponent("剪藏/新\(number).md")) }
        // The list of another library.
        try write(numbers.mapValues { _ in UUID().uuidString.lowercased() })
        try refuses(before.location)
        // Somebody already read in the new one.
        try write(numbers)
        var journal = ReadingJournal(library.location, defaults: defaults)
        journal.setFlag("star", "local:剪藏/2026/甲.md", value: true)
        try refuses(before.location)
        // A list that was cut off holds up the step, and nothing else.
        try store.write(Data("{\"version\":1,".utf8), LibraryMove.file)
        try refuses(before.location)
        #expect(try LibraryMove.carry(to: before, from: before.location, defaults: defaults, store: store) == nil)
    }

    @Test func textsThatTheToolKnowsToHaveNoArticleDoNotHoldItUp() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let numbers = try makeBoth(), names = (0...LibraryMove.most).map { "剪藏/删\($0).md" }
        for name in names { try put(name, "# 删\n\n在新库里删掉了：\(name)\n", in: old) }
        let before = try await load(old).bound(defaults), library = try await load(new)
        try write(numbers, skipped: names.map { "Spark/" + $0 })
        #expect(try LibraryMove.carry(to: library, from: before.location, defaults: defaults, store: store)?.articles == 3)
        // What was sent to a service is still known to be there.
        #expect(SyncReceipts(defaults).scope(library.location) == before.location.storageID)
    }

    @Test func aStepThatWasCutShortIsMadeAgain() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let numbers = try makeBoth(), before = try await load(old).bound(defaults)
        var journal = ReadingJournal(before.location, defaults: defaults)
        let article = try #require(before.articles.first { $0.title == "乙" }), id = try #require(journal.identity(of: article))
        journal.setFlag("later", id, value: true)
        try write(numbers)
        let library = try await load(new)
        #expect(try LibraryMove.carry(to: library, from: before.location, defaults: defaults, store: store) != nil)
        // A new list does not write over what the new library has by now.
        try write(numbers)
        #expect(throws: LibraryMove.Failure.self) { try LibraryMove.carry(to: library, from: before.location, defaults: defaults, store: store) }
        // As if Spark had ended before the list was put aside.
        defaults.set(LibraryWriter.hash(before.location.readingStorageID), forKey: LibraryMove.mark(library.location))
        #expect(try LibraryMove.carry(to: library, from: before.location, defaults: defaults, store: store) != nil)
        let after = library.bound(defaults)
        #expect(ReadingJournal(after.location, defaults: defaults).flag("later", id) == true)
    }
}
