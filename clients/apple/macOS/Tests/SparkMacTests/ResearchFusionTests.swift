import Foundation
import Testing

@testable import SparkMac

struct ResearchFusionTests {
  typealias R = ResearchRetrieval
  func hit(_ id: String) -> R.Hit {
    let a = ResearchRetrievalTests().article(id, "doc " + id, "fixture " + id)
    return .init(
      article: a, passage: .init(section: 1, offset: 0, endSection: 1, text: a.sections[0]),
      score: 0, similarity: nil, matched: [], work: id)
  }

  @Test func repeatedQueriesGetOnlyOneVoteAndDissentSurvives() {
    var fusion = R.Fusion()
    let a = ["shared", "one", "old"].map(hit)
    let b = ["other", "old", "two"].map(hit)
    fusion.add([a, b, a, a])
    #expect(fusion.routes.count == 2)
    #expect(fusion.ranked().first?.work == "old")
    let batch = fusion.batch([a, b], excluding: [], limit: 4)
    #expect(Set(batch.map(\.work)).isSuperset(of: ["shared", "other", "old"]))
    #expect(Set(batch.map(\.work)).count == batch.count)
    let carried = fusion.batch([["new"].map(hit)], excluding: [hit("other"), hit("one")], limit: 2)
    #expect(carried.map(\.work) == ["new", "old"])
  }

  @Test func secondReadingCannotRecycleTheFirstWeakWindow() async throws {
    let example = ResearchRetrievalTests()
    var doc = example.article("book", "turbine", String(repeating: "turbine power. ", count: 25))
    doc.sections += [
      String(repeating: "baseline at small scale. ", count: 19),
      String(repeating: "field failure. ", count: 25),
      String(repeating: "new context data. ", count: 24),
    ]
    let index = try await ResearchIndex.build([doc])
    let h = try #require(try await index.search("turbine").first)
    let a = try R.windows(h, query: "turbine", questions: [])
    let b = try R.windows(h, query: "turbine", questions: [], excluding: a)
    #expect(a.count == 3)
    #expect(b.count == 1)
    #expect(!a.contains(b[0]))
    #expect(try R.windows(h, query: "turbine", questions: [], excluding: a + b).isEmpty)
  }

  @Test func reconsiderationHidesSelectedWorksAndChecksIds() async throws {
    let a = hit("already")
    let b = hit("weak")
    let c = hit("missed")
    var fusion = R.Fusion()
    fusion.add([[a, b, c]])
    let result = try await R.reconsider(
      "topic", focus: "", fusion: fusion, examined: [a, b], selected: [a]
    ) { _, text in
      #expect(!text.contains("already"))
      #expect(text.contains("换段") && text.contains("补读"))
      return "[1,2]"
    }
    #expect(Set(result.pool.map(\.work)) == ["weak", "missed"])
    await #expect(throws: LibraryWriter.Failure.self) {
      try await R.reconsider("topic", focus: "", fusion: fusion, examined: [a, b], selected: [a]) {
        _, _ in "[1,1,3]"
      }
    }
  }
}
