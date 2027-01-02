import Foundation
import Testing
@testable import SparkCore

/// Review answers per part: each observation (O1…) and the analysis (A).
/// Passed observations are never rewritten. A failed one gets two repairs and
/// is then removed; a failed analysis is never removed.
@MainActor struct BrainSentenceRepairTests {
    typealias P = ResearchPipeline
    final class Fake { var revisions = 0; var prompts = [String](); var reversed = false; var partial = false; var refusals = 0; var cutFailsAnalysis = false; var unnamed = false; var problem = "unsupported" }

    /// `failing` names the part the reviewer rejects while `still` holds.
    private func run(_ fake:Fake, failing:[String], still:@escaping (_ context:String, _ revisions:Int)->Bool) async throws -> P.Report {
        let corpus = try ResearchCorpus([.init(title:"风场运行记录",paragraphs:["一号机功耗下降。","二号机功耗下降。"])])
        let p = P(question:"能耗",corpus:corpus,limit:80,chapterLimit:1,tracking:true,policy:.atomic)
        return try await p.runTeam(.init(research:"r",author:"a",critic:"c",editor:"e"),send:{ _,req in
            switch req.stage {
            case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":1,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"}]}"#
            case .challenge: return #"{"counters":[]}"#
            case .write:
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                return #"{"chapter":\#(n),"title":"记录","paragraphs":[{"observations":[{"text":"\#(fake.unnamed ? "该文称" : "")一号机功耗下降。","cardIDs":["F1"]},{"text":"二号机功耗大幅下降。","cardIDs":["F2"]}],"analysis":"下降值得复核。","analysisKind":"观点","dependsOn":[]}]}"#
            case .review,.recheck:
                var rows = [String]()
                for id in ["C1.1","C2.1"] {
                    guard let start = req.context.range(of:id+"【") else { continue }
                    let rest = String(req.context[start.lowerBound...])
                    let block = rest.range(of:"\nC2.1【").map { String(rest[..<$0.lowerBound]) } ?? rest
                    let names = block.contains("\nO2 ") ? ["O1","O2","A"] : ["O1","A"]
                    let parts = (fake.partial ? ["O1"] : names).map { name -> String in
                        let bad = failing.contains(name) && still(block,fake.revisions)
                            || fake.cutFailsAnalysis && name == "A" && block.contains("删去的句子：二号机")
                        return #"{"part":"\#(name)","supported":\#(!bad),"problem":"\#(bad ? fake.problem : "none")","reason":"\#(bad ? "原句没有这个说法" : "")"}"#
                    }
                    rows.append(#"{"id":"\#(id)","observationsSupported":true,"reason":"逐项核对","parts":[\#(parts.joined(separator:","))],"counterStatus":[],"irrelevant":[],"irrelevantReason":""}"#)
                }
                return "{\"reviews\":["+rows.joined(separator:",")+"]}"
            case .revise:
                fake.revisions += 1
                fake.prompts.append(req.context)
                let first = fake.unnamed ? "该文称一号机功耗在下降。" : "一号机的功耗在下降。"
                let second = fake.revisions > 1 ? "二号机功耗下降。" : "二号机功耗有所下降。"
                var rows = [#"{"text":"\#(first)","cardIDs":["F1"]}"#, #"{"text":"\#(second)","cardIDs":["F2"]}"#]
                if fake.reversed { rows.reverse() }
                let edits = ["C1.1","C2.1"].filter { req.context.contains($0+" ") }.map {
                    #"{"id":"\#($0)","observations":[\#(rows.joined(separator:","))],"analysis":"下降应当复核。","analysisKind":"观点"}"#
                }
                return "{\"edits\":["+edits.joined(separator:",")+"]}"
            case .summary:
                return #"{"titles":["低风速记录","复核建议"],"summary":[{"kind":"观点","text":"功耗下降值得复核。","claims":["C1.1"]}],"insights":[{"title":"复核","kind":"观点","text":"功耗下降值得复核。","claims":["C1.1"]}]}"#
            case .crossCheck:
                var ids = [String]()
                for line in req.context.split(separator:"\n") where line.contains(" ← ") {
                    let id = String(line.split(separator:" ").first ?? "")
                    if id.hasPrefix("H") || id.hasPrefix("S") || id.hasPrefix("I") { ids.append(id) }
                }
                let refuse = fake.refusals > 0
                if refuse { fake.refusals -= 1 }
                return "{\"checks\":["+ids.map { #"{"id":"\#($0)","pass":\#(!refuse),"reason":"\#(refuse ? "章名越过正文" : "忠于正文")"}"# }.joined(separator:",")+"]}"
            default: throw ResearchFailure(invalidResponse:"到此为止")
            }
        })
    }

