import Foundation
import SparkCore
import SparkMobile
import Testing
@testable import SparkMac

struct MaterialShelfTests {
    private let root: URL
    private let place: URL
    /// A `spark_id` counts only as a UUID.
    private let number = "11111111-2222-3333-4444-555555555555"

    init() throws {
        root = try WorkflowTests().root()
        place = FileManager.default.temporaryDirectory.appendingPathComponent("SparkShelf-\(UUID())")
    }

    private func put(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func shelf() async throws -> MaterialShelf {
        MaterialShelf(try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root))), root: place)
    }

    @Test func directoryFollowsTheFiles() async throws {
        try put("Spark/剪藏/甲.md", "---\nspark_id: \(number)\n---\n\n# 甲\n\n第一段。\n")
        try put("Spark/剪藏/乙.md", "# 乙\n\n没有编号。\n")
        var shelf = try await shelf()
        #expect(try shelf.update().isEmpty)
        let entries = try shelf.directory.entries()
        #expect(entries.count == shelf.library.articles.count)
        let one = try #require(entries.values.first { $0.material.id == number }).material
        let article = try #require(shelf.library.articles.first { $0.sparkID == number })
        #expect(one.revision == ReviewScope.Material(article, localLibrary: true).evidenceSource.revision)
        #expect(try await shelf.paragraphs(of: number, revision: one.revision) == article.sections)
        #expect(try await shelf.paragraphs(of: number, revision: "another") == nil)
        let start = try await shelf.changes(after: nil, limit: 10).next

        // Changed on the disk while the library is open: not handed out as what it was.
        try put("Spark/剪藏/甲.md", "---\nspark_id: \(number)\n资料体检: 暂缓引用\n---\n\n# 甲\n\n另一段。\n")
        #expect(try await shelf.paragraphs(of: number, revision: one.revision) == nil)
        shelf = try await self.shelf()
        #expect(try shelf.update().map(\.kind) == [.revised, .withdrawn])
        let now = try #require(shelf.directory.entries().values.first { $0.material.id == number }).material
        #expect(now.health == .withheld)
        #expect(try await shelf.paragraphs(of: number, revision: now.revision) == nil)
        #expect(try await shelf.changes(after: start, limit: 10).changes.count == 2)
    }

    @Test func sameNumberTwiceIsNoIdentity() async throws {
        try put("Spark/剪藏/甲.md", "---\nspark_id: \(number)\n---\n\n# 甲\n\n第一段。\n")
        try put("Spark/剪藏/乙.md", "---\nspark_id: \(number)\n---\n\n# 乙\n\n第二段。\n")
        let shelf = try await shelf()
        try shelf.update()
        let materials = try shelf.directory.entries().values.map(\.material)
        #expect(!materials.contains { $0.id == number })
        #expect(Set(materials.map(\.id)).count == shelf.library.articles.count)
    }

    @Test func aResultIsAddedOnce() async throws {
        try put("Spark/剪藏/甲.md", "# 甲\n\n第一段。\n")
        let shelf = try await shelf()
        let result = MaterialResult(id: UUID(), title: "合成：结果/一", markdown: "结论。", sources: [.init(material: "a", revision: "r")], model: "synthetic", at: 1_790_000_000)
        let id = try await shelf.add(result)
        #expect(try await shelf.add(result) == id)
        let after = try await self.shelf()
        let added = after.library.articles.filter { $0.sparkID == id }
        #expect(added.count == 1 && added.first?.kind == "报告")
        #expect(after.library.articles.count == shelf.library.articles.count + 1)
        #expect(try await after.add(result) == id)
    }

    @MainActor @Test func recordsGetASecondCopy() async throws {
        try put("Spark/剪藏/甲.md", "# 甲\n\n第一段。\n")
        let prefs = try #require(UserDefaults(suiteName: testSuite("Shelf-\(UUID())")))
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let workspace = Workspace(local: library, defaults: prefs)
        let article = try #require(workspace.local?.articles.first)
        workspace.journal?.setFlag("star", article.id, value: true)
        workspace.recordMaterial(root: place)
        await workspace.recording?.value
        let mirror = RecordMirror(MaterialShelf.file("Records", library.location, place))
        #expect(try mirror.records() == ReadingJournal.records(library.location, defaults: prefs))
        #expect(try mirror.records()[".flags"] != nil)
    }

    /// Looks through a whole library without writing into it, and says nothing about what is in there. `SPARK_SHELF_LIBRARY` names the folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SHELF_LIBRARY"] != nil)) func wholeLibrary() async throws {
        defer { try? FileManager.default.removeItem(at: place) }
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SPARK_SHELF_LIBRARY"]))
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(folder))), shelf = MaterialShelf(library, root: place)
        let clock = ContinuousClock()
        let first = try clock.measure { try shelf.update() }
        let second = try clock.measure { let again = try shelf.update(); #expect(again.isEmpty) }
        let entries = try shelf.directory.entries()
        #expect(Set(entries.keys) == Set(library.articles.map(\.id)))
        let size = try shelf.directory.changes(after: nil).next.sequence
        print("SHELF articles \(library.articles.count) entries \(entries.count) changes \(size) first \(first) second \(second)")
    }

    /// With more than 300 articles read, the earlier places lie beside the list.
    @Test func aBackupTakesEarlierPlacesAlong() async throws {
        let prefs = try #require(UserDefaults(suiteName: testSuite("Places-\(UUID())"))), location = try LibraryLocation(root)
        var journal = ReadingJournal(location, defaults: prefs)
        for number in 0...301 { journal.record("local:\(number).md", .init(part: 0, block: 1, percent: 40)) }
        let state = try ReadingJournal.exportState(location, defaults: prefs)
        try ReadingJournal.validateBackupState(state)
        let other = try LibraryLocation(WorkflowTests().root())
        try ReadingJournal.importState(state, into: other, defaults: prefs)
        #expect(ReadingJournal(other, defaults: prefs).personalReading("local:0.md", recent: [:])?.fraction == 0.4)
    }
}
