import Foundation
import Testing
@testable import SparkMac

@MainActor struct EpisodeSupplementMenuTests {
    @Test func confirmationAndJobState() async throws {
        let root = try WorkflowTests().root().appendingPathComponent("Spark")
        try "# 测试文章".write(to:root.appendingPathComponent("其他文章.md"),atomically:true,encoding:.utf8)
        let file = root.appendingPathComponent("菜单测试节目.md")
        let line = "This English podcast transcript is used to check the Mac episode menu."
        let original = """
        ---
        kind: "播客"
        spark_subtitles: true
        spark_transcript_sha256: \(LibraryWriter.hash(line))
        spark_summary: pending
        ---

        # 菜单测试节目

        ## 整理稿

        \(line)
        """ + "\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let unverifiedFile = root.appendingPathComponent("未核验菜单测试节目.md")
        let unverifiedText = original.replacingOccurrences(of: "菜单测试节目", with: "未核验菜单测试节目")
            .replacingOccurrences(of: LibraryWriter.hash(line), with: "unverified")
        try unverifiedText.write(to: unverifiedFile, atomically: true, encoding: .utf8)
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let article = try #require(library.articles.first { $0.title == "菜单测试节目" })
        let unverified = try #require(library.articles.first { $0.title == "未核验菜单测试节目" })
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkFinish13MenuTest." + UUID().uuidString)))
        let workspace = Workspace(local: library, defaults: defaults)
        let jobs = try #require(workspace.jobs)
        let menu = EpisodeSupplementMenu()
        #expect(menu.actions(for: article, in: workspace) == [.summary, .translate])
        let nonPodcast = try #require(library.articles.first { $0.kind != "播客" })
        #expect(menu.actions(for: nonPodcast, in: workspace).isEmpty)

        jobs.episodeProvider = .router
        #expect(menu.actions(for: unverified, in: workspace).contains(.summary))
        menu.request(.summary, articleID: unverified.id, in: workspace)
        #expect(menu.confirmation == nil && !jobs.busy && menu.result?.contains("改用本机模型") == true)
        menu.request(.summary, articleID: article.id, in: workspace)
        #expect(menu.confirmation == nil && !jobs.busy && menu.result?.contains("填写模型名称") == true)
        jobs.episodeCloudModels = [ModelService.router.rawValue: "fixture-model"]
        menu.request(.summary, articleID: article.id, in: workspace)
        let first = try #require(menu.confirmation)
        #expect(first.disclosure.contains("fixture-model") && first.disclosure.contains("转写正文"))
        #expect(!jobs.busy && menu.running == nil)
        menu.confirmation = nil
        menu.confirm(first, in: workspace)
        #expect(!jobs.busy && menu.running == nil)

        menu.request(.translate, articleID: article.id, in: workspace)
        let outdated = try #require(menu.confirmation)
        #expect(outdated.id != first.id && outdated.action == .translate)
        jobs.episodeCloudModels = [ModelService.router.rawValue: "unexpected-change"]
        menu.confirm(outdated, in: workspace)
        #expect(!jobs.busy && menu.result?.contains("已变化") == true)

        // Change only the temporary fixture so the real backend fails its file check before accessing any model.
        let edited = original + "\n保留这次编辑。"
        try edited.write(to: file, atomically: true, encoding: .utf8)
        menu.request(.translate, articleID: article.id, in: workspace)
        let approved = try #require(menu.confirmation)
        #expect(!jobs.busy)
        menu.confirm(approved, in: workspace)
        #expect(jobs.busy && menu.running === jobs && !jobs.importProgress.isEmpty)
        await jobs.task?.value
        menu.finishIfIdle()
        #expect(menu.running == nil && menu.result == jobs.importSummary && !jobs.importSummary.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == edited)

        jobs.episodeProvider = .local
        menu.request(.summary, articleID: article.id, in: workspace)
        #expect(menu.confirmation == nil && jobs.busy && menu.running === jobs)
        await jobs.task?.value
        menu.finishIfIdle()
        #expect(menu.running == nil && menu.result == jobs.importSummary && !jobs.importSummary.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == edited)
    }
}
