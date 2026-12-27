import Testing
import Foundation
@testable import SparkMac

/// Spark 1.0 keeps one note about a whole programme beside its episodes, as `播客/节目/节目.md`.
@MainActor struct ShowSummaryTests {
    @Test func theSummaryOfAProgrammeIsNoEpisodeOfIt() async throws {
        let root = try WorkflowTests().root()
        let spark = root.appendingPathComponent("Spark")
        let show = "合成节目"
        func put(_ path: String, _ text: String, _ day: String) throws {
            let url = spark.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            let date = try Date(day + "T12:00:00Z", strategy: .iso8601)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        // The summary is the newest file, as it is after Spark 1.0 has worked through a new episode.
        try put("播客/\(show)/\(show).md", "# \(show)\n\n## 节目总结\n\n合成总结词甲。\n", "2026-12-26")
        try put("播客/\(show)/notes/20261201_单集.md", "---\n播出: 2026-12-01\n---\n# 单集\n\n合成小结。\n", "2026-12-20")
        // An episode that happens to bear the name of its programme stays an episode.
        try put("播客/\(show)/notes/\(show).md", "---\n播出: 2026-12-02\n---\n# 同名单集\n\n## 节目总结\n\n合成小结。\n", "2026-12-20")

        let preview = try await LocalLibrary.scan(try LibraryLocation(spark))
        let library = try await LocalLibrary.load(preview)
        let defaults = try #require(UserDefaults(suiteName: testSuite("ShowSummary.\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)

        let summaries = workspace.articles.filter(\.isShowSummary)
        #expect(summaries.map(\.title) == [show])
        let summary = try #require(summaries.first)
        // What the programme's page looks for to offer 「阅读节目总结」.
        #expect(summary.showName == show)
        #expect(workspace.articles.filter { !$0.isShowSummary }.allSatisfy { $0.showFolder == summary.showFolder })

        workspace.libraryScope = "播客"
        let episodes = workspace.categoryItems
        #expect(Set(episodes.map(\.title)) == ["单集", "同名单集"])
        let lead = workspace.catalog.podcastLead(episodes, library: workspace.local, history: [summary.id], spots: [:])
        #expect(lead?.article.title == "同名单集")
        #expect(!workspace.shelfItems.contains { $0.id == summary.id })

        workspace.libraryScope = "全部"
        #expect(!workspace.shelfItems.contains { $0.id == summary.id })
        #expect(workspace.shelfItems.count == 2)
        #expect(workspace.unreadByKind["播客"] == 2)
        #expect(!workspace.countsAsUnread(summary))

        // Searching on the covers of the programmes finds it too.
        workspace.libraryScope = "播客"
        workspace.shelfQuery = "合成总结词甲"
        #expect(workspace.categoryItems.contains { $0.id == summary.id })
        workspace.shelfQuery = ""
        workspace.libraryScope = "全部"

        workspace.shelfQuery = "合成总结词甲"
        #expect(workspace.shelfItems.map(\.id) == [summary.id])
    }
}
