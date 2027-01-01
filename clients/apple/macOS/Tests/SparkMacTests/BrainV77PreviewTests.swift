import Testing
@testable import SparkMac

struct BrainV77PreviewTests {
    @Test func aDocumentOfOnlyShortSentencesStillHasAPreview() async throws {
        let doc = ResearchRetrievalTests().article("short","风机扩容","欢迎收听。风机扩容。效果很好。")
        let index = try await ResearchIndex.build([doc])
        let hit = try #require(try await index.search("风机扩容",rerank:0).first)
        let row = try ResearchRetrieval.CandidatePreview(hit,terms:ResearchIndex.tokens("风机扩容"))
        #expect(row.text.contains("效果很好") || row.text.contains("风机扩容"))
        #expect(!row.passages.isEmpty)
    }
}
