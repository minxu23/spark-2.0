import Foundation
import Testing
@testable import SparkCore

/// minxu23, 2027-01-01: an unmet applicability limit is printed under 局限 and
/// no longer blocks signing. Contradictions and same-origin notes still block.
@MainActor struct BrainLimitationTests {
    typealias P = ResearchPipeline

    private func run(_ relation:String, judged:String? = nil) async throws -> (P.Report, leadMaterial:String, signMaterial:String) {
        let corpus = try ResearchCorpus([.init(title:"风场运行记录",paragraphs:["一号机功耗下降。","结论只适用于低风速。"])])
        let p = P(question:"能耗",corpus:corpus,limit:60,chapterLimit:1,tracking:true,policy:.atomic)
        var lead = "", sign = ""
        let report = try await p.runTeam(.init(research:"r",author:"a",critic:"c",editor:"e"),send:{ _,req in
            switch req.stage {
            case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"}]}"#
            case .challenge: return #"{"counters":[{"passage":2,"sentences":[1],"relation":"\#(relation)","summary":"只适用于低风速"}]}"#
            case .write:
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                return #"{"chapter":\#(n),"title":"记录","paragraphs":[{"observations":[{"text":"一号机功耗下降。","cardIDs":["F1"]}],"analysis":"下降值得复核。","analysisKind":"观点","dependsOn":[]}]}"#
            case .consistency: return #"{"routes":[{"cardID":"X1","claims":["C1.1","C2.1"]}]}"#
            case .review,.recheck:
                let rows = ["C1.1","C2.1"].filter { req.context.contains($0+"【") }.map { #"{"id":"\#($0)","observationsSupported":true,"reason":"原句支持","counterStatus":[{"cardID":"X1","status":"unclosed","relation":"\#(judged ?? "")","reason":"正文未写风速条件"}],"irrelevant":[],"irrelevantReason":""}"# }
                return "{\"reviews\":["+rows.joined(separator:",")+"]}"
            case .revise: return #"{"edits":[]}"#
            case .summary:
                lead = req.context
                let count = req.prompt.contains("按章序给出2") || req.context.contains("C2.1") ? 2 : 1
                let titles = ["\"低风速记录\"","\"复核建议\""].prefix(count).joined(separator:",")
                return "{\"titles\":["+titles+#"],"summary":[{"kind":"观点","text":"功耗下降值得复核。","claims":["C1.1"]}],"insights":[{"title":"复核","kind":"观点","text":"功耗下降值得复核。","claims":["C1.1"]}]}"#
            case .crossCheck:
                sign += req.context
                var ids = [String]()
                for line in req.context.split(separator:"\n") where line.contains(" ← ") {
                    let id = String(line.split(separator:" ").first ?? "")
                    if id.hasPrefix("H") || id.hasPrefix("S") || id.hasPrefix("I") { ids.append(id) }
                }
                return "{\"checks\":["+ids.map { #"{"id":"\#($0)","pass":true,"reason":"忠于正文"}"# }.joined(separator:",")+"]}"
            default: throw ResearchFailure(invalidResponse:"到此为止")
            }
        })
        return (report,lead,sign)
    }

    @Test func anUnmetLimitIsPrintedPerClaimAndTheReportIsSigned() async throws {
        let (report,lead,sign) = try await run("bounds")
        #expect(report.versions?.signingComplete == true)
        #expect(report.unresolved.isEmpty)
        let markdown = report.markdown
        #expect(markdown.contains("## 局限"))
        #expect(markdown.contains("第1章第1段（C1.1）") && markdown.contains("第2章第1段（C2.1）"))
        #expect(markdown.contains("原文：「结论只适用于低风速。」 [E2]"))
        #expect(!markdown.contains("（存在未决反证"))
        // The lead writer and the signer are told, so neither drops the limit.
        #expect(lead.contains("局限：结论只适用于低风速"))
        #expect(sign.contains("局限：结论只适用于低风速"))
    }

    /// The reviewer may find that a card labelled as a contradiction only
    /// bounds this claim. Only that label can be relaxed, never same origin.
    @Test func aPairJudgedAsALimitIsPrintedAndDoesNotBlock() async throws {
        let (report,_,_) = try await run("contradicts",judged:"bounds")
        #expect(report.versions?.signingComplete == true)
        #expect(report.markdown.contains("原文：「结论只适用于低风速。」 [E2]"))
        let (same,_,_) = try await run("sameOrigin",judged:"bounds")
        #expect(same.versions?.signingComplete == false)
    }

    @Test(arguments:["contradicts","sameOrigin"])
    func otherOpenObjectionsStillBlockSigning(_ relation:String) async throws {
        let (report,_,_) = try await run(relation)
        #expect(report.versions?.signingComplete == false)
        #expect(report.unresolved.contains("C1.1 存在未决反证"))
        #expect(!report.markdown.contains("## 局限"))
    }
}
