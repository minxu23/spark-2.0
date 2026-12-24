import CryptoKit
import Foundation
import Testing
@testable import SparkMac

struct BackupIntegrityTests {
    private static let sampleRoot = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
        url.deletingLastPathComponent()
    }.appendingPathComponent("test_valut", isDirectory: true)

    private func inventory(_ root: URL, prefix: String = "") throws -> [String: String] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var result = [String: String]()
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) {
            let info = try file.resourceValues(forKeys: keys)
            try #require(info.isSymbolicLink == false)
            let path = prefix + file.lastPathComponent
            if info.isDirectory == true {
                result.merge(try inventory(file, prefix: path + "/")) { current, _ in current }
            } else {
                try #require(info.isRegularFile == true)
                result[path] = checksum(try Data(contentsOf: file))
            }
        }
        return result
    }

    private func checksum(_ bytes: Data) -> String {
        Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    private func directory(_ name: String = "SparkBackupIntegrity-" + UUID().uuidString,
                           in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @discardableResult
    private func put(_ path: String, _ text: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    private func catalog(at root: LibraryLocation) throws -> LibraryBackup.Catalog {
        try JSONDecoder().decode(
            LibraryBackup.Catalog.self,
            from: Data(contentsOf: root.folder.appendingPathComponent(LibraryBackup.manifest)))
    }

    private func writeCatalog(_ value: LibraryBackup.Catalog, at root: LibraryLocation) throws {
        try JSONEncoder().encode(value).write(to: root.folder.appendingPathComponent(LibraryBackup.manifest))
    }

    private func names(_ root: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
    }

    private func staging(in parent: URL) throws -> URL {
        let candidates = try names(parent).filter { $0.hasPrefix(".spark-copy-") }
        try #require(candidates.count == 1)
        return parent.appendingPathComponent(try #require(candidates.first), isDirectory: true)
    }

    private func state(starred: Bool) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [".flags": ["local:同名.md": starred]],
                                           format: .binary, options: 0)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: sampleRoot.path)))
    func projectSampleAcrossIndependentLibraries() async throws {
        let sample = Self.sampleRoot
        try #require(sample.resolvingSymlinksInPath().standardizedFileURL == sample.standardizedFileURL)
        let baseline = try inventory(sample)
        defer { #expect((try? inventory(sample)) == baseline) }

        let root = try directory()
        let a = root.appendingPathComponent("A", isDirectory: true)
        let b = root.appendingPathComponent("B", isDirectory: true)
        for copy in [a, b] {
            try FileManager.default.copyItem(at: sample, to: copy)
            #expect(try inventory(copy) == baseline)
        }
        let path = "笔记/备份验收同名.md"
        try put(path, "# 同名文稿\n\nA 库独有正文", in: a)
        try put(path, "# 同名文稿\n\nB 库独有正文", in: b)
        try put("笔记/备份验收空文稿.md", "", in: a)
        let oldIndex = "剪藏/索引.md"
        if baseline[oldIndex] == nil { try put(oldIndex, "# 旧版剪藏索引", in: a) }
        try put("保险箱/备份验收.md", "排除的合成文稿", in: a)
        try put(".备份验收.md", "排除的合成隐藏文件", in: a)
        try put("备份验收订阅.json", "排除的合成订阅文件", in: a)

        let aBefore = try inventory(a)
        let bBefore = try inventory(b)
        try #require(aBefore[path] != bBefore[path])
        let aLocation = try LibraryLocation(a)
        let bLocation = try LibraryLocation(b)
        let aPrefs = try #require(UserDefaults(suiteName: testSuite("SparkBackup-A-" + UUID().uuidString)))
        let bPrefs = try #require(UserDefaults(suiteName: testSuite("SparkBackup-B-" + UUID().uuidString)))
        let restoreSuite = "SparkBackup-Restore-" + UUID().uuidString
        let restorePrefs = try #require(UserDefaults(suiteName: testSuite(restoreSuite)))
        let aLibrary = try await LocalLibrary.load(LocalLibrary.scan(aLocation)).bound(aPrefs)
        let bLibrary = try await LocalLibrary.load(LocalLibrary.scan(bLocation)).bound(bPrefs)
        let aNote = try #require(aLibrary.articles.first { $0.documents.first?.path == path })
        let bNote = try #require(bLibrary.articles.first { $0.documents.first?.path == path })
        #expect(aNote.id == bNote.id)

        let aSpot = ReadingSpot(part: 0, block: 0, offset: 0.25, percent: 25)
        let bSpot = ReadingSpot(part: 0, block: 0, offset: 0.75, percent: 75)
        let pdf = try #require(aBefore.keys.first { $0.hasSuffix(".pdf") })
        var aJournal = ReadingJournal(aLocation, defaults: aPrefs)
        var bJournal = ReadingJournal(bLocation, defaults: bPrefs)
        aJournal.record(aNote.id, aSpot)
        bJournal.record(bNote.id, bSpot)
        aJournal.setFlag("star", aNote.id, value: true)
        bJournal.setFlag("star", bNote.id, value: false)
        aJournal.savePage(pdf, 3)
        bJournal.savePage(pdf, 7)
        try aJournal.save(.init(id: "a", block: 0, start: 0, quote: "A 库独有正文", comment: "A 的批注",
                                total: 1, before: "", after: ""), path: path)
        try bJournal.save(.init(id: "b", block: 0, start: 0, quote: "B 库独有正文", comment: "B 的批注",
                                total: 1, before: "", after: ""), path: path)
        let aState = try ReadingJournal.exportState(aLocation, defaults: aPrefs)
        let bState = try ReadingJournal.exportState(bLocation, defaults: bPrefs)
        #expect(aState != bState)

        let expected = aBefore.filter { path, _ in
            let parts = path.split(separator: "/").map(String.init)
            if parts.dropLast().contains(where: LocalLibrary.excluded) { return false }
            let leaf = parts.last ?? ""
            if [".tags.json", ".remarks.json", ".manifest.json", ".image-sources.json"].contains(leaf) { return true }
            let ext = (leaf as NSString).pathExtension.lowercased()
            return !leaf.hasPrefix(".") && (["md", "markdown"].contains(ext) || LibraryAsset.types[ext] != nil)
        }
        #expect(expected.keys.contains(oldIndex))
        #expect(expected.keys.contains { $0.hasSuffix("/.manifest.json") })
        #expect(expected.keys.contains(pdf))

        let backups = try directory("输出备份", in: root)
        let restores = try directory("独立恢复", in: root)
        let pack = try await LibraryBackup.transfer(from: aLocation, to: backups, state: aState, active: aLocation).0
        let v2 = try catalog(at: pack)
        #expect(v2.version == 2)
        #expect(v2.checksums == expected)
        #expect(v2.state == aState)
        #expect(v2.stateHash == checksum(aState))
        #expect(try inventory(pack.folder).filter { $0.key != LibraryBackup.manifest } == expected)

        try writeCatalog(.init(version: 1, checksums: v2.checksums, state: v2.state), at: pack)
        let (restored, state) = try await LibraryBackup.transfer(from: pack, to: restores, active: bLocation)
        #expect(restored != aLocation && restored != bLocation)
        #expect(state == aState)
        #expect(try inventory(restored.folder) == expected)
        try ReadingJournal.importState(state, into: restored, defaults: restorePrefs)
        let reopenedPrefs = try #require(UserDefaults(suiteName: testSuite(restoreSuite)))
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(restored)).bound(reopenedPrefs)
        #expect(Set(reopened.articles.map(\.id)) == Set(aLibrary.articles.map(\.id)))
        #expect(Set(reopened.assets.keys) == Set(aLibrary.assets.keys))
        let note = try #require(reopened.articles.first { $0.id == aNote.id })
        #expect(note.documents.first?.markdown == aNote.documents.first?.markdown)
        #expect(note.documents.first?.markdown != bNote.documents.first?.markdown)
        let journal = ReadingJournal(restored, defaults: reopenedPrefs)
        #expect(journal.saved(reopened.articles).first?.1 == aSpot)
        #expect(journal.flag("star", note.id) == true)
        #expect(journal.page(pdf) == 3)
        #expect(journal.marks(path).map(\.id) == ["a"])
        let mark = try #require(journal.marks(path).first)
        #expect(mark.comment == "A 的批注")
        try #require(note.sections.indices.contains(mark.block))
        #expect(note.sections[mark.block] == mark.quote)

        let migratedState = try ReadingJournal.exportState(restored, defaults: reopenedPrefs)
        let migrated = try await LibraryBackup.transfer(from: restored, to: backups, state: migratedState).0
        let upgraded = try catalog(at: migrated)
        #expect(upgraded.version == 2)
        #expect(upgraded.checksums == expected)
        #expect(upgraded.stateHash == checksum(upgraded.state))
        #expect(try inventory(a) == aBefore)
        #expect(try inventory(b) == bBefore)
        let bAfter = try ReadingJournal.exportState(bLocation, defaults: bPrefs)
        let beforePrefs = try #require(PropertyListSerialization.propertyList(from: bState, format: nil) as? NSDictionary)
        let afterPrefs = try #require(PropertyListSerialization.propertyList(from: bAfter, format: nil) as? NSDictionary)
        #expect(afterPrefs.isEqual(beforePrefs))
        let unchangedB = ReadingJournal(bLocation, defaults: bPrefs)
        #expect(unchangedB.saved(bLibrary.articles).first?.1 == bSpot)
        #expect(unchangedB.flag("star", bNote.id) == false)
        #expect(unchangedB.page(pdf) == 7)
        #expect(unchangedB.marks(path).map(\.id) == ["b"])
    }

    @Test func destinationMovedDuringAuthorizationStopsPublication() async throws {
        let source = try directory()
        _ = try put("资料.md", "# 合成资料", in: source)
        let location = try LibraryLocation(source)
        let parent = try directory()
        let moved = parent.appendingPathExtension("moved")
        await #expect(throws: (any Error).self) {
            _ = try await LibraryBackup.transfer(from: location, to: parent, state: Data(), beforePublish: {
                try FileManager.default.moveItem(at: parent, to: moved)
            })
        }
        #expect(try names(moved).allSatisfy { !$0.hasPrefix("Spark 备份") })
    }

    @Test func rejectsConflictsAndDestinationsInsideEitherLibrary() async throws {
        let root = try directory()
        let a = try directory("A", in: root)
        let b = try directory("B", in: root)
        let bChild = try directory("子目录", in: b)
        let target = try directory("B-恢复目录", in: root)
        let path = "同名.md"
        try put(path, "A 的正文", in: a)
        try put(path, "B 的正文", in: b)
        let aLocation = try LibraryLocation(a)
        let bLocation = try LibraryLocation(b)
        let pack = try await LibraryBackup.transfer(from: aLocation, to: target, state: Data()).0
        let id = UUID()
        let name = "Spark 恢复 " + String(id.uuidString.prefix(10))
        let occupied = try directory(name, in: target)
        try put(path, "已有文稿", in: occupied)
        let occupiedBefore = try inventory(occupied)
        let aBefore = try inventory(a)
        let bBefore = try inventory(b)
        let bNamesBefore = try names(b)
        let alias = root.appendingPathComponent("B 的链接")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: bChild)
        let before = try names(target)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target, active: bLocation, copyID: id)
        }
        for inside in [pack.folder, b, bChild, alias] {
            await #expect(throws: LibraryWriter.Failure.self) {
                _ = try await LibraryBackup.transfer(from: pack, to: inside, active: bLocation)
            }
        }
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: aLocation, to: a, state: Data(), active: aLocation)
        }
        #expect(try names(target) == before)
        #expect(try inventory(occupied) == occupiedBefore)
        #expect(try inventory(a) == aBefore)
        #expect(try inventory(b) == bBefore)
        #expect(try names(b) == bNamesBefore)

        let restored = try await LibraryBackup.transfer(from: pack, to: target, active: bLocation).0
        #expect(try inventory(restored.folder) == aBefore)
        #expect(try inventory(occupied) == occupiedBefore)
    }

    @Test func rejectsRestoreInsideRenamedActiveLibrary() async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("源库", in: root))
        try put("同名.md", "备份正文", in: source.folder)
        let pack = try await LibraryBackup.transfer(from: source, to: directory("备份", in: root), state: Data()).0
        let previous = try directory("正在阅读", in: root)
        try put("子目录/深层/同名.md", "当前库的哨兵", in: previous)
        let active = try LibraryLocation(previous)
        let renamed = root.appendingPathComponent("已改名的当前库", isDirectory: true)
        try FileManager.default.moveItem(at: previous, to: renamed)
        let moved = try LibraryLocation(renamed)
        #expect(moved.inode == active.inode)
        #expect(moved.volume == active.volume)
        #expect(!FileManager.default.fileExists(atPath: previous.path))

        let nested = renamed.appendingPathComponent("子目录/深层", isDirectory: true)
        let before = try inventory(renamed)
        let rootNames = try names(renamed)
        let nestedNames = try names(nested)
        for parent in [renamed, nested] {
            await #expect(throws: LibraryWriter.Failure.self) {
                _ = try await LibraryBackup.transfer(from: pack, to: parent, active: active)
            }
        }

        let replacement = try directory(previous.lastPathComponent, in: root)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: nested, active: active)
        }
        let restored = try await LibraryBackup.transfer(from: pack, to: replacement, active: active).0
        #expect(try inventory(restored.folder) == inventory(source.folder))
        #expect(try inventory(renamed) == before)
        #expect(try names(renamed) == rootNames)
        #expect(try names(nested) == nestedNames)
    }

    @Test func verifiesPresentStateHashAcrossCatalogVersions() async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("源库", in: root))
        try put("同名.md", "备份正文", in: source.folder)
        let target = try directory("恢复", in: root)
        let original = try state(starred: true)
        let modified = try state(starred: false)
        try ReadingJournal.validateBackupState(modified)
        let pack = try await LibraryBackup.transfer(from: source, to: directory("备份", in: root), state: original).0
        let good = try catalog(at: pack)
        let oldHash = try #require(good.stateHash)
        #expect(oldHash != checksum(modified))

        try writeCatalog(.init(version: 1, checksums: good.checksums, state: modified, stateHash: oldHash), at: pack)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target)
        }
        #expect(try names(target).isEmpty)

        try writeCatalog(.init(version: 2, checksums: good.checksums, state: original), at: pack)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target)
        }
        #expect(try names(target).isEmpty)

        try writeCatalog(.init(version: 1, checksums: good.checksums, state: original), at: pack)
        let restored = try await LibraryBackup.transfer(from: pack, to: target)
        #expect(restored.1 == original)
        #expect(try inventory(restored.0.folder) == good.checksums)
    }

    @Test func rejectsStaleReadingBindingsWhenCreatingBackup() async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("源库", in: root))
        let target = try directory("备份", in: root)
        let path = "同名.md"
        let text = "# 文稿\n\n相同的正文"
        let document = try put(path, text, in: source.folder)
        let preferences = try #require(UserDefaults(suiteName: testSuite("SparkBackup-StaleBindings-" + UUID().uuidString)))
        _ = try await LocalLibrary.load(LocalLibrary.scan(source)).bound(preferences)
        let snapshot = try ReadingJournal.exportState(source, defaults: preferences)
        let backup = try await LibraryBackup.transfer(from: source, to: target, state: snapshot).0
        let before = try names(target)

        try FileManager.default.moveItem(at: document, to: root.appendingPathComponent("移动的原文.md"))
        try put(path, text, in: source.folder)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: source, to: target, state: snapshot)
        }
        #expect(try names(target) == before)

        let restored = try await LibraryBackup.transfer(from: backup, to: directory("恢复", in: root))
        #expect(restored.1 == snapshot)
        #expect(try inventory(restored.0.folder) == inventory(source.folder))
    }

    @Test func refusesDamagedFilesStateAndEscapingCatalogPaths() async throws {
        let root = try directory()
        let a = try LibraryLocation(directory("A", in: root))
        let backups = try directory("备份", in: root)
        let target = try directory("恢复", in: root)
        let path = "同名.md"
        let original = "# A\n\n正文"
        try put(path, original, in: a.folder)
        let sentinel = try put("库外.md", "库外哨兵", in: root)
        let sentinelBefore = try Data(contentsOf: sentinel)
        let prefs = try #require(UserDefaults(suiteName: testSuite("SparkBackup-Corruption-" + UUID().uuidString)))
        var journal = ReadingJournal(a, defaults: prefs)
        journal.setFlag("star", "local:" + path, value: true)
        let state = try ReadingJournal.exportState(a, defaults: prefs)
        let pack = try await LibraryBackup.transfer(from: a, to: backups, state: state).0
        let good = try catalog(at: pack)
        let document = pack.folder.appendingPathComponent(path)

        try Data(repeating: 0x41, count: original.utf8.count).write(to: document)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target)
        }
        #expect(try names(target).isEmpty)
        try Data(original.utf8).write(to: document)

        try writeCatalog(.init(version: 2, checksums: good.checksums, state: Data("已损坏".utf8),
                               stateHash: good.stateHash, standalone: good.standalone), at: pack)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target)
        }
        #expect(try names(target).isEmpty)

        let invalidFields = try PropertyListSerialization.data(
            fromPropertyList: [".pages": "无法还原为页码"], format: .binary, options: 0)
        try writeCatalog(.init(version: 2, checksums: good.checksums, state: invalidFields,
                               stateHash: checksum(invalidFields), standalone: good.standalone), at: pack)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target)
        }
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: a, to: target, state: invalidFields)
        }
        #expect(try names(target).isEmpty)

        try writeCatalog(.init(version: 1, checksums: good.checksums, state: Data("损坏的旧版状态".utf8)), at: pack)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target)
        }
        #expect(try names(target).isEmpty)

        var escaping = good.checksums
        escaping["../库外.md"] = checksum(sentinelBefore)
        try writeCatalog(.init(version: 2, checksums: escaping, state: good.state,
                               stateHash: good.stateHash, standalone: good.standalone), at: pack)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target)
        }
        #expect(try names(target).isEmpty)
        #expect(try Data(contentsOf: sentinel) == sentinelBefore)

        try writeCatalog(good, at: pack)
        let (restored, restoredState) = try await LibraryBackup.transfer(from: pack, to: target)
        #expect(restoredState == state)
        #expect(try inventory(restored.folder) == good.checksums)
    }

    enum StagedEdit: CaseIterable, Sendable { case body, readingState, catalog }

    @Test(arguments: StagedEdit.allCases)
    func refusesModifiedStageAndAllowsRetry(_ edit: StagedEdit) async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("源库", in: root))
        let target = try directory("备份", in: root)
        let path = "笔记/同名.md"
        let document = try put(path, "原文甲", in: source.folder)
        let originalDate = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: document.path)
        try put(".tags.json", "{}", in: source.folder)
        try put("笔记/.manifest.json", "{}", in: source.folder)
        let before = try inventory(source.folder)
        let originalState = try state(starred: true)
        let changedState = try state(starred: false)
        let id = UUID()

        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: source, to: target, state: originalState, copyID: id) {
                let stage = try staging(in: target)
                switch edit {
                case .body:
                    try Data("原文乙".utf8).write(to: stage.appendingPathComponent(path))
                case .readingState, .catalog:
                    let url = stage.appendingPathComponent(LibraryBackup.manifest)
                    var manifest = try JSONDecoder().decode(LibraryBackup.Catalog.self, from: Data(contentsOf: url))
                    if edit == .readingState {
                        manifest = .init(version: manifest.version, checksums: manifest.checksums, state: changedState,
                                         stateHash: checksum(changedState), standalone: manifest.standalone)
                    } else {
                        manifest.standalone = !(manifest.standalone ?? false)
                    }
                    try JSONEncoder().encode(manifest).write(to: url)
                }
            }
        }
        #expect(try names(target).isEmpty)
        #expect(try inventory(source.folder) == before)

        let backup = try await LibraryBackup.transfer(from: source, to: target, state: originalState, copyID: id).0
        #expect(try names(target) == [backup.folder.lastPathComponent])
        #expect(try catalog(at: backup).checksums == before)
        #expect(try catalog(at: backup).state == originalState)
        let restored = try await LibraryBackup.transfer(from: backup, to: directory("恢复", in: root))
        #expect(try inventory(restored.0.folder) == before)
        #expect(restored.1 == originalState)
        let restoredDoc = restored.0.folder.appendingPathComponent(path)
        #expect(try restoredDoc.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == originalDate)
    }

    enum SourceEdit: CaseIterable, Sendable { case body, newDocument, catalog }

    @Test(arguments: SourceEdit.allCases)
    func refusesSourceChangesDuringRestore(_ edit: SourceEdit) async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("源库", in: root))
        let target = try directory("恢复", in: root)
        let path = "同名.md"
        try put(path, "原文甲", in: source.folder)
        let originalState = try state(starred: true)
        let changedState = try state(starred: false)
        let pack = try await LibraryBackup.transfer(from: source, to: directory("备份", in: root), state: originalState).0
        let good = try catalog(at: pack)

        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target) {
                switch edit {
                case .body:
                    try Data("原文乙".utf8).write(to: pack.folder.appendingPathComponent(path))
                case .newDocument:
                    try put("新增.md", "新增的源文件", in: pack.folder)
                case .catalog:
                    try writeCatalog(.init(version: 2, checksums: good.checksums, state: changedState,
                                           stateHash: checksum(changedState), standalone: good.standalone), at: pack)
                }
            }
        }
        #expect(try names(target).isEmpty)
    }

    @Test func leavesLateRestoreConflictUntouched() async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("源库", in: root))
        let target = try directory("恢复", in: root)
        let path = "同名.md"
        try put(path, "原文", in: source.folder)
        let pack = try await LibraryBackup.transfer(from: source, to: directory("备份", in: root), state: Data()).0
        let id = UUID()
        let occupied = "Spark 恢复 " + String(id.uuidString.prefix(10))
        let sentinel = "冲突目标的哨兵"
        let before = try inventory(pack.folder)

        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target, copyID: id) {
                _ = try staging(in: target)
                try put(path, sentinel, in: directory(occupied, in: target))
            }
        }
        #expect(try names(target) == [occupied])
        #expect(try inventory(target.appendingPathComponent(occupied)) == [path: checksum(Data(sentinel.utf8))])
        #expect(try inventory(pack.folder) == before)
        let restored = try await LibraryBackup.transfer(from: pack, to: target).0
        #expect(try inventory(restored.folder) == inventory(source.folder))
    }

    @Test func preservesUnknownEntriesWhileClearingOwnedStageFiles() async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("源库", in: root))
        let target = try directory("备份", in: root)
        try put("笔记/原文.md", "任务内文件", in: source.folder)
        try put("另一目录/原文.md", "任务内文件", in: source.folder)
        let extra = "笔记/.用户插入的目录/哨兵.md"
        let sentinel = "保留未知的隐藏文件"

        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: source, to: target, state: Data()) {
                try put(extra, sentinel, in: staging(in: target))
            }
        }
        let retained = try staging(in: target)
        #expect(try names(target) == [retained.lastPathComponent])
        #expect(try names(retained) == ["笔记"])
        #expect(try inventory(retained) == [extra: checksum(Data(sentinel.utf8))])
    }

    @Test func preservesReplacementEntriesAndOutsideSentinel() async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("Spark", in: root))
        let target = try directory("恢复", in: root)
        let outside = try directory("库外", in: root)
        let path = "同名.md"
        let nested = "笔记/原文.md"
        try put(path, "任务内根文件", in: source.folder)
        try put(nested, "任务内嵌套文件", in: source.folder)
        try put("清理后为空/原文.md", "任务内文件", in: source.folder)
        try put(path, "库外哨兵", in: outside)
        let outsideBefore = try inventory(outside)
        let movedFile = root.appendingPathComponent("被移出的暂存文件")
        let movedDirectory = root.appendingPathComponent("被移出的暂存目录")
        let replacement = "保留同名替换文件"
        let pack = try await LibraryBackup.transfer(from: source, to: directory("备份", in: root), state: Data()).0

        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: target) {
                let spark = try staging(in: target).appendingPathComponent("Spark", isDirectory: true)
                let file = spark.appendingPathComponent(path)
                let notes = spark.appendingPathComponent("笔记", isDirectory: false)
                try FileManager.default.moveItem(at: file, to: movedFile)
                try FileManager.default.moveItem(at: notes, to: movedDirectory)
                try put(path, replacement, in: spark)
                try FileManager.default.createSymbolicLink(at: notes, withDestinationURL: outside)
            }
        }
        let retained = try staging(in: target)
        let spark = retained.appendingPathComponent("Spark", isDirectory: true)
        #expect(try names(target) == [retained.lastPathComponent])
        #expect(try names(spark) == [path, "笔记"])
        #expect(try Data(contentsOf: spark.appendingPathComponent(path)) == Data(replacement.utf8))
        let link = spark.appendingPathComponent("笔记", isDirectory: false)
        #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        #expect(try inventory(outside) == outsideBefore)
        #expect(try Data(contentsOf: movedFile) == Data("任务内根文件".utf8))
        #expect(try Data(contentsOf: movedDirectory.appendingPathComponent("原文.md")) == Data("任务内嵌套文件".utf8))
    }
}

