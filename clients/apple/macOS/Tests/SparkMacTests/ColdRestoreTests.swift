import CryptoKit
import Foundation
import Testing
@testable import SparkMac

struct ColdRestoreTests {
    enum ReopenTiming: CaseIterable, Sendable {
        case betweenSecondRenameAndEdit
        case afterSecondRenameAndEdit
    }

    @Test(arguments: ReopenTiming.allCases)
    func coldReopenAndRestoreKeepReadingStateWithTheRightDraft(_ timing: ReopenTiming) async throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent("SparkColdRestore-\(UUID())")
        let a = try directory("A", in: sandbox)
        let b = try directory("B", in: sandbox)
        let backups = try directory("备份", in: sandbox)
        let restores = try directory("恢复", in: sandbox)
        let aCache = sandbox.appendingPathComponent("A-Index")
        let bCache = sandbox.appendingPathComponent("B-Index")
        let restoreCache = sandbox.appendingPathComponent("Restore-Index")
        let aSuite = "SparkColdRestore.A.\(UUID())"
        let bSuite = "SparkColdRestore.B.\(UUID())"
        let restoreSuite = "SparkColdRestore.Restore.\(UUID())"
        let aPrefs = try #require(UserDefaults(suiteName: testSuite(aSuite)))
        let bPrefs = try #require(UserDefaults(suiteName: testSuite(bSuite)))
        let restorePrefs = try #require(UserDefaults(suiteName: testSuite(restoreSuite)))
        let aLocation = try LibraryLocation(a)
        let bLocation = try LibraryLocation(b)

        let original = "Spark/剪藏/同名.md"
        let intermediate = "Spark/剪藏/中转.md"
        let final = "Spark/剪藏/归档.md"
        let legacyIndex = "Spark/剪藏/索引.md"
        let oldIndexBody = "# 旧版索引\n\nlegacyindexonly [同名](同名.md)"
        let originalBody = """
            # 同名手稿

            obsoleteamber

            潮汐证词。潮汐证词。

            ==旧版引文==[^note-1]，==旧版引文==[^note-2]。

            [^note-1]: 旧批注甲
            [^note-2]: 旧批注乙
            """
        let editedBody = originalBody
            .replacingOccurrences(of: "obsoleteamber", with: "freshcobalt")
            .replacingOccurrences(of: "潮汐证词。潮汐证词。", with: "潮汐证词。潮汐证词。潮汐证词。")
            .replacingOccurrences(of: "[^note-2]。", with: "[^note-2]，==旧版引文==[^note-3]。")
            + "\n[^note-3]: 旧批注丙"
        let replacementBody = "# 同名手稿\n\nreplacementonly"
        let bBody = "# 同名手稿\n\nbetaisolated"
        try LibraryWriter.write(aLocation, path: original, text: originalBody)
        try LibraryWriter.write(aLocation, path: legacyIndex, text: oldIndexBody)
        try LibraryWriter.write(bLocation, path: original, text: bBody)
        let aBaseline = try inventory(a)
        let bBaseline = try inventory(b)
        let firstA = try await reopen(a, cache: aCache, suite: aSuite)
        let firstB = try await reopen(b, cache: bCache, suite: bSuite)
        let aID = try article(firstA, at: original).id
        let bID = try article(firstB, at: original).id
        #expect(aID == bID)
        #expect(try inventory(a) == aBaseline)
        #expect(try inventory(b) == bBaseline)

        let aSpot = ReadingSpot(part: 0, block: 1, offset: 0.3, percent: 42)
        let bSpot = ReadingSpot(part: 0, block: 0, offset: 0.7, percent: 73)
        let marks = [
            LocalMark(id: "mine-a-1", block: 1, start: 0, quote: "潮汐证词", comment: "第一处批注",
                      total: 2, before: "", after: "。潮汐证词。"),
            LocalMark(id: "mine-a-2", block: 1, start: 5, quote: "潮汐证词", comment: "第二处批注",
                      total: 2, before: "潮汐证词。", after: "。"),
        ]
        var aJournal = ReadingJournal(aLocation, defaults: aPrefs)
        aJournal.setFlag("star", aID, value: true)
        aJournal.record(aID, aSpot)
        for mark in marks { try aJournal.save(mark, path: original) }
        var bJournal = ReadingJournal(bLocation, defaults: bPrefs)
        bJournal.setFlag("star", bID, value: false)
        bJournal.record(bID, bSpot)
        try bJournal.save(.init(id: "mine-b", block: 0, start: 0, quote: "betaisolated", comment: "乙库批注",
                                total: 1, before: "", after: ""), path: original)

