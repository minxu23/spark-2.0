import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainReviewCostTests {
    typealias P = ResearchPipeline
    let team = P.Team(research:"r",author:"a",critic:"c",editor:"e")
    struct Stop: Error {}

    private func run(_ review:String) async throws -> (P, P.Report?) {
        let corpus = try ResearchCorpus([.init(title:"运行记录",paragraphs:["风机功耗下降。","并机效果未知。"])])
        let p = P(question:"能耗",corpus:corpus,limit:30,chapterLimit:2,tracking:true,policy:.atomic)
        let report = try? await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风机","metricOrScope":"单机","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":2,"actor":"风机","metricOrScope":"双机","evidenceKind":"实测"}]}"#
            case .challenge: return #"{"counters":[{"passage":2,"sentences":[1],"relation":"bounds","summary":"甲"},{"passage":2,"sentences":[1],"relation":"bounds","summary":"乙"}]}"#
            case .write:
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                let text = n == 1 ? "风机功耗下降。" : "并机效果未知。"
                return #"{"chapter":\#(n),"title":"记录","paragraphs":[{"analysisKind":"无","observations":[{"text":"\#(text)","cardIDs":["F\#(n)"]}]}]}"#
            case .review: return review
            default: throw Stop()
            }
        })
        return (p,report)
    }
    private func rows(_ row:(String)->String) -> String {
        "{\"reviews\":["+["C1.1","C2.1"].map(row).joined(separator:",")+"]}"
    }

    @Test func aCardNeedsNoMatchInEveryBlockButIsNeverDropped() async throws {
        let corpus = try ResearchCorpus([.init(title:"质量",paragraphs:["失败条件待复验。"])])
        let bank = P.SentenceBank(corpus.batches.flatMap { $0 })
        let cards = (1...4).map { P.AtomicCounterCard(id:"X\($0)",passage:1,sentences:[1],relation:.bounds,summary:"边界") }
        // Two claim blocks: each claim alone nearly fills one routing block.
        let items = (1...4).map { P.Unit(id:"C1.\($0)",section:1,kind:"观点",text:String(repeating:"很长的记录。",count:800),evidence:$0 == 4 ? [1] : [],dependencies:[],revision:1) }
        let engine = P(question:"验收",corpus:corpus,limit:20,tracking:true,policy:.atomic)
        var blocks = 0
        let routes = try await engine.routeCounters(cards,to:items,bank:bank,ask:{ req in
            blocks += 1
            let first = req.context.contains("C1.1")
            let rows = (1...4).map { n in
                let claims = n == 1 && first ? #""C1.1""# : ""
                return #"{"cardID":"X\#(n)","claims":[\#(claims)]}"#
            }
            return "{\"routes\":["+rows.joined(separator:",")+"]}"
        },progress:{ _ in })
        #expect(blocks > 1)
        // C1.4 shares the cards' passage. That link alone is not a match.
        #expect(routes["X1"] == ["C1.1","C1.4"])
        #expect(["X2","X3","X4"].allSatisfy { routes[$0]?.count == 4 })
    }

    @Test func clearedCountersMayShareOneReason() async throws {
        let (p,_) = try await run(rows { id in
            #"{"id":"\#(id)","observationsSupported":false,"reason":"依据不足","counterStatus":[{"cardID":"X1","status":"unclosed","reason":"条件不同"}],"irrelevant":["X2"],"irrelevantReason":"指标不同"}"#
        })
        #expect(p.trace.deliveries.filter { $0.stage == P.Stage.review.rawValue }.map(\.outcome) == [.accepted])
    }

    @Test(arguments:[
        #""counterStatus":[{"cardID":"X1","status":"addressed","reason":"理由"}],"irrelevant":[],"irrelevantReason":"""#,
        #""counterStatus":[{"cardID":"X1","status":"addressed","reason":"理由"}],"irrelevant":["X1","X2"],"irrelevantReason":"理由""#,
        #""counterStatus":[{"cardID":"X1","status":"addressed","reason":"理由"}],"irrelevant":["X2","X2"],"irrelevantReason":"理由""#,
        #""counterStatus":[{"cardID":"X1","status":"addressed","reason":"理由"}],"irrelevant":["X2"],"irrelevantReason":"  ""#,
        #""counterStatus":[{"cardID":"X1","status":"addressed","reason":"理由"}],"irrelevant":["X2","X9"],"irrelevantReason":"理由""#,
    ]) func aCounterLeftOutOrListedTwiceIsRefused(_ checks:String) async throws {
        let (p,_) = try await run(rows { #"{"id":"\#($0)","observationsSupported":true,"reason":"记录","# + checks + "}" })
        #expect(p.trace.deliveries.filter { $0.stage == P.Stage.review.rawValue }.allSatisfy { $0.outcome == .invalid })
    }
}

@MainActor struct BrainReviewOverlapTests {
    typealias P = ResearchPipeline

    private func run(parallel:Bool) async throws -> (peak:Int, notes:[String], markdown:String) {
        let corpus = try ResearchCorpus([.init(title:"运行记录",paragraphs:(1...8).map { "样本\($0)功耗下降。" })])
        let p = P(question:"能耗",corpus:corpus,limit:40,chapterLimit:2,tracking:true,policy:.atomic)
        var active = 0, peak = 0, reviews = 0
        let team = P.Team(research:"r",author:"a",critic:"c",editor:"e")
        let report = try await p.runTeam(team,parallelBatches:parallel,send:{ _,req in
            switch req.stage {
            case .read:
                let rows = (1...8).map { n in #"{"passage":\#(n),"sentences":[1],"chapter":\#(n <= 4 ? 1 : 2),"actor":"风机","metricOrScope":"功耗","evidenceKind":"实测"}"# }
                return "{\"cards\":["+rows.joined(separator:",")+"]}"
            case .challenge: return #"{"counters":[{"passage":8,"sentences":[1],"relation":"bounds","summary":"甲"}]}"#
            case .write:
                let first = req.prompt.contains("只写第1章") ? 1 : 5
                let rows = (first..<first+4).map { n in #"{"analysisKind":"无","observations":[{"text":"样本\#(n)功耗下降。","cardIDs":["F\#(n)"]}]}"# }
                return "{\"chapter\":\(first == 1 ? 1 : 2),\"title\":\"记录\",\"paragraphs\":["+rows.joined(separator:",")+"]}"
            case .review:
                reviews += 1
                active += 1; peak = max(peak,active)
                // The first batch answers last, so merge order differs from arrival order.
                try await Task.sleep(for:.milliseconds(reviews == 1 ? 60 : 5))
                active -= 1
                let ids = ["C1.1","C1.2","C1.3","C1.4","C2.1","C2.2","C2.3","C2.4"].filter { req.context.contains($0+"【") }
                let rows = ids.map { #"{"id":"\#($0)","observationsSupported":false,"reason":"依据\#($0)","counterStatus":[],"irrelevant":["X1"],"irrelevantReason":"无关"}"# }
                return "{\"reviews\":["+rows.joined(separator:",")+"]}"
            case .revise: return #"{"edits":[]}"#
            default: throw ResearchFailure("停在签发前")
            }
        })
        return (peak,report.versions?.log.filter { $0.contains("· 依据") } ?? [],report.markdown)
    }

    @Test func reviewBatchesMayRunTogetherWithoutChangingTheResult() async throws {
        let one = try await run(parallel:false), two = try await run(parallel:true)
        #expect(one.peak == 1 && two.peak == 2)
        #expect(one.notes == two.notes && one.markdown == two.markdown)
    }
}
