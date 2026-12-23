import Foundation
import Testing
@testable import SparkMac

@MainActor
struct LibraryEntryTests {
    private func root() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SparkEntry-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func migrationReportsActualMissingReferencesAndLeavesOriginalsUntouched() async throws {
        let base = try root()
        let spark = base.appendingPathComponent("Spark", isDirectory: true)
        try FileManager.default.createDirectory(at: spark, withIntermediateDirectories: true)
        let doc = spark.appendingPathComponent("报告.md")
        let original = Data("""
        # 合成报告

        [已存档](附件.pdf) · [断链](<已移动 PDF.pdf>) · ![[已移动 PDF.pdf]]
        [外部资料](https://example.invalid/external.pdf)
        """.utf8)
        try original.write(to: doc)
        try Data("fixture".utf8).write(to: spark.appendingPathComponent("附件.pdf"))
        try Data("other".utf8).write(to: spark.appendingPathComponent("说明.csv"))

        let preview = try await LocalLibrary.scan(LibraryLocation(base))
        #expect(preview.sparkPrefix == "Spark/")
        #expect(preview.files.count == 1)
        #expect(preview.assets.count == 1)
        #expect(preview.attachments == 2)
        let report = try await LibraryMigrationAudit.check(preview)
        #expect(report.missing == [.init(document: "Spark/报告.md", target: "Spark/已移动 PDF.pdf")])
        #expect(try Data(contentsOf: doc) == original)
        let names = try FileManager.default.contentsOfDirectory(atPath: spark.path)
        #expect(Set(names) == ["报告.md", "附件.pdf", "说明.csv"])
    }

    @Test func rebuildUsesFreshTextAndRejectsAnIncompleteSnapshot() async throws {
        let folder = try root()
        let location = try LibraryLocation(folder)
        let note = folder.appendingPathComponent("资料.md")
        try Data("# 资料\n\n旧关键词".utf8).write(to: note)
        let first = try await PrivacySection.buildSearchIndex(for: location)
        #expect(try await first.matching("旧关键词").count == 1)

        let replacement = Data("# 资料\n\n新关键词".utf8)
        try replacement.write(to: note)
        let rebuilt = try await PrivacySection.buildSearchIndex(for: location)
        #expect(try await rebuilt.matching("新关键词").count == 1)
        #expect(try await rebuilt.matching("旧关键词").isEmpty)
        #expect(try Data(contentsOf: note) == replacement)

        try Data([0xff]).write(to: folder.appendingPathComponent("不可读.md"))
        await #expect(throws: LibraryIssue.self) {
            try await PrivacySection.buildSearchIndex(for: location)
        }
        #expect(try await rebuilt.matching("新关键词").count == 1)
    }

    @Test func readOnlyRebuildRejectsSamePathReplacement() async throws {
        let parent = try root()
        let folder = parent.appendingPathComponent("笔记库")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = try LibraryLocation(folder)
        try FileManager.default.moveItem(at: folder, to: parent.appendingPathComponent("原笔记库"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let alternate = try LibraryLocation(folder)

        #expect(old.folder == alternate.folder)
        #expect(old.storageID != alternate.storageID)
        await #expect(throws: LibraryIssue.self) {
            try await PrivacySection.buildSearchIndex(for: old)
        }
        let selected = try await PrivacySection.buildSearchIndex(for: alternate)
        #expect(selected.articles.isEmpty)
    }

    @Test func emptyStartAppearsOnlyForTheUnfilteredLocalShelf() async throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkEntryTests-\(UUID())")))
        let example = Workspace(defaults: defaults)
        example.go(.library)
        #expect(!example.showsEmptyLibrary)

        let location = try LibraryLocation(root())
        let initial = try await PrivacySection.buildSearchIndex(for: location)
        let local = Workspace(local: initial, defaults: defaults)
        local.go(.library)
        #expect(local.showsEmptyLibrary)
        #expect(local.previewMaterials.isEmpty && !local.canResume)
        local.shelfQuery = "关键词"
        #expect(!local.showsEmptyLibrary)
        local.shelfQuery = ""
        local.go(.today)
        #expect(!local.showsEmptyLibrary)
        local.go(.library)

        try Data("# 首条资料".utf8).write(to: location.folder.appendingPathComponent("资料.md"))
        let updated = try await PrivacySection.buildSearchIndex(for: location)
        local.reload(updated)
        #expect(!local.showsEmptyLibrary)
        #expect(local.articles.map(\.title) == ["首条资料"])
    }
}
