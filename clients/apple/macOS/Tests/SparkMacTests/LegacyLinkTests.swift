import Foundation
import Testing
@testable import SparkMac

struct LegacyLinkTests {
    private let speech = "Spark/播客/测试节目/speech/20261101 A & B.md"
    private let transcript = "Spark/播客/测试节目/transcripts/20261101_A & B.md"

    private func loadDrafts(transcriptMarkdown: String) async throws -> LocalLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SparkLegacyLinks-\(UUID())", isDirectory: true)
        for (path, markdown) in [(speech, "整理稿正文"), (transcript, transcriptMarkdown)] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try markdown.write(to: file, atomically: true, encoding: .utf8)
        }
        return try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
    }

    @Test(arguments: [
        "../speech/20261101 A & B.md",
        "<../speech/20261101 A & B.md>",
        "../speech/20261101%20A%20%26%20B.md",
        "../speech/A & B.md"
    ])
    func companionLinksJoinDrafts(destination: String) async throws {
        let markdown = "- 整理稿见：[配套文稿](\(destination))"
        let library = try await loadDrafts(transcriptMarkdown: markdown)
        try #require(library.articles.count == 1)
        let article = try #require(library.articles.first)
        #expect(article.kind == "播客")
        #expect(article.documents.map(\.path) == [speech, transcript])
        #expect(article.documents.map(\.tab) == ["speech", "transcript"])
        #expect(article.documents.last?.markdown == markdown)
    }

    @Test(arguments: [
        "```md\n[配套文稿](../speech/20261101 A & B.md)\n```",
        "~~~md\n[配套文稿](../speech/20261101 A & B.md)\n~~~",
        "    [配套文稿](../speech/20261101 A & B.md)",
        "`[配套文稿](../speech/20261101 A & B.md)`",
        "[别期文稿](../speech/20261102 A & B.md)"
    ])
    func codeOrDifferentTargetLeavesDraftsSeparate(markdown: String) async throws {
        let library = try await loadDrafts(transcriptMarkdown: "原始文字记录\n\n\(markdown)")
        #expect(library.articles.count == 2)
        #expect(library.articles.allSatisfy { $0.documents.count == 1 })
        #expect(Set(library.articles.flatMap(\.documents).map(\.path)) == Set([speech, transcript]))
    }
}
