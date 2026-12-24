import AppKit
import Foundation
import Testing
import WebKit
@testable import SparkMac

/// Spark 1.0 links every file of the library into its sync folder, and leaves some pictures on the web until an article is opened.
@MainActor
struct LinkedLibraryTests {
    nonisolated private static let dot = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
    private static let drawing = Data(#"<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20"/></svg>"#.utf8)

    private func put(_ root: URL, _ path: String, _ data: Data) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// The second name of each file, as the cable sync of 1.0 makes it.
    @discardableResult
    private func stage(_ root: URL) throws -> URL {
        let copy = try WorkflowTests().root(), files = FileManager.default
        for path in try files.subpathsOfDirectory(atPath: root.path) {
            let from = root.appendingPathComponent(path), to = copy.appendingPathComponent(path)
            if try from.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try files.createDirectory(at: to, withIntermediateDirectories: true)
            } else { try files.linkItem(at: from, to: to) }
        }
        return copy
    }

    private func loaded(_ root: URL) async throws -> LocalLibrary {
        try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
    }

    @Test func vaultOpensWhenItsFilesHaveASecondName() throws {
        let root = try WorkflowTests().root()
        let folder = try VaultFixture.make(root)
        try stage(root)
        let box = try #require(VaultBox(near: root))
        #expect(try box.open(VaultFixture.id, key: box.unlock(VaultFixture.password, weakest: 1000)).summary.title == "合成文章")
        // A header that cannot be read is not called damaged.
        try FileManager.default.removeItem(at: folder.appendingPathComponent(".vault.json"))
        #expect(throws: VaultBox.Issue.unreadable) { try box.unlock(VaultFixture.password, weakest: 1000) }
    }

    @Test func anEditLeavesTheOtherNameAlone() throws {
        let root = try WorkflowTests().root(), path = "Spark/剪藏/甲.md"
        try put(root, path, Data("# 甲\n\n旧\n".utf8))
        let copy = try stage(root), location = try LibraryLocation(root)
        let old = try LibraryWriter.latest(location, path: path)
        #expect(try LibraryWriter.write(location, path: path, text: "# 甲\n\n新\n", expected: old))
        #expect(try LibraryWriter.latest(location, path: path).contains("新"))
        #expect(try String(contentsOf: copy.appendingPathComponent(path), encoding: .utf8) == "# 甲\n\n旧\n")
    }

