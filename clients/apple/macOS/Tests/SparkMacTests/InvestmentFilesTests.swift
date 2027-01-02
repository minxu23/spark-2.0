import Darwin
import Foundation
import SparkCore
import Testing
@testable import SparkMac

struct InvestmentFilesTests {
    static let info = InvestmentInfo(kind: "security", lead: "local", seq: 1, data: [
        "name": "云川半导体", "question": "新品能否改善毛利率", "timezone": "Asia/Shanghai"
    ])

    static func library(spark: Bool = true) throws -> LibraryLocation {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SparkInvestment-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: spark ? url.appendingPathComponent("Spark/笔记") : url,
                                                withIntermediateDirectories: true)
        if spark { try Data("# 旧笔记\n\n正文。\n".utf8).write(to: url.appendingPathComponent("Spark/笔记/旧笔记.md")) }
        return try LibraryLocation(url)
    }

    static func write(_ files: InvestmentFiles, _ id: String, _ changes: [InvestmentChange], at now: Int) throws -> InvestmentFolder {
        try files.change(id, at: now) { project, text in
            .init(items: try project.stage(changes, author: "local", members: ["local"], now: now, text: text).map { .init(record: $0) })
        }
    }

    static func add(_ files: InvestmentFiles, _ id: String, material: String, text: InvestmentText, origin: String = "",
                    resource: String, at now: Int) throws -> InvestmentFolder {
        try files.change(id, at: now) { project, _ in
            .init(items: [.init(material: InvestmentMaterial(
                id: material, owner: "local", kind: "document", resource: resource, digest: text.digest, title: "公告",
                origin: origin, added: now, model: .local, seq: project.seq + 1))], texts: [text.frozen])
        }
    }

    static func thesis(_ statement: String, base: Int = 0, reason: String? = nil) -> InvestmentChange {
        let data: InvestmentValue = ["statement": .text(statement), "status": "pending", "owner": "local"]
        return .init("thesis", "t1", base: base, data.setting("reason", reason.map { .text($0) }))
    }

    private func log(_ files: InvestmentFiles, _ id: String) -> URL {
        files.location.folder.appendingPathComponent(files.prefix + InvestmentFiles.folder + "/" + id + "/" + InvestmentFiles.log)
    }

    @Test func projectsLiveBesideTheArticles() async throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        let files = InvestmentFiles(root, prefix: "Spark/")
        #expect(try files.list().folders.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.folder.appendingPathComponent("Spark/研究项目").path))

        let folder = try files.create(Self.info, at: 100)
        #expect(folder.id == "云川半导体")
        #expect(try files.create(Self.info, at: 100).id.hasPrefix("云川半导体（"))
        _ = try Self.write(files, folder.id, [Self.thesis("毛利率稳定在 40% 以上")], at: 101)
        let text = InvestmentText(body: "第三季度毛利率 38%。\n\n第二段。")
        let saved = try Self.add(files, folder.id, material: "a1", text: text, resource: "Spark/笔记/旧笔记.md", at: 102)
        #expect(files.text(folder.id, text.digest) == text.frozen)

        let read = try #require(try files.list().folders.first)
        #expect(read.project.seq == saved.project.seq && read.project.materials == saved.project.materials)
        #expect(read.project.record("thesis", "t1")?.text("statement") == "毛利率稳定在 40% 以上")
        #expect(read.damaged == 0)

        let scan = try await LocalLibrary.scan(root)
        #expect(scan.files.map(\.relative) == ["Spark/笔记/旧笔记.md"])
        #expect(scan.assets.isEmpty && scan.attachments == 0 && scan.projects.count == 3)
    }

    @Test func aRefusedOrFailedWriteChangesNothing() throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        var files = InvestmentFiles(root, prefix: "Spark/")
        let id = try files.create(Self.info, at: 100).id
        _ = try Self.write(files, id, [Self.thesis("甲")], at: 101)
        let before = try Data(contentsOf: log(files, id))

        #expect(throws: InvestmentProblem.self) { try Self.write(files, id, [Self.thesis("乙", reason: "晚到的修改")], at: 102) }
        #expect(try Data(contentsOf: log(files, id)) == before)

        // The disk fills up after a few bytes.
        files.output = { fd, bytes in
            guard bytes.count > 40 else { errno = ENOSPC; return -1 }
            return Darwin.write(fd, bytes.baseAddress, 40)
        }
        #expect(throws: LibraryWriter.Failure.self) { try Self.write(files, id, [Self.thesis("乙", base: 1, reason: "改写")], at: 103) }
        #expect(try Data(contentsOf: log(files, id)) == before)
        let text = InvestmentText(body: String(repeating: "正文", count: 100))
        #expect(throws: LibraryWriter.Failure.self) { try Self.add(files, id, material: "a1", text: text, resource: "x", at: 104) }
        #expect(files.text(id, text.digest) == nil)
        #expect(try files.load(id).project.materials.isEmpty)
    }

    @Test func aTornLastLineIsSkippedAndNeverSwallowsTheNext() throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        let files = InvestmentFiles(root, prefix: "Spark/")
        let id = try files.create(Self.info, at: 100).id
        _ = try Self.write(files, id, [Self.thesis("甲")], at: 101)
        let handle = try FileHandle(forWritingTo: log(files, id))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"version":1,"id":"x","at":102,"ite"#.utf8))
        try handle.close()

        let torn = try files.load(id)
        #expect(torn.damaged == 1 && torn.project.record("thesis", "t1")?.rev == 1)
        let next = try Self.write(files, id, [Self.thesis("乙", base: 1, reason: "改写")], at: 103)
        #expect(next.project.record("thesis", "t1")?.text("statement") == "乙")
        let again = try files.load(id)
        #expect(again.damaged == 1 && again.project.record("thesis", "t1")?.rev == 2)
    }

    @Test func aProjectOfANewerVersionIsLeftAlone() throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        let files = InvestmentFiles(root, prefix: "Spark/")
        let id = try files.create(Self.info, at: 100).id, other = try files.create(Self.info, at: 100).id
        let handle = try FileHandle(forWritingTo: log(files, id))
        try handle.seekToEnd()
        // Its lines may hold something this version can't decode at all.
        try handle.write(contentsOf: Data("{\"version\":2,\"entries\":{}}\n".utf8))
        try handle.close()
        let before = try Data(contentsOf: log(files, id))
        #expect(throws: LibraryWriter.Failure.self) { try Self.write(files, id, [Self.thesis("甲")], at: 101) }
        #expect(try Data(contentsOf: log(files, id)) == before)
        let found = try files.list()
        #expect(found.folders.map(\.id) == [other] && found.unreadable[id] != nil)
    }

    @Test func oneClosedFolderHidesNoOtherProject() throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        let files = InvestmentFiles(root, prefix: "Spark/")
        let id = try files.create(Self.info, at: 100).id, closed = try files.create(Self.info, at: 100).id
        let folder = log(files, closed).deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        let found = try files.list()
        #expect(found.folders.map(\.id) == [id] && found.unreadable[closed] != nil)
    }

    @Test func oneLockedProjectKeepsNoNewsFromTheOthers() throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        let files = InvestmentFiles(root, prefix: "Spark/")
        let ids = try (0..<2).map { _ in try files.create(Self.info, at: 100).id }.sorted()
        for id in ids {
            _ = try files.change(id, at: 101) { _, _ in
                .init(items: [.init(track: InvestmentTrack(source: "s", name: "来源", keywords: [], since: 101, enabled: true, known: []))])
            }
        }
        // The first one in order can be read but not written.
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: log(files, ids[0]).path)
        let item = InvestmentFeed.Item(key: "k", title: "新条目", url: "https://example.com/k", published: "2026-12-23")
        #expect(throws: LibraryWriter.Failure.self) { try files.track([InvestmentFeed(source: "s", items: [item])], at: 102) }
        #expect(try files.load(ids[0]).project.updates.isEmpty)
        #expect(try files.load(ids[1]).project.updates["k"] != nil)
    }

    @Test func copiesFromAnotherDeviceAreReadTogether() throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        let files = InvestmentFiles(root, prefix: "Spark/")
        let id = try files.create(Self.info, at: 100).id
        _ = try Self.write(files, id, [Self.thesis("甲")], at: 101)
        let main = log(files, id)
        let shared = try Data(contentsOf: main)
        _ = try Self.write(files, id, [Self.thesis("这台电脑", base: 1, reason: "改写")], at: 102)
        let here = try Data(contentsOf: main)
        try shared.write(to: main)
        _ = try Self.write(files, id, [Self.thesis("另一台电脑", base: 1, reason: "改写")], at: 103)
        try here.write(to: main.deletingLastPathComponent().appendingPathComponent("项目 2.jsonl"))

        let both = try files.load(id).project
        #expect(both.versions("thesis", "t1").count == 2)
        let clash = try #require(both.conflicts.first)
        #expect(Set(clash.versions.map { $0.text("statement") }) == ["这台电脑", "另一台电脑"])
        let settled = try Self.write(files, id, [Self.thesis("合并后", base: 2, reason: "对照后保留")], at: 104)
        #expect(settled.project.conflicts.isEmpty)
        #expect(try files.load(id).project.conflicts.isEmpty)
    }

    @Test func withdrawnTextLeavesTheDisk() throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        let files = InvestmentFiles(root, prefix: "Spark/")
        let id = try files.create(Self.info, at: 100).id
        let text = InvestmentText(body: "同一份正文")
        _ = try Self.add(files, id, material: "a1", text: text, resource: "x", at: 101)
        _ = try Self.add(files, id, material: "a2", text: text, resource: "y", at: 102)
        func withdraw(_ material: String, _ now: Int) throws {
            _ = try files.change(id, at: now) { project, _ in
                var item = try #require(project.materials[material])
                item.withdrawn = now
                item.seq = project.seq + 1
                return .init(items: [.init(material: item)])
            }
        }
        try withdraw("a1", 103)
        #expect(files.text(id, text.digest) == text.frozen)
        try withdraw("a2", 104)
        #expect(files.text(id, text.digest) == nil)
        #expect(try files.load(id).project.availableMaterials.isEmpty)
    }

    private static let quoted = "报告转述的原话"

    /// A withdrawn report `r1` whose passage was kept, and a copy of the log that a sync service made.
    private static func kept(_ files: InvestmentFiles) throws -> (id: String, copy: URL) {
        let id = try files.create(info, at: 100).id
        _ = try write(files, id, [thesis("甲")], at: 101)
        _ = try add(files, id, material: "r1", text: InvestmentText(body: "报告正文"), resource: "x", at: 102)
        _ = try files.change(id, at: 103) { project, _ in
            var item = try #require(project.materials["r1"])
            (item.withdrawn, item.excerpts, item.seq) = (103, ["e1": quoted], project.seq + 1)
            return .init(items: [.init(material: item)])
        }
        let main = files.location.folder.appendingPathComponent(files.prefix + InvestmentFiles.folder + "/" + id + "/" + InvestmentFiles.log)
        let copy = main.deletingLastPathComponent().appendingPathComponent("项目 2.jsonl")
        try FileManager.default.copyItem(at: main, to: copy)
        return (id, copy)
    }

    private static func forget(_ files: InvestmentFiles, _ id: String, first: () -> Void = {}) throws {
        _ = try files.change(id, at: 104) { project, _ in
            first()
            var item = try #require(project.materials["r1"])
            (item.excerpts, item.seq) = (nil, project.seq + 1)
            return .init(items: [.init(material: item)], forgotten: ["r1"])
        }
    }

    @Test func forgottenPassagesLeaveEveryLogWhileAnotherWindowWaits() async throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        let files = InvestmentFiles(root, prefix: "Spark/"), (id, copy) = try Self.kept(files)
        #expect(try String(contentsOf: copy, encoding: .utf8).contains(Self.quoted))
        var other: Task<Bool, any Error>?
        try Self.forget(files, id) {
            other = Task.detached {
                do { _ = try Self.write(files, id, [Self.thesis("乙", base: 1, reason: "另一窗口")], at: 105) } catch LibraryIssue.changed { return false }
                return true
            }
            // The other window opens the file and waits for the lock.
            usleep(300_000)
        }
        let saved = try await #require(other).value
        for file in [log(files, id), copy] { #expect(try !String(contentsOf: file, encoding: .utf8).contains(Self.quoted)) }
        // A refused window can save again, and nothing that was reported as saved is missing.
        if !saved { _ = try Self.write(files, id, [Self.thesis("乙", base: 1, reason: "另一窗口")], at: 106) }
        let read = try files.load(id)
        #expect(read.damaged == 0 && read.project.record("thesis", "t1")?.text("statement") == "乙")
        #expect(read.project.materials["r1"]?.excerpts == nil && read.project.materials["r1"]?.available == false)
    }

    @Test func anInterruptedRewriteKeepsTheProject() throws {
        let root = try Self.library()
        defer { try? FileManager.default.removeItem(at: root.folder) }
        var files = InvestmentFiles(root, prefix: "Spark/")
        let (id, copy) = try Self.kept(files), main = log(files, id), before = try Data(contentsOf: main)
        func rest() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: main.deletingLastPathComponent().path).filter { $0.hasSuffix(".part") }
        }
        files.output = { fd, bytes in
            guard bytes.count > 40 else { errno = ENOSPC; return -1 }
            return Darwin.write(fd, bytes.baseAddress, 40)
        }
        #expect(throws: LibraryWriter.Failure.self) { try Self.forget(files, id) }
        #expect(try Data(contentsOf: main) == before && Data(contentsOf: copy) == before && rest().isEmpty)

        // A program without the lock, such as a sync service, adds a line while the new file is being written.
        files.output = { fd, bytes in
            if let handle = try? FileHandle(forWritingTo: main) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data("late\n".utf8))
                try? handle.close()
            }
            return Darwin.write(fd, bytes.baseAddress, bytes.count)
        }
        try FileManager.default.removeItem(at: copy)
        #expect(throws: LibraryIssue.self) { try Self.forget(files, id) }
        #expect(try Data(contentsOf: main) == before + Data("late\n".utf8) && rest().isEmpty)
    }

    @Test(arguments: [true, false])
    func backupRestoresProjects(spark: Bool) async throws {
        let root = try Self.library(spark: spark)
        let away = try Self.library(spark: false)
        defer { [root, away].forEach { try? FileManager.default.removeItem(at: $0.folder) } }
        let prefix = spark ? "Spark/" : ""
        let files = InvestmentFiles(root, prefix: prefix)
        let id = try files.create(Self.info, at: 100).id
        let text = InvestmentText(body: "第三季度毛利率 38%。")
        _ = try Self.add(files, id, material: "a1", text: text, resource: "x", at: 101)
        _ = try Self.write(files, id, [
            Self.thesis("甲"),
            .init("evidence", "e1", ["material": "a1", "position": ["section": "body", "paragraph": 0], "nature": "disclosed"]),
            .init("decision", "d1", ["kind": "diary", "action": "hold", "reason": "继续观察"])
        ], at: 102)
        let report = InvestmentFiles.folder + "/" + id + "/说明.md"
        try Data("# 说明\n".utf8).write(to: root.folder.appendingPathComponent(prefix + report))

        let copy = try await LibraryBackup.transfer(from: root, to: away.folder, state: Data()).0
        let restored = try await LibraryBackup.transfer(from: copy, to: away.folder).0
        let moved = InvestmentFiles(restored, prefix: restored.folder.lastPathComponent == "Spark" ? "" : prefix)
        let original = try files.load(id).project
        let result = try moved.load(id).project
        #expect(result.currentRecords == original.currentRecords)
        #expect(result.materials == original.materials)
        #expect(moved.text(id, text.digest) == text.frozen)
        #expect(result.record("decision", "d1")?.data?["snapshot"] != nil)

        let preview = try await LibraryExport.preview(root)
        #expect(preview.entries.map(\.path).contains(prefix + InvestmentFiles.folder + "/" + id + "/" + InvestmentFiles.log))
    }

    @Test func onlyProjectFilesAreClaimed() {
        let digest = String(repeating: "a", count: 64)
        #expect(InvestmentFiles.owns("Spark/研究项目/甲_1/项目.jsonl", prefix: "Spark/"))
        #expect(InvestmentFiles.owns("研究项目/甲_1/原文/\(digest).txt", prefix: ""))
        for path in ["Spark/研究项目/甲_1/说明.txt", "Spark/研究项目/甲_1/原文/笔记.txt", "Spark/笔记/项目.jsonl", "研究项目/项目.jsonl"] {
            #expect(!InvestmentFiles.owns(path, prefix: "Spark/"))
        }
    }
}
