import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainV66Tests {
    typealias P = ResearchPipeline
    typealias Origin = ResearchTrace.Origin
    func unit(_ id:String = "C1.1",_ text:String = "仅在样本内有效。",_ refs:[Int] = [1],parents:[String] = []) -> P.Unit {
        .init(id:id,section:1,kind:"观点",text:text,evidence:refs,dependencies:parents,revision:1)
    }
    func version(_ items:[P.Unit]) -> P.Journal.Version {
        .init(status:.draft,markdown:"",sections:[.init(number:1,task:"机制",title:"证据",items:items)],lead:[],pending:[])
    }
    func origin(_ doc:String,_ span:String,_ work:String? = nil,_ obs:String? = nil,_ sample:String? = nil) -> Origin {
        .init(document:doc,work:work,passage:span,observation:obs,sharedSample:sample)
    }
    @Test func independentObservationsRequireMoreThanTwoDocumentIDs() {
        let a = origin("one","a","same","experiment","cohort")
        #expect(a.relation(to:origin("one","b")) == .sameDocument)
        #expect(a.relation(to:origin("two","b")) == .unknown)
        #expect(a.relation(to:origin("two","a")) == .repeated)
        #expect(a.relation(to:origin("two","b","same")) == .relatedWork)
        #expect(a.relation(to:origin("two","b",nil,"experiment")) == .repeated)
        #expect(a.relation(to:origin("two","b",nil,"more","cohort")) == .sharedSample)
        #expect(a.relation(to:origin("two","b",nil,"more","other")) == .separateObservation)
    }
    @Test func similarClaimNeedsVerifiableBeforeAfterPair() {
        let prefix = "实验团队在特定范围记录对照试验的观测值，按照相同方式统计数值并在报告中披露全部边界。"
        let a = unit("C1.1",prefix+"必然有效。")
        let b = unit("C1.1",prefix+"可能有效。")
        #expect(P.needsContrast(a,b))
        #expect(!P.Contrast(before:"特定范围",after:"数值").validates(a,b))
        #expect(!P.Contrast(before:"随意编造",after:"可能有效").validates(a,b))
        #expect(P.Contrast(before:"必然有效",after:"可能有效").validates(a,b))
        #expect(P.substance("增长1.2%。") != P.substance("增长12%。"))
        #expect(P.substance("观点。") == P.substance("观点！"))
    }
    @Test func noFakeContrastCanReleaseARevision() async throws {
        let corpus = try ResearchCorpus([.init(title:"试验",paragraphs:["对照研究。"])])
        let p = P(question:"范围",corpus:corpus,limit:4,tracking:true,policy:.directed)
        p.traceStart(corpus.batches.flatMap { $0 })
        let prefix = "试验记录先后进行了五项针对样本的测试，未披露样本之外的运行结果，也没有其他团队的复现。"
        let item = unit("C1.1",prefix+"一定成立。")
        let order = P.EditorialOrder(target:unit("C1.1",prefix+"必然成立。"),findings:[.revision("因果越界")])
        let reply = try await p.examine([item],sources:.init(originals:p.tracePassages,bank:[1]),pass:1,orders:[item.id:order],ask:{ req in
            #expect(req.context.contains("必然成立") && req.context.contains("一定成立"))
            return #"[{"id":"C1.1","status":"pass","reason":"已改","support":[[1],[1]],"delta":{"before":"测试","after":"样本"}}]"#
        },progress:{ _ in })
        #expect(reply.first?.status == "revise")
    }
    @Test func noWeakEvidenceCanBePromotedDuringArchiving() throws {
        let item = unit("C1.1","第一处。第二处。")
        var book = P.ProofLedger()
        let empty = P.propositions(version([item]),ledger:book,decisions:[],stale:[])
        #expect(empty.count == 2 && empty.allSatisfy { !$0.verified && $0.evidence.isEmpty })
        let corpus = try ResearchCorpus([.init(title:"试验",paragraphs:["第一处。第二处。"])])
        let source = P.Sources(originals:[1:corpus.batches[0][0]],bank:[1])
        book.proofs[item.id] = try P.directedProof(.init(id:item.id,status:"pass",reason:"引用完整",support:[[1],[1]]),item,sources:source)
        #expect(P.propositions(version([item]),ledger:book,decisions:[],stale:[]).allSatisfy { $0.verified })
        #expect(P.propositions(version([item]),ledger:book,decisions:[],stale:[item.id]).allSatisfy { !$0.verified })
    }

    @Test func peripheralScopeCannotHideAPremiseOrCounterexample() {
        var rows = (1...5).map { unit("C1.\($0)") }
        var book = P.ProofLedger()
        func scope(_ id:String,_ disputes:[P.Resolution] = []) -> [P.Part]? {
            P.releaseScope(version(rows),disputed:[id],protected:["C1.1"],decisions:disputes,ledger:book)
        }
        #expect(scope("C1.1") == nil)
        #expect(scope("C1.4")?.first?.items.count == 4)
        rows[4] = unit("C1.5",parents:["C1.4"])
        #expect(scope("C1.4") == nil)
        #expect(scope("C1.3",[.init(evidence:1,claim:"C1.3",outcome:.pending,reason:"未核",basis:"原段")]) == nil)
        #expect(scope("C1.3",[.init(evidence:1,claim:"C1.5",outcome:.addressed,reason:"依赖 C1.3",basis:"原段")]) == nil)
        book.unverified = ["C1.3"]
        #expect(scope("C1.3") == nil)
    }

    private func pipeline(_ lookup:@escaping ResearchFollowUp.Lookup) throws -> P {
        let corpus = try ResearchCorpus([.init(title:"实验",paragraphs:["甲结论。"])])
        let capability = ResearchFollowUp(snapshot:"fixed",permits:["d1","d2"],works:[:],lookup:lookup)
        let p = P(question:"性能",corpus:corpus,limit:40,chapterLimit:2,tracking:true,policy:.directed,followUp:capability)
        p.traceStart(corpus.batches.flatMap { $0 })
        p.sourceIdentities = ["d1"]
        p.trace.followUps = []; p.trace.locations = [:]
        return p
    }
    @Test func supplementSearchReusesOriginalNumbersAndDoesNotRepeat() async throws {
        let p = try pipeline { _ in
            [.init(document:"d1",title:"实验",work:"w",text:"甲结论。",section:1,offset:0),
             .init(document:"d1",title:"实验",work:"w",text:"样本说明。",section:8,offset:0),
             .init(document:"d2",title:"复现",work:"z",text:"另一组实验。",section:9,offset:5)]
        }
        var state = P.Enquiry(documents:["d1"])
        var src = P.Sources(originals:p.tracePassages,bank:[1])
        let version = version([unit()])
        for pass in 1...2 {
            let fresh = try await p.investigateGaps(version.items,focus:["C1.1"],findings:["C1.1":"缺少独立复现"],
                decisions:[],sources:&src,state:&state)
            #expect(fresh.count == (pass == 1 ? 2 : 0))
            #expect(src.originals[1]?.text == "甲结论。")
            let source = try #require(src.origins[2])
            #expect(src.origins[1]?.relation(to:source) == .sameDocument)
            #expect(p.trace.locations?[3]?.offset == 5)
        }
        #expect(p.trace.followUps?.count == 1 && src.bank == [1,2,3])
        let claims = [ResearchArchive.Claim(id:"C1.1",chapter:"证据",paragraph:"【事实】例子。 [E1][E2][E3]",pending:false)]
        let graph = try p.expandedEvidence(for:claims)
        #expect(graph.sources.count == 2 && graph.anchors.map(\.source) == [1,1,2])
        #expect(p.relationships([unit("C1.1"),unit("C2.1","另一章。",[2])]).contains("同文档E1,E2"))
    }
    @Test func aHitFromOutsideTheSnapshotFailsClosed() async throws {
        let p = try pipeline { _ in [.init(document:"private",title:"不可用",work:"x",text:"未授权内容。",section:1,offset:0)] }
        var state = P.Enquiry(documents:["d1"]), src = P.Sources(originals:p.tracePassages,bank:[1])
        do {
            _ = try await p.investigateGaps([unit()],focus:[],findings:["C1.1":"缺证"],decisions:[],sources:&src,state:&state)
            Issue.record("不应接收")
        } catch is ResearchFailure { }
        #expect(p.expandedCorpus == nil && src.bank == [1])
    }

    @Test func aRealSynonymAndUnrelatedExcerptDoNotProveCorrection() {
        let a = unit("C1.1","实验团队认为必然成立。")
        let b = unit("C1.1","实验团队认为一定成立。")
        #expect(!P.Contrast(before:"必然成立",after:"一定成立").validates(a,b))
        #expect(!P.Contrast(before:"实验团队",after:"可能成立").validates(a,unit("C1.1","实验团队认为可能成立。")))
        #expect(P.EditorialDesk.Revision(a) == P.EditorialDesk.Revision(b))
    }

    @Test func oneEvidenceSetForRulingAndRevision() {
        var state = P.Enquiry()
        #expect(state.record([4,5,4],for:"C1.1") == [4,5])
        #expect(state.record([5,4],for:"C1.1").isEmpty)
        #expect(state.record([6,7,4],for:"C1.1") == [6,7])
        #expect(state.newest["C1.1"] == [6,7])
    }

    @Test func runEditedCannotUseAnUnboundCapability() async throws {
        let p = try pipeline { _ in [] }
        p.sourceIdentities = []
        var calls = 0
        do {
            _ = try await p.runEdited(ask:{ _ in calls += 1; return "" })
            Issue.record("必须拒绝未绑定的快照")
        } catch is ResearchFailure {}
        #expect(calls == 0)
    }

    @Test func independentReaderReceivesEachPassageOnceWithoutTheTriageOpinion() throws {
        let corpus = try ResearchCorpus((1...36).map { n in
            .init(title:"文档\(n)",paragraphs:[String(repeating:"证据\(n)。",count:160)],assessments:[1:"倾向肯定"])
        })
        let all = corpus.batches.flatMap { $0 }
        let jobs = P.dissentPackets(all)
        #expect(jobs.flatMap { $0.map(\.id) } == all.map(\.id))
        for job in jobs {
            let text = P.dissentContext(job).0
            #expect(text.count <= 23200 && !text.contains("倾向肯定"))
        }
    }

    @Test func finalRefusalDoesNotRemoveTheOriginalOrCloseTheDispute() async throws {
        let corpus = try ResearchCorpus([.init(title:"证据",paragraphs:["可观察结果。"])])
        let p = P(question:"研究边界",corpus:corpus,limit:20,tracking:true,policy:.directed)
        p.traceStart(corpus.batches.flatMap { $0 })
        let src = P.Sources(originals:p.tracePassages,bank:[1])
        let rows = (1...5).map { unit("C1.\($0)","实验结果\($0)。") }
        let original = version(rows)
        var book = P.ProofLedger(), journal = P.Journal()
        for item in rows where item.id != "C1.4" {
            book.accepted[item.id] = book.key(item,sources:src)
            book.proofs[item.id] = try P.directedProof(.init(id:item.id,status:"pass",reason:"支持",support:[[1]]),item,sources:src)
        }
        journal.versions = [original]
        var signs = 0
        let value = try await p.reducedEdition(original,problems:["C1.4":"待核"],protected:["C1.1"],sources:src,
            decisions:[],objections:[],ledger:book,journal:&journal,ask:{ req in
                switch req.stage {
                case .adjudicate: return #"{"action":"omit","claims":["C1.4"],"reason":"独立的次要例子"}"#
                case .summary:
                    return #"{"titles":["范围"],"summary":[{"kind":"观点","text":"结果","claims":["C1.1"]}],"insights":[{"title":"指标","kind":"观点","text":"限制","claims":["C1.2"]}]}"#
                case .crossCheck:
                    signs += 1
                    #expect(req.context.contains("C1.4") && req.context.contains("待核"))
                    return #"{"status":"hold","reason":"影响关键反例","chapters":[],"targets":[]}"#
                default: throw ResearchFailure("意外调用")
                }
            },progress:{ _ in })
        #expect(signs == 1 && value == nil)
        #expect(journal.current?.items == original.items && journal.omissions == nil && journal.issues.isEmpty)
    }


    @Test func aDeferredRehearingKeepsItsOwnEvidenceWithoutAnAuthorTask() throws {
        let a = unit(), b = unit("C1.2")
        let corpus = try ResearchCorpus([.init(title:"样本",paragraphs:["原文。","新段。","无关。"],assessments:[1:"选材标签"])])
        let src = P.Sources(originals:Dictionary(uniqueKeysWithValues:corpus.batches.flatMap{$0}.map { ($0.id,$0) }),bank:[1,2,3])
        var ticket = try P.Dispute(reopening:.init(evidence:1,claim:a.id,outcome:.pending,reason:"需补证",basis:"原文",issue:"边界"))
        ticket.supplements = [2]
        let row = P.ChallengeRow(number:1,claim:nil,reason:"新段已解释，仍依赖 C1.2",outcome:.addressed)
        let answers = try P.matchVerdicts([row],jobs:[ticket],allowed:[a.id:a,b.id:b])
        let encoded = try JSONEncoder().encode(try #require(answers[0]))
        let prior = try JSONDecoder().decode(P.Resolution.self,from:encoded)
        let (_,jobs) = try P.carryObjections([prior],current:[a,b],changed:[b.id])
        let context = try P.disputeContext(jobs,body:[a,b],sources:src)
        #expect(jobs.first?.supplements == [2])
        #expect(context.contains("[E2] 资料1") && context.contains("新段。"))
        #expect(!context.contains("选材标签") && !context.contains("无关。"))
        let missing = P.Sources(originals:[1:corpus.batches[0][0]],bank:[1])
        #expect(throws:ResearchFailure.self) { _ = try P.disputeContext(jobs,body:[a,b],sources:missing) }
    }

    @Test func aComparisonCiteIsVisibleButNeverAdmissibleAsCurrentSupport() async throws {
        let corpus = try ResearchCorpus([.init(title:"试验",paragraphs:["新证据。","仅供回顾。"],assessments:[1:"选材标签"])])
        let p = P(question:"核对变化",corpus:corpus,limit:5,tracking:true,policy:.directed)
        p.traceStart(corpus.batches.flatMap { $0 })
        let order = P.EditorialOrder(target:unit("C1.1","上一版。",[2]),findings:[.revision("核对来源")])
        let result = try await p.examine([unit()],sources:.init(originals:p.tracePassages,bank:[1,2]),
            pass:1,orders:["C1.1":order],ask:{ req in
                #expect(!req.context.contains("选材标签"))
                #expect(req.context.contains("仅供回顾。") && req.context.contains("仅供对照 [2]"))
                return #"[{"id":"C1.1","status":"pass","reason":"沿用旧文","support":[[2]]}]"#
            },progress:{ _ in })
        #expect(result.first?.status == "unverified")
    }

    @Test func dependenciesMissingFromTheEditorialListRemainVisible() {
        let draft = version([unit(),unit("C1.10",parents:["C1.1"]),unit("C2.1",parents:["C1.10"]),unit("C3.2")])
        let blocked = draft.affected(by:["C1.1"])
        let reasons = P.pendingBody(draft,reasons:["C1.1 原始意见"],stale:blocked)
        #expect(reasons.count == 3 && reasons.first == "C1.1 原始意见")
        #expect(reasons[1].contains("C1.10 前提 C1.1") && reasons[2].contains("C2.1 前提 C1.10"))
        #expect(P.pendingBody(draft,reasons:reasons,stale:blocked) == reasons)
    }
}
