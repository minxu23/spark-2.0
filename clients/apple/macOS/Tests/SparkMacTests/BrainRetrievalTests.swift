import Foundation
import Testing
@testable import SparkMac

struct BrainRetrievalTests {
    @Test func titleRouteScansEachWorkOnceAndHandlesShortResults() async throws {
        let fixture = ResearchRetrievalTests()
        let input = (1...4).map { fixture.article(String($0),"Ocean tests \($0)","正文载荷验证 \($0)") }
        let index = try await ResearchIndex.build(input+[fixture.article("copy","Ocean tests 2","来自一次转述")])
        let hits = try index.questionTitles(["Ocean tests"])
        #expect(hits.count == 4)
        #expect(Set(hits.map(\.work)).count == hits.count)
        #expect(try index.questionTitles(["Ocean tests"],limit:2).map(\.work) == Array(hits.prefix(2)).map(\.work))
        #expect(try index.questionTitles(["the","of"]).isEmpty)
        #expect(try index.questionTitles(["Ocean tests"],limit:0).isEmpty)
    }

    @Test func usesTermFrequencyAndSearchesLastPassage() async throws {
        let fixture = ResearchRetrievalTests()
        let all = (1...30).map { fixture.article(String($0),"记录 \($0)","对照实验的周期") }
        let last = fixture.article("hit","强力复现",String(repeating:"测试条件。",count:2000)+"雪岭吞吐 traceroute")
        let near = fixture.article("near","近似","雪岭家族")
        let high = fixture.article("high","甲组","rare rare rare rare")
        let low = fixture.article("low","乙组","rare more less base")
        let index = try await ResearchIndex.build(all+[near,last,low,high])
        let hits = try index.shadow(["雪岭吞吐","traceroute","不可见词","", "OR (\"*"])
        let ranked = try index.shadow(["rare"])
        #expect(ranked[0].map(\.article.id) == ["high","low"])
        #expect(hits[0].first?.article.id == "hit")
        #expect(hits[0].first?.score ?? 0 > 0)
        #expect(hits[1].first?.passage.text.contains("traceroute") == true)
        #expect(hits[2...].allSatisfy { $0.isEmpty })
        let lanes = [[ranked[0][0],ranked[0][1]],[ranked[0][0],hits[0][0]]]
        #expect(ResearchIndex.interleave(lanes,limit:2).map(\.article.id) == ["high","hit"])
        #expect(ResearchIndex.interleave(lanes).map(\.article.id) == ["high","hit","low"])
        #expect(ResearchIndex.interleave([[],[]]).isEmpty)
        #expect(ResearchIndex.fuse([hits[0],hits[1]]).filter { $0.article.id == "hit" }.count == 1)
    }
}
