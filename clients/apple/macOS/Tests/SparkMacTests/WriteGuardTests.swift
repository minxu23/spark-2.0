import Foundation
import Testing
@testable import SparkMac

struct WriteGuardTests {
    struct Fixture {
        static let path = "Spark/笔记/草稿.md"
        let location: LibraryLocation
        let parent: URL
        let moved: URL

        init() throws {
            let sandbox = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent("SparkWriteGuard-\(UUID())", isDirectory: true)
            let root = sandbox.appendingPathComponent("library", isDirectory: true)
            parent = root.appendingPathComponent("Spark/笔记", isDirectory: true)
            moved = sandbox.appendingPathComponent("moved-outside", isDirectory: true)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            location = try LibraryLocation(root)
        }

        var library: LocalLibrary { LocalLibrary(location: location, articles: [], skipped: 0) }
        var note: URL { location.folder.appendingPathComponent(Self.path) }

        func outside(_ name: String) -> URL {
            moved.deletingLastPathComponent().appendingPathComponent(name)
        }

        func stagedNote() throws -> URL {
            let files = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            return try #require(files.first { $0.lastPathComponent.hasPrefix(".spark2-") })
        }

        func replaceParent() throws {
            try FileManager.default.moveItem(at: parent, to: moved)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        }

        func contents(of directory: URL) throws -> [String: Data] {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            return try Dictionary(uniqueKeysWithValues: files.map {
                ($0.lastPathComponent, try Data(contentsOf: $0))
            })
        }
    }

