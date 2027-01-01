import Foundation
import Testing
@testable import SparkMac

struct BrainV76PreviewTests {
    @Test func contrastsSurviveTheOpeningAndNumbers() async throws {
        var doc = ResearchRetrievalTests().article("interview","风机扩容","主持人：欢迎来到风机扩容节目，今天是第206期。")
        doc.sections += ["# 观测", "风机扩容带来的吞吐收益出现在低负载样本中。\n但是高负载下失败率升至 38%，没有复现。"]
        let index = try await ResearchIndex.build([doc])
        let hit = try #require(try await index.search("风机扩容",rerank:0).first)
        let result = try ResearchRetrieval.CandidatePreview(hit,terms:ResearchIndex.tokens("风机扩容"))
        #expect(result.text.contains("38%") && result.text.contains("低负载"))
        #expect(!result.text.contains("欢迎"))
        #expect(result.passages.allSatisfy { doc.sections.joined(separator:"\n\n").contains($0.text) })
        #expect(ResearchRetrieval.accessTerms([.init(question:"原始数据能否独立复现",terms:["数据"])]).contains("unredacted"))
        #expect(ResearchRetrieval.accessTerms([.init(question:"风机成本",terms:["价格"])]).isEmpty)
    }

    @Test func englishGreetingDoesNotSuppressTheExperiment() async throws {
        let doc = ResearchRetrievalTests().article("test","Output","Welcome to this discussion. However, output failed to rise by 3.5% in the control group.")
        let index = try await ResearchIndex.build([doc])
        let hit = try #require(try await index.search("output",rerank:0).first)
        let row = try ResearchRetrieval.CandidatePreview(hit,terms:["output"])
        #expect(row.text.contains("3.5%") && !row.text.contains("Welcome"))
    }
}