extension BackupIntegrityTests {
    @Test func rejectsSameInodeStaleBackupAndInternallyInconsistentRestore() async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("资料", in: root))
        let backups = try directory("备份", in: root)
        let restores = try directory("恢复", in: root)
        let prefs = try #require(UserDefaults(suiteName: testSuite("Digest-\(UUID())")))
        let path = "同名.md"
        let url = try put(path, "# 文章\n\n甲稿", in: source.folder)
        let first = try await LocalLibrary.load(LocalLibrary.scan(source)).bound(prefs)
        let old = try ReadingJournal.exportState(source, defaults: prefs)
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: Data("# 文章\n\n乙稿".utf8))
        try file.close()
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(source))
        #expect(first.records[path]?.inode == fresh.records[path]?.inode)
        #expect(first.records[path]?.digest != fresh.records[path]?.digest)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: source, to: backups, state: old)
        }
        #expect(try names(backups).isEmpty)
        _ = fresh.bound(prefs)
        let current = try ReadingJournal.exportState(source, defaults: prefs)
        let pack = try await LibraryBackup.transfer(from: source, to: backups, state: current).0
        let valid = try catalog(at: pack)
        try writeCatalog(.init(version: 2, checksums: valid.checksums, state: old,
                               stateHash: checksum(old), standalone: valid.standalone), at: pack)
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LibraryBackup.transfer(from: pack, to: restores)
        }
        #expect(try names(restores).isEmpty)
    }

    @Test func restoredDirectoryMoveKeepsOnlyItsOwnJournal() async throws {
        let root = try directory()
        let source = try LibraryLocation(directory("源库", in: root))
        let path = "Spark/笔记/稿.md"
        try put(path, "# 原稿\n\n第一段正文", in: source.folder)
        let prefs = try #require(UserDefaults(suiteName: testSuite("Move-\(UUID())")))
        let first = try await LocalLibrary.load(LocalLibrary.scan(source)).bound(prefs)
        let owner = try #require(first.articles.first)
        var journal = ReadingJournal(source, defaults: prefs)
        let spot = ReadingSpot(part: 0, block: 1, percent: 57)
        journal.record(owner.id, spot)
        try journal.save(.init(id: "note", block: 1, start: 0, quote: "第一段", comment: "本库批注",
                               total: 1, before: "", after: "正文"), path: path)
        let snapshot = try ReadingJournal.exportState(source, defaults: prefs)
        let pack = try await LibraryBackup.transfer(from: source, to: directory("备份", in: root), state: snapshot).0
        let (restored, state) = try await LibraryBackup.transfer(from: pack, to: directory("恢复", in: root))
        try ReadingJournal.importState(state, into: restored, defaults: prefs)
        let moved = root.appendingPathComponent("移动后的库")
        try FileManager.default.moveItem(at: restored.folder, to: moved)
        try FileManager.default.copyItem(at: moved, to: restored.folder)
        let location = try LibraryLocation(moved)
        #expect(location.inode == restored.inode)
        let opened = try await LocalLibrary.load(LocalLibrary.scan(location)).bound(prefs)
        var reopened = ReadingJournal(location, defaults: prefs)
        #expect(reopened.saved(opened.articles).first?.1 == spot)
        #expect(reopened.marks(path).first?.comment == "本库批注")
        reopened.setFlag("star", owner.id, value: true)
        #expect(ReadingJournal(source, defaults: prefs).flag("star", owner.id) == nil)
        let other = try LibraryLocation(restored.folder)
        let copy = try await LocalLibrary.load(LocalLibrary.scan(other)).bound(prefs)
        let isolated = ReadingJournal(other, defaults: prefs)
        #expect(isolated.saved(copy.articles).isEmpty)
        #expect(isolated.marks(path).isEmpty)
        #expect(isolated.flag("star", owner.id) == nil)
    }
}

