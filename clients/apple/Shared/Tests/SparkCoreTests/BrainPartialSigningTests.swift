import Foundation
import Testing
@testable import SparkCore

/// Passed judgements are signed on their own; the rest are printed as
/// assumptions. Below two thirds, or with an empty chapter, nothing is signed.
@MainActor struct BrainPartialSigningTests {
    typealias P = ResearchPipeline
    final class Fake { var refusals = 0; var offline = false; var leadPrompts = [String]() }

    /// A digit-free mark that tells one claim's analysis from another's.
    private static func mark(_ chapter:Int, _ paragraph:Int) -> String {
        "推论" + ["甲","乙","丙"][paragraph-1] + ["子","丑"][chapter-1]
    }

    /// `sizes` is the number of paragraphs in each of the two chapters;
    /// a claim in `failing` has an analysis the reviewer never accepts.
    private func run(_ fake:Fake, sizes:[Int], failing:Set<String>, depends:[String:Int] = [:]) async throws -> P.Report {
        let corpus = try ResearchCorpus([.init(title:"风场运行记录",paragraphs:["一号机功耗下降。","二号机功耗下降。"])])
        let p = P(question:"能耗",corpus:corpus,limit:80,chapterLimit:2,tracking:true,policy:.atomic)
        let ids = sizes.enumerated().flatMap { c,n in (1...n).map { "C\(c+1).\($0)" } }
        return try await p.runTeam(.init(research:"r",author:"a",critic:"c",editor:"e"),send:{ _,req in
            switch req.stage {
            case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":2,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"}]}"#
            case .challenge: return #"{"counters":[]}"#
            case .write:
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                let paragraphs = (1...sizes[n-1]).map { k -> String in
                    let id = "C\(n).\(k)", needs = depends[id].map(String.init) ?? ""
                    return #"{"observations":[{"text":"\#(n == 1 ? "一" : "二")号机功耗下降。","cardIDs":["F\#(n)"]}],"analysis":"\#(Self.mark(n,k))值得复核。","analysisKind":"观点","dependsOn":[\#(needs)]}"#
                }
                return #"{"chapter":\#(n),"title":"记录","paragraphs":[\#(paragraphs.joined(separator:","))]}"#
            case .review,.recheck:
                let rows = ids.filter { req.context.contains($0+"【") }.map { id -> String in
                    let bad = failing.contains(id)
                    return #"{"id":"\#(id)","observationsSupported":true,"reason":"逐项核对","parts":[{"part":"O1","supported":true,"problem":"none","reason":""},{"part":"A","supported":\#(!bad),"problem":"\#(bad ? "unsupported" : "none")","reason":"\#(bad ? "原句没有这个说法" : "")"}],"counterStatus":[],"irrelevant":[],"irrelevantReason":""}"#
                }
                return "{\"reviews\":["+rows.joined(separator:",")+"]}"
            case .revise:
                let edits = failing.sorted().filter { req.context.contains($0+" ") }.map { id in
                    #"{"id":"\#(id)","observations":[{"text":"\#(id.hasPrefix("C1") ? "一" : "二")号机功耗下降。","cardIDs":["F\#(id.hasPrefix("C1") ? 1 : 2)"]}],"analysis":"\#(Self.mark(Int(String(id.dropFirst().prefix(1)))!,Int(String(id.suffix(1)))!))仍须复核。","analysisKind":"观点"}"#
                }
                return "{\"edits\":["+edits.joined(separator:",")+"]}"
            case .summary:
                if fake.offline { throw ResearchFailure("预算用尽") }
                fake.leadPrompts.append(req.context)
                let claim = ids.first { req.context.contains($0) } ?? "C1.1"
                let titles = (1...2).filter { n in ids.contains { $0.hasPrefix("C\(n).") && req.context.contains($0) } }.map { "\"第\($0 == 1 ? "一" : "二")组记录\"" }
                return #"{"titles":[\#(titles.joined(separator:","))],"summary":[{"kind":"观点","text":"功耗下降值得复核。","claims":["\#(claim)"]}],"insights":[{"title":"复核","kind":"观点","text":"功耗下降值得复核。","claims":["\#(claim)"]}]}"#
            case .crossCheck:
                fake.leadPrompts.append(req.context)
                let targets = req.context.split(separator:"\n").filter { $0.contains(" ← ") }
                    .map { String($0.split(separator:" ").first ?? "") }.filter { "HSI".contains($0.prefix(1)) }
                let refuse = fake.refusals > 0
                if refuse { fake.refusals -= 1 }
                return "{\"checks\":["+targets.map { #"{"id":"\#($0)","pass":\#(!refuse),"reason":"\#(refuse ? "章名越过正文" : "忠于正文")"}"# }.joined(separator:",")+"]}"
            default: throw ResearchFailure(invalidResponse:"到此为止")
            }
        })
    }

    @Test func passedJudgementsAreSignedAndTheRestPrintedAsAssumptions() async throws {
        let fake = Fake()
        let report = try await run(fake,sizes:[2,1],failing:["C1.2"])
        let version = try #require(report.versions?.current)
        #expect(version.tally == .init(signed:2,total:3))
        #expect(version.label == "部分签发 2/3")
        #expect(version.status == .partial && report.versions?.signingComplete == false)
        #expect(version.sections.flatMap(\.items).count == 3)
        #expect(!version.lead.isEmpty)
        #expect(!fake.leadPrompts.isEmpty && fake.leadPrompts.allSatisfy { !$0.contains("C1.2") && !$0.contains("推论乙子") })
        let parts = report.markdown.components(separatedBy:"## 待核（假设）")
        #expect(parts.count == 2 && !parts[0].contains("推论乙子") && parts[1].contains("【假设】") && parts[1].contains("C1.2："))
        #expect(report.claims.filter { $0.id.hasPrefix("C") && $0.needsReview }.map(\.id) == ["C1.2"])
        #expect(report.claims.filter { !$0.id.hasPrefix("C") }.allSatisfy { !$0.needsReview })
    }

    @Test func aDependentOfAHeldJudgementIsHeldToo() async throws {
        let report = try await run(Fake(),sizes:[3,3],failing:["C1.1"],depends:["C1.2":1])
        #expect(report.versions?.current?.tally == .init(signed:4,total:6))
        #expect(report.unresolved.contains("C1.2 受待核前提影响"))
        #expect(Set(report.claims.filter { $0.id.hasPrefix("C") && $0.needsReview }.map(\.id)) == ["C1.1","C1.2"])
    }

    @Test(arguments:[([2,1],Set(["C2.1"])), ([2,2],Set(["C1.2","C2.2"]))])
    func anEmptyChapterOrTooFewPassedSignsNothing(sizes:[Int], failing:Set<String>) async throws {
        let fake = Fake()
        let report = try await run(fake,sizes:sizes,failing:failing)
        let version = try #require(report.versions?.current)
        #expect(version.tally == nil && version.lead.isEmpty && fake.leadPrompts.isEmpty)
        #expect(report.claims.allSatisfy { $0.needsReview })
        #expect(report.markdown.contains("本期未核定（没有核实，按假设对待）"))
    }

    @Test func aRefusedLeadSignsNothing() async throws {
        let fake = Fake()
        fake.refusals = 2
        let report = try await run(fake,sizes:[2,1],failing:["C1.2"])
        #expect(report.versions?.current?.tally == nil)
        #expect(report.claims.allSatisfy { $0.needsReview })
    }

    @Test func aFailedLeadCallStillDeliversTheInterimReport() async throws {
        let fake = Fake()
        fake.offline = true
        let report = try await run(fake,sizes:[2,1],failing:["C1.2"])
        #expect(report.versions?.current?.tally == nil && report.versions?.current?.status == .partial)
    }

    @Test func theBodyPageKeepsTheAssumptions() async throws {
        let report = try await run(Fake(),sizes:[2,1],failing:["C1.2"])
        let body = ResearchDialogue.Page.body.text(in:report.markdown)
        #expect(body.hasPrefix("部分签发") && body.contains("## 待核（假设）") && body.contains("C1.2："))
        #expect(!ResearchDialogue.Page.summary.text(in:report.markdown).contains("推论乙子"))
    }

    @Test func theBodyPageKeepsTheLimits() {
        let text = "## 全文\n\n正文。\n\n## 待核（假设）\n\n【假设】甲。\n\n## 局限\n\n- 适用条件。\n\n## 引用索引\n\n资料1"
        let body = ResearchDialogue.Page.body.text(in:text)
        #expect(body.contains("【假设】甲。") && body.contains("适用条件") && !body.contains("资料1"))
    }

    @Test func allPassedIsStillAFullReport() async throws {
        let report = try await run(Fake(),sizes:[2,1],failing:[])
        #expect(report.versions?.current?.status == .published && report.versions?.signingComplete == true)
        #expect(report.versions?.current?.tally == nil && !report.markdown.contains("待核（假设）"))
    }
}
