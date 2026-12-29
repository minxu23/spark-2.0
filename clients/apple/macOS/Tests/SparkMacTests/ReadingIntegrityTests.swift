import Foundation
import Testing
@testable import SparkMac

struct ReadingIntegrityTests {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingIntegrity-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func preferences() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: testSuite("ReadingIntegrity.\(UUID())")))
    }

    private func put(_ text: String, at path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func load(_ root: URL, replacing: LocalLibrary? = nil) async throws -> LocalLibrary {
        let preview = try await LocalLibrary.scan(LibraryLocation(root))
        return try await LocalLibrary.load(preview, replacing: replacing)
    }

    private func mark(_ quote: String = "原文") -> LocalMark {
        LocalMark(id: "mine-1", block: 1, start: 2, quote: quote, comment: "只属于这份稿",
                  total: 2, before: "🙂", after: "。")
    }

    private func withoutDocumentIDs(_ snapshot: Data) throws -> Data {
        var state = try #require(PropertyListSerialization.propertyList(from: snapshot, format: nil) as? [String: Any])
        let data = try #require(state[""] as? Data)
        var rows = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        for index in rows.indices {
            let removed = rows[index].removeValue(forKey: "documentID")
            #expect(removed != nil)
        }
        state[""] = try JSONSerialization.data(withJSONObject: rows)
        return try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    @Test func sameRelativePathAndReplacedRootKeepSeparateState() async throws {
        let a = try root()
        let b = try root()
        let prefs = try preferences()
        let path = "Spark/论文/篇.md"
        let pdf = "Spark/论文/附件/篇.pdf"
        try put("# 甲库\n\n甲库正文", at: path, in: a)
        try put("# 乙库\n\n乙库正文", at: path, in: b)
        let first = try await load(a).bound(prefs)
        let second = try await load(b, replacing: first).bound(prefs)
        let item = try #require(first.articles.first)
        let other = try #require(second.articles.first)
        #expect(item.id == other.id)
        var journal = ReadingJournal(first.location, defaults: prefs)
        journal.record(item.id, .init(part: 0, block: 4, offset: 0.4, percent: 41))
        journal.savePage(pdf, 6)
        journal.setFlag("star", item.id, value: true)
        journal.setFlag("later", item.id, value: true)
        try journal.save(mark(), path: path)
        #expect(throws: LibraryIssue.self) {
            _ = try journal.restore(Data(#"{"docs":[]}"#.utf8), in: second)
        }
        let secondJournal = ReadingJournal(second.location, defaults: prefs)
        #expect(secondJournal.saved(second.articles).isEmpty)
        #expect(secondJournal.page(pdf) == 0)
        #expect(secondJournal.flag("star", other.id) == nil)
        #expect(secondJournal.flag("later", other.id) == nil)
        #expect(secondJournal.marks(path).isEmpty)

        try FileManager.default.moveItem(at: a, to: a.appendingPathExtension("parked"))
        try put("# 替换后的库\n\n新正文", at: path, in: a)
        let replacement = try await load(a, replacing: first).bound(prefs)
        #expect(replacement.location.folder == first.location.folder)
        #expect(replacement.location != first.location)
        let reopened = ReadingJournal(replacement.location, defaults: prefs)
        #expect(reopened.saved(replacement.articles).isEmpty)
        #expect(!reopened.annotated(path))
        #expect(ReadingJournal(first.location, defaults: prefs).page(pdf) == 6)
    }

    @Test func rescanFollowsRenamedDraftAndResolvesPartByIdentity() async throws {
        let root = try root()
        let prefs = try preferences()
        let folder = "Spark/播客/节目/"
        let note = folder + "notes/a.md"
        let transcript = folder + "transcripts/a.md"
        let renamed = folder + "transcripts/renamed.md"
        let manifest = folder + ".manifest.json"
        try put("# 小结\n\n小结内容", at: note, in: root)
        try put("# 同名文字稿\n\n旧稿内容", at: transcript, in: root)
        try put(#"{"content_type":"series","entries":{"a":{"ok":true,"note_relative_path":"notes/a.md","relative_path":"transcripts/a.md"}}}"#,
                at: manifest, in: root)
        let first = try await load(root).bound(prefs)
        let item = try #require(first.articles.first)
        #expect(item.documents.map(\.path) == [note, transcript])
        var oldWindow = ReadingJournal(first.location, defaults: prefs)
        oldWindow.record(item.id, .init(part: 1, block: 3, offset: 0.25, percent: 56))
        oldWindow.setFlag("star", item.id, value: true)
        try oldWindow.save(mark(), path: transcript)

        let snapshot = try ReadingJournal.exportState(first.location, defaults: prefs)
        let legacyPrefs = try preferences()
        try ReadingJournal.importState(withoutDocumentIDs(snapshot), into: first.location, defaults: legacyPrefs)

        try FileManager.default.moveItem(at: root.appendingPathComponent(transcript), to: root.appendingPathComponent(renamed))
        try put("# 同名文字稿\n\n无关新稿", at: transcript, in: root)
        try put("# 中文整理稿\n\n中文整理稿的独立内容", at: folder + "speech/a.md", in: root)
        try put("# English\n\nEnglish edition body", at: folder + "speech/a-en.md", in: root)
        try put(#"{"content_type":"series","entries":{"a":{"ok":true,"note_relative_path":"notes/a.md","speech_relative_path":"speech/a.md","speech_en_relative_path":"speech/a-en.md","relative_path":"transcripts/renamed.md"}}}"#,
                at: manifest, in: root)
        let refreshed = try await load(root, replacing: first).bound(prefs)
        let episode = try #require(refreshed.articles.first { $0.legacyEntry == "a" })
        let journal = ReadingJournal(refreshed.location, defaults: prefs)
        #expect(episode.id == item.id)
        #expect(episode.documents.map(\.tab) == ["note", "speech", "speech_en", "transcript"])
        let markers = ["小结内容", "中文整理稿的独立内容", "English edition body", "旧稿内容"]
        for (draft, marker) in zip(episode.documents, markers) {
            #expect(draft.markdown.contains(marker))
        }
        #expect(journal.saved(refreshed.articles).first?.1 == .init(part: 3, block: 3, offset: 0.25, percent: 56))
        #expect(journal.flag("star", episode.id) == true)
        #expect(journal.marks(renamed).first?.block == 1)
        #expect(journal.annotated(renamed))
        #expect(journal.marks(transcript).isEmpty)
        #expect(throws: LibraryIssue.self) { try oldWindow.save(mark(), path: transcript) }
        let cold = try await load(root).bound(prefs)
        #expect(cold.articles.first { $0.legacyEntry == "a" }?.id == item.id)
        #expect(ReadingJournal(cold.location, defaults: prefs).saved(cold.articles).first?.1?.part == 3)
        let upgraded = try await load(root).bound(legacyPrefs)
        let history = ReadingJournal(upgraded.location, defaults: legacyPrefs).saved(upgraded.articles)
        #expect(history.first?.0.id == item.id)
        #expect(history.first?.1 == nil)
    }

    @Test func legacyPartZeroKeepsHistoryWhenArticleIDAndFirstDraftDisagree() async throws {
        let root = try root()
        let prefs = try preferences()
        let legacyPrefs = try preferences()
        let folder = "Spark/播客/节目/"
        let note = folder + "notes/a.md"
        let transcript = folder + "transcripts/a.md"
        let single = "Spark/笔记/独立.md"
        let manifest = folder + ".manifest.json"
        let original = #"{"content_type":"series","entries":{"a":{"ok":true,"note_relative_path":"notes/a.md","relative_path":"transcripts/a.md"}}}"#
        let reordered = #"{"content_type":"series","entries":{"a":{"ok":true,"note_relative_path":"transcripts/a.md","relative_path":"notes/a.md"}}}"#
        try put("# 小结\n\n小结内容", at: note, in: root)
        try put("# 文字记录\n\n记录内容", at: transcript, in: root)
        try put("# 独立笔记\n\n独立正文", at: single, in: root)
        try put(original, at: manifest, in: root)
        let first = try await load(root).bound(prefs)
        let episode = try #require(first.articles.first { $0.legacyEntry == "a" })
        let standalone = try #require(first.articles.first { $0.documents.first?.path == single })

        try put(reordered, at: manifest, in: root)
        let changed = try await load(root, replacing: first).bound(prefs)
        let moved = try #require(changed.articles.first { $0.legacyEntry == "a" })
        #expect(moved.id == episode.id)
        #expect(moved.documents.map(\.path) == [transcript, note])
        var journal = ReadingJournal(changed.location, defaults: prefs)
        var transcriptSpot = ReadingSpot(part: 0, block: 3, offset: 0.25, percent: 56)
        let standaloneSpot = ReadingSpot(part: 0, block: 1, percent: 80)
        journal.record(moved.id, transcriptSpot)
        journal.record(standalone.id, standaloneSpot)
        let snapshot = try ReadingJournal.exportState(changed.location, defaults: prefs)
        try ReadingJournal.importState(withoutDocumentIDs(snapshot), into: changed.location, defaults: legacyPrefs)

        try put(original, at: manifest, in: root)
        let reopened = try await load(root).bound(prefs)
        let migrated = reopened.bound(legacyPrefs)
        transcriptSpot.part = 1
        let current = ReadingJournal(reopened.location, defaults: prefs).saved(reopened.articles)
        #expect(current.first { $0.0.id == episode.id }?.1 == transcriptSpot)
        let history = ReadingJournal(migrated.location, defaults: legacyPrefs).saved(migrated.articles)
        let previousEpisode = try #require(history.first { $0.0.id == episode.id })
        #expect(previousEpisode.1 == nil)
        #expect(history.first { $0.0.id == standalone.id }?.1 == standaloneSpot)

        try put(#"{"content_type":"series","entries":{"a":{"ok":true,"note_relative_path":"notes/a.md"},"b":{"ok":true,"relative_path":"transcripts/a.md"}}}"#,
                at: manifest, in: root)
        let split = try await load(root, replacing: migrated).bound(legacyPrefs)
        let cold = try await load(root, replacing: split).bound(legacyPrefs)
        let afterSplit = ReadingJournal(cold.location, defaults: legacyPrefs).saved(cold.articles)
        let previousPrimary = try #require(afterSplit.first { $0.0.id == episode.id })
        #expect(previousPrimary.0.documents.map(\.path) == [note])
        #expect(previousPrimary.1 == nil)
    }

    @Test func identicalDraftsRestoreSeparateStateAndFollowInodeSwaps() async throws {
        let source = try root()
        let destination = try root()
        let prefs = try preferences()
        let a = "Spark/笔记/甲.md"
        let b = "Spark/笔记/乙.md"
        for folder in [source, destination] {
            for path in [a, b] { try put("# 相同标题\n\n相同的文件内容。", at: path, in: folder) }
        }
        let original = try await load(source).bound(prefs)
        let left = try #require(original.articles.first { $0.documents.first?.path == a })
        let right = try #require(original.articles.first { $0.documents.first?.path == b })
        var journal = ReadingJournal(original.location, defaults: prefs)
        let leftSpot = ReadingSpot(part: 0, block: 1, percent: 33)
        let rightSpot = ReadingSpot(part: 0, block: 2, percent: 66)
        journal.record(left.id, leftSpot)
        journal.record(right.id, rightSpot)
        journal.setFlag("star", left.id, value: true)
        var annotation = mark()
        annotation.comment = "甲稿的批注"
        try journal.save(annotation, path: a)
        annotation.comment = "乙稿的批注"
        try journal.save(annotation, path: b)

        let copy = try await load(destination)
        #expect(original.records[a]?.inode != copy.records[a]?.inode)
        #expect(original.records[b]?.inode != copy.records[b]?.inode)
        let snapshot = try ReadingJournal.exportState(original.location, defaults: prefs)
        try ReadingJournal.validateBackupState(snapshot)
        try ReadingJournal.validateBackupBindings(snapshot, files: original.records.mapValues(\.inode))
        try ReadingJournal.importState(snapshot, into: copy.location, defaults: prefs)
        let restored = copy.bound(prefs)
        let restoredJournal = ReadingJournal(restored.location, defaults: prefs)
        #expect(restoredJournal.saved(restored.articles).first { $0.0.documents.first?.path == a }?.1 == leftSpot)
        #expect(restoredJournal.saved(restored.articles).first { $0.0.documents.first?.path == b }?.1 == rightSpot)
        #expect(restoredJournal.marks(a).first?.comment == "甲稿的批注")
        #expect(restoredJournal.marks(b).first?.comment == "乙稿的批注")
        #expect(throws: LibraryIssue.self) {
            try ReadingJournal.importState(snapshot, into: copy.location, defaults: prefs)
        }

        let beforeSwap = try ReadingJournal.exportState(restored.location, defaults: prefs)
        try ReadingJournal.validateBackupBindings(beforeSwap, files: restored.records.mapValues(\.inode))
        let parked = destination.appendingPathComponent(".swap.md")
        try FileManager.default.moveItem(at: destination.appendingPathComponent(a), to: parked)
        try FileManager.default.moveItem(at: destination.appendingPathComponent(b), to: destination.appendingPathComponent(a))
        try FileManager.default.moveItem(at: parked, to: destination.appendingPathComponent(b))
        let swappedFiles = try await load(destination, replacing: restored)
        #expect(swappedFiles.records.mapValues(\.digest) == restored.records.mapValues(\.digest))
        #expect(swappedFiles.records[a]?.inode == restored.records[b]?.inode)
        #expect(swappedFiles.records[b]?.inode == restored.records[a]?.inode)
        try ReadingJournal.validateBackupState(beforeSwap)
        #expect(throws: LibraryWriter.Failure.self) {
            try ReadingJournal.validateBackupBindings(beforeSwap, files: swappedFiles.records.mapValues(\.inode))
        }
        let swapped = swappedFiles.bound(prefs)
        let afterSwap = try ReadingJournal.exportState(swapped.location, defaults: prefs)
        try ReadingJournal.validateBackupBindings(afterSwap, files: swapped.records.mapValues(\.inode))
        let swappedJournal = ReadingJournal(swapped.location, defaults: prefs)
        let nowLeft = try #require(swapped.articles.first { $0.documents.first?.path == a })
        let nowRight = try #require(swapped.articles.first { $0.documents.first?.path == b })
        #expect(nowLeft.id == right.id && nowRight.id == left.id)
        #expect(swappedJournal.flag("star", nowRight.id) == true)
        #expect(swappedJournal.flag("star", nowLeft.id) == nil)
        #expect(swappedJournal.marks(a).first?.comment == "乙稿的批注")
        #expect(swappedJournal.marks(b).first?.comment == "甲稿的批注")
        #expect(swappedJournal.saved(swapped.articles).first { $0.0.id == nowLeft.id }?.1 == rightSpot)
        #expect(swappedJournal.saved(swapped.articles).first { $0.0.id == nowRight.id }?.1 == leftSpot)

        let relocated = try root()
        let newPath = "Spark/笔记/迁入.md"
        let sameContents = "# 相同标题\n\n相同的文件内容。"
        try put(sameContents, at: a, in: relocated)
        try put(sameContents, at: newPath, in: relocated)
        let unbound = try await load(relocated)
        try ReadingJournal.importState(snapshot, into: unbound.location, defaults: prefs)
        let bound = unbound.bound(prefs)
        let relocatedJournal = ReadingJournal(bound.location, defaults: prefs)
        #expect(relocatedJournal.saved(bound.articles).map { $0.0.id } == [left.id])
        #expect(relocatedJournal.marks(a).first?.comment == "甲稿的批注")
        #expect(relocatedJournal.marks(newPath).isEmpty)
    }

    @Test func backupValidationAndImportRejectMalformedStateWithoutWritingPreferences() throws {
        let location = try LibraryLocation(root())
        let prefs = try preferences()
        let before = try ReadingJournal.exportState(location, defaults: prefs)
        let values: [String:Any] = [".flags": ["star": true], ".annotations.invalid": Data("坏数据".utf8)]
        let damaged = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        #expect(throws: (any Error).self) { try ReadingJournal.validateBackupState(damaged) }
        #expect(throws: (any Error).self) { try ReadingJournal.importState(damaged, into: location, defaults: prefs) }
        let after = try ReadingJournal.exportState(location, defaults: prefs)
        #expect(after == before)
    }

    @Test(arguments: [false, true])
    func coldRebuildFollowsDoubleRenamePastOldCopy(revised: Bool) async throws {
        let root = try root()
        let prefs = try preferences()
        let a = "Spark/剪藏/A.md"
        let b = "Spark/剪藏/B.md"
        let c = "Spark/剪藏/C.md"
        let original = "# 同名稿\n\n==原文==。"
        try put(original, at: a, in: root)
        let first = try await load(root).bound(prefs)
        let item = try #require(first.articles.first)
        let spot = ReadingSpot(part: 0, block: 1, offset: 0.25, percent: 56)
        let annotation = LocalMark(id: "original", block: 1, start: 0, quote: "原文",
                                   comment: "原稿的批注", total: 1, before: "", after: "。")
        var journal = ReadingJournal(first.location, defaults: prefs)
        journal.record(item.id, spot)
        journal.setFlag("star", item.id, value: true)
        try journal.save(annotation, path: a)

        let fm = FileManager.default
        let atA = root.appendingPathComponent(a)
        let atB = root.appendingPathComponent(b)
        let atC = root.appendingPathComponent(c)
        try fm.moveItem(at: atA, to: atB)
        let moved = try await load(root, replacing: first).bound(prefs)
        #expect(moved.articles.first?.id == item.id)
        try fm.moveItem(at: atB, to: atC)
        if revised {
            let file = try FileHandle(forWritingTo: atC)
            defer { try? file.close() }
            _ = try file.seekToEnd()
            try file.write(contentsOf: Data("\n\n==原文==。".utf8))
        }
        try put(original, at: a, in: root)

        let cold = try await load(root).bound(prefs)
        #expect(cold.reused == 0)
        let current = try #require(cold.articles.first { $0.documents.first?.path == c })
        let oldCopy = try #require(cold.articles.first { $0.documents.first?.path == a })
        #expect(cold.records[c]?.inode == first.records[a]?.inode)
        #expect(cold.records[a]?.inode != cold.records[c]?.inode)
        #expect(cold.records[a]?.digest == first.records[a]?.digest)
        #expect(current.originals[c] == original + (revised ? "\n\n==原文==。" : ""))
        #expect(oldCopy.originals[a] == original)
        #expect(current.excerpts.map(\.count) == (revised ? [2, 2] : [1]))
        #expect(current.id == item.id)
        #expect(oldCopy.id != item.id)
        let reopened = ReadingJournal(cold.location, defaults: prefs)
        #expect(reopened.saved(cold.articles).map { $0.0.documents.first?.path } == [c])
        #expect(reopened.saved(cold.articles).first?.1 == spot)
        #expect(reopened.flag("star", current.id) == true)
        #expect(reopened.flag("star", oldCopy.id) == nil)
        #expect(reopened.annotated(c))
        #expect(!reopened.annotated(a))
        #expect(reopened.marks(a).isEmpty)
        let saved = try #require(reopened.marks(c).first)
        #expect(saved.block == (revised ? ReadingJournal.anywhere : annotation.block))
        #expect(saved.total == annotation.total && saved.quote == annotation.quote && saved.comment == annotation.comment)
    }

    @Test(arguments: [false, true])
    func coldRebuildDoesNotBindReplacedFile(sameBytes: Bool) async throws {
        let root = try root()
        let prefs = try preferences()
        let path = "Spark/笔记/篇.md"
        let original = "# 同名稿\n\n原稿正文。"
        try put(original, at: path, in: root)
        let first = try await load(root).bound(prefs)
        let item = try #require(first.articles.first)
        var journal = ReadingJournal(first.location, defaults: prefs)
        journal.record(item.id, .init(part: 0, block: 1, percent: 40))
        journal.setFlag("star", item.id, value: true)
        try journal.save(mark(), path: path)

        let url = root.appendingPathComponent(path)
        let parked = url.deletingLastPathComponent().appendingPathComponent(".original.md")
        try FileManager.default.moveItem(at: url, to: parked)
        try put(sameBytes ? original : "# 同名稿\n\n另一篇的正文。", at: path, in: root)
        let cold = try await load(root).bound(prefs)
        let replacement = try #require(cold.articles.first)
        let reopened = ReadingJournal(cold.location, defaults: prefs)
        #expect(cold.records[path]?.inode != first.records[path]?.inode)
        #expect(replacement.id != item.id)
        #expect(reopened.saved(cold.articles).isEmpty)
        #expect(reopened.flag("star", replacement.id) == nil)
        #expect(!reopened.annotated(path))
        #expect(reopened.marks(path).isEmpty)
        let snapshot = try ReadingJournal.exportState(cold.location, defaults: prefs)
        try ReadingJournal.validateBackupBindings(snapshot, files: cold.records.mapValues(\.inode))
    }

    @Test func coldRebuildLeavesAmbiguousInodeUnmatched() async throws {
        let root = try root()
        let prefs = try preferences()
        let a = "Spark/笔记/A.md"
        let b = "Spark/笔记/B.md"
        let c = "Spark/笔记/C.md"
        let original = "# 同名稿\n\n原稿正文。"
        try put(original, at: a, in: root)
        let first = try await load(root).bound(prefs)
        let item = try #require(first.articles.first)
        var journal = ReadingJournal(first.location, defaults: prefs)
        journal.record(item.id, .init(part: 0, block: 1, percent: 40))
        journal.setFlag("star", item.id, value: true)
        try journal.save(mark(), path: a)

        let fm = FileManager.default
        try fm.moveItem(at: root.appendingPathComponent(a), to: root.appendingPathComponent(b))
        try fm.linkItem(at: root.appendingPathComponent(b), to: root.appendingPathComponent(c))
        try put(original, at: a, in: root)
        let cold = try await load(root).bound(prefs)
        #expect(cold.articles.count == 3)
        #expect(cold.records[b]?.inode == first.records[a]?.inode)
        #expect(cold.records[c]?.inode == first.records[a]?.inode)
        #expect(cold.records[a]?.inode != first.records[a]?.inode)
        let reopened = ReadingJournal(cold.location, defaults: prefs)
        #expect(reopened.saved(cold.articles).isEmpty)
        #expect(cold.articles.allSatisfy { reopened.flag("star", $0.id) == nil })
        #expect([a, b, c].allSatisfy { reopened.marks($0).isEmpty })
    }

    @Test func repeatedUnicodeQuotesRetainExactCountsAndStaleNote() async throws {
        let root = try root()
        let prefs = try preferences()
        let path = "Spark/剪藏/Unicode.md"
        let composed = "é🙂"
        let decomposed = "e\u{0301}🙂"
        let original = "# 样稿\n\n==\(composed)==[^note-1][^note-2]，==\(decomposed)==，==\(composed)==。\n\n"
            + "🙂第二次引用。第二次引用。\n\n[^note-1]: 第一条\n[^note-2]: 第二条"
        try put(original, at: path, in: root)
        let first = try await load(root).bound(prefs)
        let item = try #require(first.articles.first)
        #expect(item.excerpts.map(\.occurrence) == [0, 0, 1])
        #expect(item.excerpts.map(\.count) == [2, 1, 2])
        #expect(item.excerpts.first?.comment == "第一条\n第二条")
        var journal = ReadingJournal(first.location, defaults: prefs)
        let left = "🙂第二次引用。"
        let anchor = LocalMark(id: "mine-1", block: 1, start: left.utf16.count, quote: "第二次引用",
                               comment: "选中第二处", total: 2, before: left, after: "。")
        try journal.save(anchor, path: path)

        try put(original.replacingOccurrences(of: "🙂第二次引用。第二次引用。",
                                              with: "🙂第二次引用。第二次引用。\n\n🙂第二次引用。第二次引用。"),
                at: path, in: root)
        let revised = try await load(root, replacing: first).bound(prefs, editedPath: path)
        #expect(revised.articles.first?.id == item.id)
        let changed = ReadingJournal(revised.location, defaults: prefs)
        let pending = try #require(changed.marks(path).first)
        #expect(pending.block == ReadingJournal.anywhere)
        #expect(pending.start == left.count + 1)
        #expect(pending.quote == anchor.quote && pending.comment == anchor.comment)
        try put(original, at: path, in: root)
        let restored = try await load(root, replacing: revised).bound(prefs, editedPath: path)
        #expect(ReadingJournal(restored.location, defaults: prefs).marks(path).first?.block == anchor.block)
    }

    @Test func disputedManifestPathsAndCodeExamplesStayIndependent() async throws {
        let root = try root()
        let folder = "Spark/播客/节目/"
        let paths = ["notes/a.md", "speech/b.md", "transcripts/c.md", "notes/d.md"]
        for path in paths { try put("# 共用标题\n\n\(path)", at: folder + path, in: root) }
        try put(#"""
        {"content_type":"series","entries":{
          "a":{"ok":true,"note_relative_path":"notes/a.md","relative_path":"transcripts/c.md"},
          "b":{"ok":true,"speech_relative_path":"speech/b.md","relative_path":"transcripts/c.md"},
          "c":{"ok":true,"note_relative_path":"notes/d.md","speech_relative_path":"notes/d.md"}
        }}
        """#, at: folder + ".manifest.json", in: root)
        let title = "20261217_同名.md"
        let independent = "Spark/播客/另一个节目/"
        let example = "[小结](<../notes/\(title)>)"
        try put("# 小结", at: independent + "notes/" + title, in: root)
        let speech = independent + "speech/" + title
        let codeExamples = "```markdown\n\(example)\n```\n\n    \(example)\n\n\t\(example)\n\n>     \(example)"
        try put("# 整理稿\n\n" + codeExamples, at: speech, in: root)
        let first = try await load(root)
        #expect(first.articles.count == 6)
        #expect(first.articles.allSatisfy { $0.documents.count == 1 && $0.legacyEntry == nil })
        #expect(Set(first.articles.flatMap(\.documents).map(\.path)).count == 6)

        let counterexamples = [
            "-     \(example)",
            "> -     \(example)",
            "> ~~~markdown\n> \(example)\n> ~~~~",
            "```markdown\n\(example)",
            "行内示例 ``\n\(example)\n`` 结束。",
            "!\(example)\n\n\\\(example)"
        ]
        for code in counterexamples {
            try put("# 整理稿\n\n" + code, at: speech, in: root)
            let library = try await load(root, replacing: first)
            #expect(library.articles.count == 6, "\(code)")
            #expect(library.articles.allSatisfy { $0.documents.count == 1 })
        }

        try put("# 整理稿\n\n~~~markdown\n\(example)\n~~~~\n\n- \(example)", at: speech, in: root)
        let next = try await load(root, replacing: first)
        #expect(next.articles.count == 5)
        #expect(next.articles.first { $0.documents.count == 2 }?.documents.map(\.path)
                == [independent + "notes/" + title, independent + "speech/" + title])
    }

    @Test func unknownTagVersionIsCountedAndMarkdownRemainsReadable() async throws {
        let root = try root()
        let article = #"""
        ---
        tags: ["内置标签"]
        ---
        # 独立稿件

        正文内容
        """#
        try put(article, at: "Spark/笔记/篇.md", in: root)
        let index = "Spark/.tags.json"
        try put(#"{"version":1,"docs":{"笔记/篇.md":["原标签"]},"aliases":{"原标签":"可兼容"}}"#, at: index, in: root)
        let known = try await load(root)
        #expect(Set(known.articles.first?.tags ?? []) == ["内置标签", "可兼容"])
        for version in ["99", "true", #""1""#, "null"] {
            try put(#"{"version":\#(version),"docs":{"笔记/篇.md":["未知格式标签"]},"aliases":{"内置标签":"未知格式别名"}}"#,
                    at: index, in: root)
            let unknown = try await load(root, replacing: known)
            #expect(unknown.skipped == known.skipped + 1, "\(version)")
            #expect(unknown.articles.count == 1 && unknown.articles.first?.title == "独立稿件")
            #expect(unknown.articles.first?.documents.first?.markdown.contains("正文内容") == true)
            #expect(unknown.articles.first?.tags == ["内置标签"])
        }
        try put(#"{"docs":{"笔记/篇.md":["无版本旧标签"]}}"#, at: index, in: root)
        let legacy = try await load(root.appendingPathComponent("Spark"))
        #expect(legacy.skipped == known.skipped)
        #expect(Set(legacy.articles.first?.tags ?? []) == ["内置标签", "无版本旧标签"])
    }

    @Test func malformedTagDocsAreCountedAndValidRowsRemainReadable() async throws {
        let root = try root()
        let path = "Spark/笔记/篇.md"
        let index = "Spark/.tags.json"
        try put("---\ntags: [\"内置标签\"]\n---\n# 独立稿件\n\n正文内容", at: path, in: root)
        try put(#"{"version":1,"aliases":{"内置标签":"正式标签"}}"#, at: index, in: root)
        let baseline = try await load(root)
        #expect(baseline.articles.first?.tags == ["正式标签"])

        for docs in ["null", "[]", #""标签""#] {
            try put(#"{"version":1,"docs":\#(docs),"aliases":{"内置标签":"正式标签"}}"#, at: index, in: root)
            let malformed = try await load(root)
            #expect(malformed.skipped == baseline.skipped + 1, "\(docs)")
            #expect(malformed.articles.first?.tags == ["正式标签"])
            #expect(malformed.articles.first?.documents.first?.markdown == baseline.articles.first?.documents.first?.markdown)
        }

        try put("# 另一篇\n\n正文", at: "Spark/笔记/另篇.md", in: root)
        try put(#"{"docs":{"笔记/篇.md":["索引标签"],"笔记/另篇.md":["坏标签", 3]}}"#, at: index, in: root)
        let mixed = try await load(root)
        #expect(mixed.skipped == baseline.skipped + 1)
        #expect(mixed.articles.count == 2)
        #expect(Set(mixed.articles.first { $0.title == "独立稿件" }?.tags ?? []) == ["内置标签", "索引标签"])
        #expect(mixed.articles.first { $0.title == "另一篇" }?.tags == [])
    }

    @Test func historicalLogCannotContradictPathOrReplaceCurrentProgress() async throws {
        let root = try root()
        let folder = "Spark/播客/节目/"
        try put("# 甲", at: folder + "notes/a.md", in: root)
        try put("# 乙", at: folder + "notes/b.md", in: root)
        try put(#"""
        {"content_type":"series","entries":{
          "a":{"ok":true,"note_relative_path":"notes/a.md"},
          "b":{"ok":true,"note_relative_path":"notes/b.md"}
        }}
        """#, at: folder + ".manifest.json", in: root)
        let library = try await load(root)
        let a = try #require(library.articles.first { $0.legacyEntry == "a" })
        let b = try #require(library.articles.first { $0.legacyEntry == "b" })
        var journal = ReadingJournal(library.location, defaults: nil)
        let current = ReadingSpot(part: 0, block: 6, offset: 0.4, percent: 72)
        journal.record(a.id, current)
        let log = #"""
        {"path":"Spark/播客/节目/notes/a.md","show":"Spark/播客/节目","entry":"b","at":1760000020}
        {"show":"Spark/播客/节目","entry":"b","at":1760000010}
        """#
        let imported = try journal.restore(Data(log.utf8), in: library)
        #expect(imported.matched == 1 && imported.skipped == 1)
        #expect(journal.saved(library.articles).map { $0.0.id } == [b.id, a.id])
        #expect(journal.saved(library.articles).first?.1 == nil)
        #expect(journal.saved(library.articles).last?.1 == current)
        let older = Data(#"{"path":"Spark/播客/节目/notes/b.md","at":1760000000}"#.utf8)
        #expect(try journal.restore(older, in: library).matched == 0)
    }
}

extension ReadingIntegrityTests {
    @Test func sparkIDSurvivesRewriteAndKeepsTranscript() async throws {
        let folder = try root()
        let location = try LibraryLocation(folder)
        let path = "Spark/笔记/稿.md"
        let original = LibraryWriter.document("初稿", kind: "随手记", source: "测试", body: "原文",
                                              transcript: "字幕/第一篇.md")
        let id = try #require(MarkdownIdentity(original).id)
        #expect(UUID(uuidString: id) != nil)
        try LibraryWriter.write(location, path: path, text: original)
        let replacement = LibraryWriter.document("改稿", kind: "随手记", source: "测试", body: "新正文")
        #expect(MarkdownIdentity(replacement).id != id)
        try LibraryWriter.write(location, path: path, text: replacement, expected: original)
        let saved = try LibraryWriter.latest(location, path: path)
        #expect(saved.contains("spark_transcript: \"字幕/第一篇.md\""))
        #expect(saved.contains("新正文"))
        #expect(MarkdownIdentity(saved).id == id)
        let draft = "---\r\ncustom: keep\r\n---\r\n正文"
        try LibraryWriter.write(location, path: path, text: draft, expected: saved)
        let edited = try LibraryWriter.latest(location, path: path)
        #expect(edited.hasSuffix("custom: keep\r\n---\r\n正文"))
        #expect(edited.contains("spark_transcript: \"字幕/第一篇.md\""))
        let library = try await load(folder)
        #expect(library.articles.first?.sparkID == id)
        let copy = try LibraryWriter.saveConflict(location, path: path, draft: edited)
        let copied = try LibraryWriter.latest(location, path: copy)
        let copyID = try #require(MarkdownIdentity(copied).id)
        #expect(copyID != id)
    }

    @Test func sparkIDRequiresOneValidTopLevelField() {
        let id = UUID().uuidString
        #expect(MarkdownIdentity("\u{FEFF}---\r\nspark_id: '\(id)'\r\n---\r\n稿").id == id.lowercased())
        #expect(MarkdownIdentity("---\nspark_id: \(id)\nspark_id: \(id)\n---\n稿").id == nil)
        #expect(MarkdownIdentity("---\nspark_id: invalid\n---\nspark_id: \(id)").id == nil)
        #expect(MarkdownIdentity("---\ninfo:\n  spark_id: \(id)\n---\n稿").id == nil)
        #expect(MarkdownIdentity("---\nspark_id: \(id)\n未闭合").id == nil)
    }

    @Test(arguments: [false, true])
    func sparkIDRecoversAfterCopyRenameAndPathReuse(changed: Bool) async throws {
        let folder = try root()
        let prefs = try preferences()
        let a = "Spark/笔记/原名.md", b = "Spark/笔记/新目录/新名.md"
        let text = LibraryWriter.document("原名", kind: "随手记", source: "测试", body: "🙂原文。")
        try put(text, at: a, in: folder)
        let first = try await load(folder).bound(prefs)
        let item = try #require(first.articles.first)
        let spot = ReadingSpot(part: 0, block: 1, percent: 42)
        var journal = ReadingJournal(first.location, defaults: prefs)
        journal.record(item.id, spot)
        try journal.save(mark(), path: a)
        try put(changed ? text.replacingOccurrences(of: "原名", with: "新名") : text, at: b, in: folder)
        try put(LibraryWriter.document("原名", kind: "随手记", source: "测试", body: "🙂原文。"), at: a, in: folder)
        let cold = try await load(folder).bound(prefs)
        let reopened = ReadingJournal(cold.location, defaults: prefs)
        #expect(cold.records[b]?.inode != first.records[a]?.inode)
        #expect(reopened.saved(cold.articles).map { $0.0.documents.first?.path } == [b])
        #expect(reopened.saved(cold.articles).first?.1 == spot)
        #expect(reopened.marks(a).isEmpty)
        #expect(reopened.annotated(b))
        #expect(reopened.marks(b).first?.comment == "只属于这份稿")
        #expect(reopened.marks(b).first?.block == (changed ? ReadingJournal.anywhere : 1))
    }

    @Test func duplicateSparkIDNeverInheritsAnotherOwnersState() async throws {
        let folder = try root()
        let prefs = try preferences()
        let a = "Spark/笔记/A.md", b = "Spark/笔记/B.md", c = "Spark/笔记/C.md"
        let text = LibraryWriter.document("同名", kind: "随手记", source: "测试", body: "原文")
        let id = try #require(MarkdownIdentity(text).id)
        try put(text, at: a, in: folder)
        let first = try await load(folder).bound(prefs)
        let item = try #require(first.articles.first)
        var journal = ReadingJournal(first.location, defaults: prefs)
        journal.record(item.id, .init(part: 0, block: 5))
        try journal.save(mark(), path: a)
        try put(text.replacingOccurrences(of: id, with: id.uppercased()), at: b, in: folder)
        let both = try await load(folder, replacing: first).bound(prefs)
        let second = try #require(both.articles.first { $0.documents.first?.path == b })
        #expect(second.sparkID == id)
        #expect(second.id != item.id)
        journal.syncAliases()
        #expect(journal.marks(b).isEmpty)
        #expect(journal.saved(both.articles).map { $0.0.id } == [item.id])
        try put(text, at: a, in: folder)
        let resaved = try await load(folder).bound(prefs)
        let same = ReadingJournal(resaved.location, defaults: prefs)
        #expect(same.marks(a).count == 1)
        #expect(same.marks(b).isEmpty)
        try put(text, at: c, in: folder)
        try put("# 替换 A", at: a, in: folder)
        try put("# 替换 B", at: b, in: folder)
        let last = try await load(folder).bound(prefs)
        let reopened = ReadingJournal(last.location, defaults: prefs)
        #expect(reopened.saved(last.articles).isEmpty)
        #expect(reopened.marks(c).isEmpty)
    }
}

extension ReadingIntegrityTests {
    @Test func movedSparkIDRejectsWritesThroughAbandonedPath() async throws {
        let folder = try root()
        let prefs = try preferences()
        let old = "Spark/笔记/旧稿.md", new = "Spark/笔记/改名.md"
        let text = LibraryWriter.document("稿", kind: "随手记", source: "测试", body: "原文")
        try put(text, at: old, in: folder)
        let first = try await load(folder).bound(prefs)
        var journal = ReadingJournal(first.location, defaults: prefs)
        try journal.save(mark(), path: old)
        try FileManager.default.moveItem(at: folder.appendingPathComponent(old), to: folder.appendingPathComponent(new))
        let moved = try await load(folder).bound(prefs)
        #expect(moved.articles.first?.id == first.articles.first?.id)
        var stale = mark()
        stale.comment = "过期窗口"
        #expect(throws: LibraryIssue.self) { try journal.save(stale, path: old) }
        journal.syncAliases()
        #expect(!journal.annotated(old))
        #expect(journal.marks(old).isEmpty)
        #expect(throws: LibraryIssue.self) { try journal.save(stale, path: old) }
        #expect(journal.marks(new).first?.comment == "只属于这份稿")
    }

    @Test func rewrittenSparkIDKeepsIncomingFieldsAndExplicitTranscriptChange() {
        let id = UUID().uuidString.lowercased()
        let original = MarkdownIdentity("---\nspark_id: \(id)\nspark_transcript: attachments/a.vtt\n---\n旧稿")
        let replacement = "---\nspark_transcript: attachments/b.vtt\nspark_id: invalid\ntags: [研究]\nspark_id: invalid\n---\n正文\nspark_id: 示例"
        let saved = MarkdownIdentity(replacement).preserving(original)
        #expect(saved == "---\nspark_id: \(id)\nspark_transcript: attachments/b.vtt\ntags: [研究]\n---\n正文\nspark_id: 示例")
        let plain = MarkdownIdentity("新正文").preserving(original)
        #expect(MarkdownIdentity(plain).id == id)
        #expect(plain.contains("spark_transcript: attachments/a.vtt\n"))
        #expect(plain.hasSuffix("---\n新正文"))
    }
}

extension ReadingIntegrityTests {
    @Test(arguments: [false, true])
    func sameInodeAndTitleDoNotIdentifyReplacement(renamed: Bool) async throws {
        let folder = try root()
        let prefs = try preferences()
        let a = "Spark/笔记/甲.md"
        let b = renamed ? "Spark/笔记/乙.md" : a
        let common = "# 同名稿\n\n固定模板第一行。\n固定模板第二行。\n固定模板第三行。\n\n"
        try put(common + "🙂原文。", at: a, in: folder)
        let first = try await load(folder).bound(prefs)
        let owner = try #require(first.articles.first)
        var journal = ReadingJournal(first.location, defaults: prefs)
        journal.record(owner.id, .init(part: 0, block: 1, percent: 60))
        journal.setFlag("star", owner.id, value: true)
        try journal.save(mark(), path: a)
        let url = folder.appendingPathComponent(b)
        if renamed { try FileManager.default.moveItem(at: folder.appendingPathComponent(a), to: url) }
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 0)
        try file.write(contentsOf: Data((common + "另一篇文章。").utf8))
        try file.close()
        let cold = try await load(folder).bound(prefs)
        let replacement = try #require(cold.articles.first)
        #expect(cold.records[b]?.inode == first.records[a]?.inode)
        #expect(replacement.id != owner.id)
        let reopened = ReadingJournal(cold.location, defaults: prefs)
        #expect(reopened.saved(cold.articles).isEmpty)
        #expect(reopened.marks(b).isEmpty)
        #expect(!reopened.annotated(b))
        #expect(reopened.flag("star", replacement.id) == nil)
    }
}
