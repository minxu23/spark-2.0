import Foundation
import Testing
@testable import SparkMac

@MainActor @Suite(.serialized) struct StagedOpeningTests {
    @Test func incrementalSearchSurvivesReorderDeletionAndCorruption() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = SearchSnapshot(location: try LibraryLocation(root), root: root)
        func item(_ name: String, _ text: String) -> Article {
            Article(id: name, kind: "信息", source: "本机", title: name, summary: "", sections: [text])
        }
        let a = item("a", "旧版内容"), b = item("b", "保留文章"), c = item("c", "删除文章")
        let first = try TextIndex([a,b,c], snapshot: cache)
        #expect(first.reused == 0)
        let warm = try TextIndex([c,b,a], snapshot: cache)
        #expect(warm.reused == 3)
        #expect(warm.candidates("旧版") == [2])
        let changed = try TextIndex([b,item("a", "新版内容")], snapshot: cache)
        #expect(changed.reused == 1)
        #expect(changed.candidates("新版") == [1])
        #expect(changed.candidates("旧版") == [])
        #expect(changed.candidates("删除") == [])
        for shard in try FileManager.default.contentsOfDirectory(at: cache.file.deletingLastPathComponent(), includingPropertiesForKeys: nil) {
            try Data(repeating: 7, count: 120).write(to: shard)
        }
        let rebuilt = try TextIndex([a], snapshot: cache)
        #expect(rebuilt.reused == 0)
        #expect(rebuilt.candidates("旧版") == [0])
    }

    @Test func cancellationAndReplacedFiles() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Opening-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<180 {
            try "开头\n\n原稿".write(to: root.appendingPathComponent("\(i).md"), atomically: true, encoding: .utf8)
        }
        let location = try LibraryLocation(root)
        let session = LibrarySession(defaults: nil)
        session.inspect(root, expected: location)
        #expect(session.showsWelcomePage && session.opening?.isEmpty == true)
        session.cancel()
        #expect(session.opening == nil && session.workspace.local == nil && !session.busy)
        session.inspect(root, expected: location)
        let start = ContinuousClock.now
        while session.opening?.first == nil && session.busy && start.duration(to: .now) < .seconds(8) {
            await Task.yield()
        }
        let article = try #require(session.opening?.first)
        #expect(session.showsWelcomePage)
        let path = try #require(article.documents.first?.path)
        session.openingSelection = article.id
        #expect(!session.showsWelcomePage)
        session.openingSelection = nil
        #expect(session.showsWelcomePage)
        session.openingSelection = article.id
        try "替换后的新稿".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        while session.busy && start.duration(to: .now) < .seconds(15) { try await Task.sleep(for: .milliseconds(5)) }
        let library = try #require(session.workspace.local)
        #expect(!session.showsWelcomePage && session.opening == nil)
        #expect(library.articles.count == 180)
        #expect(library.records[path]?.article.sections.first == "替换后的新稿")
        #expect(session.workspace.route.articleID == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_STAGED_COPY"] != nil))
    func isolatedLaunches() async throws {
        let input = try #require(ProcessInfo.processInfo.environment["SPARK_STAGED_COPY"])
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Staged-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Spark")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: input), to: folder)
        let location = try LibraryLocation(folder)
        let defaults = try #require(UserDefaults(suiteName: testSuite("staged")))
        defaults.set(try JSONEncoder().encode(location), forKey: LibrarySession.key)
        let cache = SearchSnapshot(location: location, root: root)
        let probe = folder.appendingPathComponent("剪藏/staged-probe.md")
        let remove = folder.appendingPathComponent("剪藏/staged-remove.md")
        try "旧词甲乙".write(to: probe, atomically: true, encoding: .utf8)
        try "移除丙丁".write(to: remove, atomically: true, encoding: .utf8)
        let stamp = try probe.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        for run in 0...2 {
            if run == 2 {
                try "新词甲乙".write(to: probe, atomically: false, encoding: .utf8)
                if let stamp { try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: probe.path) }
                try FileManager.default.removeItem(at: remove)
                try "新增戊己".write(to: folder.appendingPathComponent("剪藏/staged-add.md"), atomically: true, encoding: .utf8)
            }
            let session = LibrarySession(defaults: defaults)
            session.searchRoot = root
            let start = ContinuousClock.now
            session.restore()
            var page: Duration?
            while session.busy && start.duration(to: .now) < .seconds(90) {
                if case .failure(let message) = session.phase { Issue.record("Opening failed: \(message)"); return }
                if page == nil, let item = session.opening?.first {
                    page = start.duration(to: .now)
                    #expect(session.workspace.local == nil)
                    session.openingSelection = item.id
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            let ready = start.duration(to: .now)
            #expect(page != nil)
            #expect(session.workspace.route.articleID != nil)
            while session.workspace.local?.index == nil && start.duration(to: .now) < .seconds(90) {
                try await Task.sleep(for: .milliseconds(2))
            }
            let elapsed = start.duration(to: .now)
            let library = try #require(session.workspace.local)
            let index = try #require(library.index)
            #expect(library.reused >= 40)
            if run > 0 { #expect(index.reused > 0) }
            if run == 2 {
                #expect(try await library.matching("旧词甲乙").isEmpty)
                #expect(try await library.matching("移除丙丁").isEmpty)
                #expect(try await library.matching("新词甲乙").count == 1)
                #expect(try await library.matching("新增戊己").count == 1)
            }
            print("STARTUP", run, "page", page ?? .zero, "ready", ready, "indexed", elapsed, "articles", library.articles.count, "reused", index.reused, "cached", cache.read().count)
        }
    }
}