extension BackupIntegrityTests {
    @Test func verifiedLegacyReadingNamespaceSurvivesUpgradeAndMove() async throws {
        let root = try directory()
        let location = try LibraryLocation(directory("初始目录", in: root))
        let path = "文稿.md"
        try put(path, "# 文章\n\n原文", in: location.folder)
        let originalPrefs = try #require(UserDefaults(suiteName: testSuite("LegacySource-\(UUID())")))
        let upgradedPrefs = try #require(UserDefaults(suiteName: testSuite("LegacyDestination-\(UUID())")))
        let library = try await LocalLibrary.load(LocalLibrary.scan(location)).bound(originalPrefs)
        let article = try #require(library.articles.first)
        var journal = ReadingJournal(location, defaults: originalPrefs)
        let spot = ReadingSpot(part: 0, block: 2, percent: 71)
        journal.record(article.id, spot)
        let state = try ReadingJournal.exportState(location, defaults: originalPrefs)
        let values = try #require(PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any])
        let oldKey = "spark2.reading." + checksum(Data(location.storageID.utf8))
        for (suffix, value) in values { upgradedPrefs.set(value, forKey: oldKey + suffix) }
        _ = library.bound(upgradedPrefs)
        let moved = root.appendingPathComponent("移后目录")
        try FileManager.default.moveItem(at: location.folder, to: moved)
        let newLocation = try LibraryLocation(moved)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(newLocation)).bound(upgradedPrefs)
        let current = ReadingJournal(newLocation, defaults: upgradedPrefs)
        #expect(current.saved(reopened.articles).first?.1 == spot)
        #expect(upgradedPrefs.data(forKey: oldKey) != nil)
    }
}
