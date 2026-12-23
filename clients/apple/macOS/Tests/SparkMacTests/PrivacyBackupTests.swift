import CryptoKit
import Foundation
import Testing
@testable import SparkMac

@MainActor
struct PrivacyBackupTests {
    @Test func confirmedBackupAndRestoreUseTheWindowReadingStore() async throws {
        let root = try directory("SparkPrivacyBackup-\(UUID())", in: FileManager.default.temporaryDirectory)
        let active = try directory("笔记库", in: root.folder)
        let target = try directory("备份存放位置", in: root.folder)
        let restoreTarget = try directory("恢复存放位置", in: root.folder)
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkPrivacyBackup-\(UUID())")))
        let document = "资料.md"
        let attachment = "合成附件.pdf"
        let sourceFiles = [
            document: Data("# 资料\n\n用于备份和恢复的合成正文。".utf8),
            attachment: Data("合成附件字节".utf8),
            ".排除.md": Data("不应进入备份".utf8)
        ]
        for (path, data) in sourceFiles {
            try data.write(to: active.folder.appendingPathComponent(path))
        }
        let local = try await LocalLibrary.load(LocalLibrary.scan(active))
        let article = try #require(local.articles.first)
        var journal = ReadingJournal(active, defaults: defaults)
        journal.setFlag("star", article.id, value: true)
        let state = try ReadingJournal.exportState(active, defaults: defaults)

        let request = PrivacyBackupRequest(active: active, backup: nil, destination: target)
        let backup = try await request.transfer(defaults: defaults)
        let catalog = try JSONDecoder().decode(LibraryBackup.Catalog.self, from:
            Data(contentsOf: backup.location.folder.appendingPathComponent(LibraryBackup.manifest)))
        let included = sourceFiles.filter { !$0.key.hasPrefix(".") }
        #expect(catalog.checksums == included.mapValues {
            Data(SHA256.hash(data: $0)).base64EncodedString()
        })
        #expect(catalog.state == state)

        let restore = PrivacyBackupRequest(active: active, backup: backup.location, destination: restoreTarget)
        let copy = try await restore.transfer(defaults: defaults)
        #expect(copy.location != active)
        #expect(copy.readingState == state)
        try ReadingJournal.importState(copy.readingState, into: copy.location, defaults: defaults)
        #expect(ReadingJournal(copy.location, defaults: defaults).flag("star", article.id) == true)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: copy.location.folder.path)) == Set(included.keys))
        for (path, bytes) in included {
            #expect(try Data(contentsOf: copy.location.folder.appendingPathComponent(path)) == bytes)
        }
        for (path, bytes) in sourceFiles {
            #expect(try Data(contentsOf: active.folder.appendingPathComponent(path)) == bytes)
        }
    }

    @Test func confirmationRejectsAReplacedDestination() async throws {
        let root = try directory("SparkPrivacyBackup-\(UUID())", in: FileManager.default.temporaryDirectory)
        let active = try directory("笔记库", in: root.folder)
        let target = try directory("已选择位置", in: root.folder)
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkPrivacyBackup-\(UUID())")))
        let request = PrivacyBackupRequest(active: active, backup: nil, destination: target)
        try FileManager.default.moveItem(at: target.folder, to: root.folder.appendingPathComponent("原目标"))
        let replacement = try directory("已选择位置", in: root.folder)

        await #expect(throws: LibraryIssue.self) {
            _ = try await request.transfer(defaults: defaults)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: replacement.folder.path).isEmpty)
    }

    private func directory(_ name: String, in parent: URL) throws -> LibraryLocation {
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return try LibraryLocation(folder)
    }
}
