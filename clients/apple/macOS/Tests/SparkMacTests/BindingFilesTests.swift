import Foundation
import Testing
@testable import SparkMac

struct BindingFilesTests {
    private static let suffix = ".bindings"
    private static let pointers = "spark2.readingFile."

    private func library(_ texts: [String: String]) async throws -> (URL, LocalLibrary) {
        let root = try WorkflowTests().root()
        for (path, text) in texts { try put(root, path, text) }
        return (root, try await load(root))
    }

    private func put(_ root: URL, _ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func load(_ root: URL) async throws -> LocalLibrary {
        try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
    }

    private func preferences() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: testSuite("Bindings-\(UUID())")))
    }

    /// As a Spark up to build 51 has left them.
    private func old(_ prefs: UserDefaults, _ key: String) throws -> Data {
        let files = BindingFiles(prefs), bytes = try #require(try files.read(key))
        prefs.set(bytes, forKey: key + Self.suffix)
        prefs.removeObject(forKey: BindingFiles.pointer(key))
        return bytes
    }

    private func key(_ prefs: UserDefaults) throws -> String {
        let name = try #require(prefs.dictionaryRepresentation().keys.first { $0.hasPrefix(Self.pointers) })
        return "spark2.reading." + name.dropFirst(Self.pointers.count)
    }

    private let mark = LocalMark(id: "mine-1", block: 1, start: 0, quote: "正文", comment: "批注", total: 2, before: "", after: "内容")

    @Test func whatAnOlderSparkStoredMovesOutAndIsKept() async throws {
        let path = "Spark/剪藏/甲.md", (root, first) = try await library([path: "# 甲\n\n正文内容足够长，可以认出来。\n"]), prefs = try preferences()
        let article = try #require(first.bound(prefs).articles.first)
        var journal = ReadingJournal(first.location, defaults: prefs)
        journal.record(article.id, .init(part: 0, block: 1, offset: 0.5, percent: 50))
        journal.setFlag("star", article.id, value: true)
        try journal.save(mark, path: path)
        let key = try key(prefs), bytes = try old(prefs, key), before = try ReadingJournal.exportState(first.location, defaults: prefs)
        // A library that is not open takes room as well.
        prefs.set(bytes, forKey: "spark2.reading.other" + Self.suffix)

        // The note follows a document that was renamed since, which only the bindings know.
        let renamed = "Spark/剪藏/乙.md"
        try FileManager.default.moveItem(at: root.appendingPathComponent(path), to: root.appendingPathComponent(renamed))
        let second = try await load(root).bound(prefs)
        #expect(!prefs.dictionaryRepresentation().keys.contains { $0.hasSuffix(Self.suffix) })
        #expect(try BindingFiles(prefs).read("spark2.reading.other") == bytes)
        let reopened = ReadingJournal(second.location, defaults: prefs)
        #expect(second.articles.first?.id == article.id)
        #expect(reopened.marks(renamed).first?.comment == "批注" && reopened.flag("star", article.id) == true)
        #expect(reopened.saved(second.articles).first?.1?.percent == 50)

        // A backup looks the same wherever they lie, and never names the file.
        let after = try ReadingJournal.exportState(second.location, defaults: prefs)
        func names(_ data: Data) throws -> Set<String> {
            Set(try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]).keys)
        }
        #expect(try names(before) == names(after) && names(after).contains(Self.suffix))
        try ReadingJournal.validateBackupState(after)
        #expect(try ((FileManager.default.attributesOfItem(atPath: BindingFiles(prefs).folder.path)[.posixPermissions]) as? Int) == 0o700)
    }

    @Test func withoutRoomForAFileTheyStayInThePreferences() throws {
        let prefs = try preferences(), blocked = try WorkflowTests().root().appendingPathComponent("file")
        try Data().write(to: blocked)
        var files = BindingFiles(prefs, folder: blocked)
        files.write(Data("a".utf8), "spark2.reading.a")
        #expect(prefs.data(forKey: "spark2.reading.a" + Self.suffix) == Data("a".utf8) && prefs.object(forKey: BindingFiles.pointer("spark2.reading.a")) == nil)
        #expect(try files.read("spark2.reading.a") == Data("a".utf8))
        files.folder = try WorkflowTests().root()
        files.moveOut { _, _ in nil }
        #expect(prefs.object(forKey: "spark2.reading.a" + Self.suffix) == nil)
        #expect(try files.read("spark2.reading.a") == Data("a".utf8))
    }

    @Test func aFileThatCannotBeUnderstoodIsNotReplaced() async throws {
        let (root, first) = try await library(["Spark/剪藏/甲.md": "# 甲\n\n正文\n"]), prefs = try preferences()
        _ = first.bound(prefs)
        let key = try key(prefs), files = BindingFiles(prefs), name = try #require(prefs.string(forKey: BindingFiles.pointer(key)))
        let newer = Data(#"{"from":"a newer Spark"}"#.utf8)
        try newer.write(to: files.folder.appendingPathComponent(name))
        _ = try await load(root).bound(prefs)
        #expect(try Data(contentsOf: files.folder.appendingPathComponent(name)) == newer)
        #expect(prefs.string(forKey: BindingFiles.pointer(key)) != name)
        try ReadingJournal.validateBackupState(ReadingJournal.exportState(first.location, defaults: prefs))
        // One that is gone makes a backup fail instead of leaving them out.
        try FileManager.default.removeItem(at: files.folder.appendingPathComponent(#require(prefs.string(forKey: BindingFiles.pointer(key)))))
        #expect(throws: (any Error).self) { try ReadingJournal.exportState(first.location, defaults: prefs) }
    }

    @Test func aScanWithoutChangesWritesNothing() async throws {
        let (root, first) = try await library(["Spark/剪藏/甲.md": "# 甲\n\n正文\n"]), prefs = try preferences()
        _ = first.bound(prefs)
        _ = try await load(root).bound(prefs)
        let files = BindingFiles(prefs), file = files.folder.appendingPathComponent(try #require(prefs.string(forKey: BindingFiles.pointer(key(prefs)))))
        let inode = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int
        _ = try await load(root).bound(prefs)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int == inode)
    }

    @Test func whatAnOlderSparkChangedLaterIsTakenIn() async throws {
        let first = "Spark/剪藏/甲.md", renamed = "Spark/剪藏/乙.md", plain = "Spark/剪藏/丙.md"
        let (root, library) = try await library([first: "# 甲\n\n正文内容足够长，可以认出来。\n", plain: "# 丙\n\n另一篇\n"]), prefs = try preferences()
        _ = library.bound(prefs)
        var journal = ReadingJournal(library.location, defaults: prefs)
        try journal.save(mark, path: first)
        try FileManager.default.moveItem(at: root.appendingPathComponent(first), to: root.appendingPathComponent(renamed))
        _ = try await load(root).bound(prefs)
        let key = try key(prefs), name = prefs.string(forKey: BindingFiles.pointer(key))

        // The older one starts without bindings, and both documents are written anew there.
        prefs.removeObject(forKey: BindingFiles.pointer(key))
        try put(root, renamed, "# 甲\n\n完全重写的内容，和原来不同。\n")
        try put(root, plain, "# 丙\n\n改过的另一篇\n")
        _ = try await load(root).bound(prefs)
        var older = ReadingJournal(library.location, defaults: prefs)
        try older.save(mark, path: plain)
        _ = try old(prefs, key)
        prefs.set(name, forKey: BindingFiles.pointer(key))

        let back = try await load(root).bound(prefs), reopened = ReadingJournal(back.location, defaults: prefs)
        #expect(reopened.marks(renamed).first?.comment == "批注")
        #expect(reopened.marks(plain).first?.comment == "批注")
        #expect(prefs.object(forKey: key + Self.suffix) == nil)
    }

    @Test func aFileThatCannotBeReadNowIsWaitedFor() async throws {
        let path = "Spark/剪藏/甲.md", renamed = "Spark/剪藏/乙.md"
        let (root, first) = try await library([path: "# 甲\n\n正文内容足够长，可以认出来。\n"]), prefs = try preferences()
        _ = first.bound(prefs)
        var journal = ReadingJournal(first.location, defaults: prefs)
        try journal.save(mark, path: path)
        try FileManager.default.moveItem(at: root.appendingPathComponent(path), to: root.appendingPathComponent(renamed))
        _ = try await load(root).bound(prefs)
        let name = try #require(prefs.string(forKey: BindingFiles.pointer(key(prefs)))), file = BindingFiles(prefs).folder.appendingPathComponent(name)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        _ = try await load(root).bound(prefs)
        #expect(try prefs.string(forKey: BindingFiles.pointer(key(prefs))) == name)
        #expect(throws: (any Error).self) { try ReadingJournal.exportState(first.location, defaults: prefs) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let back = try await load(root).bound(prefs)
        #expect(ReadingJournal(back.location, defaults: prefs).marks(renamed).first?.comment == "批注")
    }
}
