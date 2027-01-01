import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainLightweightTopicTests {
    @Test func wholePacketsAndInvalidCardsAreAccountedFor() async throws {
        let packets = try ResearchPipeline.packets(["AAAA", "BBBB", "CCCC"], room: 12) { $0 }
        #expect(packets == [["AAAA","BBBB"],["CCCC"]])
        #expect(throws: ResearchFailure.self) { try ResearchPipeline.packets(["XXXX"], room: 3) { $0 } }
        let corpus = try ResearchCorpus([.init(title:"实验",paragraphs:["实测耗电下降 5%。"])])
        let engine = ResearchPipeline(question:"能耗",corpus:corpus,limit:4,tracking:true,policy:.atomic)
        do {
            _ = try await engine.runTopicCards { request in
                if request.stage == .read {
                    return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"实验","metricOrScope":"耗电","evidenceKind":"实测"}]}"#
                }
                return #"{"title":"实验","summary":"摘要","cards":[{"kind":"事实","statement":"下降 65%。","falsification":"复测无变化","cardIDs":["F1","F999"]}]}"#
            }
            Issue.record("无效来源与错数不应产生判断")
        } catch is ResearchFailure {
            #expect(engine.calls >= 2 && engine.calls <= 4)
            #expect(engine.stream.event?.phase == .paused && engine.stream.result == nil)
        }
    }

    @Test func buildTopicCardsProducesTrackableArchiveInTwoCalls() async throws {
        let corpus = try ResearchCorpus([
            .init(title: "乐观锁压测", paragraphs: ["在 90% 读负载下吞吐量提升 2.4 倍。在 80% 写负载下尾延迟恶化 3 倍。"])
        ])
        var calls = 0
        let report = try await ResearchPipeline.buildTopicCards(question: "乐观锁适用边界", corpus: corpus, maxCards: 5) { req in
            calls += 1
            if req.stage == .read {
                return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"压测","metricOrScope":"读吞吐","evidenceKind":"实测"},{"passage":1,"sentences":[2],"chapter":1,"actor":"压测","metricOrScope":"写延迟","evidenceKind":"实测"}]}"#
            }
            return #"{"title":"乐观锁适用边界","summary":"低冲突提升吞吐，高冲突退化尾延迟。","cards":[{"kind":"事实","statement":"90% 读负载下吞吐量提升 2.4 倍。","falsification":"同硬件读负载吞吐低于 1.2 倍。","cardIDs":["F1"]},{"kind":"观点","statement":"高争用写负载下尾延迟恶化 3 倍，不宜全量启用。","falsification":"引入退避策略后写争用 P99 持平悲观锁。","cardIDs":["F2"]}]}"#
        }
        #expect(calls == 2)
        #expect(report.versions?.current?.status == .partial)
        #expect(report.claims.count >= 2)
        #expect(report.markdown.contains("证伪条件"))
        let c1 = try #require(report.versions?.current?.sections[0].items[0])
        #expect(c1.confidence == nil && report.claims.allSatisfy(\.needsReview))
        #expect(c1.anchors == [.init(passage: 1, sentence: 1)])
        // Verify full compatibility with ResearchEvidence & SparkBrain.proposals
        let src = ResearchEvidence.Source(id: "doc-1", carrier: "bench-1", paragraphs: corpus.sources[0].paragraphs)
        let graph = try ResearchEvidence(corpus: corpus, sources: [src], claims: report.claims)
        let archive = ResearchArchive(
            question: "乐观锁适用边界", markdown: report.markdown, claims: report.claims,
            baseline: [ResearchArchive.fingerprint("doc-1", corpus.sources[0].paragraphs)],
            inputs: .init(ids: ["doc-1"], references: [], chapters: 2, separate: false, parent: nil, tracking: true),
            versions: report.versions, evidence: graph
        )
        let revised = ["在 90% 读负载下吞吐量仅提升 1.1 倍。在 80% 写负载下尾延迟恶化 3 倍。"]
        let revisedSrc = ResearchEvidence.Source(id: "doc-1", carrier: "bench-1", paragraphs: revised)
        let proposals = try SparkBrain.proposals(source: revisedSrc, paragraphs: revised, in: [archive])
        #expect(!proposals.isEmpty)
        #expect(proposals.first?.changedCitation == true)
    }
}
