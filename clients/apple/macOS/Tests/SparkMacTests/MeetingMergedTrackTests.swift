import Testing
@testable import SparkMac

struct MeetingMergedTrackTests {
    @Test func tracksAppearOnceAndKeepBothTalks() {
        let talks = ["Main Stage","Vision Track"].map { name in
            Article(id: "local:Spark/会议/2026 Mistral AI Now/\(name)/speech/001.md", kind: "会议", source: name, title: name, summary: "", sections: [])
        }
        let index = MeetingIndex(talks, all: talks)
        #expect(index.editions.count == 1)
        #expect(index.subject(talks[0]) == "2 个分会场")
        #expect(index.topics["Mistral AI Now"] == "2 个分会场")
        #expect(index.counts["Mistral AI Now"]?["2026"] == 2)
        #expect(Set(index.recent.map(\.shelfSubject)) == ["Vision Track", "Main Stage"])
    }
}
