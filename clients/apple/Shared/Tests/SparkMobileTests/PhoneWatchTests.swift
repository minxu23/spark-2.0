import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor struct PhoneWatchTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "PhoneWatch-" + UUID().uuidString)
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func put(_ library: LocalLibrary, _ id: String, _ title: String, _ body: String, days: Int = 0, link: String? = nil, category: String = "剪藏") async throws {
        let time = Int(now.timeIntervalSince1970) - days * 86_400
        var entry = LocalLibrary.Entry(id: id, title: title, rev: 1, created: time, updated: time, category: category)
        entry.link = link
        try await library.create(entry, body: body, files: [])
    }

    @Test func pointsOutNewMaterialOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await put(library, "old", "旧文", "电网的容量。")
        var watch = PhoneWatch(library)
        let names: Set<String> = ["电网"]
        await watch.check(names, at: now)
        #expect(watch.rows(names, at: now).isEmpty && watch.problem == nil)

        try await put(library, "new", "新文", "电网要扩建了。", link: "https://example.com/a?utm_source=x")
        try await put(library, "else", "别的", "与此无关。")
        // Came today and was made long ago, as with the first sync from a Mac.
        try await put(library, "late", "很久以前", "电网的历史。", days: 30)
        try await put(library, "note", "随手记", "电网。", category: "随手记")
        await watch.check(names, at: now)
        let row = try #require(watch.rows(names, at: now).first)
        #expect(watch.rows(names, at: now).count == 1 && row.title == "新文" && row.item.words == "关注的「电网」有新资料")
        #expect(watch.rows([], at: now).isEmpty)

        // Spark was closed in between.
        watch = PhoneWatch(library)
        await watch.check(names, at: now)
        #expect(watch.rows(names, at: now) == [row])
        watch.postpone(row, until: now.addingTimeInterval(60))
        #expect(watch.rows(names, at: now).isEmpty && watch.rows(names, at: now.addingTimeInterval(61)).count == 1)
        watch.finish(row)

        try await put(library, "repost", "转载", "电网要扩建了。")
        try await put(library, "same", "同一页", "电网要扩建了，略有不同。", link: "https://example.com/a")
        await watch.check(names, at: now)
        #expect(watch.rows(names, at: now.addingTimeInterval(61)).isEmpty)
    }
}
