import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainReviewCycleTests {
    typealias P = ResearchPipeline
    enum Case { case multiple, drift, unchanged, cycle, leadFailure, leadOnly }

    /// Exercise the public team path. The second chapter is a tempting but
    /// unrelated target for a critic who forgets the original dispute.
    private func run(_ scenario:Case) async throws {
        let c = try ResearchCorpus([.init(title:"基线",paragraphs:["样本测量。"])])
        let p = P(question:"性能",corpus:c,limit:60,chapterLimit:2,tracking:true,policy:.directed)
        var edits = 0, summaries = 0, checks = 0, signs = 0, replies = 0
        let ids = ["C1.1","C1.2","C1.3","C2.1","C2.2","C2.3"]
        let team = P.Team(research:"r",author:"a",critic:"c",editor:"e")
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read: return #"[{"id":1,"chapter":1,"note":"记录"}]"#
            case .write:
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                let line = #"{"kind":"观点","text":"初始判断。","evidence":[1]}"#
                return "{\"chapter\":\(n),\"title\":\"样本\",\"paragraphs\":["+Array(repeating:line,count:3).joined(separator:",")+"]}"
            case .summary:
                summaries += 1
                if scenario == .leadFailure && edits > 0 { return "{}" }
                let heading = edits == 0 && summaries == 1 ? "初始标题" : "校准标题"
                return #"{"titles":["\#(heading)","范围"],"summary":[{"kind":"观点","text":"\#(heading)","claims":["C1.1"]}],"insights":[{"title":"核对","kind":"观点","text":"样本有限","claims":["C1.1"]}]}"#
            case .challenge: return #"[{"evidence":1,"basis":"E1.1","issue":"样本量不足"}]"#
            case .review, .recheck:
                let visible = ids.filter { req.context.contains($0) }
                return "["+visible.map { id in
                    #"{"id":"\#(id)","status":"pass","reason":"与原文一致","support":[[1]]}"#
                }.joined(separator:",")+"]"
            case .adjudicate:
                checks += 1
                let drift = scenario == .drift && edits > 0 && replies == 0
                if edits > 0 {
                    #expect(req.context.contains("C1.1") && req.context.contains("缺少样本边界"))
                    replies += 1
                }
                let target = drift ? "C2.1" : "C1.1"
                let ok = scenario == .leadOnly || edits >= 2 || (scenario == .drift && edits > 0) || scenario == .leadFailure && edits > 0
                let verdict = ok ? "addressed" : "revise"
                return #"[{"number":1,"claim":"\#(target)","outcome":"\#(verdict)","reason":"缺少样本边界"}]"#
            case .revise:
                edits += 1
                var text = edits == 1 ? "仅在小样本。" : "仅在受控样本。"
                if scenario == .unchanged || (scenario == .cycle && edits == 2) { text = "初始判断。" }
                return #"[{"id":"C1.1","change":{"kind":"观点","text":"\#(text)","evidence":[1]}}]"#
            case .crossCheck:
                signs += 1
                if scenario == .leadOnly && signs == 1 {
                    return #"{"status":"revise","reason":"收窄摘要","chapters":[],"targets":["初始标题"]}"#
                }
                #expect(req.context.contains("校准标题") && !req.context.contains("初始标题"))
                return #"{"status":"pass","reason":"一致","chapters":[],"targets":[]}"#
            default: throw ResearchFailure("未预计阶段")
            }
        })
        let final = try #require(report.versions?.current)
        switch scenario {
        case .multiple:
            #expect(edits == 2 && checks == 3 && summaries == 2)
            #expect(final.status == .published && signs == 1)
            #expect(final.markdown.contains("仅在受控样本。"))
        case .drift:
            #expect(checks == 3 && signs == 1)
            #expect(p.trace.resolutions?.first?.claim == "C1.1")
        case .unchanged, .cycle:
            #expect(edits == (scenario == .cycle ? 2 : 1))
            #expect(signs == 0 && final.status == .partial && !final.pending.isEmpty)
            #expect(report.versions?.issues.filter { $0.closed }.isEmpty == true)
            if scenario == .cycle { #expect(final.markdown.contains("仅在小样本。")) }
        case .leadOnly:
            #expect(signs == 2 && summaries == 2 && edits == 0 && checks == 1)
            #expect(final.status == .published)
        case .leadFailure:
            #expect(signs == 0 && final.status == .partial && !final.pending.isEmpty)
            #expect(!final.markdown.contains("校准标题"))
            #expect(p.trace.support?.isEmpty == true && p.trace.resolutions?.first?.outcome == .pending)
            #expect(!(final.markdown.contains("初始标题") && final.markdown.contains("仅在小样本。")))
        }
    }
    @Test func leadOnlyRevisionLeavesBodyAndChecksAlone() async throws { try await run(.leadOnly) }

    @Test func reconsiderOnlyRulingsThatRelyOnAChangedNeighbour() throws {
        let items = (1...3).map { n in
            P.Unit(id:"C1.\(n)",section:1,kind:"观点",text:"判断。",evidence:[1],dependencies:[],revision:1)
        }
        let prior = [2,3].map { n in
            P.Resolution(evidence:1,claim:"C1.1",outcome:.addressed,reason:"边界见 C1.\(n) 的说明",
                         basis:"边界",chapter:1,issue:"范围\(n)")
        }
        let (keep,reopen) = try P.carryObjections(prior,current:items,changed:["C1.2"])
        #expect(keep == [prior[1]])
        #expect(reopen.map(\.prior) == [prior[0]])
    }

    @Test func onlyRebuildReaderFacingEdition() async throws { try await run(.multiple) }
    @Test func criticCannotMoveAnObjectionToAnotherClaim() async throws { try await run(.drift) }
    @Test func identicalRevisionStopsWithoutSigning() async throws { try await run(.unchanged) }
    @Test func oscillatingEditsPreserveLastDistinctCandidate() async throws { try await run(.cycle) }
    @Test func failedEditionNeverSplicesStaleSummary() async throws { try await run(.leadFailure) }

    @Test func followUpUsesTheOriginalBindingButFirstReviewMustChoose() throws {
        let c = try ResearchCorpus([.init(title:"记录",paragraphs:["观察。"])])
        let p = P(question:"效果",corpus:c,limit:2,tracking:true,policy:.directed)
        let item = P.Unit(id:"C3.6",section:3,kind:"观点",text:"有限证据。",evidence:[1],dependencies:[],revision:1)
        let ticket = try P.Dispute(reopening:.init(evidence:1,claim:item.id,outcome:.revise,
                                                   reason:"限定",basis:"观察",chapter:3,issue:"范围"))
        let reply = try p.directedRows(P.ChallengeRow.self,#"{"number":1,"outcome":"addressed","reason":"已限定"}"#,expected:1)
        let result = try P.matchVerdicts(reply,jobs:[ticket],allowed:[item.id:item])
        #expect(result.first.flatMap { $0 }?.claim == item.id)
        #expect(throws:ResearchFailure.self) {
            _ = try P.matchVerdicts(reply,jobs:[P.Dispute(ticket.objection)],allowed:[item.id:item])
        }
        #expect(throws:ResearchFailure.self) {
            _ = try P.matchVerdicts(reply+reply,jobs:[ticket],allowed:[item.id:item])
        }
    }

    @Test func repairOnlyTheMisassignedRowAndRetainItsPremises() async throws {
        let c = try ResearchCorpus([.init(title:"来源",paragraphs:["独立验证材料。"])])
        let p = P(question:"验证范围",corpus:c,limit:10,tracking:true,policy:.directed)
        p.traceStart(c.batches.flatMap { $0 })
        let items = (1...4).map { i in
            P.Unit(id:"C1.\(i)",section:1,kind:"观点",text:"当前判断\(i)。",evidence:[1],
                   dependencies:i > 1 && i < 4 ? ["C1.\(i-1)"] : [],revision:2)
        }
        let disputes = try [3,4].map { n in
            try P.Dispute(reopening:.init(evidence:1,claim:"C1.\(n)",outcome:.revise,
                                          reason:"理由\(n)",basis:"独立验证",chapter:1,issue:"原异议\(n)"))
        }
        var calls = 0
        let final = try await p.weigh(disputes,body:items,sources:.init(originals:p.tracePassages,bank:[1]),ask:{ req in
            calls += 1
            if calls == 1 {
                return #"[{"number":2,"claim":"C1.4","outcome":"addressed","reason":"四已核"},{"number":1,"claim":"C1.1","outcome":"addressed","reason":"换了对象"}]"#
            }
            #expect(!req.context.contains("原异议4") && !req.context.contains("当前判断4"))
            #expect(req.context.contains("当前判断1") && req.context.contains("当前判断2"))
            return #"{"number":1,"claim":"C1.3","outcome":"pending","reason":"仍需查证"}"#
        },progress:{ _ in })
        #expect(calls == 2)
        #expect(final.map(\.claim) == ["C1.3","C1.4"])
        #expect(final.map(\.outcome) == [.pending,.addressed])
        #expect(final.map(\.issue) == ["原异议3","原异议4"])
    }
}
