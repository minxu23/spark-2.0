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

    @Test func roundupsAndMeetingSummariesAreNoNews() async throws {
        let root = try WorkflowTests().root()
        let spark = root.appendingPathComponent("Spark")
        func put(_ path: String, _ text: String) throws {
            let url = spark.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try put("播客/合成节目/notes/20261201_单集.md", "# 单集\n\n合成小结。\n")
        try put("播客/合成节目/topics/合成主题.md", "<!-- summit2md -->\n# 合成主题\n\n## 主题综述\n\n合成综述。\n")
        try put("会议/合成大会/合成专题/notes/001_演讲.md", "# 演讲\n\n合成小结。\n")
        try put("会议/合成大会/合成专题/合成专题.md", "# 合成专题\n\n## 包含的官网议程\n\n合成。\n")
        try put("会议/合成大会/topics/合成会议主题.md", "<!-- summit2md -->\n# 合成会议主题\n\n## 主题综述\n\n合成。\n")
        try put("会议/合成大会/大会导读/大会导读.md", "# 合成大会导读\n\n## 整理稿与文字记录\n\n合成。\n")
        try put("会议/合成大会/前几个专题的小结.md", "# 合成大会\n\n## 大会总结\n\n合成。\n")

        let preview = try await LocalLibrary.scan(try LibraryLocation(spark))
        let library = try await LocalLibrary.load(preview)
        let defaults = try #require(UserDefaults(suiteName: testSuite("AboutPages.\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)

        #expect(Set(workspace.articles.filter(\.isAbout).map(\.title)) == ["合成主题", "合成专题", "合成大会", "合成会议主题", "合成大会导读"])
        #expect(workspace.unreadByKind["播客"] == 1)
        #expect(workspace.unreadByKind["会议"] == 1)
        #expect(Set(TodayEdition(workspace).updates.map(\.title)) == ["单集", "演讲"])
        workspace.libraryScope = "播客"
        #expect(workspace.categoryItems.map(\.title) == ["单集"])
        workspace.libraryScope = "会议"
        #expect(workspace.categoryItems.map(\.title) == ["演讲"])
        // They are still there for the meeting's page, and a meeting of summaries alone keeps its cover.
        #expect(workspace.articles.filter(\.isMeetingSummary).count == 4)
        try put("会议/只有总结的大会/只有总结的大会.md", "# 只有总结的大会\n\n## 大会总结\n\n合成。\n")
        let again = Workspace(local: try await LocalLibrary.load(try await LocalLibrary.scan(try LibraryLocation(spark))), defaults: defaults)
        again.libraryScope = "会议"
        #expect(Set(again.categoryItems.map(\.title)) == ["演讲", "只有总结的大会"])
    }

    @Test func theMigratedLibraryIsJudgedByItsClassAndNotByItsFolders() async throws {
        let root = try WorkflowTests().root()
        let spark = root.appendingPathComponent("Spark")
        func put(_ path: String, _ title: String, _ material: String, _ order: Int? = nil) throws {
            let url = spark.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let kind = path.prefix(2), place = path.split(separator: "/")[1]
            try """
            ---
            spark_id: \(UUID().uuidString.lowercased())
            title: "\(title)"
            kind: "\(kind)"
            source: "\(place)"
            \(order.map { "agenda_order: \($0)\n" } ?? "")资料分类: "\(material)"
            资料体检: "可用"
            ---

            # \(title)

            合成正文。

            """.write(to: url, atomically: true, encoding: .utf8)
        }
        try put("播客/合成节目/20261201 单集.md", "单集", "访谈与对谈")
        try put("播客/合成节目/合成节目 综述.md", "节目的综述", "节目综述")
        try put("播客/合成节目/主题/题.md", "节目的专题", "专题综述")
        try put("会议/合成大会/开场.md", "开场", "会议发言", 1)
        try put("会议/合成大会/合成专题/演讲.md", "演讲", "技术演讲", 2)
        try put("会议/合成大会/合成专题/专题.md", "大会的专题", "专题综述")
        try put("会议/合成大会/综述.md", "大会的综述", "大会综述", 0)

        let library = try await LocalLibrary.load(try await LocalLibrary.scan(try LibraryLocation(spark)))
        let defaults = try #require(UserDefaults(suiteName: testSuite("MaterialClass.\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)
        func titles(_ isOne: (Article) -> Bool) -> Set<String> { Set(workspace.articles.filter(isOne).map(\.title)) }
        #expect(titles(\.isShowSummary) == ["节目的综述"] && titles(\.isRoundup) == ["节目的专题"])
        #expect(titles(\.isMeetingSummary) == ["大会的专题", "大会的综述"])
        #expect(workspace.unreadByKind["播客"] == 1 && workspace.unreadByKind["会议"] == 2)
        #expect(Set(TodayEdition(workspace).updates.map(\.title)) == ["单集", "开场", "演讲"])
    }

    @Test func commentsAndTheFoldersOfSpark1AreNotShown() {
        #expect(Article.shelfSummary(["<!-- made-by-a-program\nkey: 1\n-->\n合成正文。"], title: "题") == "合成正文。")
        #expect(Article.shelfSummary(["<!-- cut off\nkey: 1"], title: "题") == "")
        let item = Article(id: "a", kind: "会议", source: "会议/合成大会/旧版产物/topics", title: "题", summary: "", sections: [])
        #expect(item.sourceWord == "会议/合成大会")
        #expect(Article(id: "b", kind: "会议", source: "根目录遗留", title: "题", summary: "", sections: []).sourceWord == "")
    }
}
