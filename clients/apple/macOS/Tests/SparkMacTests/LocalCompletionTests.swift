import Testing
import Foundation
import AppKit
@testable import SparkMac

struct LocalCompletionTests {
    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "等待本机任务状态超时")
    }

    // Cancellation is observable before cleanup has finished.
    @MainActor private func holdCollection(_ jobs: LibraryJobs) -> AsyncStream<Void>.Continuation {
        let (events, release) = AsyncStream.makeStream(of: Void.self)
        let cleanup = Task { for await _ in events {} }
        jobs.busy = true
        jobs.task = Task {
            await cleanup.value
            jobs.busy = false
            jobs.task = nil
        }
        return release
    }

    @MainActor @Test func switchWaitsForOldCollection() async throws {
        let a = try LibraryLocation(WorkflowTests().root())
        let b = try LibraryLocation(WorkflowTests().root())
        let path = "Spark/saved.md"
        let manuscript = "# 已保存\n\n原稿。"
        try LibraryWriter.write(a, path: path, text: manuscript)
        let session = LibrarySession(defaults: nil)
        session.inspect(a.folder, expected: a)
        try await waitUntil { session.workspace.local?.location == a }
        let old = try #require(session.workspace.jobs)
        let release = holdCollection(old)
        defer { release.finish() }

        session.inspect(b.folder)
        try await waitUntil { if case .confirm = session.phase { true } else { false } }
        session.cancel()
        #expect(old.service.permits(a))
        #expect(old.task?.isCancelled == false)

        session.inspect(b.folder)
        try await waitUntil { if case .confirm = session.phase { true } else { false } }
        session.confirm()
        try await waitUntil { session.stopping }
        #expect(old.task?.isCancelled == true)
        #expect(!old.accepts(a) && !old.accepts(b))
        #expect(session.workspace.jobs === old)
        session.cancel()
        #expect(session.stopping)

        release.finish()
        try await waitUntil { session.workspace.local?.location == b }
        #expect(!old.hasServiceWork)
        #expect(session.workspace.jobs?.accepts(b) == true)
        #expect(try LibraryWriter.latest(a, path: path) == manuscript)
        #expect(!FileManager.default.fileExists(atPath: b.folder.appendingPathComponent(path).path))
        session.inspect(a.folder, expected: a)
        try await waitUntil { session.workspace.local?.location == a }
        #expect(session.workspace.jobs !== old)
        #expect(session.workspace.jobs?.accepts(a) == true)
    }

    @MainActor @Test func pauseAndExitWaitsForWorkStartedWhilePrompting() async throws {
        let first = LibraryJobs(try LibraryLocation(WorkflowTests().root()), defaults: nil)
        let late = LibraryJobs(try LibraryLocation(WorkflowTests().root()), defaults: nil)
        let exit = ServiceExit()
        var registered = [first]
        var replies = 0
        let firstRelease = holdCollection(first)
        defer { firstRelease.finish() }
        let keepRunning = exit.terminationReply(currentJobs: { registered }, confirmPause: { false }, reply: { replies += 1 })
        #expect(keepRunning == .terminateCancel)
        #expect(first.service.permits(first.service.location))
        #expect(first.task?.isCancelled == false)
        #expect(replies == 0)

        let translation = late.translation
        let path = "Spark/episode.md"
        let original = "# 隔离样稿\n\n## 整理稿\n\nTestimony."
        try LibraryWriter.write(late.service.location, path: path, text: original)
        let row = FeedResult(.init(title: "隔离样稿", link: "", key: "fixture"), path: path, status: .stored)
        var lateRelease: AsyncStream<Void>.Continuation?
        defer { lateRelease?.finish() }
        let pause = exit.terminationReply(currentJobs: { registered }, confirmPause: {
            translation.translate(late, row, restoreOnly: true)
            #expect(translation.running)
            #expect(!late.accepts(late.service.location))
            lateRelease = holdCollection(late)
            registered.append(late)
            return true
        }, reply: { replies += 1 })
        #expect(pause == .terminateLater)
        #expect(first.task?.isCancelled == true)
        #expect(late.task?.isCancelled == true)
        #expect(late.translation === translation)
        let retry = exit.terminationReply(currentJobs: { registered }, confirmPause: {
            Issue.record("停止期间重复弹出退出确认")
            return true
        }, reply: { replies += 1 })
        #expect(retry == .terminateLater)
        firstRelease.finish()
        try await waitUntil { !first.hasServiceWork && !translation.running }
        #expect(replies == 0)
        lateRelease?.finish()
        try await waitUntil { replies > 0 }
        #expect(replies == 1)
        #expect(!late.hasServiceWork)
        #expect(!late.service.permits(late.service.location))
        #expect(try LibraryWriter.latest(late.service.location, path: path) == original)
    }

    @Test func cacheRootAliasKeepsCheckpointsBoundToTheirDirectory() throws {
        let library = try LibraryLocation(WorkflowTests().root())
        let fixture = try WorkflowTests().root()
        let cache = fixture.appendingPathComponent("cache", isDirectory: true)
        let alias = fixture.appendingPathComponent("cache-alias")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: cache)
        func store(_ root: URL) -> TranslationStore {
            TranslationStore(root: root, location: library, path: "episode.md", model: "fixture", parts: ["First source"])
        }
        let turn = TranslatedTurn(id: 0, original: "First source", translation: "首段译文")
        #expect(try store(alias).restore().isEmpty)
        try store(alias).save(turn)
        #expect(try store(cache).restore().map(\.translation) == [turn.translation])

        let redirectedCache = fixture.appendingPathComponent("redirected", isDirectory: true)
        let outside = fixture.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: redirectedCache, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let libraryBucket = redirectedCache.appendingPathComponent(LibraryWriter.hash(library.storageID))
        try FileManager.default.createSymbolicLink(at: libraryBucket, withDestinationURL: outside)
        #expect(throws: LibraryIssue.self) { try store(redirectedCache).save(turn) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func reopenTranslation() throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let other = try LibraryLocation(WorkflowTests().root())
        let root = try WorkflowTests().root()
        let notes = EpisodeNotes(String(repeating:"A line of testimony. ",count:200))
        func store(_ target:LibraryLocation, _ model:String) -> TranslationStore {
            TranslationStore(root:root,location:target,path:"episode.md",model:model,notes:notes)
        }
        let original = store(loc,"a")
        try original.save(.init(id:0,original:original.parts[0],translation:"第一段"))
        #expect(try store(loc,"a").restore().first?.translation == "第一段")
        let revised = EpisodeNotes(String(repeating:"A line of testimony. ",count:200)+"An edit.")
        let updated = TranslationStore(root:root,location:loc,path:"episode.md",model:"a",notes:revised)
        #expect(updated.parts[0] == original.parts[0])
        #expect(try updated.restore().isEmpty)
        let files = try #require(FileManager.default.enumerator(at:root,includingPropertiesForKeys:nil))
        let part = try #require(files.compactMap{$0 as? URL}.first{$0.pathExtension=="txt"})
        try Data("broken".utf8).write(to:part)
        #expect(try original.restore().isEmpty)
        try original.save(.init(id:0,original:original.parts[0],translation:"恢复"))
        #expect(try original.restore().first?.translation == "恢复")
        #expect(try store(loc,"b").restore().isEmpty)
        #expect(try store(other,"a").restore().isEmpty)
        let changed = TranslationStore(root:root,location:loc,path:"episode.md",model:"a",notes:EpisodeNotes("Changed."))
        #expect(try changed.restore().isEmpty)
        #expect(throws:LibraryIssue.self) {try original.save(.init(id:0,original:"wrong",translation:"错误"))}
    }

    @Test func finalTranslationFailureResumesInItsOwnLibrary() async throws {
        let a = try LibraryLocation(WorkflowTests().root())
        let b = try LibraryLocation(WorkflowTests().root())
        let cache = try WorkflowTests().root()
        let body = (1...240).map { "Witness \($0) described a different detail in the report." }.joined(separator: " ")
        let notes = EpisodeNotes(body)
        func store(_ library: LibraryLocation) -> TranslationStore {
            TranslationStore(root: cache, location: library, path: "Spark/episode.md", model: "fixture", notes: notes)
        }
        let first = store(a)
        let last = try #require(first.parts.last)
        try #require(first.parts.count > 2)
        await #expect(throws: LibraryWriter.Failure.self) {
            try await notes.translated(checkpoint: { try first.save($0) }) { part in
                part == last ? " \n" : "已译：\(part)"
            }
        }
        let other = store(b)
        #expect(try other.restore().isEmpty)
        try other.save(.init(id: 0, original: other.parts[0], translation: "B 库首段"))

        let reopened = store(try LibraryLocation(a.folder))
        let prefix = try reopened.restore()
        #expect(prefix.map(\.original) == Array(first.parts.dropLast()))

        let (generation, entered) = AsyncStream.makeStream(of: Void.self)
        let (release, finish) = AsyncStream.makeStream(of: Void.self)
        defer { finish.finish() }
        let generator = Task { for await _ in release {} }
        let pending = Task {
            defer { entered.finish() }
            return try await notes.translated(resume: prefix, checkpoint: { try reopened.save($0) }) { _ in
                entered.yield(())
                await generator.value
                return "取消后才返回的译文"
            }
        }
        var started = generation.makeAsyncIterator()
        let reachedFinalSegment = await started.next() != nil
        #expect(reachedFinalSegment)
        pending.cancel()
        finish.finish()
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(try reopened.restore().map(\.translation) == prefix.map(\.translation))

        var requested = [String]()
        let finished = try await notes.translated(resume: prefix, checkpoint: { try reopened.save($0) }) { part in
            requested.append(part)
            return "已补齐末段"
        }
        #expect(requested == [last])
        #expect(finished.map(\.original) == first.parts)
        #expect(try store(a).restore().map(\.translation) == finished.map(\.translation))
        #expect(try other.restore().map(\.translation) == ["B 库首段"])

        var invalid = finished
        invalid[1] = .init(id: 0, original: first.parts[1], translation: "段号不符")
        requested = []
        _ = try await notes.translated(resume: invalid) { part in requested.append(part); return "重新翻译" }
        #expect(requested == Array(first.parts.dropFirst()))
    }

    @Test func copiedLegacyFirstSegmentCannotCompleteTranslation() throws {
        let library = try LibraryLocation(WorkflowTests().root())
        let cache = try WorkflowTests().root()
        let parts = ["First source", "Middle source", "Last source"]
        func openStore() -> TranslationStore {
            TranslationStore(root: cache, location: library, path: "episode.md", model: "fixture", parts: parts)
        }
        let store = openStore()
        for (index, part) in parts.enumerated() {
            try store.save(.init(id: index, original: part, translation: "已校验译文 \(index)"))
        }
        let entries = try #require(FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil))
        let slots = entries.compactMap { $0 as? URL }.filter { $0.pathExtension == "txt" }.sorted { $0.path < $1.path }
        try #require(slots.count == parts.count)
        let old = "旧版首段译文"
        let legacy = Data((LibraryWriter.hash(old) + "\n" + old).utf8)
        try legacy.write(to: slots[0], options: .atomic)
        try Data(contentsOf: slots[0]).write(to: slots[2], options: .atomic)

        #expect(try openStore().restore().isEmpty)
        #expect(try Data(contentsOf: slots[0]) == legacy)
        #expect(try Data(contentsOf: slots[2]) == legacy)
        try store.save(.init(id: 0, original: parts[0], translation: "重译首段"))
        #expect(try openStore().restore().map(\.translation) == ["重译首段", "已校验译文 1"])
        #expect(try Data(contentsOf: slots[2]) == legacy)

        try store.save(.init(id: 2, original: parts[2], translation: "重译末段"))
        #expect(try openStore().restore().map(\.translation) == ["重译首段", "已校验译文 1", "重译末段"])
        let archives = try FileManager.default.contentsOfDirectory(at: slots[0].deletingLastPathComponent(),
                                                                   includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "legacy" }
        #expect(archives.count == 2)
        for archive in archives { #expect(try Data(contentsOf: archive) == legacy) }
    }

    @Test func cacheRepairsFirstInvalidSegmentAndPreservesVerifiedPrefix() throws {
        let library = try LibraryLocation(WorkflowTests().root())
        let cache = try WorkflowTests().root()
        let parts = ["First source", "Middle source", "Last source"]
        let store = TranslationStore(root: cache, location: library, path: "episode.md", model: "fixture", parts: parts)
        for (index, part) in parts.enumerated() {
            try store.save(.init(id: index, original: part, translation: "译文 \(index)"))
        }
        let entries = try #require(FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil))
        let slots = entries.compactMap { $0 as? URL }.filter { $0.pathExtension == "txt" }.sorted { $0.path < $1.path }
        try #require(slots.count == parts.count)
        let blank = " \n"
        try Data((LibraryWriter.hash(blank) + "\n" + blank).utf8).write(to: slots[1], options: .atomic)
        #expect(try store.restore().map(\.translation) == ["译文 0"])
        try Data(contentsOf: slots[2]).write(to: slots[1], options: .atomic)
        #expect(try store.restore().map(\.translation) == ["译文 0"])

        let blocked = try WorkflowTests().root()
        let obstructed = TranslationStore(root: blocked, location: library, path: "episode.md", model: "fixture", parts: parts)
        try obstructed.save(.init(id: 0, original: parts[0], translation: "译文 0"))
        let otherEntries = try #require(FileManager.default.enumerator(at: blocked, includingPropertiesForKeys: nil))
        let firstSlot = try #require(otherEntries.compactMap { $0 as? URL }.first { $0.pathExtension == "txt" })
        let obstruction = firstSlot.deletingLastPathComponent().appendingPathComponent(slots[1].lastPathComponent)
        try FileManager.default.createDirectory(at: obstruction, withIntermediateDirectories: false)
        #expect(try obstructed.restore().map(\.translation) == ["译文 0"])
        try obstructed.save(.init(id: 1, original: parts[1], translation: "续译中段"))
        #expect(try obstructed.restore().map(\.translation) == ["译文 0", "续译中段"])
        #expect(try obstruction.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)

        try store.save(.init(id: 1, original: parts[1], translation: "修复中段"))
        #expect(try store.restore().map(\.translation) == ["译文 0", "修复中段", "译文 2"])
    }

    @Test func anonymousTurns() throws {
        let input = #"{"text":"aaa","speaker_segments":[{"start":2,"end":3,"speaker":"A","text":"三"},{"start":0,"end":1,"speaker":"A","text":"一"},{"start":1,"end":2,"speaker":"B","text":"二"}]}"#
        let doc = try JSONDecoder().decode(SpeakerTranscript.self,from:Data(input.utf8))
        let turns = try SpeakerTranscript.render(doc.speaker_segments ?? [])
        #expect(turns == "发言人 1　一\n\n发言人 2　二\n\n发言人 1　三")
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_STEREO_TEST"] != nil))
    func splitChannels() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_STEREO_TEST"])
        let text = try await Transcription.recognize(URL(fileURLWithPath:path),mode:.channels)
        #expect(text.contains("发言人 1") && text.contains("发言人 2"))
        #expect(text.lowercased().components(separatedBy:"library").count >= 3)
    }
}
