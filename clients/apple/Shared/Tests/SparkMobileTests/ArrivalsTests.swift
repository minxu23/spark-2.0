import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// What 「新到」 and the card of 「今天」 are made of. All material here is made up.
@Suite struct ArrivalsTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "spark-arrivals-" + UUID().uuidString)

    private func put(_ library: LocalLibrary, _ id: String, _ category: String, _ source: String, at updated: Int, body: String = "正文", archived: Bool = false) async throws {
        var entry = LocalLibrary.Entry(id: id, title: id, rev: 1, created: updated, updated: updated)
        (entry.category, entry.source, entry.archived) = (category, source, archived)
        let folder = await library.folder(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: folder.appending(path: LocalLibrary.body(1)))
        try await library.save(entry)
    }

    @Test func oneMeetingThatCameAtOnceStandsAsOne() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        try await put(library, "news", "信息", "某来源", at: 500)
        for (number, time) in [400, 450, 300].enumerated() { try await put(library, "talk\(number)", "会议", "示例大会", at: time) }
        try await put(library, "one", "播客", "只来了一期的节目", at: 420)
        try await put(library, "early", "会议", "示例大会", at: 50)
        try await put(library, "gone", "播客", "只来了一期的节目", at: 430, archived: true)
        try await put(library, "loose", "会议", "", at: 200)
        try await put(library, "also", "会议", "", at: 210)
        let all = try await library.arrivals(since: 100, limit: 20, [:], nil)
        #expect(all.count == 6)
        guard case .article(let first) = all[0], case .batch(let category, let name, let count, let updated) = all[1] else {
            Issue.record("\(all)")
            return
        }
        #expect(first.id == "news" && category == "会议" && name == "示例大会" && count == 3 && updated == 450)
        // A programme stands by its name also with one episode. Those that name no meeting, and what came before the days counted, stand by themselves.
        #expect(all[2] == .batch(category: "播客", name: "只来了一期的节目", count: 1, updated: 420))
        #expect(all.dropFirst(3).map { if case .article(let item) = $0 { item.id } else { "" } } == ["also", "loose", "early"])
        #expect(try await library.arrivals(since: 100, limit: 2, [:], nil).count == 2)
        // A folded source stands once, and does not take the room of the others.
        try await put(library, "news2", "信息", "某来源", at: 499)
        let folded = try await library.arrivals(since: 100, limit: 2, folding: Folding(names: ["某来源"]), [:], nil)
        #expect(folded.map(\.id) == ["doc/news", "会议\n示例大会"])
    }

    @Test func summariesAndRoundupsAreNoNews() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        try await put(library, "one", "播客", "合成节目 The Show", at: 400)
        try await put(library, "round", "播客", "合成节目 The Show", at: 500)
        var round = try #require(await library.entry("round"))
        round.role = MeetingRole.theme.rawValue
        try await library.save(round)
        // The folder cannot bear the colon of the name.
        try await put(library, "sum", "播客", "合成节目 The Show", at: 510, body: "# 合成节目: The Show\n\n## 节目总结\n\n合成。")
        var summary = try #require(await library.entry("sum"))
        summary.title = "合成节目: The Show"
        try await library.save(summary)
        #expect(try await library.arrivals(since: 100, limit: 20, [:], nil) == [.batch(category: "播客", name: "合成节目 The Show", count: 1, updated: 400)])
    }

    /// Nor are they unread: no count has them, and neither has the list of the unread.
    @Test func summariesAndRoundupsAreNotCountedAsUnread() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        try await put(library, "one", "播客", "示例节目", at: 400)
        for (id, role) in [("round", MeetingRole.theme), ("sum", .overview)] {
            try await put(library, id, "播客", "示例节目", at: 500)
            var entry = try #require(await library.entry(id))
            entry.role = role.rawValue
            try await library.save(entry)
        }
        func asked(_ operation: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
            var request = URLRequest(url: try #require(URL(string: "https://library.invalid/api/v1/" + operation)))
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let data = try await library.send { [:] }(request, nil, .init(idle: 1, total: 1)).0
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func first(_ value: [String: Any], _ key: String) -> [String: Any]? { (value[key] as? [[String: Any]])?.first }
        let facets = try await asked("shelf_facets")
        #expect((facets["lists"] as? [String: Any])?["unread"] as? Int == 1)
        #expect(first(facets, "categories")?["unread"] as? Int == 1 && first(facets, "sources")?["unread"] as? Int == 1)
        #expect(first(facets, "categories")?["count"] as? Int == 3)
        var filter = ShelfFilter()
        filter.list = .unread
        #expect(try await library.timelineRows(filter, order: .newest, states: [:], there: nil, hideOverviews: false).map(\.id) == ["one"])
        // The tab of everything leaves them out as well; the page of the programme gathers them by itself.
        #expect(try await library.timelineRows(ShelfFilter(), order: .newest, states: [:], there: nil, hideOverviews: true).map(\.id) == ["one"])
        #expect(try await library.tallies([:])["示例节目"]?.unread == 1)
        #expect(try await library.unread(of: ["示例节目"], [:]) == ["one"])
        let brief = try await asked("brief", ["today": 100])
        #expect(brief["total"] as? Int == 1 && brief["unread"] as? Int == 1)
    }

    @Test func theEditionIsTodaysAndKeepsItsNumbers() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LocalLibrary(root)
        try await library.load()
        try await put(library, "old", "简报", "", at: 50, body: "昨天的")
        #expect(try await library.edition(since: 100, [:], nil) == nil)
        try await put(library, "today", "简报", "", at: 200, body: "# 简报\n\n电网排队变长[1](https://example.org/a)，储能补位[[2]](spark:doc/x)。")
        let edition = try #require(try await library.edition(since: 100, [:], nil))
        #expect(edition.item.id == "today" && edition.words == "电网排队变长[1]，储能补位[2]。")
        #expect(try await library.arrivals(since: 0, limit: 5, [:], nil).isEmpty)
    }
}
