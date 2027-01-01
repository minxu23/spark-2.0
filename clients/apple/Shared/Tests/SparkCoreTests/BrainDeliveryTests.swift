import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainDeliveryTests {
    @Test func pendingUnionExcludesDirectDuplicatesAndLegacyDoesNotSign() {
        let rows = (1...39).map { n in
            ResearchVersions.Item(id:"C\(n)",section:1,kind:n > 24 && n <= 32 ? "观点" : "事实",
                                  text:"判断", evidence:[1], dependencies:n > 24 && n <= 32 ? ["C\(n - 1)"] : [],revision:1)
        }
        let pending = Set(rows.prefix(24).map(\.id))
        let parts = BrainEditionContract.partition(rows, unresolved: pending)
        #expect(parts.direct.count == 24 && parts.affected.count == 8 && parts.supported.count == 7)
        #expect(Set(parts.direct + parts.affected).count == 32)
        let both = BrainEditionContract.partition(rows, unresolved: pending.union(["C28"]))
        #expect(both.direct.count == 25 && both.affected.count == 7)
        let old = ResearchArchive(question: "旧版", markdown: "正式报告", claims: [], baseline: [])
        #expect(BrainEditionContract(old, permitted: [:]).state == .legacy)
    }

    @Test func omittedNonNumericClauseAndForeignEvidenceCannotInheritSupport() throws {
        let corpus = try ResearchCorpus([.init(title:"来源", paragraphs:["冷链运转。"])])
        let engine = ResearchPipeline(question:"冷链", corpus:corpus, limit:4, tracking:true)
        engine.traceStart(corpus.batches.flatMap { $0 })
        let item = ResearchVersions.Item(id:"A",section:1,kind:"事实",text:"冷链运转。损耗下降。",evidence:[1],dependencies:[],revision:1)
        for values in [[[1]], [[1],[1,998]], [[1],[]]] {
            let row = ResearchPipeline.CheckRow(id:"A",status:"pass",reason:"核对",support:nil,basis:nil,
                clauseSupport:values.enumerated().map { .init(clause:$0.offset+1,basis:"原文",evidence:$0.element) })
            #expect(ResearchPipeline.convergentProof(row:row,item:item,sources:.init(originals:engine.tracePassages,bank:[1])) == nil)
        }
    }
}