    @Test(arguments: [false, true])
    func movedMarkdownParent(replacing: Bool) throws {
        let fixture = try Fixture()
        let original = "原稿"
        let draft = "更新稿"
        let sentinel = Data("同目录哨兵".utf8)
        try sentinel.write(to: fixture.parent.appendingPathComponent("sentinel.txt"))
        if replacing {
            try LibraryWriter.write(fixture.location, path: Fixture.path, text: original)
        }
        let before = try fixture.contents(of: fixture.parent)

        #expect(throws: LibraryIssue.changed) {
            try LibraryWriter.write(fixture.location, path: Fixture.path, text: draft,
                                    expected: replacing ? original : nil) {
                let staged = try fixture.contents(of: fixture.parent).filter { $0.key.hasPrefix(".spark2-") }
                try #require(Array(staged.values) == [Data(draft.utf8)])
                try fixture.replaceParent()
            }
        }
        #expect(try LibraryLocation(fixture.location.folder) == fixture.location)
        #expect(try fixture.contents(of: fixture.parent).isEmpty)
        #expect(try fixture.contents(of: fixture.moved) == before)
    }

    @Test func stableMarkdownSaveRetainsOriginalBackup() throws {
        let fixture = try Fixture()
        let original = "原稿"
        let draft = "更新稿"

        #expect(try LibraryWriter.write(fixture.location, path: Fixture.path, text: original))
        #expect(try LibraryWriter.write(fixture.location, path: Fixture.path, text: draft, expected: original))

        #expect(try LibraryWriter.latest(fixture.location, path: Fixture.path) == draft)
        let files = try fixture.contents(of: fixture.parent)
        #expect(files.count == 2)
        #expect(Array(files.filter { $0.key.hasSuffix(".bak") }.values) == [Data(original.utf8)])
    }

    @Test(arguments: [false, true])
    func rejectsSameLengthMarkdownCorruption(replacing: Bool) throws {
        let fixture = try Fixture()
        let original = "原稿"
        let draft = "abc"
        let wrong = Data("xyz".utf8)
        try #require(wrong.count == draft.utf8.count && wrong != Data(draft.utf8))
        if replacing {
            try LibraryWriter.write(fixture.location, path: Fixture.path, text: original)
        }
        let before = try fixture.contents(of: fixture.parent)

        #expect(throws: LibraryIssue.changed) {
            try LibraryWriter.write(fixture.location, path: Fixture.path, text: draft,
                                    expected: replacing ? original : nil) {
                let handle = try FileHandle(forWritingTo: fixture.stagedNote())
                defer { try? handle.close() }
                try handle.write(contentsOf: wrong)
                try handle.synchronize()
            }
        }
        #expect(try fixture.contents(of: fixture.parent) == before)
    }

    @Test func rejectsDestinationSymlinkAndPreservesItsTarget() throws {
        let fixture = try Fixture()
        let original = "原稿"
        let originalCopy = fixture.outside("original.md")
        let sentinel = fixture.outside("sentinel.md")
        let external = Data("库外正文".utf8)
        try external.write(to: sentinel)
        try LibraryWriter.write(fixture.location, path: Fixture.path, text: original)

        #expect(throws: LibraryIssue.changed) {
            try LibraryWriter.write(fixture.location, path: Fixture.path, text: "草稿", expected: original) {
                try FileManager.default.moveItem(at: fixture.note, to: originalCopy)
                try FileManager.default.createSymbolicLink(at: fixture.note, withDestinationURL: sentinel)
            }
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: fixture.note.path) == sentinel.path)
        #expect(try Data(contentsOf: originalCopy) == Data(original.utf8))
        #expect(try fixture.contents(of: fixture.parent) == [fixture.note.lastPathComponent: external])
        #expect(try Data(contentsOf: sentinel) == external)
    }

    @Test(arguments: [false, true])
    func preservesExternalEditsOnExchangeConflict(replacedAfterSwap: Bool) throws {
        let fixture = try Fixture()
        let original = "原稿"
        let draft = "草稿"
        let external = Data("交换前的外部版本".utf8)
        let originalCopy = fixture.outside("original.md")
        let movedDraft = fixture.outside("draft.md")
        try LibraryWriter.write(fixture.location, path: Fixture.path, text: original)

        let exchange = LibraryWriter.Exchange { dir, staged, destination in
            try FileManager.default.moveItem(at: fixture.note, to: originalCopy)
            try external.write(to: fixture.note, options: .withoutOverwriting)
            let result = try LibraryWriter.Exchange.disk.perform(dir, staged, destination)
            if result == 0 && replacedAfterSwap {
                try FileManager.default.moveItem(at: fixture.note, to: movedDraft)
                // The new occupant has the draft's bytes but its own inode.
                try Data(draft.utf8).write(to: fixture.note, options: .withoutOverwriting)
            }
            return result
        }
        #expect(throws: LibraryWriter.Conflict.self) {
            try LibraryWriter.write(fixture.location, path: Fixture.path, text: draft, expected: original,
                                    exchange: exchange)
        }
        #expect(try Data(contentsOf: originalCopy) == Data(original.utf8))
        let files = try fixture.contents(of: fixture.parent)
        if replacedAfterSwap {
            #expect(files.count == 2)
            #expect(files[fixture.note.lastPathComponent] == Data(draft.utf8))
            #expect(Array(files.filter { $0.key.hasSuffix(".bak") }.values) == [external])
            #expect(try Data(contentsOf: movedDraft) == Data(draft.utf8))
        } else {
            #expect(files == [fixture.note.lastPathComponent: external])
        }
    }

    enum Route: CaseIterable, Sendable {
        case replace, create, attachment

        var asset: OfflineCapture.Asset { .init(data: Data("abc".utf8), ext: "mp4") }
        var operation: LibraryWriter.Exchange { self == .replace ? .disk : .exclusive }

        func prepare(_ fixture: Fixture) throws {
            if self == .replace {
                try LibraryWriter.write(fixture.location, path: Fixture.path, text: "原稿")
            }
        }

        func publish(_ fixture: Fixture, using rename: LibraryWriter.Exchange) throws {
            switch self {
            case .replace:
                try LibraryWriter.write(fixture.location, path: Fixture.path, text: "abc",
                                        expected: "原稿", exchange: rename)
            case .create:
                try LibraryWriter.write(fixture.location, path: Fixture.path, text: "abc", rename: rename)
            case .attachment:
                try OfflineCapture.store(asset, at: Fixture.path, library: fixture.library, create: rename)
            }
        }
    }

    @Test(arguments: Route.allCases, [false, true])
    func parentMovedInsideRename(route: Route, moveAfterRename: Bool) throws {
        let fixture = try Fixture()
        try route.prepare(fixture)
        let sentinel = Data("原目录哨兵".utf8)
        let external = Data("新目录同名文件".utf8)
        try sentinel.write(to: fixture.parent.appendingPathComponent("sentinel.txt"))
        let before = try fixture.contents(of: fixture.parent)
        let name = route == .attachment ? route.asset.name : fixture.note.lastPathComponent
        let rename = LibraryWriter.Exchange { dir, staged, destination in
            if !moveAfterRename { try fixture.replaceParent() }
            let result = try route.operation.perform(dir, staged, destination)
            try #require(result == 0)
            if moveAfterRename { try fixture.replaceParent() }
            try external.write(to: fixture.parent.appendingPathComponent(name), options: .withoutOverwriting)
            // Prove the real rename did publish through the now detached descriptor.
            try #require(try Data(contentsOf: fixture.moved.appendingPathComponent(name)) == Data("abc".utf8))
            return result
        }

        #expect(throws: LibraryIssue.changed) { try route.publish(fixture, using: rename) }
        #expect(try fixture.contents(of: fixture.moved) == before)
        #expect(try fixture.contents(of: fixture.parent) == [name: external])
    }

    @Test(arguments: Route.allCases, [false, true])
    func preservesChangedDestinationAfterRename(route: Route, sameBytesNewInode: Bool) throws {
        let fixture = try Fixture()
        try route.prepare(fixture)
        let savedDraft = fixture.outside("published")
        let external = Data((sameBytesNewInode ? "abc" : "xyz").utf8)
        let name = route == .attachment ? route.asset.name : fixture.note.lastPathComponent
        let target = fixture.parent.appendingPathComponent(name)
        let rename = LibraryWriter.Exchange { dir, staged, destination in
            let result = try route.operation.perform(dir, staged, destination)
            try #require(result == 0)
            if sameBytesNewInode {
                try FileManager.default.moveItem(at: target, to: savedDraft)
                try external.write(to: target, options: .withoutOverwriting)
            } else {
                let editor = try FileHandle(forWritingTo: target)
                defer { try? editor.close() }
                try editor.write(contentsOf: external)
                try editor.synchronize()
            }
            return result
        }

        #expect(throws: LibraryIssue.changed) { try route.publish(fixture, using: rename) }
        let files = try fixture.contents(of: fixture.parent)
        #expect(files[name] == external)
        #expect(files.count == (route == .replace ? 2 : 1))
        if route == .replace {
            #expect(Array(files.filter { $0.key.hasSuffix(".bak") }.values) == [Data("原稿".utf8)])
        }
        if sameBytesNewInode { #expect(try Data(contentsOf: savedDraft) == Data("abc".utf8)) }
    }

    @Test(arguments: [false, true])
    func sameBytesReplacementOfOriginal(insideExchange: Bool) throws {
        let fixture = try Fixture()
        try Route.replace.prepare(fixture)
        let saved = fixture.outside("original.md")
        let bytes = Data("原稿".utf8)
        func substitute() throws {
            try FileManager.default.moveItem(at: fixture.note, to: saved)
            try bytes.write(to: fixture.note, options: .withoutOverwriting)
        }
        if insideExchange {
            let exchange = LibraryWriter.Exchange { dir, staged, destination in
                try substitute()
                return try LibraryWriter.Exchange.disk.perform(dir, staged, destination)
            }
            #expect(throws: LibraryWriter.Conflict.self) { try Route.replace.publish(fixture, using: exchange) }
        } else {
            #expect(throws: LibraryIssue.changed) {
                try LibraryWriter.write(fixture.location, path: Fixture.path, text: "abc",
                                        expected: "原稿", beforePublish: substitute)
            }
        }
        #expect(try fixture.contents(of: fixture.parent) == [fixture.note.lastPathComponent: bytes])
        #expect(try Data(contentsOf: saved) == bytes)
    }

    @Test(arguments: Route.allCases)
    func thrownErrorAfterRenameRestoresPriorState(route: Route) throws {
        let fixture = try Fixture()
        try route.prepare(fixture)
        let before = try fixture.contents(of: fixture.parent)
        let rename = LibraryWriter.Exchange { dir, staged, destination in
            let result = try route.operation.perform(dir, staged, destination)
            try #require(result == 0)
            throw LibraryIssue.unavailable
        }
        #expect(throws: LibraryIssue.unavailable) { try route.publish(fixture, using: rename) }
        #expect(try fixture.contents(of: fixture.parent) == before)
    }

    @Test(arguments: [Route.create, .attachment])
    func exclusiveRollbackPreservesReoccupiedTemp(route: Route) throws {
        let fixture = try Fixture()
        let external = Data("外部临时文件".utf8)
        let rename = LibraryWriter.Exchange { dir, staged, destination in
            try fixture.replaceParent()
            let result = try route.operation.perform(dir, staged, destination)
            try #require(result == 0)
            try external.write(to: fixture.moved.appendingPathComponent(staged), options: .withoutOverwriting)
            return result
        }
        #expect(throws: LibraryIssue.changed) { try route.publish(fixture, using: rename) }
        let files = try fixture.contents(of: fixture.moved)
        #expect(Array(files.values) == [external])
        #expect(files.keys.first?.hasPrefix(".spark2-") == true)
        #expect(try fixture.contents(of: fixture.parent).isEmpty)
    }

    @Test(arguments: [Route.create, .attachment], [false, true])
    func competingExclusiveCreate(route: Route, identical: Bool) throws {
        let fixture = try Fixture()
        let external = Data((identical ? "abc" : "xyz").utf8)
        let name = route == .attachment ? route.asset.name : fixture.note.lastPathComponent
        let rename = LibraryWriter.Exchange { dir, staged, destination in
            try external.write(to: fixture.parent.appendingPathComponent(destination), options: .withoutOverwriting)
            return try LibraryWriter.Exchange.exclusive.perform(dir, staged, destination)
        }
        if route == .create {
            #expect(throws: LibraryWriter.Failure.self) { try route.publish(fixture, using: rename) }
        } else if identical {
            try route.publish(fixture, using: rename)
        } else {
            #expect(throws: LibraryIssue.changed) { try route.publish(fixture, using: rename) }
        }
        #expect(try fixture.contents(of: fixture.parent) == [name: external])
    }

    @Test func movedAttachmentParent() throws {
        let fixture = try Fixture()
        let sentinel = Data("同目录哨兵".utf8)
        try sentinel.write(to: fixture.parent.appendingPathComponent("sentinel.txt"))
        let asset = OfflineCapture.Asset(data: Data("abc".utf8), ext: "mp4")

        #expect(throws: LibraryIssue.changed) {
            try OfflineCapture.store(asset, at: Fixture.path, library: fixture.library) { handle, bytes in
                try handle.write(contentsOf: bytes)
                try fixture.replaceParent()
            }
        }
        #expect(try LibraryLocation(fixture.location.folder) == fixture.location)
        #expect(try fixture.contents(of: fixture.parent).isEmpty)
        #expect(try fixture.contents(of: fixture.moved) == ["sentinel.txt": sentinel])
    }

    @Test func rejectsSameLengthAttachmentCorruptionAndAllowsRetry() throws {
        let fixture = try Fixture()
        let asset = OfflineCapture.Asset(data: Data("abc".utf8), ext: "mp4")
        let wrong = Data("xyz".utf8)
        try #require(wrong.count == asset.data.count && wrong != asset.data)

        #expect(throws: LibraryIssue.changed) {
            try OfflineCapture.store(asset, at: Fixture.path, library: fixture.library) { handle, _ in
                try handle.write(contentsOf: wrong)
            }
        }
        #expect(try fixture.contents(of: fixture.parent).isEmpty)

        try OfflineCapture.store(asset, at: Fixture.path, library: fixture.library)
        try OfflineCapture.store(asset, at: Fixture.path, library: fixture.library) { _, _ in
            Issue.record("已存在的正确附件不应重新写入")
        }
        let expectedName = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad.mp4"
        #expect(try fixture.contents(of: fixture.parent) == [expectedName: asset.data])
    }
}
