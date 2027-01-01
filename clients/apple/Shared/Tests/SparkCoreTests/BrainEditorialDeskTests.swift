import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainEditorialDeskTests {
    typealias P = ResearchPipeline
    private enum Scenario { case silence, uncertain, joint, unresolved, failedPremise, appeal, forged, implicit }

    private func exercise(_ scenario:Scenario) async throws {
        let corpus = try ResearchCorpus([
            .init(title:"实测",paragraphs:["环境记录。"]),
            .init(title:"复现",paragraphs:["只测了一次。"]),
            .init(title:"限定条件",paragraphs:["复测尚缺基线。"]),
            .init(title:"题外材料",paragraphs:["无关信号。"])
        ])
        let pipeline = P(question:"如何解释速度",corpus:corpus,limit:48,chapterLimit:2,tracking:true,policy:.directed)
        let team = P.Team(research:"reader",author:"author",critic:"critic",editor:"editor")
        var edits = 0, signs = 0, hearings = 0
        let joint = scenario == .joint || scenario == .unresolved
        let appeal = [.appeal,.forged,.implicit].contains(scenario)
        let result = try await pipeline.runTeam(team,send:{ model,req in
            switch req.stage {
            case .read:
                return #"[{"id":1,"chapter":1,"note":"记录"}]"#
            case .write:
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                let links = n == 1 && scenario == .failedPremise ? "[[2,1]]" : "[]"
                let part = #"{"kind":"观点","text":"受控环境可能有效。","evidence":[1]}"#
                return "{\"chapter\":\(n),\"links\":\(links),\"title\":\"观察结果\",\"paragraphs\":["+Array(repeating:part,count:3).joined(separator:",")+"]}"
            case .summary:
                return #"{"titles":["观察","边界"],"summary":[{"kind":"观点","text":"观察","claims":["C1.1"]}],"insights":[{"title":"样本","kind":"观点","text":"边界","claims":["C1.1"]}]}"#
            case .challenge:
                if joint { return #"[{"evidence":2,"basis":"E2.1","issue":"样本数量"},{"evidence":3,"basis":"E3.1","issue":"对照基线"}]"# }
                if scenario == .uncertain { return #"[{"evidence":2,"basis":"E2.1","issue":"采样时间未知"}]"# }
                return "[]"
            case .review,.recheck:
                if joint && req.stage == .recheck {
                    #expect(req.context.contains("只测了一次。") && req.context.contains("复测尚缺基线。"))
                }
                let ids = ["C1.1","C1.2","C1.3","C2.1","C2.2","C2.3"]
                let values = ids.filter { req.context.contains($0+"【") }.compactMap { id -> String? in
                    if id == "C1.1" {
                        if scenario == .silence || scenario == .failedPremise { return nil }
                        if appeal {
                            return #"{"id":"C1.1","status":"revise","reason":"根据环境记录确认因果关系","support":[]}"#
                        }
                        if joint && edits == 0 {
                            return #"{"id":"C1.1","status":"revise","reason":"明确环境","support":[]}"#
                        }
                    }
                    return #"{"id":"\#(id)","status":"pass","reason":"原文可证","support":[[1]]}"#
                }
                return "["+values.joined(separator:",")+"]"
            case .adjudicate:
                hearings += 1
                #expect(model == "editor")
                if appeal {
                    #expect(req.context.contains("作者质疑") && req.context.contains("环境记录。"))
                    #expect(!req.context.contains("C1.2【"))
                    let ruling = scenario == .implicit ? "" : #","overruled":true"#
                    return #"[{"id":"C1.1","status":"pass","reason":"原句已限定可能性，不能推定因果","support":[[1]]\#(ruling)}]"#
                }
                if scenario == .uncertain {
                    return #"[{"number":1,"claim":"C1.1","outcome":"pending","reason":"无法确定时间"}]"#
                }
                if edits == 0 {
                    return #"[{"number":1,"claim":"C1.1","outcome":"revise","reason":"标注样本量"},{"number":2,"claim":"C1.1","outcome":"revise","reason":"限定对照"}]"#
                }
                let second = scenario == .unresolved ? "pending" : "addressed"
                return #"[{"number":1,"outcome":"addressed","reason":"已标明样本"},{"number":2,"outcome":"\#(second)","reason":"对照尚有局限"}]"#
            case .revise:
                edits += 1
                if appeal {
                    let quote = scenario == .forged ? "并无此文。" : "环境记录。"
                    return #"[{"id":"C1.1","challenge":{"reason":"无法从记录断定因果","evidence":1,"quote":"\#(quote)"}}]"#
                }
                #expect(joint && edits == 1)
                #expect(req.context.contains("只测了一次。") && req.context.contains("复测尚缺基线。"))
                #expect(!req.context.contains("无关信号。"))
                return #"[{"id":"C1.1","change":{"kind":"观点","text":"仅限当前受控样本，未能确定净加速。","evidence":[1]}}]"#
            case .crossCheck:
                signs += 1
                return #"{"status":"pass","reason":"一致","chapters":[],"targets":[]}"#
            default: throw ResearchFailure("出现未计划的调用")
            }
        })
        let journal = try #require(result.versions)
        if appeal {
            #expect(signs == (scenario == .appeal ? 1 : 0))
            #expect(journal.current?.status == (scenario == .appeal ? .published : .partial))
            #expect(journal.firstDraft?.sections.first?.items == journal.current?.sections.first?.items)
            #expect(journal.issues.contains { $0.closed && $0.decision.action == .reject } == (scenario == .appeal))
            if scenario == .forged { #expect(hearings == 0) }
            return
        }
        #expect(signs == (scenario == .joint ? 1 : 0))
        #expect(journal.current?.status == (scenario == .joint ? .published : .partial))
        if joint {
            #expect(hearings == 2 && edits == 1)
            let issue = try #require(journal.issues.first)
            #expect(issue.decision.requirements?.count == 3)
            #expect(issue.closed == (scenario == .joint))
            if scenario == .unresolved { #expect(result.unresolved.contains { $0.contains("对照尚有局限") }) }
        } else {
            #expect(edits == 0)
            #expect(!result.unresolved.isEmpty)
            #expect(journal.issues.contains { $0.decision.action == .deferClaim && !$0.closed })
            if scenario == .failedPremise {
                #expect(result.unresolved.contains { $0.contains("C1.2") })
            }
        }
    }

    @Test func missingVerdictIsNotAnEdit() async throws { try await exercise(.silence) }
    @Test func pendingObjectionRequiresEvidenceInsteadOfRewriting() async throws { try await exercise(.uncertain) }
    @Test func recheckIncludesAllDisputedEvidence() async throws { try await exercise(.joint) }
    @Test func unresolvedSubconditionBlocksPublication() async throws { try await exercise(.unresolved) }
    @Test func unresolvedPremiseBlocksItsChild() async throws { try await exercise(.failedPremise) }

    private func items() -> [P.Unit] {
        (1...3).map { n in
            P.Unit(id:"C1.\(n)",section:1,kind:"观点",text:"本次性能受限\(n)。",evidence:[1],dependencies:[],revision:1)
        }
    }

    private func version(_ rows:[P.Unit]) -> P.Journal.Version {
        .init(status:.draft,markdown:"",sections:[.init(number:1,task:"",title:"样本",items:rows)],lead:[],pending:[])
    }

    @Test func newConditionCannotEraseAnUnverifiedEarlierOne() throws {
        var desk = P.EditorialDesk(), journal = P.Journal()
        let rows = items(), ledger = P.ProofLedger()
        let orders = desk.decide(version(rows),findings:["C1.1":"条件甲"],decisions:[],ledger:ledger,journal:&journal)
        var edited = rows
        edited[0] = .init(id:"C1.1",section:1,kind:"观点",text:"第二版。",evidence:[1],dependencies:[],revision:2)
        _ = desk.accept(version(edited).sections,from:version(rows),orders:orders,journal:&journal)
        let next = desk.decide(version(edited),findings:["C1.1":"条件乙"],decisions:[],ledger:ledger,journal:&journal)
        #expect(next["C1.1"]?.requirements == ["条件甲","条件乙"])
    }

    @Test func resolvedCrossClaimObjectionCanLeaveDeferral() throws {
        var desk = P.EditorialDesk(), journal = P.Journal(), ledger = P.ProofLedger()
        let rows = items()
        let initial = P.Resolution(evidence:1,claim:"C1.1",outcome:.pending,reason:"需对照 C1.2",basis:"样本",chapter:1,issue:"范围")
        let orders = desk.decide(version(rows),findings:["C1.2":"范围有误"],decisions:[initial],ledger:ledger,journal:&journal)
        var edited = rows
        edited[1] = .init(id:"C1.2",section:1,kind:"观点",text:"限于单个样本。",evidence:[1],dependencies:[],revision:2)
        _ = desk.accept(version(edited).sections,from:version(rows),orders:orders,journal:&journal)
        let after = P.Resolution(evidence:1,claim:"C1.1",outcome:.addressed,reason:"已限定范围",basis:"样本",chapter:1,issue:"范围")
        ledger.reasons = ["C1.1":"已核","C1.2":"已核"]
        let next = desk.decide(version(edited),findings:[:],decisions:[after],ledger:ledger,journal:&journal)
        #expect(desk.pending(next).isEmpty)
    }

    @Test func firstBadChangeDoesNotInvalidateItsSibling() async throws {
        let corpus = try ResearchCorpus([.init(title:"实验",paragraphs:["有效原段。"])])
        let p = P(question:"性能",corpus:corpus,limit:8,tracking:true,policy:.directed)
        p.traceStart(corpus.batches.flatMap { $0 })
        let rows = items()
        let orders = Dictionary(uniqueKeysWithValues:rows.prefix(2).map { ($0.id,P.EditorialOrder(target:$0,findings:[.revision("条件")])) })
        var calls = 0
        let parts = try await p.correctDirected(version(rows).sections,orders:orders,sources:.init(originals:p.tracePassages,bank:[1]),ask:{ req in
            calls += 1
            if calls == 1 {
                return #"[{"id":"C1.1","change":{"text":"甲修。","kind":"观点","evidence":[1]}},{"id":"C1.2","change":{"text":"错误。","kind":"观点","evidence":[999]}}]"#
            }
            #expect(!req.context.contains("C1.1"))
            return #"{"id":"C1.2","change":{"text":"乙修。","kind":"观点","evidence":[1]}}"#
        },progress:{ _ in })
        #expect(parts.parts[0].items.map(\.text) == ["甲修。","乙修。",rows[2].text])
        #expect(calls == 2)
    }

    @Test func verifiedObjectionCanDefeatAnUnreasonableEdit() async throws { try await exercise(.appeal) }
    @Test func anInventedQuoteCannotOverruleTheReviewer() async throws { try await exercise(.forged) }
    @Test func anImplicitPassIsNotAnAppealRuling() async throws { try await exercise(.implicit) }

    @Test func allEarlierDemandsNeedExplicitReceipts() async throws {
        let corpus = try ResearchCorpus([.init(title:"记录",paragraphs:["样本条件。"])])
        let engine = P(question:"性能",corpus:corpus,limit:15,tracking:true,policy:.directed)
        engine.traceStart(corpus.batches.flatMap { $0 })
        let source = P.Sources(originals:engine.tracePassages,bank:[1])
        let item = items()[0]
        let order = P.EditorialOrder(target:item,findings:[.revision("时间"),.revision("对照")])
        for receipt in ["[2]","[1,1]","[1,2]"] {
            let p = P(question:"性能",corpus:corpus,limit:15,tracking:true,policy:.directed)
            let rows = try await p.examine([item],sources:source,pass:2,orders:[item.id:order],ask:{ req in
                #expect(req.context.contains("条件1 时间") && req.context.contains("条件2 对照"))
                return #"{"id":"C1.1","status":"pass","reason":"完成","support":[[1]],"resolved":\#(receipt)}"#
            },progress:{ _ in })
            #expect(rows.first?.status == (receipt == "[1,2]" ? "pass" : "unverified"))
        }
    }

    @Test func aSharedFragmentCannotLocateTheWrongParagraph() {
        let body = version(items())
        let quote = P.Certification(status:"revise",reason:"过度推断",chapters:[1],targets:["本次性能受限"])
        #expect(!quote.located(in:body,visible:body.sections[0].proof,lead:"",unique:true))
        let narrowed = P.Certification(status:"revise",reason:"过度推断",chapters:[1],targets:["本次性能受限1"])
        #expect(narrowed.located(in:body,visible:body.sections[0].proof,lead:"",unique:true))
    }

    @Test func missingReferenceCanBeReplacedWithinTheSelectedBank() async throws {
        let corpus = try ResearchCorpus([
            .init(title:"假设",paragraphs:["环境不同。"]),
            .init(title:"实测",paragraphs:["实测性能受限，给出对照基线。"]),
            .init(title:"其他",paragraphs:["实测性能受限，未给出对照基线。"])])
        let p = P(question:"性能",corpus:corpus,limit:8,tracking:true,policy:.directed)
        p.traceStart(corpus.batches.flatMap { $0 })
        let source = P.Sources(originals:p.tracePassages,bank:[1,2])
        let row = items()[0]
        let prepared = P.supplement([row.id:.init(target:row,findings:[.revision("核对实测对照基线")])],sources:source)
        #expect(prepared[row.id]?.evidence == [1,2])
        let update = try await p.correctDirected(version([row]).sections,orders:prepared,sources:source,ask:{ req in
            #expect(!req.context.contains("未给出"))
            return #"{"id":"C1.1","change":{"kind":"观点","text":"实测受限。","evidence":[2]}}"#
        },progress:{ _ in })
        #expect(update.parts.first?.items.first?.evidence == [2])
    }

    @Test func unchangedItemAndDependentStopWhileAnotherEditContinues() {
        var rows = items(), journal = P.Journal(), desk = P.EditorialDesk()
        rows[1] = .init(id:"C1.2",section:1,kind:"观点",text:"依赖。",evidence:[1],dependencies:["C1.1"],revision:1)
        let v = version(rows)
        let orders = desk.decide(v,findings:["C1.1":"前提","C1.2":"关联","C1.3":"独立"],decisions:[],ledger:.init(),journal:&journal)
        for i in [1,2] {
            rows[i] = .init(id:rows[i].id,section:1,kind:"观点",text:"已收窄。",evidence:[1],dependencies:rows[i].dependencies,revision:2)
        }
        let parts = desk.accept(version(rows).sections,from:v,orders:orders,journal:&journal)
        #expect(desk.frozen == ["C1.1"] && Set(desk.deferred.keys) == ["C1.1","C1.2"])
        #expect(Set(desk.assigned.keys) == ["C1.3"])
        #expect(parts[0].items[1].text == "依赖。" && parts[0].items[2].text == "已收窄。")
    }

    @Test func chapterPrioritiesRotateBySourceBeforeFillingSpareSpace() throws {
        let corpus = try ResearchCorpus([
            .init(title:"甲",paragraphs:["甲一。","甲二。","甲三。"]),
            .init(title:"乙",paragraphs:["乙一。","乙二。"])])
        let windows = corpus.batches.flatMap { $0 }
        let source = P.Sources(originals:Dictionary(uniqueKeysWithValues:windows.map { ($0.id,$0) }),bank:windows.map(\.id))
        #expect(try P.chapterEvidence(primary:[1,2,1,4],bank:source.bank,shown:[3],sources:source) == [1,4,2,5,3])
        let room = source.text([1,2]).count+1
        let fitted = try P.chapterEvidence(primary:[1,2,4],bank:source.bank,shown:[],sources:source,room:room)
        #expect(fitted == [1,2])
    }

    @Test func unusedCandidatesAreNotSentAsSupportOrRepeatedAtRecheck() async throws {
        let corpus = try ResearchCorpus([.init(title:"记录",paragraphs:["实际引文。","明确要求。","未用候选。"])])
        let p = P(question:"性能",corpus:corpus,limit:8,tracking:true,policy:.directed)
        p.traceStart(corpus.batches.flatMap { $0 })
        let source = P.Sources(originals:p.tracePassages,bank:[1,2,3])
        let row = items()[0]
        let order = P.EditorialOrder(target:row,findings:[.revision("比对E2")],requested:[2],candidates:[3])
        let verdict = try await p.examine([row],sources:source,pass:1,orders:[row.id:order],ask:{ req in
            #expect(req.context.contains("明确要求。") && !req.context.contains("未用候选。"))
            return #"{"id":"C1.1","status":"pass","reason":"只用旧引文","support":[[2]]}"#
        },progress:{ _ in })
        #expect(verdict.first?.status == "unverified")
    }

    @Test func malformedSupportDoesNotResubmitAnotherClaim() async throws {
        let corpus = try ResearchCorpus([.init(title:"资料",paragraphs:["核查原文。"])])
        let p = P(question:"性能",corpus:corpus,limit:8,tracking:true,policy:.directed)
        p.traceStart(corpus.batches.flatMap { $0 })
        let source = P.Sources(originals:p.tracePassages,bank:[1])
        var calls = 0
        let result = try await p.examine(Array(items().prefix(2)),sources:source,pass:1,ask:{ req in
            calls += 1
            if calls == 1 {
                return #"[{"id":"C1.1","status":"pass","reason":"成立","support":[[1]]},{"id":"C1.2","status":"pass","reason":"缺项","support":"格式错"}]"#
            }
            #expect(!req.context.contains("C1.1【"))
            return #"{"id":"C1.2","status":"revise","reason":"缺证","support":[]}"#
        },progress:{ _ in })
        #expect(calls == 2 && result.map(\.status) == ["pass","revise"])
    }

    @Test func silentBatchDoesNotFanOutToEveryClaim() async throws {
        let corpus = try ResearchCorpus([.init(title:"实验",paragraphs:["原文。"])])
        let p = P(question:"性能",corpus:corpus,limit:12,tracking:true,policy:.directed)
        p.traceStart(corpus.batches.flatMap { $0 })
        let source = P.Sources(originals:p.tracePassages,bank:[1])
        let rows = (1...9).map { n in
            P.Unit(id:"C1.\(n)",section:1,kind:"观点",text:"实验\(n)。",evidence:[1],dependencies:[],revision:1)
        }
        var calls = 0
        let checks = try await p.examine(rows,sources:source,pass:0,ask:{ _ in
            calls += 1
            return "[]"
        },progress:{ _ in })
        #expect(calls <= 6 && checks.count == 9 && checks.allSatisfy { $0.status == "unverified" })
    }
}