    private func first(_ report:P.Report) -> ResearchVersions.Item? {
        report.versions?.current?.items.first { $0.id == "C1.1" }
    }

    @Test func aPassedSentenceStaysWordForWord() async throws {
        let fake = Fake()
        let report = try await run(fake,failing:["O2"]) { block,_ in block.contains("\nO2 二号机功耗大幅") }
        #expect(fake.revisions == 1)
        #expect(fake.prompts.first?.contains("未过：O2") == true)
        #expect(first(report)?.observations == ["一号机功耗下降。","二号机功耗有所下降。"])
        #expect(first(report)?.analysis == "下降值得复核。")
        #expect(report.versions?.signingComplete == true)
    }

    @Test func aSentenceGetsOneMoreRepair() async throws {
        let fake = Fake()
        let report = try await run(fake,failing:["O2"]) { _,revisions in revisions < 2 }
        #expect(fake.revisions == 2)
        #expect(first(report)?.observations?.last == "二号机功耗下降。")
        #expect(report.versions?.signingComplete == true)
    }

    @Test func afterTwoRepairsTheSentenceIsRemovedAndSaidSo() async throws {
        let fake = Fake()
        let report = try await run(fake,failing:["O2"]) { block,_ in block.contains("二号机") }
        #expect(fake.revisions == 2)
        #expect(first(report)?.observations == ["一号机功耗下降。"])
        #expect(!report.markdown.contains("二号机功耗"))
        #expect(report.markdown.contains("第1章第1段删去 1 句未获原文支持的表述"))
        #expect(report.versions?.signingComplete == true)
    }

    /// The reviewer is told what was cut, so an analysis still resting on it
    /// can be failed, and then the claim does not pass.
    @Test func theRecheckAfterARemovalNamesWhatWasCut() async throws {
        let fake = Fake()
        fake.cutFailsAnalysis = true
        let report = try await run(fake,failing:["O2"]) { block,_ in block.contains("\nO2 二号机") }
        #expect(first(report)?.observations == ["一号机功耗下降。"])
        #expect(report.versions?.signingComplete == false)
        #expect(report.unresolved.contains { $0.hasPrefix("C1.1 ") })
    }

    /// A wording fault holds the claim back, but a supported sentence is
    /// never removed for it or reported as unsupported.
    @Test func aWordingFaultNeverRemovesASentence() async throws {
        let fake = Fake()
        fake.unnamed = true
        let report = try await run(fake,failing:[]) { _,_ in false }
        #expect(first(report)?.observations?.count == 2)
        #expect(first(report)?.observations?.first?.hasPrefix("该文称") == true)
        #expect(!report.markdown.contains("未获原文支持的表述"))
        #expect(report.versions?.signingComplete == false)
    }

