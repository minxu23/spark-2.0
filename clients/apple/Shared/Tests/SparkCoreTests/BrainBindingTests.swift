import Foundation
import Testing
@testable import SparkCore

/// A fact the writer takes from a counter card needs a sentence it can be
/// checked against, and the reviewer needs to know whose sentence it is.
@MainActor struct BrainBindingTests {
    typealias P = ResearchPipeline

    @Test func aCounterFactCanBeCitedAndTheReviewerSeesWhereItComesFrom() async throws {
        let corpus = try ResearchCorpus([.init(title:"风场运行记录",paragraphs:["一号机功耗下降。","二号机功耗没有下降。"])])
        let p = P(question:"能耗",corpus:corpus,limit:40,chapterLimit:1,tracking:true,policy:.atomic)
        var review = "", writing = "", revision = ""
        _ = try? await p.runTeam(.init(research:"r",author:"a",critic:"c",editor:"e"),send:{ _,req in
            switch req.stage {
            case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"}]}"#
            case .challenge: return #"{"counters":[{"passage":2,"sentences":[1],"relation":"contradicts","summary":"二号机例外"}]}"#
            case .write:
                writing = req.prompt + req.context
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                return #"{"chapter":\#(n),"title":"记录","paragraphs":[{"observations":[{"text":"一号机功耗下降。","cardIDs":["F1"]},{"text":"二号机功耗没有下降。","cardIDs":["X1"]}],"analysis":"下降不是普遍结果。","analysisKind":"观点","dependsOn":[]}]}"#
            case .consistency: return #"{"routes":[{"cardID":"X1","claims":["C1.1","C2.1"]}]}"#
            case .review:
                review = req.context
                let rows = ["C1.1","C2.1"].filter { req.context.contains($0+"【") }.map { #"{"id":"\#($0)","observationsSupported":false,"reason":"待改","counterStatus":[{"cardID":"X1","status":"unclosed","reason":"范围未限定"}],"irrelevant":[],"irrelevantReason":""}"# }
                return "{\"reviews\":["+rows.joined(separator:",")+"]}"
            case .revise:
                revision = req.prompt
                return #"{"edits":[]}"#
            default: throw ResearchFailure(invalidResponse:"到此为止")
            }
        })
        #expect(writing.contains("X 号"))
        #expect(review.contains("二号机功耗没有下降 ← E2#S1\n"))
        #expect(review.contains("一号机功耗下降 ← E1#S1\n"))
        #expect(review.contains("E2#S1（《风场运行记录》）二号机功耗没有下降。"))
        #expect(revision.contains("X 号"))
    }

    /// F and X pooled in one observation would defeat the direction check, and
    /// a counter sentence alone never makes a paragraph a plain fact.
    @Test(arguments:[
        #"{"observations":[{"text":"功耗下降。","cardIDs":["F1","X1"]}],"analysis":"限于样本。","analysisKind":"观点","dependsOn":[]}"#,
        #"{"observations":[{"text":"二号机功耗没有下降。","cardIDs":["X1"]}],"analysisKind":"无","dependsOn":[]}"#])
    func aCounterCitationIsRepairedWhenItCannotBeChecked(_ paragraph:String) async throws {
        let corpus = try ResearchCorpus([.init(title:"风场运行记录",paragraphs:["一号机功耗下降。","二号机功耗没有下降。"])])
        let p = P(question:"能耗",corpus:corpus,limit:40,chapterLimit:1,tracking:true,policy:.atomic)
        var repairs = [String]()
        _ = try? await p.runTeam(.init(research:"r",author:"a",critic:"c",editor:"e"),send:{ _,req in
            switch req.stage {
            case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"}]}"#
            case .challenge: return #"{"counters":[{"passage":2,"sentences":[1],"relation":"contradicts","summary":"二号机例外"}]}"#
            case .write:
                if req.prompt.contains("只修复") { repairs.append(req.prompt); throw ResearchFailure(invalidResponse:"到此为止") }
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                return "{\"chapter\":\(n),\"title\":\"记录\",\"paragraphs\":[\(paragraph)]}"
            default: throw ResearchFailure(invalidResponse:"到此为止")
            }
        })
        #expect(!repairs.isEmpty)
    }
}