        let indexed = try await reopen(a, cache: aCache, suite: aSuite)
        #expect(indexed.reused == 1)
        #expect(indexed.index?.reused == 1)
        #expect(try await indexed.matching("obsoleteamber").map(\.id) == [aID])
        #expect(try await indexed.matching("legacyindexonly").isEmpty)
        let indexedDraft = try article(indexed, at: original)
        #expect(indexedDraft.excerpts.map(\.count) == [2, 2])
        let indexedJournal = ReadingJournal(aLocation, defaults: aPrefs)
        #expect(indexedJournal.marks(original).map(\.block) == [1, 1])
        #expect(indexedJournal.saved(indexed.articles).first?.1 == aSpot)

        try FileManager.default.moveItem(at: a.appendingPathComponent(original), to: a.appendingPathComponent(intermediate))
        try LibraryWriter.write(aLocation, path: original, text: replacementBody)
        let afterFirstRename = try await reopen(a, cache: aCache, suite: aSuite)
        try #require(try article(afterFirstRename, at: intermediate).id == aID)
        let renamedInode = try #require(afterFirstRename.records[intermediate]?.inode)
        try FileManager.default.moveItem(at: a.appendingPathComponent(intermediate), to: a.appendingPathComponent(final))
        if timing == .betweenSecondRenameAndEdit {
            let afterSecondRename = try await reopen(a, cache: aCache, suite: aSuite)
            try #require(try article(afterSecondRename, at: final).id == aID)
        }
        // 模拟关闭期间的原地编辑，保留 inode，同时让磁盘索引里的旧正文过期。
        try overwrite(editedBody, at: a.appendingPathComponent(final))
        let cold = try await reopen(a, cache: aCache, suite: aSuite)
        #expect(cold.records[final]?.inode == renamedInode)
        #expect(cold.reused == 1)
        #expect(cold.index?.reused == 1)
        try await checkReopened(cold, suite: aSuite, original: original, final: final, id: aID,
                                spot: aSpot, marks: marks, body: editedBody, replacement: replacementBody)
        let expected = [original: checksum(Data(replacementBody.utf8)), final: checksum(Data(editedBody.utf8)),
                        legacyIndex: try #require(aBaseline[legacyIndex])]
        #expect(try inventory(a) == expected)

        let state = try ReadingJournal.exportState(aLocation, defaults: aPrefs)
        let backupID = UUID()
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: aLocation, to: backups, state: state, active: aLocation,
                                                 copyID: backupID) {
                try Data("# 复制中被改写的索引".utf8).write(to: a.appendingPathComponent(legacyIndex), options: .atomic)
            }
        }
        #expect(try names(backups).isEmpty)
        var changed = expected
        changed[legacyIndex] = checksum(Data("# 复制中被改写的索引".utf8))
        #expect(try inventory(a) == changed)
        try Data(oldIndexBody.utf8).write(to: a.appendingPathComponent(legacyIndex), options: .atomic)
        let (backup, _) = try await LibraryBackup.transfer(from: aLocation, to: backups, state: state,
                                                            active: aLocation, copyID: backupID)
        let catalog = try JSONDecoder().decode(LibraryBackup.Catalog.self,
            from: Data(contentsOf: backup.folder.appendingPathComponent(LibraryBackup.manifest)))
        #expect(catalog.checksums == expected)
        #expect(catalog.stateHash == checksum(state))
        let backupBaseline = try inventory(backup.folder)

        let bad = backups.appendingPathComponent("坏清单")
        try FileManager.default.copyItem(at: backup.folder, to: bad)
        let damaged = LibraryBackup.Catalog(version: 2, checksums: catalog.checksums, state: catalog.state,
                                            stateHash: checksum(Data("错误校验值".utf8)), standalone: catalog.standalone)
        try JSONEncoder().encode(damaged).write(to: bad.appendingPathComponent(LibraryBackup.manifest))
        let badLocation = try LibraryLocation(bad)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: badLocation, to: restores, active: bLocation)
        }
        #expect(try names(restores).isEmpty)

        let collisionID = UUID()
        let occupied = "Spark 恢复 " + String(collisionID.uuidString.prefix(10))
        let sentinel = "已有副本的正文"
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: backup, to: restores, active: bLocation, copyID: collisionID) {
                let location = try LibraryLocation(directory(occupied, in: restores))
                try LibraryWriter.write(location, path: original, text: sentinel)
            }
        }
        #expect(try names(restores) == [occupied])
        let occupiedURL = restores.appendingPathComponent(occupied)
        let occupiedBaseline = [original: checksum(Data(sentinel.utf8))]
        #expect(try inventory(occupiedURL) == occupiedBaseline)

        let (restored, restoredState) = try await LibraryBackup.transfer(from: backup, to: restores, active: bLocation)
        #expect(restored != aLocation && restored != bLocation)
        #expect(restoredState == state)
        try ReadingJournal.importState(restoredState, into: restored, defaults: restorePrefs)
        let reopened = try await reopen(restored.folder, cache: restoreCache, suite: restoreSuite)
        #expect(reopened.reused == 0)
        #expect(reopened.index?.reused == 0)
        try await checkReopened(reopened, suite: restoreSuite, original: original, final: final, id: aID,
                                spot: aSpot, marks: marks, body: editedBody, replacement: replacementBody)
        #expect(try inventory(restored.folder) == expected)
        #expect(try inventory(a) == expected)
        #expect(try inventory(backup.folder) == backupBaseline)
        #expect(try inventory(occupiedURL) == occupiedBaseline)

        let coldB = try await reopen(b, cache: bCache, suite: bSuite)
        let currentB = try article(coldB, at: original)
        let journalB = ReadingJournal(bLocation, defaults: bPrefs)
        #expect(currentB.originals[original] == bBody)
        #expect(try await coldB.matching("freshcobalt").isEmpty)
        #expect(journalB.flag("star", currentB.id) == false)
        #expect(journalB.saved(coldB.articles).first?.1 == bSpot)
        #expect(journalB.marks(original).map(\.comment) == ["乙库批注"])
        #expect(try inventory(b) == bBaseline)
    }

    private func checkReopened(_ library: LocalLibrary, suite: String, original: String, final: String, id: String,
                               spot: ReadingSpot, marks: [LocalMark], body: String, replacement: String) async throws {
        let prefs = try #require(UserDefaults(suiteName: testSuite(suite)))
        let journal = ReadingJournal(library.location, defaults: prefs)
        let renamed = try article(library, at: final)
        let decoy = try article(library, at: original)
        #expect(library.articles.count == 2)
        #expect(renamed.id == id)
        #expect(decoy.id != id && decoy.id != renamed.id)
        #expect(renamed.originals[final] == body)
        #expect(decoy.originals[original] == replacement)
        #expect(try await library.matching("freshcobalt").map(\.id) == [renamed.id])
        #expect(try await library.matching("replacementonly").map(\.id) == [decoy.id])
        #expect(try await library.matching("obsoleteamber").isEmpty)
        #expect(try await library.matching("legacyindexonly").isEmpty)
        #expect(journal.flag("star", renamed.id) == true)
        #expect(journal.flag("star", decoy.id) == nil)
        let saved = journal.saved(library.articles)
        #expect(saved.map { $0.0.id } == [renamed.id])
        #expect(saved.first?.1 == spot)
        #expect(journal.marks(original).isEmpty)
        #expect(journal.annotated(final))
        let reopenedMarks = journal.marks(final)
        #expect(reopenedMarks.map(\.id) == marks.map(\.id))
        for (actual, expected) in zip(reopenedMarks, marks) {
            #expect(actual.block == -1)
            #expect(actual.start == expected.start && actual.total == expected.total)
            #expect(actual.quote == expected.quote && actual.comment == expected.comment)
            #expect(actual.before == expected.before && actual.after == expected.after)
        }
        #expect(renamed.excerpts.map(\.comment) == ["旧批注甲", "旧批注乙", "旧批注丙"])
        #expect(renamed.excerpts.map(\.occurrence) == [0, 1, 2])
        #expect(renamed.excerpts.map(\.count) == [3, 3, 3])
    }

    private func reopen(_ root: URL, cache: URL, suite: String) async throws -> LocalLibrary {
        let prefs = try #require(UserDefaults(suiteName: testSuite(suite)))
        let preview = try await LocalLibrary.scan(LibraryLocation(root))
        return try await LocalLibrary.load(preview, cacheDirectory: cache).bound(prefs)
    }

    private func article(_ library: LocalLibrary, at path: String) throws -> Article {
        try #require(library.articles.first { $0.documents.first?.path == path })
    }

    private func overwrite(_ text: String, at url: URL) throws {
        let bytes = Data(text.utf8)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.write(contentsOf: bytes)
        try file.truncate(atOffset: UInt64(bytes.count))
        try file.synchronize()
    }

    private func directory(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func names(_ root: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
    }

    private func inventory(_ root: URL, prefix: String = "") throws -> [String: String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var result = [String: String]()
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys) {
            let type = try url.resourceValues(forKeys: Set(keys))
            try #require(type.isSymbolicLink == false)
            let path = prefix + url.lastPathComponent
            if type.isDirectory == true {
                result.merge(try inventory(url, prefix: path + "/")) { current, _ in current }
            } else {
                try #require(type.isRegularFile == true)
                result[path] = checksum(try Data(contentsOf: url))
            }
        }
        return result
    }

    private func checksum(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }
}