    /// A rewrite may split a passed entry into its sentences.
    @Test func piecesOfAPassedEntryAreNotAppendedAgain() {
        func paragraph(_ texts:[String], analysis:String) -> P.AtomicParagraphInput {
            .init(kind:nil, analysisKind:"观点", observations:texts.map { .init(text:$0, cardIDs:[$0.hasPrefix("二号机") ? "F2" : "F1"]) },
                  analysis:analysis, dependsOn:nil)
        }
        let old = paragraph(["一号机功耗下降。记录限定冬季。"], analysis:"旧推论。")
        let new = paragraph(["一号机功耗下降。","记录限定冬季。","二号机功耗下降。"], analysis:"新推论。")
        let spliced = P.splice(old, new, failed:["A"], counterOpen:true)
        #expect(spliced.observations.map(\.text) == ["一号机功耗下降。记录限定冬季。","二号机功耗下降。"])
        #expect(spliced.analysis == "新推论。")
    }

    /// Supported but badly said: rewritten again, never cut.
    @Test func aSentenceWithAWordingFaultIsNotRemoved() async throws {
        let fake = Fake()
        fake.problem = "wording"
        let report = try await run(fake,failing:["O2"]) { block,_ in block.contains("二号机") }
        #expect(fake.revisions == 3)
        #expect(first(report)?.observations?.count == 2)
        #expect(!report.markdown.contains("未获原文支持的表述"))
        #expect(report.unresolved.contains("C1.1 出处或措辞未改好"))
    }

    @Test func anAnalysisLeftOnACutSentenceIsRepairedOnceMore() async throws {
        let fake = Fake()
        fake.cutFailsAnalysis = true
        let report = try await run(fake,failing:["O2"]) { block,_ in block.contains("\nO2 二号机") }
        #expect(fake.revisions == 3)
        #expect(fake.prompts.last?.contains("删去的句子") == true)
        #expect(first(report)?.observations == ["一号机功耗下降。"])
    }

    /// The case that passed on 2027-01-02: a trend written as a present state.
    @Test func aTrendWrittenAsAStateNeverPasses() {
        let source = [["随着模型能自主处理越来越长的任务周期（数周），评估可能覆盖不到。"]]
        #expect(P.wordingFaults(["一份访谈整理称，随着模型能自主处理数周的任务周期，评估可能覆盖不到。"], sources:source).count == 1)
        #expect(P.wordingFaults(["一份访谈整理称，随着模型能自主处理越来越长的任务周期，评估可能覆盖不到。"], sources:source).isEmpty)
        #expect(P.wordingFaults(["一份访谈整理称，评估周期约两个月。"], sources:source).isEmpty)
    }

    /// A rewrite that joins sentences of two passed entries appends nothing
    /// that is already there.
    @Test func aRewriteJoiningPassedEntriesAddsOnlyWhatIsNew() {
        func paragraph(_ texts:[String], _ card:String = "F2") -> P.AtomicParagraphInput {
            .init(kind:nil, analysisKind:"观点", observations:texts.map { .init(text:$0, cardIDs:[card]) },
                  analysis:"推论。", dependsOn:nil)
        }
        let old = paragraph(["一号机功耗下降。记录限定冬季。","二号机功耗上升。","三号机停机。"], "F1")
        let joined = P.splice(old, paragraph(["记录限定冬季。二号机功耗上升。"]), failed:["A"], counterOpen:true)
        #expect(joined.observations.map(\.text) == old.observations.map(\.text))
        let partly = P.splice(old, paragraph(["记录限定冬季。二号机功耗上升。四号机未测。"]), failed:["A"], counterOpen:true)
        #expect(partly.observations.map(\.text) == old.observations.map(\.text) + ["四号机未测。"])
        let quoted = "值班员写道：“记录限定冬季。不可外推”。"
        let kept = P.splice(old, paragraph([quoted]), failed:["A"], counterOpen:true)
        #expect(kept.observations.last?.text == quoted)
    }

