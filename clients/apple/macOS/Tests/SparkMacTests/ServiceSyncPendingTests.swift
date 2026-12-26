import Foundation
import Testing
@testable import SparkMac

@MainActor struct ServiceSyncPendingTests {
    private func document(_ body: String = "正文", revision: Int = 1) -> ServiceConnection.Document {
        .init(id:"sample",owner:"owner",title:"标题",rev:revision,body:body,archived:false)
    }

    private func interrupted() async throws -> (ServiceSync,URL,URL) {
        let api = try ServiceConnection(address:"https://fixture.invalid",token:String(repeating:"a",count:32)) { _ in
            throw URLError(.notConnectedToInternet)
        }
        let info = ServiceConnection.Info(version:1,workspace:"fixture",service:"team",member:"owner",role:"owner",
                                          paired:false,episode:false,remaining:0)
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let link = ServiceLink(api:api,info:info)
        let sync = ServiceSync(link:link,library:library,book:SyncReceipts(nil))
        #expect(throws: CancellationError.self) {
            try sync.accept(document()) { throw CancellationError() }
        }
        let folder = location.folder.appendingPathComponent(library.prefix + "笔记/服务同步")
        let entries = try FileManager.default.contentsOfDirectory(atPath:folder.path)
        let prefix = ".spark2-sync-"
        let marker = try #require(entries.first { $0.hasPrefix(prefix) })
        let note = folder.appendingPathComponent("标题（服务副本）.md")
        #expect(!FileManager.default.fileExists(atPath:note.path))
        return (ServiceSync(link:link,library:library,book:SyncReceipts(nil)),note,folder.appendingPathComponent(marker))
    }

    @Test func retryOnlyOriginalDownload() async throws {
        let (sync,note,marker) = try await interrupted()
        let pending = try Data(contentsOf:marker)
        #expect(throws:LibraryWriter.Conflict.self) { try sync.accept(document("另一稿")) }
        #expect(throws:LibraryWriter.Conflict.self) { try sync.accept(document(revision:2)) }
        #expect(try Data(contentsOf:marker) == pending)
        let saved = try sync.accept(document())
        #expect(saved.path.hasSuffix(note.lastPathComponent))
        #expect(try String(contentsOf:marker,encoding:.utf8) == note.lastPathComponent)
        #expect(try String(contentsOf:note,encoding:.utf8).hasSuffix("正文"))
        #expect(try sync.accept(document("新版",revision:2)).path == saved.path)
    }

    @Test func neverReplaceOtherDraft() async throws {
        let (sync,note,marker) = try await interrupted()
        let pending = try Data(contentsOf:marker)
        let draft = Data("同名本地稿".utf8)
        try draft.write(to:note,options:.withoutOverwriting)
        #expect(throws:LibraryWriter.Conflict.self) { try sync.accept(document()) }
        #expect(try Data(contentsOf:note) == draft)
        #expect(try Data(contentsOf:marker) == pending)
    }

    @Test func finishAfterBodyPublished() async throws {
        let (sync,note,marker) = try await interrupted()
        let pending = try Data(contentsOf:marker)
        let saved = try sync.accept(document())
        let bytes = try Data(contentsOf:note)
        try pending.write(to:marker)
        let reopened = ServiceSync(link:sync.link,library:sync.library,book:SyncReceipts(nil))
        #expect(try reopened.accept(document()).path == saved.path)
        #expect(try Data(contentsOf:note) == bytes)
        #expect(try String(contentsOf:marker,encoding:.utf8) == note.lastPathComponent)
    }

    // A download that an earlier version of Spark began keeps the name that version chose.
    @Test func finishesWhatAnEarlierVersionBegan() async throws {
        let (sync,note,marker) = try await interrupted()
        let identity = String(marker.lastPathComponent.dropFirst(".spark2-sync-".count))
        let lines = try String(contentsOf:marker,encoding:.utf8).components(separatedBy:"\n")
        #expect(lines.count == 3 && lines[1] == note.lastPathComponent)
        let old = note.deletingLastPathComponent().appendingPathComponent("标题 - " + identity + ".md")
        #expect(!FileManager.default.fileExists(atPath:old.path))
        _ = sync
    }
}
