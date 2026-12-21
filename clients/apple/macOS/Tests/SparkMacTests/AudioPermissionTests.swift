import Dispatch
import Foundation
import Testing
@testable import SparkMac

@MainActor struct AudioPermissionTests {
    @MainActor private final class Grant {
        var revoked = false
        var cancelRefresh: (() -> Void)?
    }

    private enum DiskFailure: Error { case write, mainThread }

    private struct Fixture: Sendable {
        let library: LocalLibrary
        let feed: Subscription
        let entry: FeedParser.Entry
        let asset = OfflineCapture.Asset(data: Data("RIFF-test-audio".utf8), ext: "wav")
        let path: String
        let original: String

        init(title: String = "测试集") async throws {
            let root = try WorkflowTests().root()
            let location = try LibraryLocation(root)
            let empty = try await LocalLibrary.load(LocalLibrary.scan(location))
            let feed = Subscription(title: "授权测试", kind: "播客", url: URL(string: "https://example.invalid/feed")!, download: true)
            let entry = FeedParser.Entry(title: title, body: "原始正文", key: "test",
                                         enclosure: "https://example.invalid/test.wav")
            let path = entry.path(in: empty, for: feed)
            let count = try LocalTasks.store(feed, library: empty, entries: [entry])
            try #require(count == 1)
            library = try await LocalLibrary.load(LocalLibrary.scan(location))
            original = try LibraryWriter.latest(location, path: path)
            self.feed = feed
            self.entry = entry
            self.path = path
        }

        var note: URL { library.location.folder.appendingPathComponent(path) }
        var folder: URL { note.deletingLastPathComponent() }
        var attachment: URL { folder.appendingPathComponent("测试集-" + asset.name.prefix(12) + ".wav") }

        func files() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        }