    /// A repair that returns nothing for a failed entry does not drop it, and
    /// a passed entry returned word for word claims no other rewrite.
    @Test func aRewriteCannotQuietlyDropOrSwallowAnEntry() {
        func paragraph(_ texts:[String]) -> P.AtomicParagraphInput {
            .init(kind:nil, analysisKind:"观点", observations:texts.map { .init(text:$0, cardIDs:["F1"]) },
                  analysis:"推论。", dependsOn:nil)
        }
        let old = paragraph(["一号机功耗下降。","二号机功耗上升。"])
        let none = P.splice(old, paragraph(["一号机功耗下降。"]), failed:["O2"], counterOpen:false)
        #expect(none.observations.map(\.text) == ["一号机功耗下降。","二号机功耗上升。"])
        let two = P.splice(old, paragraph(["一号机功耗下降。","二号机功耗持平。","三号机功耗持平。"]), failed:["O2"], counterOpen:false)
        #expect(two.observations.map(\.text) == ["一号机功耗下降。","二号机功耗持平。","三号机功耗持平。"])
    }

    @Test func sourceNumbersBecomeTitlesInReportText() {
        let titles = ["一号机运行记录：冬季？", "冷却复核"]
        #expect(P.readerLabels("资料1作者认为功耗下降。", titles:titles) == "《一号机运行记录》作者认为功耗下降。")
        #expect(P.readerLabels("据资料2《冷却复核》称停机。", titles:titles) == "据《冷却复核》称停机。")
        #expect(P.readerLabels("训练资料8万条，资料9未列出。", titles:titles) == "训练资料8万条，资料9未列出。")
        #expect(P.wordingFaults(["审阅资料指出功耗下降。"]).map(\.index) == [0])
    }

    @Test func aQuotationWithoutASpeakerNeverPasses() {
        #expect(P.wordingFaults(["该文指出损耗正在下降。"]).map(\.index) == [0])
        #expect(P.wordingFaults(["运行记录写明一号机功耗下降。","有关冷却侧的原话是“几乎到了拐点”。"]).map(\.index) == [1])
        #expect(P.wordingFaults(["运行记录写明一号机功耗下降。","该记录未给出原因。","值班员的原话是“已停机”。"]).isEmpty)
    }

    @Test func aFailedAnalysisIsNeverRemoved() async throws {
        let fake = Fake()
        let report = try await run(fake,failing:["A"]) { _,_ in true }
        #expect(fake.revisions == 2)
        #expect(first(report)?.analysis?.isEmpty == false)
        #expect(first(report)?.kind == "观点")
        #expect(report.versions?.signingComplete == false)
        #expect(report.unresolved.contains("C1.1 原文或审阅依据不足"))
    }

    @Test func aParagraphWithNothingSupportedStaysPending() async throws {
        let fake = Fake()
        let report = try await run(fake,failing:["O1","O2"]) { _,_ in true }
        #expect(first(report)?.observations?.count == 2)
        #expect(report.versions?.signingComplete == false)
    }

    /// A reply may list its edits in any order or reword a passed sentence.
    @Test func aReorderedRewriteCannotTouchAPassedSentence() async throws {
        let fake = Fake()
        fake.reversed = true
        let report = try await run(fake,failing:["O2"]) { block,_ in block.contains("\nO2 二号机功耗大幅") }
        #expect(first(report)?.observations == ["一号机功耗下降。","二号机功耗有所下降。"])
    }

    @Test func aPartListThatSkipsAPartPassesNothing() async throws {
        let fake = Fake()
        fake.partial = true
        let report = try await run(fake,failing:[]) { _,_ in false }
        #expect(report.versions?.signingComplete == false)
    }

    @Test func oneRefusalRewritesTheLeadAndSignsAgain() async throws {
        let fake = Fake()
        fake.refusals = 1
        let report = try await run(fake,failing:[]) { _,_ in false }
        #expect(report.versions?.signingComplete == true)
    }

    @Test func aSecondRefusalStands() async throws {
        let fake = Fake()
        fake.refusals = 2
        let report = try await run(fake,failing:[]) { _,_ in false }
        #expect(report.versions?.signingComplete == false)
    }
}
