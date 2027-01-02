import Darwin
import Foundation
import Testing
@testable import SparkMac

struct ArchiveDestinationTests {
    @Test(arguments: [true, false])
    func reopenAndDisambiguate(nested: Bool) async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(nested ? root : root.appendingPathComponent("Spark"))
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let prefix = nested ? "Spark/" : ""
        let day = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12)))
        for (kind, folder) in [("信息","信息/AI Lab"), ("播客","播客/AI Lab"), ("会议","会议/AI/Lab"),
                               ("随手记","随手记/2026"), ("论文","论文/2026"), ("剪藏","剪藏/2026"),
                               ("报告","报告/复盘"), ("简报","报告/简报")] {
            let path = LibraryWriter.path(library, kind: kind, title: "20261202_测试 /  链接?#[^].MD", source: "AI/Lab", date: day)
            #expect(path == prefix + folder + "/20261202_测试 链接.md")
            try LibraryWriter.write(location, path: path, text: LibraryWriter.document("标题 " + kind, kind: kind, source: "AI Lab", body: "内容"))
        }
        let stale = LibraryWriter.path(library, kind: "剪藏", title: "测试 链接", date: day)
        #expect(stale == prefix + "剪藏/2026/20261202_测试 链接（1200）.md")
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(reopened.articles.count == 8)
        for item in reopened.articles { #expect(item.title == "标题 " + item.kind) }
        let second = LibraryWriter.path(reopened, kind: "剪藏", title: "测试 链接", date: day)
        #expect(second == prefix + "剪藏/2026/20261202_测试 链接（1200）.md")
        let long = LibraryWriter.path(reopened, kind: "会议", title: String(repeating: "🎙", count: 80), source: "../保险箱", date: day)
        #expect(long.hasPrefix(prefix + "会议/手动收录/"))
        #expect((long as NSString).lastPathComponent.utf8.count <= 255)
        #expect(LibraryWriter.path(reopened, kind: "报告", title: "研究", reportType: "专题研究", date: day)
                    == prefix + "报告/专题研究/20261202_研究.md")
        #expect(LibraryWriter.periodPath(reopened, weekly: false, stamp: "2026-12-02")
                    == prefix + "报告/简报/20261202_今日简报.md")
    }

    @Test func newYearKeepsOldCapturesAndNumbersOnlyTheNewFolder() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let calendar = Calendar(identifier: .gregorian)
        let date = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        for (kind, oldFolder) in [("随手记", "笔记"), ("论文", "论文"), ("剪藏", "剪藏")] {
            let old = "Spark/" + oldFolder + "/20270101_同题.md"
            try LibraryWriter.write(location, path: old, text: "# 旧稿")
            let library = try await LocalLibrary.load(LocalLibrary.scan(location))
            let destination = LibraryWriter.archiveDestination(library, kind: kind, title: "同题", date: date)
            let stem = "Spark/" + kind + "/2027/20270101_同题"
            #expect(try destination.create("# 第一篇") == stem + ".md")
            #expect(try destination.create("# 第二篇") == stem + "（" + LibraryWriter.hash("# 第二篇").prefix(8) + "）.md")
            #expect(try LibraryWriter.latest(location, path: old) == "# 旧稿")
            #expect(try LibraryWriter.latest(location, path: stem + ".md") == "# 第一篇")
        }
    }

    @Test func manualConferenceValidatesEveryLevelAndRejectsSymlinks() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        func destination(_ source: String) -> LibraryWriter.ArchiveDestination {
            LibraryWriter.archiveDestination(library, kind: "会议", title: "合成报告", source: source)
        }
        #expect(destination("大会 / 2026 / 系统.app / 分场").path.hasPrefix("Spark/会议/大会/2026/系统_app/分场/"))
        for source in ["/绝对路径", "大会//系统", "大会/../旁路", "大会/ .隐藏 /系统", "大会/保险箱/系统",
                       "大会/废纸篓", "大会/回收站/系统", "大会/分场\\旁路", "大会/分场\0旁路"] {
            #expect(destination(source).path.hasPrefix("Spark/会议/手动收录/"))
        }
        let outside = try WorkflowTests().root()
        let parent = root.appendingPathComponent("Spark/会议/大会")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: parent.appendingPathComponent("跳转"), withDestinationURL: outside)
        #expect(throws: LibraryIssue.self) { try destination("大会/跳转/分场").create("# 合成稿") }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("分场").path))
    }

    @Test func exclusiveCreateRetriesInTheSameAttachmentFolder() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let destination = LibraryWriter.archiveDestination(library, kind: "会议", title: "同名", source: "合成会议")
        let original = destination.path
        try LibraryWriter.write(location, path: original, text: "# 原稿")
        let preview = destination.path
        let stem = String(original.dropLast(3))
        #expect(preview.hasPrefix(stem + "（") && DistinctName.matches((preview as NSString).lastPathComponent, stem: (stem as NSString).lastPathComponent))

        let asset = OfflineCapture.Asset(data: Data("合成附件".utf8), ext: "pdf")
        try OfflineCapture.store(asset, at: preview, library: library)
        let newText = "# 新稿\n\n[附件](<\(asset.name)>)"
        var attemptedNames: [String] = []
        let saved = try destination.create(newText, rename: .init { directory, staged, name in
            attemptedNames.append(name)
            if attemptedNames.count == 1 {
                try LibraryWriter.write(location, path: preview, text: "# 并发稿")
            }
            return renameatx_np(directory, staged, directory, name, UInt32(RENAME_EXCL))
        })
        #expect(saved != preview && saved.hasPrefix(stem + "（"))
        #expect(attemptedNames == [preview, saved].map { ($0 as NSString).lastPathComponent })
        #expect(try LibraryWriter.latest(location, path: original) == "# 原稿")
        #expect(try LibraryWriter.latest(location, path: preview) == "# 并发稿")
        #expect(try LibraryWriter.latest(location, path: saved) == newText)
        let folder = root.appendingPathComponent(saved).deletingLastPathComponent()
        #expect(try Data(contentsOf: folder.appendingPathComponent(asset.name)) == asset.data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 4)
    }

    @Test func writeFailureDoesNotAllocateAnotherName() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let destination = LibraryWriter.archiveDestination(library, kind: "随手记", title: "写入失败")
        let path = destination.path
        var attempts = 0
        #expect(throws: LibraryIssue.self) {
            try destination.create("# 草稿", rename: .init { _, _, _ in
                attempts += 1
                errno = EIO
                return -1
            })
        }
        #expect(attempts == 1)
        #expect(destination.path == path)

        try LibraryWriter.write(location, path: path, text: "# 磁盘上的新版本")
        #expect(throws: LibraryWriter.Conflict.self) {
            try LibraryWriter.write(location, path: path, text: "# 本机编辑", expected: "# 旧版本")
        }
        #expect(try LibraryWriter.latest(location, path: path) == "# 磁盘上的新版本")
        let folder = root.appendingPathComponent(path).deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [(path as NSString).lastPathComponent])
    }

    @Test @MainActor func fetchedPageKeepsDraftTitleAndCategorySources() throws {
        let url = try #require(URL(string: "https://example.invalid/article"))
        var drafts = LibraryTools.Drafts()
        for (kind, name) in [("会议", " 合成会议 "), ("播客", "合成节目"), ("信息", "合成来源")] {
            drafts.capture.sourceNames[kind] = name
        }
        #expect(drafts.hasChanges)
        drafts.capture.title = "手填标题"
        drafts.capture.applyPage(.init(title: "网页标题", markdown: "合成网页正文", url: url))
        #expect(drafts.capture.title == "手填标题")
        #expect(drafts.capture.body == "合成网页正文")
        #expect(drafts.capture.address == url.absoluteString)
        #expect(drafts.capture.source(for: "会议") == "合成会议")
        #expect(drafts.capture.source(for: "播客") == "合成节目")
        #expect(drafts.capture.source(for: "信息") == "合成来源")
        #expect(drafts.capture.source(for: "剪藏") == url.host)
    }
}
