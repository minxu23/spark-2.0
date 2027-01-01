import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainV76Tests {
    typealias P = ResearchPipeline
    let team = P.Team(research:"r",author:"a",critic:"c",editor:"e")
    enum Stop: Error { case verified }

    @Test func legacyAnalysisHasNoPathToFact() throws {
        func decode(_ text:String) throws -> String? {
            try JSONDecoder().decode(P.AtomicParagraphInput.self,from:Data(text.utf8)).classification
        }
        #expect(try decode(#"{"kind":"事实","observations":[],"analysis":"应当扩大。"}"#) == "观点")
        #expect(try decode(#"{"analysisKind":"无","observations":[],"analysis":"应当扩大。"}"#) == nil)
        #expect(try decode(#"{"analysisKind":"假设","observations":[],"analysis":"或适用。"}"#) == "假设")
        #expect(try decode(#"{"analysisKind":"观点","observations":[],"analysis":null}"#) == nil)
    }

    @Test func numberedPassageMustBeComplete() throws {
        let p = ResearchCorpus.Passage(id:1,source:1,paragraph:2,offset:0,title:"实验",text:"单机达标。集群失败。",assessment:"待查")
        let sent = P.SentenceBank([p]).formatted([p],includeAssessment:false)
        func recorded(_ text:String) -> ResearchTrace.Inclusion {
            ResearchTrace.Delivery(stage:P.Stage.challenge.rawValue,target:"盲读",context:text,passages:[1:p]).inclusion(1)
        }
        #expect(recorded(sent) == .full)
        #expect(recorded(sent.replacingOccurrences(of:"集群失败。",with:"")) != .full)
        #expect(recorded("[E1]") != .full)
    }

    @Test func aMalformedParagraphRepairsOnlyThatPosition() async throws {
        let corpus = try ResearchCorpus([.init(title:"运行记录",paragraphs:["风机功耗下降。","并机效果未知。"])])
        let p = P(question:"能耗",corpus:corpus,limit:16,chapterLimit:2,tracking:true,policy:.atomic)
        var targeted = 0
        do {
            _ = try await p.runTeam(team,send:{ _,req in
                switch req.stage {
                case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风机","metricOrScope":"单机","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":2,"actor":"风机","metricOrScope":"双机","evidenceKind":"实测"}]}"#
                case .challenge: return #"{"counters":[]}"#
                case .write:
                    if req.prompt.contains("只修复第2段") {
                        targeted += 1
                        #expect(req.prompt.contains("cardIDs") && !req.context.contains("完好段"))
                        return #"{"chapter":1,"title":"能耗","paragraphs":[{"analysisKind":"无","observations":[{"text":"风机功耗下降。","cardIDs":["F1"]}]}]}"#
                    }
                    if req.prompt.contains("只写第1章") {
                        return #"{"chapter":1,"title":"单机功耗下降","paragraphs":[{"analysisKind":"观点","observations":[{"text":"风机功耗下降。","cardIDs":["F1"]}],"analysis":"完好段。"},{"analysisKind":"无","observations":[{"text":"错引。","cardIDs":["F2"]}]}]}"#
                    }
                    return #"{"chapter":2,"title":"并机效果未知","paragraphs":[{"analysisKind":"无","observations":[{"text":"并机效果未知。","cardIDs":["F2"]}]}]}"#
                case .review:
                    let items = try #require(p.savedDraft?.sections.first?.items)
                    #expect(items.map(\.id) == ["C1.1","C1.2"])
                    #expect(items.first?.analysis == "完好段。" && items.last?.evidence == [1])
                    throw Stop.verified
                default: throw ResearchFailure("意外调用")
                }
            })
            Issue.record("missing review")
        } catch Stop.verified { #expect(targeted == 1) }
    }

    @Test func largeCounterSetNeverDisappearsAndBadRoutingBroadensReview() async throws {
        let corpus = try ResearchCorpus([.init(title:"质量",paragraphs:["失败条件待复验。"])])
        let passages = corpus.batches.flatMap { $0 }
        let bank = P.SentenceBank(passages)
        let facts = (1...10).map { P.AtomicFactCard(id:"F\($0)",passage:1,sentences:[1],chapter:1,actor:"设备",metricOrScope:"功率",evidenceKind:"实测") }
        let cards = (1...60).map { P.AtomicCounterCard(id:"X\($0)",passage:1,sentences:[1],relation:.bounds,summary:String(repeating:"大负载下未复现。",count:30)) }
        let packets = try P.writingPackets(facts,counters:cards,bank:bank)
        #expect(packets.count > 1)
        #expect(Set(packets.flatMap(\.counters).map(\.id)) == Set(cards.map(\.id)))
        #expect(Set(packets.flatMap(\.facts).map(\.id)) == Set(facts.map(\.id)))
        let engine = P(question:"验收",corpus:corpus,limit:20,tracking:true,policy:.atomic)
        let items = (1...4).map { P.Unit(id:"C1.\($0)",section:1,kind:"事实",text:"记录",evidence:[],dependencies:[],revision:1) }
        let routes = try await engine.routeCounters(cards,to:items,bank:bank,ask:{ _ in
            #"{"routes":[{"cardID":"X1","claims":["C7.1"]}]}"#
        },progress:{ _ in })
        #expect(routes.count == 60 && routes.values.allSatisfy { $0.count == 4 })
    }
}
