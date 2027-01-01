import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainDirectedTests {
    typealias P = ResearchPipeline

    @Test func uniqueEnvelopePreservesFieldsAndRejectsAmbiguity() {
        let a = "[[1,2],[3,1]]"
        #expect(ResearchEnvelope.unique("thinking\n"+a) == a)
        #expect(ResearchEnvelope.unique("check\n"+a+"\nvalid\n"+a) == a)
        #expect(ResearchEnvelope.unique(a+"\n[[3,2]]") == nil)
        #expect(ResearchEnvelope.unique("[\n"+a) == nil)
        #expect(ResearchEnvelope.unique(#"{"q":"quoted ] and \" [ inside"}"#) != nil)
        #expect(ResearchEnvelope.unique(a+"{}") == nil)
        #expect(ResearchEnvelope.unique(a+"}") == a)
        #expect(ResearchEnvelope.unique(a+"}}") == nil)
        #expect(ResearchEnvelope.unique("[[1,2]") == nil)
    }

    @Test func objectReplyIsOnlyForASingleJob() throws {
        let c = try ResearchCorpus([.init(title:"记录",paragraphs:["数据。"])])
        let p = P(question:"测试",corpus:c,limit:2,tracking:true,policy:.directed)
        let raw = #"{"number":1,"claim":"C1.1","outcome":"addressed","reason":"符合原文"}"#
        let rows = try p.directedRows(P.ChallengeRow.self,raw,expected:1)
        #expect(rows.count == 1 && rows.first?.claim == "C1.1")
        #expect(throws:ResearchFailure.self) { _ = try p.directedRows(P.ChallengeRow.self,raw,expected:2) }
        #expect(throws:ResearchFailure.self) { _ = try p.directedRows(P.ChallengeRow.self,raw + "{}",expected:1) }
    }

    @Test func literalQuotePairAfterClauseLabelIsConfinedToReason() throws {
        let raw = #"{"reason":"句2"结论"是从E15"观察"推出。","support":[[15]]}"#
        #expect(P.escapeProse(raw) == nil)
        let fixed = try #require(P.escapeProse(raw,reviewLabels:true))
        #expect(fixed == #"{"reason":"句2\"结论\"是从E15\"观察\"推出。","support":[[15]]}"#)
        #expect(P.escapeProse(#"{"basis":"句2"引文"为原文"}"#,reviewLabels:true) == nil)
        #expect(P.escapeProse(#"{"reason":"句2"结论"是推断""support":[[15]]}"#,reviewLabels:true) == nil)
        #expect(P.escapeProse(#"{"reason":"句2"证据[3]"是推断"}"#,reviewLabels:true) == nil)
    }

    @Test func disputedSpansCannotBeBorrowedOrInvented() throws {
        let text = String(repeating:"a",count:100)+String(repeating:"b",count:100)+"第三段完整的内容。"
        let corpus = try ResearchCorpus([.init(title:"来源",paragraphs:[text,"无关原文资料。"])])
        let passage = try #require(corpus.batches.first?.first)
        let menu = P.quoteMenu(corpus.batches.flatMap { $0 })
        let (literal,ok) = P.disputedSpan("E1.1, E1.2",in:passage,menu:menu)
        #expect(ok && literal == String(text.prefix(200)))
        let (fallback,valid) = P.disputedSpan("E1.1,E2.1",in:passage,menu:menu)
        #expect(!valid && fallback == text)
        let p = P(question:"研究",corpus:corpus,limit:8,tracking:true,policy:.directed)
        let row = try p.proseAnswer(P.DirectedChapter.self,#"{"chapter":2","title":"示例","paragraphs":[]}"#)
        #expect(row.chapter == 2)
    }

    @Test func missingCitationIsolatedWithoutReplacingValidSiblings() async throws {
        let c = try ResearchCorpus([.init(title:"样本",paragraphs:["实测记录第一条。","这是第二条原始记录。"])])
        let p = P(question:"耗时",corpus:c,limit:7,tracking:true,policy:.directed)
        p.traceStart(c.batches.flatMap { $0 })
        let chapter = try p.proseAnswer(P.DirectedChapter.self,#"""
        {"title":"样本限度","chapter":3,"paragraphs":[
          {"text":"甲。","kind":"事实","evidence":[1]},
          {"text":"乙。","kind":"观点","evidence":[]},
          {"text":"丙。","kind":"假设","evidence":[2]},
          {"text":"丁。","kind":"事实或观点","evidence":[2]},
          {"text":"戊。","kind":"事实"}]}
        """#)
        var calls = 0
        let fixed = try await p.completeParagraphs(chapter,visible:[1,2],sources:.init(originals:p.tracePassages,bank:[1,2]),ask:{ req in
            calls += 1
            #expect(req.stage == .revise)
            #expect(!req.context.contains("甲。") && !req.context.contains("丙。"))
            if calls == 1 {
                return #"[{"number":1,"change":{"text":"越权改动","kind":"事实","evidence":[1]}}]"#
            }
            return #"""
            [{"number":5,"change":{"text":"戊修。","kind":"假设","evidence":[2]}},
             {"number":2,"change":{"text":"乙修。","kind":"观点","evidence":[1]}},
             {"number":4,"change":{"text":"丁修。","kind":"事实","evidence":[2]}}]
            """#
        },progress:{ _ in })
        #expect(calls == 2)
        #expect(fixed.map(\.text) == ["甲。","乙修。","丙。","丁修。","戊修。"])
        #expect(fixed.map(\.evidence) == [[1],[1],[2],[2],[2]])
    }

    @Test func redundantFootnoteBeforeDashRequiresMatchingEvidence() async throws {
        let c = try ResearchCorpus([.init(title:"样本",paragraphs:["实测记录。"])])
        let p = P(question:"耗时",corpus:c,limit:2,tracking:true,policy:.directed)
        p.traceStart(c.batches.flatMap { $0 })
        let chapter = try p.proseAnswer(P.DirectedChapter.self,#"""
        {"title":"上限","chapter":1,"paragraphs":[
          {"text":"结果[E1]——样本内成立。","kind":"事实","evidence":[1]},
          {"text":"猜测[E999]——未知。","kind":"观点","evidence":[1]}]}
        """#)
        let invalid = try #require(chapter.paragraphs[1].statement)
        #expect(invalid.text.contains("[E999]"))
        #expect(throws:ResearchFailure.self) { try P.checkParagraphs([invalid],allowed:[1]) }
        let fixed = try await p.completeParagraphs(chapter,visible:[1],sources:.init(originals:p.tracePassages,bank:[1]),ask:{ req in
            #expect(req.context.contains("[E999]") && !req.context.contains("样本内成立"))
            return #"{"number":2,"change":{"text":"限于实测。","kind":"观点","evidence":[1]}}"#
        },progress:{ _ in })
        #expect(fixed.map(\.text) == ["结果——样本内成立。","限于实测。"])
        #expect(fixed.map(\.evidence) == [[1],[1]])
    }

    @Test func paragraphPatchCannotImportAnUnseenSource() async throws {
        let c = try ResearchCorpus([.init(title:"样本",paragraphs:["实测记录。","隐藏记录。"])])
        let p = P(question:"耗时",corpus:c,limit:3,tracking:true,policy:.directed)
        p.traceStart(c.batches.flatMap { $0 })
        let chapter = try p.proseAnswer(P.DirectedChapter.self,#"{"title":"上限","chapter":1,"paragraphs":[{"text":"需证据","kind":"事实","evidence":[]}]}"#)
        do {
            _ = try await p.completeParagraphs(chapter,visible:[1],sources:.init(originals:p.tracePassages,bank:[1,2]),ask:{ req in
                #expect(!req.context.contains("隐藏记录"))
                return #"[{"number":1,"change":{"text":"伪造。","kind":"事实","evidence":[2]}}]"#
            },progress:{ _ in })
            Issue.record("不可接受未展示的证据")
        } catch let error as ResearchFailure { #expect(error.invalidResponse) }
    }


    @Test func silenceIsNotApprovalAndCannotInvalidateSiblingProofs() async throws {
        let c = try ResearchCorpus([.init(title:"来源",paragraphs:["样本事实。"])])
        let p = P(question:"耗时",corpus:c,limit:10,tracking:true,policy:.directed)
        p.traceStart(c.batches.flatMap { $0 })
        let rows = (1...2).map { i in
            P.Unit(id:"C1.\(i)",section:1,kind:"事实",text:"记录\(i)。",evidence:[1],dependencies:[],revision:1)
        }
        let source = P.Sources(originals:p.tracePassages,bank:[1])
        let version = P.Journal.Version(status:.draft,markdown:"",sections:[.init(number:1,task:"",title:"",items:rows)],lead:[],pending:[])
        var ledger = P.ProofLedger(), journal = P.Journal()
        let issues = try await p.auditBody(version,pass:0,sources:source,ledger:&ledger,journal:&journal,ask:{ req in
            if req.context.contains("记录2") {
                return #"[{"id":"C1.2","status":"pass","reason":"原文支持","basis":["原文"],"support":[[1]]}]"#
            }
            return "[]"
        },progress:{ _ in })
        #expect(Set(issues.keys) == ["C1.1"])
        #expect(ledger.checked == 1)
        #expect(p.stream.reviewed == ["C1.2"])
        #expect(ledger.invalidated(version,sources:source) == ["C1.1"])
        #expect(p.trace.support?.map(\.claim) == ["C1.2"])
    }

    @Test func directionIsIndependentOfSearchResults() {
        let d = ResearchDirection("面向制药的冷链")
        #expect(d.subject == "冷链")
        #expect(d.beneficiary == "制药")
        #expect(ResearchDirection("Storage for Labs").beneficiary == "Labs")
        #expect(ResearchDirection("峰值负载").beneficiary == nil)
        #expect(ResearchDirection("面向的").beneficiary == nil)
    }

    @Test func inferenceCannotBeCertifiedAsDirectEvidence() async throws {
        let c = try ResearchCorpus([.init(title:"记录",paragraphs:["本次耗时下降。"])])
        let p = P(question:"耗时",corpus:c,limit:2,tracking:true,policy:.directed)
        p.traceStart(c.batches.flatMap { $0 })
        let sources = P.Sources(originals:p.tracePassages,bank:[1])
        let fact = P.Unit(id:"C1.1",section:1,kind:"事实",text:"本次耗时下降。扩大规模后仍会下降。",
                          evidence:[1],dependencies:[],revision:1)
        for labels:[String]? in [nil, ["原文"], ["原文","其他"], ["原文","推断"], ["原文","缺证"]] {
            let reply = P.CheckRow(id:fact.id,status:"pass",reason:"总体可信",support:[[1],[1]],basis:labels)
            #expect(throws:ResearchFailure.self) { _ = try P.directedProof(reply,fact,sources:sources) }
        }
        var calls = 0
        let verdicts = try await p.examine([fact],sources:sources,pass:0,ask:{ req in
            calls += 1
            #expect(req.context.contains("basis 共 2 项"))
            return #"[{"id":"C1.1","status":"pass","reason":"末句为合理推断","support":[[1],[1]],"basis":["原文","推断"]}]"#
        },progress:{ _ in })
        #expect(calls == 1)
        #expect(verdicts.first?.status == "revise" && verdicts.first?.reason.contains("第2句为推断") == true)
    }

    @Test func proofCannotSurviveAnEditedSpanOrDependency() throws {
        let a = P.Unit(id:"A",section:1,kind:"事实",text:"甲。乙。",evidence:[1,2],dependencies:[],revision:1)
        let b = P.Unit(id:"B",section:2,kind:"观点",text:"丙。",evidence:[2],dependencies:["A"],revision:1)
        let c = P.Unit(id:"C",section:2,kind:"假设",text:"丁。",evidence:[2],dependencies:["B"],revision:1)
        func sources(_ text:String) throws -> P.Sources {
            let corpus = try ResearchCorpus([.init(title:"实验",paragraphs:[text,"对照记录"])])
            return .init(originals:Dictionary(uniqueKeysWithValues:corpus.batches.flatMap { $0 }.map { ($0.id,$0) }),bank:[1,2])
        }
        let s = try sources("测量记录")
        var ledger = P.ProofLedger()
        for item in [a,b,c] {
            let row = P.CheckRow(id:item.id,status:"pass",reason:"已定位",support:item == a ? [[1],[2]] : [[2]],basis:item == a ? ["原文","原文"] : nil)
            ledger.proofs[item.id] = try P.directedProof(row,item,sources:s)
            ledger.accepted[item.id] = ledger.key(item,sources:s)
        }
        for groups in [[[1]],[[1],[1]],[[1],[2,3]],[[1,1],[2]],[[1,2],[]]] {
            let row = P.CheckRow(id:"A",status:"pass",reason:"已核",support:groups,basis:["原文","原文"])
            #expect(throws:ResearchFailure.self) { _ = try P.directedProof(row,a,sources:s) }
        }
        let version = P.Journal.Version(status:.draft,markdown:"",sections:[
            .init(number:1,task:"",title:"",items:[a]),.init(number:2,task:"",title:"",items:[b,c])
        ],lead:[],pending:[])
        #expect(ledger.invalidated(version,sources:s).isEmpty)
        let changed = try sources("更新后的测量记录")
        let invalid = ledger.invalidated(version,sources:changed)
        #expect(invalid == ["A","B","C"])
        #expect(ledger.proofs.isEmpty)
    }

    @Test func onlyEditedClaimRecheckedAndLeadRebuilt() async throws {
        let c = try ResearchCorpus([.init(title:"样本",paragraphs:["记录本次实验结果，没有外推。"])])
        let p = P(question:"实验结果",corpus:c,limit:32,chapterLimit:2,tracking:true,policy:.directed)
        var leadCalls = 0, rechecks = 0, checked = false
        let report = try await p.runTeam(.init(research:"x",author:"x",critic:"x",editor:"x"),send:{ _,req in
            switch req.stage {
            case .read: return #"[{"id":1,"chapter":1,"note":"本次"}]"#
            case .write:
                let chapter = req.prompt.contains("只写第1章") ? 1 : 2
                let paragraph = #"{"kind":"观点","text":"判断。","evidence":[1]}"#
                return "{\"chapter\":\(chapter),\"title\":\"本章结果\",\"paragraphs\":["+Array(repeating:paragraph,count:3).joined(separator:",")+"]}"
            case .summary:
                leadCalls += 1
                let title = leadCalls == 1 ? "普遍成立" : "只限样本"
                return #"{"titles":["\#(title)","观测有限"],"summary":[{"kind":"观点","text":"\#(title)","claims":["C1.1"]}],"insights":[{"title":"需要复测","kind":"观点","text":"\#(title)","claims":["C1.1"]}]}"#
            case .challenge:
                #expect(!req.context.contains("普遍成立"))
                return #"[{"evidence":1,"basis":"E1.1","issue":"样本有限"}]"#
            case .review:
                #expect(req.prompt.contains("假设") && req.prompt.contains("推理"))
                let ids = ["C1.1","C1.2","C1.3","C2.1","C2.2","C2.3"]
                return "["+ids.map { id in
                    let status = id == "C1.1" ? "revise" : "pass"
                    return #"{"id":"\#(id)","status":"\#(status)","reason":"仅限样本","support":[[1]]}"#
                }.joined(separator:",")+"]"
            case .adjudicate:
                let status = req.context.contains("仅本次有效") ? "addressed" : "revise"
                return #"[{"number":1,"claim":"C1.1","outcome":"\#(status)","reason":"明确适用范围"}]"#
            case .revise:
                return #"[{"id":"C1.1","change":{"kind":"观点","text":"仅本次有效。","evidence":[1]}}]"#
            case .recheck:
                rechecks += 1
                #expect(!req.context.contains("C1.2") && req.context.contains("仅本次有效"))
                return #"[{"id":"C1.1","status":"pass","reason":"范围匹配","support":[[1]]}]"#
            case .crossCheck:
                checked = true
                #expect(!req.context.contains("普遍成立"))
                return #"{"status":"pass","chapters":[],"targets":[],"reason":"一致"}"#
            default: throw ResearchFailure("未预计的步骤")
            }
        })
        #expect(checked && rechecks == 1 && leadCalls == 2)
        #expect(report.versions?.current?.status == .published)
        #expect(report.versions?.issues.first?.closed == true)
        #expect(!report.markdown.contains("普遍成立"))
        #expect(p.trace.resolutions?.first?.outcome == .addressed)
        #expect(p.trace.support?.count == 6)
    }
}
