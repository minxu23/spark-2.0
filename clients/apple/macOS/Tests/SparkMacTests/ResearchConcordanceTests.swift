import Foundation
import Testing
@testable import SparkMac

struct ResearchConcordanceTests {
  private func note(_ id: String, _ title: String, _ sections: [String], path: String? = nil) -> Article {
    var a = Article(id:id, kind:"论文", source:"Test", title:title, summary:"", sections:sections)
    a.documents = [.init(path:path ?? (id + ".md"), markdown:"")]
    return a
  }

  private var fixtures: [Article] {
    let definition = "Solid Oxide Fuel Cell (SOFC) 固体氧化物燃料电池（SOFC）"
    return [
      note("a","Methods",[definition, "Hydrotest and ENRG compared the lifetime of a SOFC stack."]),
      note("b","Materials",[definition, "ENRG and Hydrotest collected SOFC data in a lab."]),
      note("c","Scale",["固体氧化物燃料电池的寿命"]),
      note("d","Sampling",["solid oxide fuel cell performance"]),
      note("e","ENRG asks Hydrotest for details",["## 摘要","SOFC is in a summary", "## 正文",
        "Hydrotest supplied a partial report to ENRG."]),
      note("f","ENRG Hydrotest",["First section by ENRG.", "Hydrotest is only mentioned here."]),
      note("g","No source",["[link](https://example.org/SOFC)"]),
      note("h","Excluded",[definition], path:"报告/archive.md"),
    ]
  }

  @Test func bilingualAndCoMentionStaySeparate() throws {
    let output = try ResearchConcordance.compile("SOFC", from:fixtures)
    #expect(output.forms == ["SOFC", "solid oxide fuel cell", "固体氧化物燃料电池"])
    #expect(output.direct.map(\.id) == ["a","b","c","d"])
    #expect(output.connections.count == 1)
    let link = try #require(output.connections.first)
    #expect(link.from.map(\.id) == ["a","b"])
    #expect(link.to.map(\.id) == ["e"])
    #expect(link.to.first?.section == 4)
  }

  @Test func duplicateAndWithdrawnSourcesCannotVoteTwice() throws {
    var a = fixtures
    a[0].meta.episodeURL = URL(string:"https://example.org/article")
    a[1].meta.episodeURL = a[0].meta.episodeURL
    let output = try ResearchConcordance.compile("SOFC", from:a)
    #expect(output.forms == ["SOFC"])
    #expect(output.connections.isEmpty)
    let next = try ResearchConcordance.compile("SOFC", from:Array(fixtures.dropFirst()))
    #expect(next.forms == ["SOFC"])
    #expect(next.connections.isEmpty)
    #expect(try ResearchConcordance.compile("SOFC", from:fixtures.reversed()).direct
            == ResearchConcordance.compile("SOFC", from:fixtures).direct)
  }

  @Test func conflictingDefinitionsDoNotMerge() throws {
    let docs = [note("1","A",["Acid Base Concentration (ABC)"]),
                note("2","B",["Acid Base Concentration (ABC)"]),
                note("3","C",["Alpine Boot Collection (ABC)"]),
                note("4","D",["Alpine Boot Collection (ABC)"]),
                note("5","E",["Start with xABC and ABCD."])]
    let output = try ResearchConcordance.compile("ABC", from:docs)
    #expect(output.forms == ["ABC"])
    #expect(output.direct.count == 4)
    #expect(throws: CocoaError.self) { try ResearchConcordance.compile(".*", from:docs) }
  }

  @Test func referencesToASingleInterviewHaveOneOrigin() throws {
    let recap = note("a","Interview summary",["- 链接：https://youtu.be/abcdeFGH012?t=80"])
    let transcript = note("b","Transcript",["- 视频链接：https://www.youtube.com/watch?v=abcdeFGH012"])
    let other = note("c","Interview summary",["- 视频链接：https://www.youtube.com/watch?v=abcdeFGH456"])
    #expect(ResearchOrigin.source(recap) != nil)
    #expect(ResearchOrigin.source(recap) == ResearchOrigin.source(transcript))
    #expect(ResearchOrigin.source(recap) != ResearchOrigin.source(other))
    #expect(ResearchOrigin.source(note("d","Interview summary",["Cites https://youtu.be/abcdeFGH012"])) == nil)
  }

  @Test func paperVersionsAndMixedEvidence() throws {
    var a = fixtures[0], b = fixtures[1]
    a.meta.episodeURL = URL(string:"https://arxiv.org/pdf/2407.12345v2.pdf")
    b.meta.episodeURL = URL(string:"https://arxiv.org/abs/2407.12345")
    #expect(ResearchOrigin.source(a) != nil)
    #expect(ResearchOrigin.source(a) == ResearchOrigin.source(b))
    let links: [ResearchOrigin.Attribution] = [
      .init(document:"paper", claim:"speed", verifiedOrigin:"study"),
      .init(document:"translation", claim:"speed", verifiedOrigin:"study"),
      .init(document:"commentary", claim:"speed", verifiedOrigin:"study"),
      .init(document:"commentary", claim:"speed", verifiedOrigin:"replication"),
      .init(document:"paper", claim:"cost", verifiedOrigin:"study"),
      .init(document:"another", claim:"speed", verifiedOrigin:nil),
    ]
    let result = ResearchOrigin.observations(links)
    #expect(result.count == 3)
    #expect(result.keys.filter { $0.claim == "speed" }.count == 2)
    #expect(result[.init(claim:"speed", origin:"study")]?.count == 3)
  }
}
