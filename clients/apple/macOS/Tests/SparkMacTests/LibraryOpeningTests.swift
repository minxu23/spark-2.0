import Foundation
import Testing
@testable import SparkMac

@Suite struct LibraryOpeningTests {
    @Test func aDayAtTheStartIsRead() {
        let day = { (text: String) in Article.leadingDay(text).map { [$0.0, $0.1, $0.2] } }
        for text in ["2026-01-31", "2026.01.31", "20260131", "202601-31", "20260131_节目", "2026-01-31 08:00"] {
            #expect(day(text) == [2026, 1, 31])
        }
        for text in ["", "2026", "2026-1-31", "202601311", "2026--01-31", "节目 2026-01-31", "2026/01/31", "2026-01"] {
            #expect(day(text) == nil)
        }
        #expect(Article.contentDate(["date": "2026-13-40"], "") == nil)
        #expect(Article.contentDate(["published": "2026-01-31T08:00:00Z"], "") == Date(timeIntervalSince1970: 1_769_846_400))
    }

    @Test func manyFilesKeepTheirOrderAndAreUsedAgain() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        for i in 0..<1100 {
            try LibraryWriter.write(location, path: "Spark/信息/\(i).md", text: "# 第 \(i) 篇\n\n正文 \(i)\n\n==划线 \(i)==")
        }
        try Data([0x23, 0x20, 0x00, 0x41]).write(to: location.folder.appendingPathComponent("Spark/信息/坏.md"))
        let first = try await LocalLibrary.load(LocalLibrary.scan(location), indexing: false)
        #expect(first.articles.count == 1100 && first.skipped == 1 && first.reused == 0 && first.index == nil)
        #expect(first.articles.allSatisfy { $0.excerpts.count == 1 && $0.title == "第 " + $0.id.dropFirst("local:Spark/信息/".count).dropLast(3) + " 篇" })
        let again = try await LocalLibrary.load(LocalLibrary.scan(location), replacing: first)
        #expect(again.reused == 1100 && again.index != nil)
        #expect(again.articles.map(\.id) == first.articles.map(\.id))
    }

    @MainActor @Test func theSearchIndexFollowsTheOpenLibrary() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        try LibraryWriter.write(location, path: "Spark/信息/甲.md", text: "# 甲\n\n校验词蓝鹭")
        let library = try await LocalLibrary.load(LocalLibrary.scan(location), indexing: false)
        let workspace = Workspace(local: library, defaults: UserDefaults(suiteName: testSuite("opening")))
        #expect(try await workspace.local?.matching("蓝鹭").count == 1)
        workspace.indexText()
        for _ in 0..<200 where workspace.local?.index == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(workspace.local?.index?.candidates("蓝鹭") == [0])
        #expect(try await workspace.local?.matching("蓝鹭").count == 1)
    }
}