        @MainActor func update(authorized: @escaping @MainActor @Sendable () -> Bool = { true },
                               write: @escaping @Sendable (FileHandle, Data) throws -> Void = OfflineCapture.writeBytes) async throws {
            _ = try await LocalTasks.update(feed, library: library, authorized: authorized,
                                            read: { _, _ in [entry] }, writeAudio: write,
                                            fetch: { _, _, _ in asset })
        }
    }

    @Test func cancellationDuringAudioWritePreventsPublication() async throws {
        let fixture = try await Fixture()
        let grant = Grant()
        let refresh = Task {
            try await fixture.update(write: { file, bytes in
                guard !Thread.isMainThread else { throw DiskFailure.mainThread }
                try file.write(contentsOf: bytes)
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated { grant.cancelRefresh?() }
                }
            })
        }
        grant.cancelRefresh = { refresh.cancel() }
        defer { grant.cancelRefresh = nil }
        await #expect(throws: CancellationError.self) { try await refresh.value }
        #expect(refresh.isCancelled)
        #expect(try String(contentsOf: fixture.note, encoding: .utf8) == fixture.original)
        #expect(try fixture.files() == [fixture.note.lastPathComponent])
    }

    @Test(arguments: [false, true])
    func revocationDuringAudioWrite(writeFails: Bool) async throws {
        let fixture = try await Fixture()
        let grant = Grant()
        await #expect(throws: CancellationError.self) {
            try await fixture.update(authorized: {
                if grant.revoked { #expect(!FileManager.default.fileExists(atPath: fixture.attachment.path)) }
                return !grant.revoked
            }, write: { file, bytes in
                guard !Thread.isMainThread else { throw DiskFailure.mainThread }
                try file.write(contentsOf: bytes)
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated { grant.revoked = true }
                }
                if writeFails { throw DiskFailure.write }
            })
        }
        #expect(grant.revoked)
        #expect(try String(contentsOf: fixture.note, encoding: .utf8) == fixture.original)
        #expect(try fixture.files() == [fixture.note.lastPathComponent])

        // A new authorized refresh can still commit the same enclosure.
        try await fixture.update()
        #expect(try Data(contentsOf: fixture.attachment) == fixture.asset.data)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(fixture.library.location))
        let article = try #require(reopened.records[fixture.path]?.article)
        #expect(article.meta.audio == fixture.attachment.lastPathComponent)
        #expect(article.track(reopened)?.path == LibraryAsset.resolve(article.meta.audio, from: fixture.path))
    }

    @Test(arguments: [false, true])
    func revocationBeforeNotePublish(attachmentAlreadyExists: Bool) async throws {
        let fixture = try await Fixture()
        if attachmentAlreadyExists {
            try fixture.asset.data.write(to: fixture.attachment, options: .withoutOverwriting)
        }
        let initialFiles = try fixture.files()
        let grant = Grant()
        await #expect(throws: CancellationError.self) {
            try await fixture.update(authorized: {
                if (try? fixture.files().contains(where: { $0.hasPrefix(".spark2-") && $0.hasSuffix(".bak") })) == true {
                    #expect(FileManager.default.fileExists(atPath: fixture.attachment.path))
                    do {
                        let note = try String(contentsOf: fixture.note, encoding: .utf8)
                        #expect(note == fixture.original)
                    } catch {
                        Issue.record("撤权前读取测试笔记失败：\(error)")
                    }
                    grant.revoked = true
                }
                return !grant.revoked
            })
        }
        #expect(grant.revoked)
        #expect(try String(contentsOf: fixture.note, encoding: .utf8) == fixture.original)
        #expect(try fixture.files() == initialFiles)
        if attachmentAlreadyExists { #expect(try Data(contentsOf: fixture.attachment) == fixture.asset.data) }
    }

    @Test func concurrentNoteEditRollsBackNewAttachment() async throws {
        let fixture = try await Fixture()
        let edited = fixture.original + "\n并发编辑\n"
        await #expect(throws: LibraryWriter.Conflict.self) {
            try await fixture.update(write: { file, bytes in
                try file.write(contentsOf: bytes)
                try LibraryWriter.write(fixture.library.location, path: fixture.path, text: edited,
                                        expected: fixture.original)
            })
        }
        #expect(try String(contentsOf: fixture.note, encoding: .utf8) == edited)
        #expect(!FileManager.default.fileExists(atPath: fixture.attachment.path))
        #expect(try fixture.files().allSatisfy { !$0.hasSuffix(".part") })
    }

    @Test func inPlaceAudioNameSurvivesReload() async throws {
        let fixture = try await Fixture(title: "'../ 测试\\音轨 #1 %2F [访谈] '")
        try await fixture.update()
        let expected = "测试 音轨 1 2F 访谈-" + fixture.asset.name.prefix(12) + ".wav"
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(fixture.library.location))
        let article = try #require(reopened.records[fixture.path]?.article)
        #expect(article.meta.audio == expected)
        let track = try #require(article.track(reopened))
        #expect(track.path == (fixture.path as NSString).deletingLastPathComponent + "/" + expected)
        #expect(try await track.read() == fixture.asset.data)
    }

    @Test func existingHashReferenceSkipsAudioDownload() async throws {
        let fixture = try await Fixture()
        try OfflineCapture.store(fixture.asset, at: fixture.path, library: fixture.library)
        let old = "---\naudio_file: \(fixture.asset.name)\n" + fixture.original.dropFirst(4)
        try LibraryWriter.write(fixture.library.location, path: fixture.path, text: old, expected: fixture.original)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(fixture.library.location))
        let files = try fixture.files()
        _ = try await LocalTasks.update(fixture.feed, library: reopened, read: { _, _ in [fixture.entry] },
                                       fetch: { _, _, _ in
            Issue.record("已有音频引用时不应重新下载")
            throw DiskFailure.write
        })
        #expect(try fixture.files() == files)
        #expect(try LibraryWriter.latest(fixture.library.location, path: fixture.path) == old)
        let track = try #require(reopened.records[fixture.path]?.article.track(reopened))
        #expect(try await track.read() == fixture.asset.data)
    }

    @Test(arguments: [false, true])
    func rejectsDifferentAudioBytes(existing: Bool) async throws {
        let fixture = try await Fixture()
        let different = Data("RIFF-test-audiX".utf8)
        try #require(different.count == fixture.asset.data.count && different != fixture.asset.data)
        if existing { try different.write(to: fixture.attachment, options: .withoutOverwriting) }
        let initialFiles = try fixture.files()
        await #expect(throws: LibraryWriter.Failure.self) {
            try await fixture.update(write: { file, _ in
                if existing { Issue.record("同名音频内容冲突时不得覆盖") }
                try file.write(contentsOf: different)
            })
        }
        #expect(try fixture.files() == initialFiles)
        if existing { #expect(try Data(contentsOf: fixture.attachment) == different) }
        #expect(try LibraryWriter.latest(fixture.library.location, path: fixture.path) == fixture.original)
    }
}
