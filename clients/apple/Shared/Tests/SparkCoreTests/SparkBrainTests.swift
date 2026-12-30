import Foundation
import Testing
@testable import SparkCore

struct SparkBrainTests {
    private let original = ["该实验用时 10 分钟。", "作者简介"]

    private func archive(_ id: String, _ carrier: String?, cite: Int = 1) throws -> ResearchArchive {
        let corpus = try ResearchCorpus([.init(title: "实验", paragraphs: original)])
        let claim = ResearchArchive.Claim(id: "C", chapter: "实验", paragraph: "【事实】记录 [E\(cite)]", pending: false)
        let graph = try ResearchEvidence(corpus: corpus,
            sources: [.init(id: id, carrier: carrier, paragraphs: original)], claims: [claim])
        var versions = ResearchVersions()
        let lead = ["S", "I"].map {
            ResearchVersions.Item(id: $0, section: 0, kind: "观点", text: "解释", evidence: [],
                                  dependencies: [$0 == "S" ? "C" : "S"], revision: 1)
        }
        versions.versions = [.init(status: .published, markdown: "原稿", sections: [], lead: lead, pending: [])]
        return ResearchArchive(question: "实验", markdown: "原稿", claims: [claim], baseline: [],
                               versions: versions, evidence: graph)
    }

    @Test func changedCitationOnlyReopensDependentReports() throws {
        let a = try archive("a", "paper"), b = try archive("a", "paper", cite: 2)
        let unrelated = try archive("b", "other")
        let updated = [original[0] + " 更正为 20 分钟。", original[1]]
        let item = ResearchEvidence.Source(id: "a", carrier: "paper", paragraphs: updated)
        let result = try SparkBrain.assess(.received(item, paragraphs: updated), in: [a, b, unrelated])
        #expect(result.impacts.count == 1)
        let impact = try #require(result.impacts.first)
        #expect(impact.report == a.id && impact.reason == .changedDocument)
        #expect(impact.evidence == [1] && impact.direct == ["C"] && impact.dependent == ["S","I"])
        #expect(result.unchanged == [b.id])
        #expect(a.markdown == "原稿")
    }

    @Test func editionDoesNotImplyIndependentEvidence() throws {
        let a = try archive("a", "paper")
        let copy = ResearchEvidence.Source(id: "b", carrier: "paper", paragraphs: original)
        let same = try SparkBrain.assess(.received(copy, paragraphs: original), in: [a])
        #expect(same.unchanged == [a.id] && same.impacts.isEmpty)
        let newer = ResearchEvidence.Source(id: "b", carrier: "paper", paragraphs: ["新结果"])
        let edited = try SparkBrain.assess(.received(newer, paragraphs: ["新结果"]), in: [a])
        #expect(edited.impacts.map(\.reason) == [.relatedEdition])
        #expect(try SparkBrain.assess(.withdrawn(copy), in: [a]).impacts.isEmpty)
    }

    @Test func missingCarrierIsNotAJoinKeyAndOldArchivesStayUnknown() throws {
        let a = try archive("a", nil)
        let legacy = ResearchArchive(question: "旧主题", markdown: "旧稿", claims: [], baseline: [])
        let new = ResearchEvidence.Source(id: "other", carrier: nil, paragraphs: ["新材料"])
        let result = try SparkBrain.assess(.received(new, paragraphs: ["新材料"]), in: [a, legacy])
        #expect(result.impacts.isEmpty && result.unchanged.isEmpty)
        #expect(result.withoutEvidenceIndex == [legacy.id])
    }

    @Test func accessLossIsScopedToTheActualDocument() throws {
        let a = try archive("a", "paper"), b = try archive("b", "paper")
        let withdrawn = ResearchEvidence.Source(id: "a", carrier: "paper", paragraphs: [], restricted: true)
        let cases: [(SparkBrain.Change, SparkBrain.Impact.Reason)] = [
            (.withdrawn(withdrawn), .unavailable), (.received(withdrawn, paragraphs: []), .restricted)
        ]
        for (change, reason) in cases {
            let result = try SparkBrain.assess(change, in: [a, b])
            #expect(result.impacts.map(\.report) == [a.id])
            #expect(result.impacts.map(\.reason) == [reason])
        }
    }

    @Test func staleAndExternalEventsAreRejected() throws {
        let a = try archive("a", "paper")
        let source = ResearchEvidence.Source(id: "a", carrier: "paper", paragraphs: original)
        let remote = ResearchEvidence.Source(id: "a", carrier: "paper", paragraphs: original, external: true)
        #expect(throws: ResearchFailure.self) { try SparkBrain.assess(.received(source, paragraphs: []), in: [a]) }
        #expect(throws: ResearchFailure.self) { try SparkBrain.assess(.withdrawn(remote), in: [a]) }
        #expect(throws: ResearchFailure.self) { try SparkBrain.assess(.withdrawn(source), in: [a,a]) }
    }
}
