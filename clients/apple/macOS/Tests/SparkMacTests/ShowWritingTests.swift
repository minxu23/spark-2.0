import Foundation
import Testing
@testable import SparkMac

/// Every programme, episode and answer here is made up. No model is called.
@MainActor
struct ShowWritingTests {
    private let folder = "Spark/播客/示例节目"
    private let overview = """
        ### 内容总结
        讲示例内容。

        ### 长期主线
        #### 甲线
        说甲。

        ### 主题索引
        主题：甲线
        - 【1】
        - 【2】
        - 【99】
        """

    private func note(_ title: String, quote: String, points: String) -> String {
        "---\ntitle: \"\(title)\"\nkind: \"播客\"\nsource: \"示例节目\"\n资料分类: \"访谈与对谈\"\n---\n\n# \(title)\n\n> \(quote)\n\n## 本期要点\n\n- \(points)\n\n## 整理稿\n\n不该发送的整理稿正文。\n"
    }

    private func write(_ location: LibraryLocation, _ path: String, _ text: String) throws {
        let url = location.folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ location: LibraryLocation, _ path: String) throws -> String {
        try String(contentsOf: location.folder.appendingPathComponent(path), encoding: .utf8)
    }

    private struct Desk {
        let workspace: Workspace, jobs: LibraryJobs, location: LibraryLocation
        /// Stands in for the trash of the Mac.
        var bin: URL { location.folder.appendingPathExtension("bin") }
        var binned: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: bin.path)) ?? []).sorted() }
    }

    private func desk(_ files: [(String, String)] = []) async throws -> Desk {
        let location = try LibraryLocation(WorkflowTests().root())
        try write(location, folder + "/20260101_第一期.md", note("第一期", quote: "第一期一句话", points: "第一期的要点"))
        try write(location, folder + "/20260201_第二期.md", note("第二期", quote: "第二期一句话", points: "第二期的要点"))
        try write(location, folder + "/20260301_没有小结.md", "---\ntitle: \"没有小结\"\nkind: \"播客\"\nsource: \"示例节目\"\n---\n\n# 没有小结\n\n正文。\n")
        for (path, text) in files { try write(location, path, text) }
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let defaults = try #require(UserDefaults(suiteName: testSuite("ShowWriting-\(UUID())")))
        let workspace = Workspace(quietDay: false, local: library, defaults: defaults)
        let jobs = try #require(workspace.jobs)
        jobs.modelRoutes["report"] = ModelService.router.rawValue
        jobs.modelRoutes["report." + ModelService.router.rawValue] = "example/report"
        return Desk(workspace: workspace, jobs: jobs, location: location)
    }

    private func plan(_ desk: Desk, _ writing: ShowWriting) throws -> ShowPlan? {
        let show = try #require(ShowSummary(articles: desk.workspace.articles, folder: folder))
        return ShowPlan.make(writing, show: show, articles: desk.workspace.articles, library: desk.workspace.local!)
    }

    private func run(_ desk: Desk, _ plan: ShowPlan, answer: @escaping @Sendable (String) async throws -> String) async -> String? {
        let bin = desk.bin
        return await withCheckedContinuation { continuation in
            desk.jobs.writeAboutShow(plan, workspace: desk.workspace, approval: desk.jobs.meetingTarget, ask: answer, discard: { url in
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
            }) {
                continuation.resume(returning: $0)
            }
        }
    }

    @Test func notesOfEveryShapeAreRead() {
        let migrated = ShowSummary.read("# 题\n\n> 一句话\n\n## 本期要点\n\n- 要点 [链接](https://example.invalid)\n\n## 观点与分歧\n\n分歧\n\n## 整理稿\n\n正文")
        #expect(migrated.line == "一句话" && migrated.notes == "要点 链接\n分歧")
        let own = ShowSummary.read("---\na: 1\n---\n## 单集小结\n\n**导语**\n\n### 要点\n细节\n\n## 原文\n正文")
        #expect(own.line == "导语" && own.notes == "要点\n细节")
        let none = ShowSummary.read("# 题\n\n> 来源：某处\n\n正文")
        #expect(none.line.isEmpty && none.notes.isEmpty)
    }

    @Test func aSummaryIsWrittenBesideNoEpisodeAndCarriedOn() async throws {
        let desk = try await desk()
        defer { try? FileManager.default.removeItem(at: desk.location.folder) }
        let first = try #require(try plan(desk, .summary(full: false)))
        #expect(!first.isUpdate && first.sent == 2)
        #expect(first.prompt.contains("第二期的要点") && !first.prompt.contains("不该发送") && !first.prompt.contains("没有小结"))
        let answer = overview
        let path = try #require(await run(desk, first) { _ in answer })
        #expect(path == folder + "/示例节目.md" && desk.jobs.importSummary == "已保存 示例节目.md")
        let text = try read(desk.location, path)
        #expect(text.contains("资料分类: \"节目综述\"") && text.contains("## 节目总结") && text.contains("## 全部单集（共 3 期）"))
        #expect(text.contains("- [第二期](<20260201_第二期.md>)") && !text.contains("【99】"))
        #expect(ShowSummary.untouched(text))
        // It is found as the summary of the programme, and is no episode of it.
        let page = try #require(ShowPlan.summary(desk.workspace.articles, folder: folder))
        #expect(page.isShowSummary && page.showName == "示例节目")
        let shelf = desk.workspace.articles.filter { $0.kind == "播客" && !$0.isAbout }
        #expect(shelf.count == 3)
        #expect(PhoneExport.place(path, isOverview: false, material: page.meta.materialClass)?.role == "overview")
        #expect(ShowSummary.Page(text).topics(in: first.show).map(\.name) == ["甲线"])
        // Nothing new: nothing to send.
        #expect(try plan(desk, .summary(full: false)) == nil)
        #expect(try plan(desk, .summary(full: true))?.isUpdate == false)

        try write(desk.location, folder + "/20260401_第三期.md", note("第三期", quote: "第三期一句话", points: "第三期的要点"))
        let library = try await LocalLibrary.load(LocalLibrary.scan(desk.location), replacing: try #require(desk.workspace.local))
        desk.workspace.reload(library)
        let update = try #require(try plan(desk, .summary(full: false)))
        #expect(update.isUpdate && update.sent == 1)
        #expect(update.prompt.contains("第三期的要点") && !update.prompt.contains("第一期的要点") && update.prompt.contains("说甲。"))
        let id = try #require(text.firstMatch(of: /spark_id: ([0-9a-f\-]+)/)).1
        #expect(await run(desk, update) { _ in answer } == path)
        let next = try read(desk.location, path)
        #expect(next.contains("spark_id: " + id) && next.contains("第三期") && ShowSummary.untouched(next))
    }

    @Test func anEpisodeNotedLaterAndNumbersInTheTextAreTakenUp() async throws {
        let desk = try await desk()
        defer { try? FileManager.default.removeItem(at: desk.location.folder) }
        let first = try #require(try plan(desk, .summary(full: false)))
        let answer = "### 内容总结\n如【1】所说【42】。\n\n### 长期主线\n#### 甲线\n见【2】。\n\n### 主题索引\n主题：甲线\n- 【1】【2】"
        let path = try #require(await run(desk, first) { _ in answer })
        let text = try read(desk.location, path)
        #expect(text.contains("如[第二期](<20260201_第二期.md>)所说。") && text.contains("见[第一期](<20260101_第一期.md>)。"))
        #expect(!text.contains("【") && ShowSummary.Page(text).topics(in: first.show).first?.ids.count == 2)
        #expect(text.contains("依据 2 期的小结生成"))

        try write(desk.location, folder + "/20260301_没有小结.md", note("没有小结", quote: "后来的一句话", points: "后来补上的要点"))
        desk.workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(desk.location), replacing: desk.workspace.local!))
        let update = try #require(try plan(desk, .summary(full: false)))
        #expect(update.isUpdate && update.sent == 1 && update.prompt.contains("后来补上的要点"))
        #expect(update.prompt.contains("《第二期》") && !update.prompt.contains("20260201_第二期.md"))
        // The themes stay when the new answer brings no index.
        let bare = "### 内容总结\n新。\n\n### 长期主线\n#### 甲线\n新。"
        #expect(await run(desk, update) { _ in bare } == path)
        let next = try read(desk.location, path)
        #expect(next.contains("并入 1 期") && ShowSummary.Page(next).topics(in: update.show).first?.ids.count == 2)

        let ids = Set(update.show.material.map(\.id))
        let roundup = try #require(try plan(desk, .roundup(topic: "乙", episodes: ids)))
        let themed = "### 主题综述\n【1】与【9】不同。"
        let page = try read(desk.location, try #require(await run(desk, roundup) { _ in themed }))
        #expect(page.contains("[没有小结](<../20260301_没有小结.md>)与不同。") && !page.contains("【"))
    }

    @Test func whatThePersonMarkedOrWroteIsNotSent() async throws {
        let text = """
            # 题

            > ==划过的引文==[^note-1]

            ## 本期要点

            - ==划过的要点==[^note-2] %%藏起的话%% <!-- 注释
            还在注释里 -->
            - a != b 与 c == d
            [^note-2]: 我的批注
            批注第二行

            ## 观点与分歧

            分歧^[行内批注]
            %%没有收尾的话
            后面也是
            """
        let found = ShowSummary.read(text)
        #expect(found.line == "划过的引文")
        #expect(found.notes == "划过的要点\na != b 与 c == d\n分歧")

        let old = "---\ntitle: \"示例节目\"\n资料分类: \"节目综述\"\n---\n\n## 节目总结\n\n### 内容总结\n==旧的要点==[^note-1] %%私下的话%%\n\n### 长期主线\n旧线。\n\n## 全部单集（共 1 期）\n\n- [第一期](20260101_第一期.md) —— 第一期一句话\n\n[^note-1]: 我的批注\n"
        let desk = try await desk([(folder + "/节目总结.md", old)])
        defer { try? FileManager.default.removeItem(at: desk.location.folder) }
        let update = try #require(try plan(desk, .summary(full: false)))
        #expect(update.isUpdate && update.prompt.contains("旧的要点"))
        for private_ in ["私下的话", "我的批注", "==旧", "[^note"] { #expect(!update.prompt.contains(private_), "\(private_)") }
    }

    @Test func theDayIsThatOfTheLocalCalendar() throws {
        let east = try #require(TimeZone(identifier: "Asia/Shanghai")), west = try #require(TimeZone(identifier: "America/Los_Angeles"))
        for zone in [east, west] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 1)))
            #expect(ShowSummary.day(midnight, in: zone) == "2026-03-01")
        }
        // As the app reads a day without a time.
        let published = try #require(Article.contentDate(["published": "2026-03-01"], ""))
        #expect(ShowSummary.day(published) == "2026-03-01")
    }

    @Test func anEpisodeNotSentYetIsOfferedAgain() async throws {
        let many = (1...301).map { number in
            let title = String(format: "长节目%03d", number)
            return (folder + "/2025\(String(format: "%02d%02d", (number - 1) / 28 % 12 + 1, (number - 1) % 28 + 1))_\(title).md",
                    note(title, quote: "一句话", points: "要点"))
        }
        let desk = try await desk(many)
        defer { try? FileManager.default.removeItem(at: desk.location.folder) }
        let first = try #require(try plan(desk, .summary(full: false)))
        let total = first.show.material.count
        #expect(total == 303 && first.sent == 300 && first.merged.count == 300)
        let answer = overview
        let path = try #require(await run(desk, first) { _ in answer })
        let update = try #require(try plan(desk, .summary(full: false)))
        #expect(update.isUpdate && update.sent == 3 && update.merged.count == 303)
        #expect(await run(desk, update) { _ in answer } == path)
        #expect(try plan(desk, .summary(full: false)) == nil)
    }

    @Test func theSourceAndTheLengthsStandOnThePage() async throws {
        #expect(ShowSummary.length(591) == "9:51" && ShowSummary.length(3725) == "1:02:05" && ShowSummary.length(8) == "0:08")
        #expect(ShowSummary.page(of: URL(string: "https://www.youtube.com/feeds/videos.xml?playlist_id=PL-x")!)
                == "https://www.youtube.com/playlist?list=PL-x")
        #expect(ShowSummary.page(of: URL(string: "https://feeds.example.invalid/show")!) == "https://feeds.example.invalid/show")
        let old = "---\ntitle: \"示例节目\"\nkind: \"播客\"\n资料分类: \"节目综述\"\n---\n\n# 示例节目\n\n> 来源：https://example.invalid/list  \n> 共 2 期\n\n## 节目总结\n\n旧的。\n"
        let desk = try await desk([(folder + "/节目总结.md", old)])
        let first = try #require(try plan(desk, .summary(full: true)))
        #expect(first.prompt.contains("话题不同就分开成线") && first.prompt.contains("不要成串罗列标题"))
        let answer = overview
        let path = try #require(await run(desk, first) { _ in answer })
        #expect(try read(desk.location, path).contains("> 来源：https://example.invalid/list"))
    }

    private func summary(_ body: String, extra: String = "") -> String {
        "---\ntitle: \"示例节目\"\nkind: \"播客\"\nsource: \"示例节目\"\n资料分类: \"节目综述\"\n\(extra)---\n\n# 示例节目\n\n## 节目总结\n\n### 内容总结\n\(body)\n\n### 长期主线\n旧线。\n\n## 全部单集（共 1 期）\n\n- 01-01 · [第一期](20260101_第一期.md)（10 分钟） —— 第一期一句话\n"
    }

    @Test func theOlderSummaryGoesToTheTrashAndTheNewOneBearsTheNameOfTheProgramme() async throws {
        let desk = try await desk([(folder + "/节目总结.md", summary("旧。")), (folder + "/节目总结_2.md", summary("较新。"))])
        defer { for url in [desk.location.folder, desk.bin] { try? FileManager.default.removeItem(at: url) } }
        let update = try #require(try plan(desk, .summary(full: false)))
        let answer = overview
        #expect(await run(desk, update) { _ in answer } == folder + "/示例节目.md")
        #expect(desk.binned == ["节目总结.md", "节目总结_2.md"] && desk.jobs.importSummary == "已保存 示例节目.md")
        #expect(ShowPlan.summary(desk.workspace.articles, folder: folder)?.documents.map(\.path) == [folder + "/示例节目.md"])
    }

    @Test func aPageOfSpark1InThatPlaceIsKeptInTheTrash() async throws {
        let old = summary("旧。")
        let desk = try await desk([(folder + "/示例节目.md", old)])
        defer { for url in [desk.location.folder, desk.bin] { try? FileManager.default.removeItem(at: url) } }
        let full = try #require(try plan(desk, .summary(full: true)))
        let answer = overview
        #expect(await run(desk, full) { _ in answer } == folder + "/示例节目.md")
        #expect(desk.binned == ["示例节目（旧节目总结）.md"])
        #expect(try String(contentsOf: desk.bin.appendingPathComponent(desk.binned[0]), encoding: .utf8) == old)
        let written = try read(desk.location, folder + "/示例节目.md")
        #expect(ShowSummary.untouched(written))
    }

    @Test func theUntouchedPageOfThisSparkIsInTheTrashToo() async throws {
        let old = ShowSummary(folder: folder, name: "示例节目", episodes: []).file("示例节目", material: "节目综述", body: "## 节目总结\n\n旧的一份。")
        let desk = try await desk([(folder + "/示例节目.md", old)])
        defer { for url in [desk.location.folder, desk.bin] { try? FileManager.default.removeItem(at: url) } }
        let full = try #require(try plan(desk, .summary(full: true)))
        let answer = overview
        #expect(await run(desk, full) { _ in answer } == folder + "/示例节目.md")
        #expect(desk.binned == ["示例节目（旧节目总结）.md"])
        #expect(try String(contentsOf: desk.bin.appendingPathComponent(desk.binned[0]), encoding: .utf8) == old)
    }

    @Test(arguments: ["划过==这里==。", "starred: true\n", "later: true\n", "link", "edited"])
    func aSummaryThePersonPutSomethingIntoStays(_ what: String) async throws {
        var files: [(String, String)] = [(folder + "/节目总结.md", summary(what.hasPrefix("划") ? what : "旧。", extra: what.hasSuffix("\n") ? what : ""))]
        if what == "link" {
            files.append((folder + "/20260315_引用.md", "---\ntitle: \"引用\"\nkind: \"播客\"\nsource: \"示例节目\"\n---\n\n见[总结](<节目总结.md>)。\n"))
        }
        if what == "edited" {
            let made = ShowSummary(folder: folder, name: "示例节目", episodes: []).file("示例节目", material: "节目综述", body: "## 节目总结\n\n旧。")
            files = [(folder + "/节目总结.md", made + "\n手写一句\n")]
        }
        let desk = try await desk(files)
        defer { for url in [desk.location.folder, desk.bin] { try? FileManager.default.removeItem(at: url) } }
        let old = try read(desk.location, folder + "/节目总结.md")
        let full = try #require(try plan(desk, .summary(full: true)))
        let answer = overview
        #expect(await run(desk, full) { _ in answer } == folder + "/示例节目.md")
        let after = try read(desk.location, folder + "/节目总结.md")
        #expect(desk.binned.isEmpty && after == old)
        #expect(desk.jobs.importSummary.contains("旧稿没有移走：节目总结.md（"), "\(desk.jobs.importSummary)")
    }

    @Test func aMarkedPageInThePlaceOfTheNewOneStopsBeforeAnythingIsSent() async throws {
        let old = summary("划过==这里==。")
        let desk = try await desk([(folder + "/示例节目.md", old)])
        defer { for url in [desk.location.folder, desk.bin] { try? FileManager.default.removeItem(at: url) } }
        let full = try #require(try plan(desk, .summary(full: true)))
        #expect(await run(desk, full) { _ in Issue.record("sent"); return "" } == nil)
        let after = try read(desk.location, folder + "/示例节目.md")
        #expect(desk.binned.isEmpty && after == old && desk.jobs.importSummary.contains("请先决定它的去留"))
        let names = try FileManager.default.contentsOfDirectory(atPath: desk.location.folder.appendingPathComponent(folder).path)
        #expect(!names.contains { $0.contains("_2") })
    }

    @Test func anEpisodeOfTheSameNameIsNotWrittenOver() async throws {
        let episode = note("示例节目", quote: "同名单集", points: "要点")
        let desk = try await desk([(folder + "/示例节目.md", episode)])
        defer { for url in [desk.location.folder, desk.bin] { try? FileManager.default.removeItem(at: url) } }
        let first = try #require(try plan(desk, .summary(full: false)))
        let answer = overview
        #expect(await run(desk, first) { _ in answer } == folder + "/示例节目 节目总结.md")
        #expect(try read(desk.location, folder + "/示例节目.md") == episode && desk.binned.isEmpty)
    }

    @Test func linksToAFileAreFound() {
        let path = "播客/节目/节目总结.md"
        for (text, from) in [("[a](<节目总结.md>)", "播客/节目/x.md"), ("[a](%E8%8A%82%E7%9B%AE%E6%80%BB%E7%BB%93.md)", "播客/节目/x.md"),
                             ("[a](<../节目总结.md>)", "播客/节目/专题/x.md"), ("[[播客/节目/节目总结]]", "y.md"), ("[[节目总结|看]]", "播客/节目/x.md")] {
            #expect(ShowSummary.links(text, from: from, to: path), "\(text)")
        }
        #expect(!ShowSummary.links("[a](节目总结.md) [[节目总结]]", from: "播客/别的/x.md", to: path))
    }

    @Test func roundupsAreNamedAndNeverOverwritten() async throws {
        let desk = try await desk()
        defer { try? FileManager.default.removeItem(at: desk.location.folder) }
        let show = try #require(ShowSummary(articles: desk.workspace.articles, folder: folder))
        let ids = Set(show.material.map(\.id))
        #expect(try plan(desk, .roundup(topic: "", episodes: [show.material[0].id])) == nil)
        let chosen = try #require(try plan(desk, .roundup(topic: "", episodes: ids)))
        #expect(chosen.sent == 2 && chosen.prompt.contains("标题：xxx"))
        let answer = "标题：共同的问题\n\n### 主题综述\n两期都谈。"
        let path = try #require(await run(desk, chosen) { _ in answer })
        #expect(path == folder + "/专题/共同的问题.md")
        let text = try read(desk.location, path)
        #expect(text.contains("资料分类: \"专题综述\"") && text.contains("### 包含的期数") && text.contains("- [第一期](<../20260101_第一期.md>)"))
        #expect(!text.contains("标题："))
        let article = try #require(desk.workspace.articles.first { $0.documents.first?.path == path })
        #expect(article.isRoundup && article.showFolder == folder)
        #expect(PhoneExport.place(path, isOverview: false, material: article.meta.materialClass)?.role == "theme")
        let again = await run(desk, chosen) { _ in answer }
        #expect(again?.hasPrefix(folder + "/专题/共同的问题（") == true)
        // A programme that 1.0 kept keeps its folder.
        try write(desk.location, folder + "/topics/占位.md", "占位")
        let named = try #require(try plan(desk, .roundup(topic: "甲线: 一/二", episodes: ids)))
        let themed = "### 主题综述\n正文。"
        #expect(await run(desk, named) { _ in themed } == folder + "/topics/甲线 一 二.md")
    }

    @Test func nothingIsWrittenWithoutAWholeAnswerAndTheApprovedModel() async throws {
        let desk = try await desk()
        defer { try? FileManager.default.removeItem(at: desk.location.folder) }
        let first = try #require(try plan(desk, .summary(full: false)))
        #expect(await run(desk, first) { _ in "只有一句话" } == nil)
        #expect(desk.jobs.importSummary.contains("不完整"))
        #expect(await run(desk, first) { _ in throw CancellationError() } == nil)
        let approved = desk.jobs.meetingTarget
        desk.jobs.modelRoutes["report." + ModelService.router.rawValue] = "example/other"
        desk.jobs.writeAboutShow(first, workspace: desk.workspace, approval: approved, ask: { _ in Issue.record("called"); return "" })
        #expect(desk.jobs.importSummary == "模型已变化，请重新确认。" && !desk.jobs.busy)
        #expect(!FileManager.default.fileExists(atPath: desk.location.folder.appendingPathComponent(folder + "/示例节目.md").path))
    }

    @Test func theSheetSaysModelCallsAndPrice() async throws {
        let desk = try await desk()
        defer { try? FileManager.default.removeItem(at: desk.location.folder) }
        let first = try #require(try plan(desk, .summary(full: false)))
        let ledger = ModelUsage.Store(directory: desk.location.folder.appendingPathComponent(".ledger"))
        let unpriced = ShowSummaryCost.text(first, target: desk.jobs.meetingTarget, ledger: ledger)
        #expect(unpriced.contains("example/report") && unpriced.contains("调用 1 次") && unpriced.contains("2 期") && unpriced.contains("无法估算"))
        let priced = ShowSummaryCost.text(first, target: .init(provider: .router, model: "anthropic/claude-sonnet-5.5", podcast: true), ledger: ledger)
        #expect(priced.contains("估计费用约 $0.07，最多约 $0.48"))
        #expect(ShowSummary.tokens("中文abcdefgh") == 4)
    }
}
