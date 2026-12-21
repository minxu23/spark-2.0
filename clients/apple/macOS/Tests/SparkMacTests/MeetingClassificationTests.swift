import Testing
@testable import SparkMac

struct MeetingClassificationTests {
    private func talk(_ path: String, source: String) -> Article {
        Article(id: "local:Spark/会议/\(path)/演讲.md", kind: "会议", source: source,
                title: "演讲", summary: "", sections: [])
    }

    @Test func legacyTracksShareEdition() {
        var security = talk("2026 OCP Global Summit/Security/transcripts", source: "Security")
        security.meta = ShelfMetadata(["series":"Security", "year":"2025"])
        var ai = talk("2026 OCP Global Summit/AI Clusters/speech", source: "AI Clusters")
        ai.meta = ShelfMetadata(["topic":"芯片"])
        #expect(security.edition == "OCP Global Summit · 2026")
        #expect(ai.edition == security.edition)
        #expect(Meeting.grouped([security, ai]).count == 1)
        #expect(security.shelfSubject == "Security")
        #expect(ai.shelfSubject == "芯片")
        #expect(ai.shelfMatch("OCP AI Clusters"))
    }

    @Test func yearDirectoriesAndLegacyNames() {
        for path in ["论坛/2026/系统/分场", "2026/论坛/系统", "论坛 2026/系统"] {
            let item = talk(path, source: "旧名")
            #expect(item.edition == "论坛 · 2026")
            #expect(item.shelfSubject == "系统")
            #expect(item.shelfMatch("旧名"))
        }
        let old = Article(id: "old", kind: "会议", source: "会议/OCP 2025", title: "", summary: "", sections: [])
        #expect(old.edition == "OCP · 2025")
    }

    @Test func sameNameSeparatesMetadataYearsAndUnknownYear() {
        var old = talk("论坛/甲", source: "论坛")
        old.meta = ShelfMetadata(["year":"2025"])
        var recent = talk("论坛/乙", source: "论坛")
        recent.meta = ShelfMetadata(["year":"2026"])
        var unknown = talk("论坛/丙", source: "论坛")
        unknown.modified = .init(timeIntervalSince1970: 1700000000)
        let groups = Meeting.grouped([recent, unknown, old])
        #expect(groups.map(\.id) == ["论坛 · 2026", "论坛", "论坛 · 2025"])
        #expect(groups.map(\.year) == ["2026", "", "2025"])
        #expect(groups.allSatisfy { $0.lines == "论坛" })
    }

    @Test func equivalentPathsUseOneNavigationKey() throws {
        let items = ["2026 论坛", "论坛 2026", "2026/论坛", "论坛/2026"].map {
            talk($0 + "/系统/transcripts", source: "系统")
        }
        let groups = Meeting.grouped(items)
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.id == "论坛 · 2026")
        #expect(group.year == "2026")
        #expect(group.articles.count == items.count)
        #expect(items.allSatisfy { Meeting.name($0) == group.id && $0.edition == group.id })
    }
}
