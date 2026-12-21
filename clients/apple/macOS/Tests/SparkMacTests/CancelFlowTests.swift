import Foundation
import Testing
@testable import SparkMac

struct CancelFlowTests {
    @Test(arguments: [("仅填标题", ""), ("", "https://example.invalid/article"),
                      ("标题和链接", "https://example.invalid/article")])
    @MainActor func metadataOnlyCaptureReturnsFromSubscriptions(title: String, address: String) {
        var drafts = LibraryTools.Drafts()
        drafts.capture.title = title
        drafts.capture.address = address

        #expect(drafts.capture.body.isEmpty)
        #expect(drafts.hasChanges)
        #expect(drafts.subscriptionReturn(to: "收录") == "收录")
        #expect(drafts.capture.title == title)
        #expect(drafts.capture.address == address)

        drafts.capture = .init()
        #expect(!drafts.hasChanges)
        #expect(drafts.subscriptionReturn(to: "收录") == nil)
    }

    @Test @MainActor func attachmentsAndClearedEditsAreStillDrafts() {
        var drafts = LibraryTools.Drafts()
        let path = "正文.md"
        drafts.originals[path] = "# 原文"
        drafts.edits[path] = "# 原文"
        #expect(!drafts.hasChanges)

        drafts.edits[path] = ""
        #expect(drafts.subscriptionReturn(to: "编辑") == "编辑")
        #expect(drafts.edits[path] == "")
        drafts.edits.removeValue(forKey: path)

        drafts.capture.pdf = .init(data: Data("synthetic".utf8), ext: "pdf")
        #expect(drafts.subscriptionReturn(to: "收录") == "收录")
        #expect(drafts.capture.pdf?.ext == "pdf")
    }

    enum Checkpoint: CaseIterable, Sendable {
        case afterCopy, beforePublication
    }

    @Test(arguments: [false, true], Checkpoint.allCases)
    func cancelledTransferLeavesNoCopyAndCanRetry(restore: Bool, checkpoint: Checkpoint) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SparkCancelFlow-" + UUID().uuidString, isDirectory: true)
        let library = root.appendingPathComponent("资料库", isDirectory: true)
        let backups = root.appendingPathComponent("备份样本", isDirectory: true)
        let output = root.appendingPathComponent("输出", isDirectory: true)
        let path = "笔记/正文.md"
        let content = Data("# 合成文稿\n\n取消与重试。\n".utf8)
        let sourceNote = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: sourceNote.deletingLastPathComponent(), withIntermediateDirectories: true)
        for folder in [backups, output] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        try content.write(to: sourceNote, options: .withoutOverwriting)
        let active = try LibraryLocation(library)
        let readingState = try PropertyListSerialization.data(
            fromPropertyList: [".flags": ["local:" + path: true]], format: .binary, options: 0)
        let source = restore
            ? try await LibraryBackup.transfer(from: active, to: backups, state: readingState, active: active).0
            : active
        let state = restore ? nil : readingState
        let existing = output.appendingPathComponent("已有文件.md")
        let sentinel = Data("# 已有文件\n".utf8)
        try sentinel.write(to: existing, options: .withoutOverwriting)
        let copyID = UUID()

        let cancel: @Sendable () throws -> Void = {
            let names = try FileManager.default.contentsOfDirectory(atPath: output.path)
            #expect(names.count == 2)
            #expect(names.contains { $0.hasPrefix(".spark-copy-") })
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let operation = Task {
            try await LibraryBackup.transfer(
                from: source, to: output, state: state, active: active, copyID: copyID,
                afterCopy: {
                    if checkpoint == .afterCopy { try cancel() }
                },
                beforePublish: checkpoint == .beforePublication ? cancel : nil
            )
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path) == [existing.lastPathComponent])
        #expect(try Data(contentsOf: existing) == sentinel)
        #expect(try Data(contentsOf: sourceNote) == content)
        #expect(try Data(contentsOf: source.folder.appendingPathComponent(path)) == content)

        let (copy, restoredState) = try await LibraryBackup.transfer(
            from: source, to: output, state: state, active: active, copyID: copyID
        )
        let expectedName = (restore ? "Spark 恢复 " : "Spark 备份 ") + String(copyID.uuidString.prefix(10))
        #expect(copy.folder.lastPathComponent == expectedName)
        #expect(try Data(contentsOf: copy.folder.appendingPathComponent(path)) == content)
        #expect(try Data(contentsOf: existing) == sentinel)
        #expect(restoredState == (restore ? readingState : Data()))
    }
}
