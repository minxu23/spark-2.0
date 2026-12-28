import Foundation
import Testing
@testable import SparkMac

@MainActor struct LocalLibraryTests {
    nonisolated private static let sampleRoot = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
        url.deletingLastPathComponent()
    }.appendingPathComponent("test_valut", isDirectory: true)

    @Test(.enabled(if: FileManager.default.fileExists(atPath: sampleRoot.path)))
    func projectSampleLibrary() async throws {
        let root = Self.sampleRoot
        try #require(root.resolvingSymlinksInPath().standardizedFileURL == root.standardizedFileURL)
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let counts = Dictionary(grouping: library.articles, by: \.kind).mapValues { $0.count }
        print("本地测试资料库", counts, "跳过", library.skipped)
        #expect(Set(counts.keys) == ["播客", "会议", "论文", "随手记", "信息", "简报", "剪藏", "报告"])
        #expect(library.skipped == 0)
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("SparkFixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func put(_ name: String, in root: URL, text: String) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func categoryNamesInSourceFoldersDoNotReclassifyDocuments() async throws {
        let root = try fixture()
        try put("Spark/信息/论文/e.md", in: root, text: "# 戊")
        try put("Spark/信息/笔记/a.md", in: root, text: "# 甲")
        try put("Spark/会议/信息跟进/b.md", in: root, text: "# 乙")
        try put("Spark/信息跟进/简报/c.md", in: root, text: "# 丙")
        try put("Spark/笔记/d.md", in: root, text: "---\nkind: 论文\n---\n# 丁")
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let kinds = Dictionary(uniqueKeysWithValues: library.articles.map { ($0.title, $0.kind) })
        #expect(kinds == ["甲":"信息", "乙":"会议", "丙":"简报", "丁":"论文", "戊":"信息"])
    }

    @Test func readsOnlyConfirmedMarkdown() async throws {
        let root = try fixture()
        let original = "---\ntitle: '研究周报'\n---\n# 研究周报\n\n第一段\n\n独有关键词"
        try put("会议/同名.MD", in: root, text: original)
        try put("笔记/同名.markdown", in: root, text: "# 另一篇\n\n茶叶")
        try put("空白.md", in: root, text: "")
        try put("附件.jpg", in: root, text: "无需读取")
        for name in ["保险箱", "回收站", ".obsidian", ".git", "废纸篓"] {
            try put(name + "/隐藏.md", in: root, text: "隐藏内容")
        }
        let outside = try fixture()
        try put("外部.md", in: outside, text: "外部")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("链接"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("链接.md"),
                                                   withDestinationURL: outside.appendingPathComponent("外部.md"))
        let preview = try await LocalLibrary.scan(LibraryLocation(root))
        #expect(preview.files.count == 3)
        #expect(preview.attachments == 1)
        try put("随后新增.md", in: root, text: "下次刷新")
        let library = try await LocalLibrary.load(preview)
        let workspace = Workspace(local: library)
        #expect(workspace.articles.count == 3)
        #expect(Set(workspace.articles.map(\.id)).count == 3)
        #expect(workspace.articles.allSatisfy { $0.place == "本机" })
        #expect(workspace.previewMaterials.isEmpty)
        #expect(!workspace.canResume)
        workspace.shelfQuery = "独有关键词"
        let note = try #require(workspace.shelfItems.first)
        #expect(note.title == "研究周报")
        #expect(note.kind == "会议")
        #expect(note.sections == ["第一段", "独有关键词"])
        workspace.open(note)
        #expect(workspace.selected?.title == "研究周报")
        #expect(try String(contentsOf: root.appendingPathComponent("会议/同名.MD"), encoding: .utf8) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("会议").path) == ["同名.MD"])
    }

    @Test func refusesReplacedDirectory() async throws {
        let folder = try fixture()
        let old = try LibraryLocation(folder)
        let preview = try await LocalLibrary.scan(old)
        let empty = try await LocalLibrary.load(preview)
        #expect(empty.articles.isEmpty)
        try FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("old"))
        await #expect(throws: LibraryIssue.self) { try await LocalLibrary.scan(old) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await #expect(throws: LibraryIssue.self) { try await LocalLibrary.load(preview) }
    }

    @Test func badFilesAndLinksAreSkipped() async throws {
        let root = try fixture()
        try put("普通.md", in: root, text: "本机文稿")
        try put("文件夹/原文.md", in: root, text: "原文")
        try Data([0xFF, 0xFF]).write(to: root.appendingPathComponent("非文本.md"))
        let preview = try await LocalLibrary.scan(LibraryLocation(root))
        let dir = root.appendingPathComponent("文件夹")
        let new = root.appendingPathComponent("保存原件")
        try FileManager.default.moveItem(at: dir, to: new)
        try FileManager.default.createSymbolicLink(at: dir, withDestinationURL: new)
        let library = try await LocalLibrary.load(preview)
        #expect(library.articles.map(\.title) == ["普通"])
        #expect(library.skipped == 2)
    }

    private func waitForChange(_ session: LibrarySession) async throws {
        for _ in 0..<400 {
            switch session.phase {
            case .loading, .scanning: try await Task.sleep(for: .milliseconds(10))
            default: return
            }
        }
        Issue.record("检查或打开文件夹超时")
    }

    @Test func comingToTheFrontReadsNewFiles() async throws {
        let root = try fixture()
        try put("资料.md", in: root, text: "# 第一篇")
        let prefs = try #require(UserDefaults(suiteName: testSuite("SparkLocalTests." + UUID().uuidString)))
        let session = LibrarySession(defaults: prefs)
        session.inspect(root)
        try await waitForChange(session)
        session.confirm()
        try await waitForChange(session)
        let before = try #require(session.workspace.local?.generation)
        session.catchUp()
        await session.catchingUp?.value
        #expect(session.workspace.local?.generation == before)
        try put("报告/简报/20261226 信息简报：测试.md", in: root, text: "# 信息简报：测试")
        session.catchUp()
        await session.catchingUp?.value
        #expect(session.phase == nil)
        #expect(session.workspace.articles.filter { $0.kind == "简报" }.map(\.title) == ["信息简报：测试"])
    }

    @Test func watchTellsOfAnotherProgramsFiles() async throws {
        #expect(LibraryWatch.matters("报告/简报/a.md") && LibraryWatch.matters("论文/attachments/a.pdf"))
        #expect(!LibraryWatch.matters(".related.json") && !LibraryWatch.matters("播客/x/logs/task.log"))
        #expect(!LibraryWatch.matters(".summary-backups/a.md"))
        let root = try fixture()
        let (changes, told) = AsyncStream<Void>.makeStream()
        let watch = try #require(LibraryWatch(root, latency: 0.2) { told.yield() })
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/cp")
        other.arguments = ["/etc/hosts", root.appendingPathComponent("新增.md").path]
        try other.run()
        other.waitUntilExit()
        let limit = Task { try await Task.sleep(for: .seconds(10)); told.finish() }
        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() != nil)
        limit.cancel()
        withExtendedLifetime(watch) {}
    }

    @Test func cancelRestoreSwitchAndRefresh() async throws {
        let root = try fixture()
        try put("资料.md", in: root, text: "# 第一篇")
        let prefs = try #require(UserDefaults(suiteName: testSuite("SparkLocalTests." + UUID().uuidString)))
        let session = LibrarySession(defaults: prefs)
        #expect(session.welcome)
        session.inspect(root)
        try await waitForChange(session)
        guard case .confirm = session.phase else { Issue.record("未弹出确认"); return }
        #expect(!session.workspace.isLocal)
        #expect(prefs.data(forKey: LibrarySession.key) == nil)
        session.cancel()
        session.inspect(root)
        try await waitForChange(session)
        session.confirm()
        try await waitForChange(session)
        #expect(!session.welcome && session.workspace.route.space == .today)
        #expect(session.workspace.articles.map(\.title) == ["第一篇"])
        let reopened = LibrarySession(defaults: prefs)
        reopened.restore()
        try await waitForChange(reopened)
        #expect(reopened.workspace.articles.map(\.title) == ["第一篇"])
        try put("新增.md", in: root, text: "另一篇")
        reopened.refresh()
        try await waitForChange(reopened)
        #expect(reopened.workspace.articles.count == 2)
        let next = try fixture()
        reopened.inspect(next)
        try await waitForChange(reopened)
        reopened.cancel()
        #expect(reopened.workspace.articles.count == 2)
        reopened.inspect(next)
        try await waitForChange(reopened)
        reopened.confirm()
        try await waitForChange(reopened)
        let nextLocation = try LibraryLocation(next)
        #expect(reopened.workspace.local?.location == nextLocation)
        #expect(reopened.workspace.articles.isEmpty)
        reopened.showDemo()
        #expect(prefs.data(forKey: LibrarySession.key) == nil)
        #expect(!reopened.workspace.isLocal)
    }

    @Test func legacyGroupingAndScope() async throws {
        let root = try fixture()
        try put("私人笔记.md", in: root, text: "其他目录不应加载")
        try put("Spark/剪藏/索引.md", in: root, text: "自动索引")
        try put("Spark/笔记/收件箱.md", in: root, text: "# 本周小记")
        try put("Spark/Quiet/notes/a.md", in: root, text: "---\nstarred: true\nlater: 2026-09-01\n---\n# 小结\n\n小结段落")
        try put("Spark/Quiet/transcripts/a.md", in: root, text: "# 文字记录\n\n后半部分")
        try put("Spark/Quiet/.manifest.json", in: root, text: #"""
        {"content_type":"series","entries":{
          "a":{"ok":true,"entry":{"title":"这一集"},"note_relative_path":"notes/a.md","relative_path":"transcripts/a.md"},
          "b":{"ok":true,"relative_path":"../../私人笔记.md"}
        }}
        """#)
        try put("Spark/.tags.json", in: root, text: #"""
        {"version":1,"aliases":{"DIY":"动手做"},"docs":{"Quiet/notes/a.md":["DIY"]}}
        """#)
        try put("Spark/.remarks.json", in:root, text:#"{"items":{"a":{"folder":"Quiet","note":"节目备注"}}}"#)
        try put("output/复盘/一周.md", in: root, text: "一周回顾")
        let preview = try await LocalLibrary.scan(LibraryLocation(root))
        #expect(preview.files.count == 4)
        let library = try await LocalLibrary.load(preview)
        #expect(library.articles.count == 3)
        let episode = try #require(library.articles.first { $0.kind == "播客" })
        #expect(episode.title == "这一集")
        #expect(episode.remark == "节目备注")
        #expect(episode.parts.map(\.label) == ["小结","文字记录"])
        #expect(episode.matches("动手做"))
        #expect(episode.matches("DIY"))
        #expect(episode.tags == ["动手做"])
        #expect(episode.matches("后半部分"))
        #expect(episode.wasLater && episode.wasStarred)
        #expect(library.articles.contains { $0.kind == "报告" })
        let standalone = try await LocalLibrary.scan(LibraryLocation(root.appendingPathComponent("Spark")))
        let content = try await LocalLibrary.load(standalone)
        #expect(content.articles.count == 2)
        #expect(content.articles.contains { $0.title == episode.title })
    }

    @Test func legacyOverviewAndAbstract() async throws {
        let root = try fixture()
        try put("Spark/Quiet/.manifest.json", in: root, text: #"{"content_type":"series","entries":{}}"#)
        try put("Spark/Quiet/Quiet.md", in: root, text: "# Quiet\n\n> 来源：样例\n\n### 节目总结\n这里是内容。")
        try put("Spark/剪藏/一篇.md", in: root, text: "---\nsource: 原杂志\ntldr: 真正的摘要\n---\n# 标题\n\n- 发布时间：昨天\n\n正文")
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let show = try #require(library.articles.first { $0.kind == "播客" })
        #expect(show.source == "Quiet")
        #expect(show.summary == "这里是内容。")
        #expect(show.sections.suffix(2) == ["### 节目总结", "这里是内容。"])
        let clip = try #require(library.articles.first { $0.kind == "剪藏" })
        #expect(clip.source == "原杂志")
        #expect(clip.summary == "真正的摘要")
    }

    // 仅在显式指定旧工程 fixture-vault 的隔离副本时运行。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_LEGACY_FIXTURE"] != nil))
    func legacySample() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_LEGACY_FIXTURE"])
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let preview = try await LocalLibrary.scan(LibraryLocation(root))
        #expect(preview.files.count == 35)
        let library = try await LocalLibrary.load(preview)
        #expect(library.articles.count == 31)
        #expect(library.skipped == 0)
        let counts = Dictionary(grouping: library.articles, by: \.kind).mapValues { $0.count }
        print("旧版样例库", counts)
        #expect(counts == ["播客": 5, "会议": 3, "论文": 3, "随手记": 3, "信息": 5, "简报": 1, "剪藏": 8, "报告": 3])
        let item = try #require(library.articles.first { $0.title.contains("Keeping a Lab Notebook") })
        #expect(item.parts.map(\.label) == ["小结", "整理稿", "文字记录"])
        #expect(item.wasLater)
        #expect(item.tags.contains("实验记录"))
        #expect(library.articles.contains { $0.summary.hasPrefix("阳台堆肥靠平衡碳氮") })
    }
}
