import Foundation
import Testing
@testable import SparkMac

struct MigrationBindingTests {
    @Test func migratedDraftsAndQuotedTitleReopen() async throws {
        let root = try WorkflowTests().root().appendingPathComponent("Spark")
        func put(_ path: String, _ text: String) throws {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let folder = "播客/合成/"
        try put(folder + ".manifest.json", #"{"content_type":"series","entries":{"a":{"ok":true,"entry":{"title":"四稿"},"relative_path":"raw.md","note_relative_path":"note.md","speech_relative_path":"zh.md","speech_en_relative_path":"en.md"}}}"#)
        let labels = ["note":"小结", "zh":"整理稿", "en":"英文整理稿", "raw":"文字记录"]
        for key in labels.keys { try put(folder + key + ".md", "# 稿件\n\n唯一标记-" + key) }
        let note = "\u{feff}---\r\ntitle: '甲''乙'\r\ndate: 2025-03-01\r\n---\r\n==引文==[^1]\r\n[^1]: 备注"
        try put("随手记/2025/20250301_甲'乙.md", note)
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let episode = try #require(library.articles.first { $0.kind == "播客" })
        #expect(episode.documents.count == 4)
        for (key, label) in labels {
            let doc = try #require(episode.documents.first { $0.label == label })
            #expect(doc.markdown.contains("唯一标记-" + key))
        }
        let memo = try #require(library.articles.first { $0.kind == "随手记" })
        #expect(memo.title == "甲'乙")
        #expect(memo.documents.first?.markdown.contains("[^1]: 备注") == true)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_MIGRATION_TEST_COPY"] != nil))
    func reopenCopiedLibrary() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_MIGRATION_TEST_COPY"])
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        print("迁移复核", library.articles.count, "跳过", library.skipped, Dictionary(grouping: library.articles, by: \.kind).mapValues { $0.count })
        #expect(!library.articles.isEmpty)
        #expect(library.skipped == 0)
    }
}
