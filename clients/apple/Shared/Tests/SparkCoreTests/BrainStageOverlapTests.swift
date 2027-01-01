import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainStageOverlapTests {
    typealias P = ResearchPipeline
    struct Offline: Error {}
    struct Run: Equatable { let markdown:String; let notes:[String]; let calls:Int }

    /// Answers arrive in reverse order of sending, so any merge by arrival shows.
    private func run(width:Int, failing:P.Stage? = nil) async throws -> (Run, peaks:[String:Int], sends:Int) {
        let corpus = try ResearchCorpus([.init(title:"运行记录",paragraphs:(1...27).map { "样本\($0)功耗下降。"+String(repeating:"背景资料",count:500) })])
        let p = P(question:"能耗",corpus:corpus,limit:200,chapterLimit:2,tracking:true,policy:.atomic)
        var active = [String:Int](), peaks = [String:Int](), sent = 0, intros = 0
        let team = P.Team(research:"r",author:"a",critic:"c",editor:"e")
        let claims = ["C1.1","C1.2","C1.3","C2.1","C2.2","C2.3"]
        func passages(_ context:String) -> [Int] { context.matches(of:/\[E(\d+)\] 资料/).compactMap { Int($0.1) } }
        func answer(_ req:P.Request) throws -> String {
            switch req.stage {
            case .read:
                let rows = passages(req.context).filter { $0 <= 6 }.map { n in #"{"passage":\#(n),"sentences":[1],"chapter":\#(n <= 3 ? 1 : 2),"actor":"风机","metricOrScope":"功耗","evidenceKind":"实测"}"# }
                return "{\"cards\":["+rows.joined(separator:",")+"]}"
            case .challenge:
                let rows = passages(req.context).prefix(3).map { n in #"{"passage":\#(n),"sentences":[1],"relation":"bounds","summary":"边界\#(n)\#(String(repeating:"条件待复验。",count:400))"}"# }
                return "{\"counters\":["+rows.joined(separator:",")+"]}"
            case .write:
                let first = req.prompt.contains("只写第1章") ? 1 : 4
                let rows = (first..<first+3).map { n in #"{"analysisKind":"无","observations":[{"text":"样本\#(n)功耗下降。","cardIDs":["F\#(n)"]}]}"# }
                return "{\"chapter\":\(first == 1 ? 1 : 2),\"title\":\"记录\",\"paragraphs\":["+rows.joined(separator:",")+"]}"
            case .consistency:
                let ids = req.context.matches(of:/\[(X\d+)\]/).map { String($0.1) }
                return "{\"routes\":["+ids.map { #"{"cardID":"\#($0)","claims":[]}"# }.joined(separator:",")+"]}"
            case .review,.recheck:
                let targets = claims.filter { req.context.contains($0+"【") }
                let cards = req.context.matches(of:/\[(X\d+)\]/).map { String($0.1) }
                let rows = targets.map { id in
                    let list = cards.map { #"{"cardID":"\#($0)","status":"unclosed","reason":"\#(id+String(repeating:"条件不同。",count:req.stage == .review ? 300 : 1))"}"# }.joined(separator:",")
                    return #"{"id":"\#(id)","observationsSupported":false,"reason":"依据\#(id)","counterStatus":[\#(list)],"irrelevant":[],"irrelevantReason":""}"#
                }
                return "{\"reviews\":["+rows.joined(separator:",")+"]}"
            case .revise:
                let rows = claims.enumerated().filter { req.context.contains($0.element+" 样本") }.map { i,id in
                    #"{"id":"\#(id)","analysisKind":"观点","observations":[{"text":"样本\#(i+1)功耗下降。","cardIDs":["F\#(i+1)"]}],"analysis":"限于本样本。"}"#
                }
                return "{\"edits\":["+rows.joined(separator:",")+"]}"
            case .summary: throw ResearchFailure(invalidResponse:"初稿导读略过")
            default: throw ResearchFailure("停在签发前")
            }
        }
        var broken = failing
        let send: P.SendRequest = { _,req in
            let stage = req.stage.rawValue
            active[stage,default:0] += 1
            peaks[stage] = max(peaks[stage] ?? 0,active[stage]!)
            sent += 1
            // The intro reply is refused on purpose and so is asked again on resume.
            if req.stage == .summary { intros += 1 }
            try await Task.sleep(for:.milliseconds(max(1,120-sent*3)))
            active[stage]! -= 1
            if req.stage == broken { broken = nil; throw Offline() }
            return try answer(req)
        }
        func once() async throws -> P.Report {
            try await p.runTeam(team,parallelBatches:width > 1,batchWidth:width,send:send)
        }
        let report: P.Report
        if failing == nil { report = try await once() }
        else {
            await #expect(throws:Offline.self) { _ = try await once() }
            report = try await once()
        }
        return (Run(markdown:report.markdown,notes:report.versions?.log ?? [],calls:p.calls),peaks,sent - intros)
    }

    /// One lost request must cost one resend, not the answers of its siblings.
    @Test(arguments:[P.Stage.challenge,.write,.consistency,.review,.revise,.recheck])
    func aStoppedRunResumesWithoutPayingTwice(_ stage:P.Stage) async throws {
        let clean = try await run(width:4), resumed = try await run(width:4,failing:stage)
        #expect(resumed.sends == clean.sends + 1)
        #expect(resumed.0.markdown == clean.0.markdown)
    }

    @Test func everyIndependentStageGivesTheSameResultWhenRunTogether() async throws {
        let one = try await run(width:1), four = try await run(width:4)
        #expect(one.0 == four.0)
        #expect(one.peaks.values.allSatisfy { $0 == 1 })
        for stage in [P.Stage.challenge,.write,.consistency,.review,.revise,.recheck] {
            #expect((four.peaks[stage.rawValue] ?? 0) > 1,"\(stage.rawValue)")
        }
        #expect(four.peaks.values.allSatisfy { $0 <= 4 })
    }
}
