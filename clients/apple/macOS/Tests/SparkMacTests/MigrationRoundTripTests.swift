import Foundation
import Testing
@testable import SparkMac

struct MigrationRoundTripTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_MIGRATION_COPY"] != nil))
    func migratedSamplePreservesDocumentsAndPositions() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_MIGRATION_COPY"])
        let base = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        try #require(base.deletingLastPathComponent().path == URL(fileURLWithPath: "/private/tmp").resolvingSymlinksInPath().path && base.lastPathComponent.hasPrefix("spark-move-"))
        let target = base.appendingPathComponent("target")
        let old = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(base.appendingPathComponent("source"))))
        let new = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(target)))
        #expect(old.skipped == 0 && new.skipped == 0)
        #expect(old.articles.count == 162)
        #expect(old.articles.map(\.kind).sorted() == new.articles.map(\.kind).sorted())
        #expect(old.articles.flatMap { $0.originals.values.map(LibraryWriter.hash) }.sorted() ==
                new.articles.flatMap { $0.originals.values.map(LibraryWriter.hash) }.sorted())
        #expect(old.articles.flatMap(\.excerpts).map(\.text).sorted() == new.articles.flatMap(\.excerpts).map(\.text).sorted())
        let data = try Data(contentsOf: target.appendingPathComponent(".migration/history/reading-positions.json"))
        var journal = ReadingJournal(new.location, defaults: nil)
        let imported = try journal.restore(data, in: new)
        #expect(imported.matched == 9 && imported.skipped == 0)
        let saved = journal.saved(new.articles)
        #expect(saved.allSatisfy { $0.0.source == "AI Insider" })
        #expect(saved.compactMap { $0.1?.block }.sorted() == Array(1...9))
        print("迁移后", new.articles.count, "篇，跳过", new.skipped, "，继承位置", imported.matched)
    }
}
