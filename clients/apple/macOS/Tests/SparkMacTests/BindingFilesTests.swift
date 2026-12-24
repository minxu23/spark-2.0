import Foundation
import Testing
@testable import SparkMac

struct BindingFilesTests {
    private static let suffix = ".bindings"
    private static let pointer = ".bindings.file"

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
        prefs.removeObject(forKey: key + Self.pointer)
        return bytes
    }

    private func key(_ prefs: UserDefaults) throws -> String {
        let name = try #require(prefs.dictionaryRepresentation().keys.first { BindingFiles.isPointer($0) })
        return String(name.dropLast(Self.pointer.count))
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
        #expect(prefs.data(forKey: "spark2.reading.a" + Self.suffix) == Data("a".utf8) && prefs.object(forKey: "spark2.reading.a" + Self.pointer) == nil)
        #expect(try files.read("spark2.reading.a") == Data("a".utf8))
        files.folder = try WorkflowTests().root()
        files.moveOut()
        #expect(prefs.object(forKey: "spark2.reading.a" + Self.suffix) == nil)
        #expect(try files.read("spark2.reading.a") == Data("a".utf8))
    }

    @Test func aFileThatCannotBeUnderstoodIsNotReplaced() async throws {
        let (root, first) = try await library(["Spark/剪藏/甲.md": "# 甲\n\n正文\n"]), prefs = try preferences()
        _ = first.bound(prefs)
        let key = try key(prefs), files = BindingFiles(prefs), name = try #require(prefs.string(forKey: key + Self.pointer))
        let newer = Data(#"{"from":"a newer Spark"}"#.utf8)
        try newer.write(to: files.folder.appendingPathComponent(name))
        _ = try await load(root).bound(prefs)
        #expect(try Data(contentsOf: files.folder.appendingPathComponent(name)) == newer)
        #expect(prefs.string(forKey: key + Self.pointer) != name)
        try ReadingJournal.validateBackupState(ReadingJournal.exportState(first.location, defaults: prefs))
        // One that is gone makes a backup fail instead of leaving them out.
        try FileManager.default.removeItem(at: files.folder.appendingPathComponent(#require(prefs.string(forKey: key + Self.pointer))))
        #expect(throws: (any Error).self) { try ReadingJournal.exportState(first.location, defaults: prefs) }
    }

    @Test func aScanWithoutChangesWritesNothing() async throws {
        let (root, first) = try await library(["Spark/剪藏/甲.md": "# 甲\n\n正文\n"]), prefs = try preferences()
        _ = first.bound(prefs)
        _ = try await load(root).bound(prefs)
        let files = BindingFiles(prefs), file = files.folder.appendingPathComponent(try #require(prefs.string(forKey: key(prefs) + Self.pointer)))
        let inode = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int
        _ = try await load(root).bound(prefs)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int == inode)
    }
}
