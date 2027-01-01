import Foundation
import SparkCore
import Testing
@testable import SparkMac

@MainActor struct ChangeWatchTests {
    private let root: URL
    private let place = FileManager.default.temporaryDirectory.appendingPathComponent("SparkWatchTest-\(UUID())")
    private let prefs: UserDefaults

    init() throws {
        root = try WorkflowTests().root()
        prefs = try #require(UserDefaults(suiteName: testSuite("Watch-\(UUID())")))
    }

    private func put(_ name: String, _ text: String) throws {
        let folder = root.appendingPathComponent("Spark/剪藏", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("# \(name)\n\n\(text)\n".utf8).write(to: folder.appendingPathComponent(name + ".md"))
    }

    private func look(_ watch: ChangeWatch, hidden: Set<String> = []) async throws {
        let shelf = MaterialShelf(try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root))), root: place)
        try shelf.update()
        await watch.check(shelf, recent: [], hidden: hidden)
    }

    @Test func newMaterialIsPointedOutOnceWithoutAPage() async throws {
        try put("旧文", "电网的容量。")
        let location = try LibraryLocation(root)
        var follows = SparkBrain.Tracking(scope: BrainSubjectSettings.personal(location))
        follows.follows = ["电网"]
        prefs.set(try JSONEncoder().encode(follows), forKey: "Spark.Brain.Watches." + follows.scope.space)
        var watch = ChangeWatch(location, defaults: prefs, root: place)
        // What was there before is nothing new.
        try await look(watch)
        #expect(watch.items(hidden: []).isEmpty && watch.problem.isEmpty)

        try put("新文", "电网要扩建了。")
        try put("别的", "与此无关。")
        try await look(watch)
        let item = try #require(watch.items(hidden: []).first)
        #expect(watch.items(hidden: []).count == 1 && item.words == "关注的「电网」有新资料")
        #expect(watch.items(hidden: [item.local]).isEmpty)
        // Spark was closed in between.
        watch = ChangeWatch(location, defaults: prefs, root: place)
        #expect(watch.items(hidden: []).map(\.id) == [item.id])
        watch.finish(item)
        try await look(watch)
        #expect(watch.items(hidden: []).isEmpty)
        #expect(ChangeWatch(location, defaults: prefs, root: place).items(hidden: []).isEmpty)

        // The same text under another heading is a repost.
        let text = try String(contentsOf: root.appendingPathComponent("Spark/剪藏/新文.md"), encoding: .utf8)
        try Data(text.utf8).write(to: root.appendingPathComponent("Spark/剪藏/转载.md"))
        try await look(watch)
        #expect(watch.items(hidden: []).isEmpty)
    }

    @Test func aDayToLookAgainIsShownUntilItIsDone() throws {
        let location = try LibraryLocation(root)
        var follows = SparkBrain.Tracking(scope: BrainSubjectSettings.personal(location))
        follows.follows = ["甲", "乙"]
        follows.deadlines = ["甲": .now.addingTimeInterval(-1), "乙": .now.addingTimeInterval(60)]
        prefs.set(try JSONEncoder().encode(follows), forKey: "Spark.Brain.Watches." + follows.scope.space)
        let watch = ChangeWatch(location, defaults: prefs, root: place)
        #expect(watch.due() == ["甲"])
        watch.finish(due: "甲")
        #expect(watch.due().isEmpty)
    }
}