    @Test func backupExportAndCleanupTakeLinkedFiles() async throws {
        let root = try WorkflowTests().root()
        try put(root, "Spark/剪藏/甲.md", Data("# 甲\n".utf8))
        try put(root, "Spark/剪藏/attachments/free.png", Self.dot)
        let copy = try stage(root), location = try LibraryLocation(root)
        let output = try LibraryLocation(WorkflowTests().root())
        let zip = try await LibraryExport.write(LibraryExport.preview(location), to: output, filename: "样例.zip")
        #expect(FileManager.default.fileExists(atPath: zip.path))
        let backup = try await LibraryBackup.transfer(from: location, to: output.folder, state: Data()).0
        #expect(try Data(contentsOf: backup.folder.appendingPathComponent("Spark/剪藏/attachments/free.png")) == Self.dot)

        let later = Date().addingTimeInterval(3 * 86_400), scan = try await DataCleanup.scan(location, now: later)
        #expect(scan.unused.map(\.name) == ["free.png"])
        let bin = try WorkflowTests().root()
        let report = try await DataCleanup.clean(location, seen: scan, pictures: Set(scan.unused.map(\.path)), copies: [], now: later, permits: { true },
                                                 trash: { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent(UUID().uuidString)) })
        #expect(report.moved.count == 1 && report.skipped.isEmpty)
        #expect(FileManager.default.fileExists(atPath: copy.appendingPathComponent("Spark/剪藏/attachments/free.png").path))
    }

    private static let name = "0123456789abcdef.jpg"
    private static let picture = "Spark/剪藏/attachments/" + name

    private func withTable(_ address: String = "https://pictures.example/a.jpg") async throws -> LocalLibrary {
        let root = try WorkflowTests().root()
        try put(root, "Spark/剪藏/甲.md", Data("# 甲\n\n第一段。\n\n![图](attachments/\(Self.name))\n\n第二段。\n".utf8))
        try put(root, "Spark/剪藏/.image-sources.json", JSONSerialization.data(withJSONObject: ["version": 1, "images": [Self.name: address]]))
        return try await loaded(root)
    }

    @Test func aPictureLeftOnTheWebIsStoredOnce() async throws {
        let library = try await withTable("http://pictures.example/a.jpg")
        let missing = try #require(MissingPicture(Self.picture, library: library))
        #expect(missing.address.absoluteString == "https://pictures.example/a.jpg")
        let file = library.location.folder.appendingPathComponent(Self.picture)
        await #expect(throws: LibraryIssue.self) { try await missing.bytes(load: { _ in Data("<html><svg></svg></html>".utf8) }, permits: { true }) }
        await #expect(throws: CancellationError.self) { try await missing.bytes(load: { _ in Self.dot }, permits: { false }) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try await missing.bytes(load: { _ in Self.dot }, permits: { true }) == Self.dot)
        #expect(try Data(contentsOf: file) == Self.dot)
        // What is there already is neither loaded again nor replaced.
        #expect(try await missing.bytes(load: { _ in throw LibraryIssue.unavailable }, permits: { true }) == Self.dot)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == [Self.name])
    }

    @Test func onlyNamesAndAddressesOfSparkOneCount() async throws {
        let library = try await withTable()
        #expect(MissingPicture(Self.picture, library: library) != nil)
        for path in ["Spark/剪藏/attachments/other.jpg", "Spark/剪藏/attachments/fedcba9876543210.jpg", "Spark/剪藏/" + Self.name, Self.name] {
            #expect(MissingPicture(path, library: library) == nil)
        }
        for address in ["file:///etc/hosts", "https://localhost/a.jpg", "https://192.168.1.2/a.jpg", "https://[::1]/a.jpg", "https://nas.local/a.jpg",
                        "https://name:word@pictures.example/a.jpg", "http://pictures.example:8080/a.jpg", "https://2130706433/a.jpg"] {
            #expect(MissingPicture.allowed(address) == nil)
        }
    }

    @Test func theBytesDecideWhatAPictureIs() {
        #expect(LibraryAsset.pictureKind(Self.dot) == "image/png")
        #expect(LibraryAsset.pictureKind(Self.drawing) == "image/svg+xml")
        #expect(LibraryAsset.pictureKind(Data("<!-- a --><svg viewBox='0 0 1 1'></svg>".utf8)) == "image/svg+xml")
        #expect(LibraryAsset.pictureKind(Data("<!DOCTYPE html><svg></svg>".utf8)) == nil)
        #expect(LibraryAsset.pictureKind(Data()) == nil)
    }

    @Test func readerShowsBothKinds() async throws {
        _ = NSApplication.shared
        let library = try await withTable(), root = library.location.folder
        // Stored after the library was read, so the reader finds it on the way to the web.
        try put(root, Self.picture, Self.drawing)
        let article = try #require(library.articles.first), defaults = try #require(UserDefaults(suiteName: testSuite("Linked-\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)
        workspace.open(article)
        let reader = RichArticle(workspace: workspace, article: article, library: library, style: .init(), green: false, night: false, jump: nil,
                                 pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
        let coordinator = reader.makeCoordinator(), web = coordinator.makeView()
        web.frame = NSRect(x: 0, y: 0, width: 820, height: 580)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { RichArticle.dismantleNSView(web, coordinator: coordinator); window.close() }
        var width = 0
        for _ in 0..<200 where width == 0 {
            try await Task.sleep(for: .milliseconds(25))
            if coordinator.loaded { width = try await web.evaluateJavaScript("document.querySelector('article img')?.naturalWidth ?? 0") as? Int ?? 0 }
        }
        #expect(width == 40)
    }
}
