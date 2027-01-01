import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainTopicTests {
    typealias Pipeline = ResearchPipeline
    private func sample() throws -> Pipeline {
        let corpus = try ResearchCorpus([
            .init(title:"原始表格",paragraphs:["运行八小时，另有两小时返工。"]),
            .init(title:"转载",paragraphs:["作者复述运行八小时。"]),
            .init(title:"复测",paragraphs:["同口径总计十小时。"])
        ])
        let p = Pipeline(question:"周期",corpus:corpus,limit:12,tracking:true,policy:.evidenceSets)
        p.traceStart(corpus.batches.flatMap { $0 })
        return p
    }
    let row = ResearchVersions.Item(id:"C1.1",section:1,kind:"事实",text:"周期十小时。",
                                    evidence:[1,2,3],dependencies:[],revision:1)

    private func note(_ p:Pipeline,parent:UUID? = nil,status:ResearchVersions.Status = .published,
                      copy:Bool = false, restricted:Bool = false) throws -> ResearchArchive {
        var journal = ResearchVersions()
        let section = ResearchVersions.Section(number:1,task:"周期",title:"工时",items:[row])
        let lead = ResearchVersions.Item(id:"S1",section:0,kind:"观点",text:"不宜只算运行。",
                                          evidence:[1],dependencies:[row.id],revision:1)
        journal.versions.append(.init(status:status,markdown:"样本",sections:[section],lead:[lead],pending:["返工能否减少"]))
        let claim = ResearchArchive.Claim(id:row.id,chapter:"工时",paragraph:row.line,pending:false)
        let ids = ["a","b","c"].map { (copy ? "copy-" : "")+$0 }
        let sources = zip(ids,p.corpus.sources).map {
            ResearchEvidence.Source(id:$0.0,carrier:nil,paragraphs:$0.1.paragraphs,restricted:restricted)
        }
        let graph = try ResearchEvidence(corpus:p.corpus,sources:sources,claims:[claim],reviewedOrigins:[1:"A",2:"A",3:"B"])
        var note = ResearchArchive(question:"周期",markdown:"",claims:[claim],baseline:[],
            inputs:.init(ids:ids,references:[],chapters:1,separate:true,parent:parent,tracking:true),
            versions:journal,evidence:graph)
        note.trace = p.trace
        return note
    }

    @Test func verificationResolvesOriginalQuotationWithoutTranscribingPunctuation() async throws {
        let corpus = try ResearchCorpus([
            .init(title:"复查",paragraphs:[#"原始记录 "速度" 提升两倍。"#])
        ])
        let p = Pipeline(question:"速度",corpus:corpus,limit:4,tracking:true,policy:.evidenceSets)
        p.traceStart(corpus.batches.flatMap { $0 })
        let item = ResearchVersions.Item(id:"C1.1",section:1,kind:"事实",text:"原始记录称速度提升两倍。",
                                         evidence:[1],dependencies:[],revision:1)
        let findings = try await p.checkPropositions([item],sources:.init(originals:p.tracePassages,bank:[1]),ask:{ task in
            #expect(task.context.contains(#"E1.1 原始记录 "速度" 提升两倍。"#))
            return #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"原文注明","witnesses":[{"group":1,"source":"E1","basis":"E1.1"}]}]}"#
        },progress:{_ in})
        #expect(findings.isEmpty)
        #expect(p.calls == 1)
        #expect(p.trace.support?.first?.alternatives == [[1]])
    }

    @Test func locatorListsNeverLoseAnInvalidMemberOrInventIndependentEvidence() async throws {
        let text = "第一次实验仅记录了计算时间，运行需要八小时，未计入其他时间。第二次加入了两小时返工。"
        let corpus = try ResearchCorpus([.init(title:"工时",paragraphs:[text])])
        let item = ResearchVersions.Item(id:"C1.1",section:1,kind:"事实",text:"运行八小时，另有返工。",
                                          evidence:[1],dependencies:[],revision:1)
        let valid = [#""E1.1, E1.2""#, #"["E1.1","E1.2"]"#]
        let invalid = [#"["E1.1","E2.1"]"#,#""E1.1, E1.9""#,#"["E1.1","E1.1"]"#,
                       #"["E1.1","原文片段"]"#,"[]",#""E1.1,,E1.2""#]
        for value in valid + invalid {
            let p = Pipeline(question:"工时",corpus:corpus,limit:4,tracking:true,policy:.evidenceSets)
            p.traceStart(corpus.batches.flatMap { $0 })
            let raw = #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"按原段","witnesses":[{"group":1,"source":"E1","basis":\#(value)}]}]}"#
            let source = Pipeline.Sources(originals:p.tracePassages,bank:[1])
            if valid.contains(value) {
                let errors = try await p.checkPropositions([item],sources:source,ask:{_ in raw},progress:{_ in})
                #expect(errors.isEmpty)
                #expect(p.trace.support?.first?.alternatives == [[1]])
            } else {
                await #expect(throws:ResearchFailure.self) {
                    try await p.checkPropositions([item],sources:source,ask:{_ in raw},progress:{_ in})
                }
                #expect(p.trace.support == nil)
            }
        }
    }

    @Test func verificationRejectsForeignMissingAndRepeatedLocators() async throws {
        for ref in ["E2.1", "E1.0", "E1.99", "E1.1"] {
            let p = try sample()
            let extra = ref == "E1.1" ? #",{"group":1,"source":"E1","basis":"运行八小时，另有两小时返工。"}"# : ""
            let raw = #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"错引","witnesses":[{"group":1,"source":"E1","basis":"\#(ref)"}\#(extra)]}]}"#
            await #expect(throws:ResearchFailure.self) {
                try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{_ in raw},progress:{_ in})
            }
            #expect(p.calls == 2)
            #expect(p.trace.support == nil)
        }
    }

    @Test func counterRulingCorrectionDistinguishesOverlengthFromMisattribution() async throws {
        let p = try sample()
        let objections = [Pipeline.Objection(evidence:2,issue:"是否独立复测",chapter:1)]
        let parts = [ResearchVersions.Section(number:1,task:"对比",title:"工时",items:[row])]
        var calls = 0
        let replies = try await p.resolveObjections(objections,parts:parts,
            sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{ request in
                calls += 1
                #expect(request.prompt.contains("evidence 固定填 2"))
                if calls == 2 {
                    #expect(request.prompt.contains("裁决理由为 261 字"))
                    #expect(!request.prompt.contains("原段编号和片号分开填写"))
                }
                let reason = calls == 1 ? String(repeating:"重",count:261) : "作者复述，不能当作复测"
                return #"{"evidence":2,"span":1,"claim":"C1.1","outcome":"duplicate","reason":"\#(reason)"}"#
            },progress:{_ in})
        #expect(calls == 2)
        #expect(replies.first?.outcome == .duplicate)
        #expect(replies.first?.basis == "作者复述运行八小时。")
    }

    @Test func jointProofAndSourceRemovalPreserveAnAlternativeWithoutCountingReposts() async throws {
        let p = try sample()
        let proof = #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"总量含返工","witnesses":[{"group":1,"source":"E1","basis":"运行八小时"},{"group":1,"source":"E2","basis":"复述运行八小时"},{"group":2,"source":"E3","basis":"总计十小时"}]}]}"#
        let findings = try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{ task in
            #expect(task.prompt.contains("witnesses"))
            return proof
        },progress:{_ in})
        #expect(findings.isEmpty)
        let a = try note(p)
        let page = try #require(BrainTopicPage(viewing:a.id,confirmed:nil,readable:[a]))
        let entry = try #require(page.entries.first)
        #expect(entry.coverageComplete)
        #expect(entry.groups == [[1,2],[3]])
        let sources = try #require(a.evidence?.sources)
        var permitted = Dictionary(uniqueKeysWithValues: zip(sources, p.corpus.sources).map { ($0.document, $1.paragraphs) })
        let receipt = BrainEvidenceContract(a, claim: row.id, permitted: permitted)
        #expect(receipt.canConfirm && receipt.requiresNewExternalConsent)
        #expect(receipt.clauses.first?.alternatives.map(\.count) == [2,1])
        #expect(receipt.cards[0].observation == receipt.cards[1].observation)
        let first = try #require(receipt.cards.first)
        #expect(receipt.quote(first, in: a, permitted: permitted) == "运行八小时，另有两小时返工。")
        let data = try JSONEncoder().encode(receipt)
        #expect(!String(decoding:data, as:UTF8.self).contains("运行八小时"))
        #expect(try JSONDecoder().decode(BrainEvidenceContract.self, from: data) == receipt)
        permitted[first.document] = ["修订过的版本。"]
        #expect(BrainEvidenceContract(a, claim: row.id, permitted: permitted).cards.first?.access == .changed)
        #expect(receipt.quote(first, in: a, permitted: permitted) == nil)
        permitted[first.document] = nil
        #expect(!receipt.revalidate(in: a, permitted: permitted))
        let denied = BrainEvidenceContract(a, claim: row.id, permitted: permitted)
        #expect(denied.cards.first?.access == .denied && denied.cards.first?.observation == nil)
        #expect(denied.complete && !denied.canConfirm && denied.clauses.first?.alternatives.count == 1)
        #expect(entry.unsupported(removing:[1,2]).isEmpty)
        #expect(entry.unsupported(removing:[2,3]) == [1])
        var changed = a
        let prior = try #require(changed.trace?.support?.first)
        changed.trace?.support = [.init(claim:prior.claim,signature:"stale",part:1,alternatives:prior.alternatives,spans:prior.spans)]
        #expect(BrainTopicPage(viewing:a.id,confirmed:nil,readable:[changed])?.entries.first?.coverageComplete == false)
    }

    @Test func carriedChapterRequiresFullCoverageOfThisRevision() async throws {
        let p = try sample()
        let proof = #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"同批","witnesses":[{"group":1,"source":"E3","basis":"总计十小时"}]}]}"#
        _ = try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1,2,3]),
                                          ask:{ _ in proof },progress:{_ in})
        let item = try note(p)
        let parts = try #require(item.versions?.current?.sections)
        let child = try sample()
        #expect(child.rowsToVerify(parts,carried:[1]).map(\.id) == [row.id])
        child.prior = item
        #expect(child.rowsToVerify(parts,carried:[1]).isEmpty)
        #expect(child.trace.support == p.trace.support)
        #expect(child.rowsToVerify(parts,carried:[]).map(\.id) == [row.id])
        child.trace.windows.removeAll { $0.id == 3 }
        #expect(child.rowsToVerify(parts,carried:[1]).map(\.id) == [row.id])
        #expect(child.trace.support?.isEmpty == true)
        let records = try #require(p.trace.support)
        let updated = ResearchVersions.Item(id:row.id,section:1,kind:row.kind,text:row.text,
                                            evidence:row.evidence,dependencies:[],revision:2)
        #expect(ResearchTrace.checkedSupport(records,for:updated,digest:{ records[0].spans[$0] }) == nil)
        #expect(ResearchTrace.checkedSupport(records+records,for:row,digest:{ records[0].spans[$0] }) == nil)
    }

    @Test func correctionUsesRealIdsAndCannotBorrowTheExampleCitation() async throws {
        let p = try sample()
        let item = ResearchVersions.Item(id:"C2.6",section:2,kind:"观点",text:"作者转载。未提供第二次实测。",
                                         evidence:[2],dependencies:[],revision:1)
        var attempt = 0
        let decisions = try await p.checkPropositions([item],sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{ input in
            attempt += 1
            #expect(input.context.hasSuffix("可用 source=E2"))
            #expect(input.prompt.contains(#""source":"E2","basis":"E2.1""#))
            #expect(!input.prompt.contains(#""basis":"连续原句""#))
            #expect(input.context.contains("E2.1 作者复述运行八小时。"))
            let original = try #require(input.context.range(of:"[E2] 资料"))
            let guide = try #require(input.context.range(of:"原文定位表"))
            #expect(original.upperBound < guide.lowerBound)
            #expect(!input.prompt.contains(#""source":"E1""#))
            if attempt == 1 {
                return #"{"checks":[{"claim":"C2.6","part":1,"verdict":"pass","reason":"错引","witnesses":[{"group":1,"source":"E1","basis":"运行八小时"}]},{"claim":"C2.6","part":2,"verdict":"revise","reason":"未说明样本","witnesses":[]}]}"#
            }
            #expect(input.context.contains("claim=C2.6 part=1 可用 source=E2"))
            #expect(!input.context.contains("未提供第二次实测"))
            return #"{"checks":[{"claim":"C2.6","part":1,"verdict":"pass","reason":"转述","witnesses":[{"group":1,"source":"E2","basis":"作者复述"}]}]}"#
        },progress:{_ in})
        #expect(decisions.map(\.reason) == ["未说明样本"])
        #expect(p.trace.support?.first?.alternatives == [[2]])
        #expect(p.calls == 2)
    }

    @Test func groupNumbersMustStartAtOneAndNeverSkip() async throws {
        for valid in [true,false] {
            let p = try sample()
            var seen = 0
            _ = try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{ _ in
                seen += 1
                let group = valid || seen == 2 ? 1 : 2
                return #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"原句","witnesses":[{"group":\#(group),"source":"E1","basis":"运行八小时"}]}]}"#
            },progress:{_ in})
            #expect(seen == (valid ? 1 : 2))
        }
    }

    @Test func twoQuotesOneSourceAndEmptyListNeverMeansPass() async throws {
        let p = try sample()
        var seen = 0
        _ = try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{ _ in
            seen += 1
            if seen == 1 { return #"{"checks":[]}"# }
            return #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"原句","witnesses":[{"group":1,"source":"E1","basis":"运行八小时"},{"group":1,"source":"E1","basis":"两小时返工"}]}]}"#
        },progress:{_ in})
        #expect(p.trace.deliveries.map(\.outcome) == [.invalid,.accepted])
        #expect(p.trace.support?.first?.alternatives == [[1]])
    }

    @Test func distinctShortQuotesFromOnePassageAreNotIndependentAlternatives() async throws {
        let p = try sample()
        let result = try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1]),ask:{ _ in
            return #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"同一张表","witnesses":[{"group":1,"source":"E1","basis":"运行八小时"},{"group":2,"source":"E1","basis":"两小时返工"}]}]}"#
        },progress:{_ in})
        #expect(result.isEmpty)
        #expect(p.trace.support?.first?.alternatives == [[1]])
        #expect(p.calls == 1)
    }

    @Test func verifiedButUncitedNeighbourRequiresEditorialDecision() async throws {
        let p = try sample()
        let a = ResearchVersions.Item(id:"C1.1",section:1,kind:"事实",text:"原表",evidence:[1],dependencies:[],revision:1)
        let b = ResearchVersions.Item(id:"C1.2",section:1,kind:"观点",text:"转述",evidence:[2],dependencies:[],revision:1)
        // The first part is initially absent, so E1 is still visible on the second attempt.
        var attempts = 0
        let findings = try await p.checkPropositions([a,b],sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{ _ in
            attempts += 1
            let first = #"{"claim":"C1.1","part":1,"verdict":"pass","reason":"基准","witnesses":[{"group":1,"source":"E1","basis":"运行八小时"}]}"#
            let second = #"{"claim":"C1.2","part":1,"verdict":"pass","reason":"缺少原表","witnesses":[{"group":1,"source":"E1","basis":"运行八小时"},{"group":1,"source":"E2","basis":"作者复述"}]}"#
            return #"{"checks":["# + (attempts == 1 ? second : first + "," + second) + "]}"
        },progress:{_ in})
        #expect(attempts == 2)
        #expect(findings.map(\.id) == ["C1.2"])
        #expect(findings.first?.verdict == "revise")
        #expect(findings.first?.reason.contains("未引用的 E1") == true)
        #expect(p.trace.support?.map(\.claim) == ["C1.1"])
    }

    @Test func headerOnlySupportMustGoBackToTheEditor() async throws {
        let p = try sample()
        let result = try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1]),ask:{ _ in
            return #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"资料标题","witnesses":[{"group":1,"source":"E1","basis":"资料1《原始表格》第1段：运行八小时"}]}]}"#
        },progress:{_ in})
        #expect(p.calls == 2)
        #expect(result.first?.verdict == "revise")
        #expect(result.first?.reason.contains("标题") == true)
        #expect(p.trace.support?.isEmpty == true)
    }

    @Test func ordinaryGroupedAuditEscalatesTitleInsteadOfRetainingItAsProof() async throws {
        let parent = try sample()
        let p = Pipeline(question:"周期",corpus:parent.corpus,limit:4,tracking:true,policy:.groupedPropositions)
        p.traceStart(parent.corpus.batches.flatMap { $0 })
        let results = try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1]),ask:{ _ in
            return #"[{"claim":"C1.1","part":1,"verdict":"pass","reason":"标题指向该实验","evidence":1,"basis":"原始表格"}]"#
        },progress:{_ in})
        #expect(p.calls == 2)
        #expect(results.first?.verdict == "revise")
        #expect(results.first?.reason.contains("标题") == true)
    }

    @Test func invalidFinalPacketCannotPoisonTheResumeCache() async throws {
        let p = try sample()
        var count = 0
        let ask:Pipeline.Ask = { _ in
            count += 1
            let quote = count < 3 ? "资料1《伪造记录》第1段：运行十小时" : "运行八小时"
            return #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"复核","witnesses":[{"group":1,"source":"E1","basis":"\#(quote)"}]}]}"#
        }
        let input = Pipeline.Sources(originals:p.tracePassages,bank:[1])
        await #expect(throws:ResearchFailure.self) {
            try await p.checkPropositions([row],sources:input,ask:ask,progress:{_ in})
        }
        #expect(count == 2)
        #expect(p.trace.deliveries.last?.outcome == .invalid)
        #expect(p.trace.support == nil)
        let result = try await p.checkPropositions([row],sources:input,ask:ask,progress:{_ in})
        #expect(count == 3)
        #expect(result.isEmpty)
        #expect(p.trace.support?.first?.alternatives == [[1]])
    }

    @Test func forgedAlternativeCannotPassOrLeakIntoProof() async throws {
        let p = try sample()
        let proof = #"{"checks":[{"claim":"C1.1","part":1,"verdict":"pass","reason":"复核","witnesses":[{"group":1,"source":"E1","basis":"运行八小时"},{"group":2,"source":"E3","basis":"未发生返工"}]}]}"#
        await #expect(throws:ResearchFailure.self) {
            try await p.checkPropositions([row],sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{ _ in proof },progress:{_ in})
        }
        #expect(p.trace.support == nil)
        #expect(p.calls == 2)
    }

    @Test func onlyConfirmedPublishedLineageIsABaseline() throws {
        let p = try sample()
        var a = try note(p)
        var trace = p.trace
        trace.selection = .init(rounds:[.init(route:"主题",lanes:[],displayed:[],proposed:[],open:[1,0,5,2])],
                                questions:["口径","样本"],selected:[],stop:"完成")
        a.trace = trace
        let b = try note(p,parent:a.id,status:.draft)
        let c = try note(p,copy:true)
        let denied = try note(p,restricted:true)
        let all = [b,a,c,denied]
        let page = try #require(BrainTopicPage(viewing:b.id,confirmed:a.id,readable:all))
        #expect(page.baseline == a.id)
        #expect(Set(page.timeline.map(\.id)) == [a.id,b.id])
        #expect(page.links.map(\.id) == [c.id])
        #expect(BrainTopicPage(viewing:a.id,confirmed:b.id,readable:all)?.baseline == nil)
        #expect(BrainTopicPage(viewing:denied.id,confirmed:a.id,readable:all) == nil)
        #expect(BrainTopicPage(viewing:b.id,confirmed:a.id,readable:[b]) == nil)
        #expect(BrainTopicPage(viewing:a.id,confirmed:c.id,readable:all)?.baseline == nil)
        #expect(BrainTopicPage(viewing:a.id,confirmed:nil,readable:[a])?.questions == ["返工能否减少","口径","样本"])
    }

    @Test func crossArchiveWithdrawalIsScopedAndFlowsToSummary() throws {
        let p = try sample()
        let note1 = try note(p)
        var notice = try note(p)
        let graph = try #require(notice.evidence)
        let withdrawal = try ObservationReview(source:graph.sources[0],anchor:graph.anchors[0],origin:"A",
                            sample:"",conditions:"",reason:"原表更正",action:.corrected)
        try notice.record(withdrawal)
        let page = try #require(BrainTopicPage(viewing:note1.id,confirmed:nil,readable:[note1,notice]))
        #expect(page.impacted == ["C1.1","S1"])
        #expect(page.entries.first?.invalid == [1])
        #expect(page.entries.first?.groups == [[2],[3]])
        #expect(BrainTopicPage(viewing:note1.id,confirmed:nil,readable:[note1])?.impacted.isEmpty == true)
        #expect(note1.originReviews == nil)
    }

    @Test func privateNotebookCannotTriggerLeadEdits() async throws {
        let p = try sample()
        let item = try note(p)
        let version = try #require(item.versions?.current)
        var attempts = 0
        let outcome = try await p.certify(version,sources:.init(originals:p.tracePassages,bank:[1,2,3]),
                                          challenge:"内部反证需要复核",exclusions:[],ask:{ request in
            #expect(request.context.contains("内部反证需要复核"))
            attempts += 1
            if attempts == 1 {
                return #"{"status":"revise","reason":"内部反证写错了","chapters":[],"targets":["内部反证需要复核"]}"#
            }
            #expect(request.prompt.contains("不能作为改稿对象"))
            return #"{"status":"revise","reason":"复查时间口径","chapters":[1],"targets":["周期十小时"]}"#
        },progress:{_ in})
        #expect(attempts == 2)
        #expect(outcome.chapters == [1])
    }

    @Test func normalizeOnlyPairedProseQuotesAndNeverRepairCitations() throws {
        let p = try sample()
        let raw = #"{"text":"采用"计算换内存"的策略。","kind":"事实","evidence":[3]}"#
        let value = try p.proseAnswer(Pipeline.Statement.self,raw)
        #expect(value.text == "采用\"计算换内存\"的策略。")
        #expect(value.evidence == [3])
        #expect(Pipeline.escapeProse(#"{"text":"中\"正确\"文"}"#) == nil)
        #expect(Pipeline.escapeProse(#"{"basis":"中"原句"文"}"#) == nil)
        #expect(Pipeline.escapeProse(#"{"reason":"中"标题"文","basis":"中"原句"文"}"#) == nil)
        #expect(Pipeline.escapeProse(#"{"reason":"中"标题"文","targets":["中"原文"里"]}"#) == nil)
        let reason = try p.proseAnswer(Pipeline.Finding.self,#"{"id":"C1.1","reason":"需要"十小时"才能完成","verdict":"revise"}"#)
        #expect(reason.verdict == "revise")
        #expect(reason.reason == #"需要"十小时"才能完成"#)
        #expect(Pipeline.escapeProse(#"{"text":"中"原句"文","evidence":[1,]}"#) == nil)
        #expect(Pipeline.escapeProse(#"{"text":"中"原句"文""evidence":[9]}"#) == nil)
    }

    @Test func completeConditionReversalSurvivesAnIncompleteSibling() async throws {
        let p = try sample()
        var journal = ResearchVersions(), count = 0
        let list = [ResearchVersions.Resolution(id:"A",action:.retain,reason:"一",requirements:["改成实测"]),
                    ResearchVersions.Resolution(id:"B",action:.narrow,reason:"二",requirements:["范围","分母"])]
        let result = try await p.reviewConditions(list,issues:"条件审阅",ids:[1],
            sources:.init(originals:p.tracePassages,bank:[1]),journal:&journal,ask:{ task in
                count += 1
                if count == 1 {
                    return #"[{"id":"A","accepted":[],"corrections":[{"index":1,"objection":"并非直接实测","replacement":"注明按原表加总"}]},{"id":"B","accepted":[2],"corrections":[]}]"#
                }
                #expect(!task.context.contains("改成实测"))
                #expect(task.context.contains("B 共 2 条"))
                return #"[{"id":"B","accepted":[1,2],"corrections":[]}]"#
            },progress:{_ in})
        #expect(count == 2)
        #expect(result[0].requirements == ["注明按原表加总"])
        #expect(result[1].requirements == ["范围","分母"])
        #expect(journal.conditionReviews?.map(\.id) == ["A","B"])
    }

    @Test func distinctAnalogyPairsGetOneIndependentDecisionPerTarget() async throws {
        let p = try sample()
        var journal = ResearchVersions()
        for id in ["X","Y"] {
            let old = ResearchVersions.Item(id:id,section:1,kind:"事实",text:"旧稿",evidence:[1],dependencies:[],revision:1)
            journal.issues.append(.init(target:old,objection:"同类",
               decision:.init(id:id,action:.narrow,reason:"范围",requirements:["改"]),
               result:"验收",closed:true))
        }
        var scans = 0, checks = 0
        let sections = [ResearchVersions.Section(number:1,task:"周期",title:"工时",items:[row])]
        let results = try await p.sweep(sections,journal:&journal,sources:.init(originals:p.tracePassages,bank:[1,2,3]),ask:{ req in
            if req.stage == .consistency {
                scans += 1
                if scans == 1 { return #"[{"origin":"X","id":"Y","reason":"越界"}]"# }
                return #"[{"origin":"X","id":"C1.1","reason":"质疑甲"},{"origin":"Y","id":"C1.1","reason":"质疑乙"}]"#
            }
            checks += 1
            #expect(req.context.contains("质疑甲") && req.context.contains("质疑乙"))
            return #"[{"id":"C1.1","verdict":"pass","reason":"同口径"}]"#
        },progress:{_ in})
        #expect(results.isEmpty)
        #expect(scans == 2)
        #expect(checks == 1)
        #expect(journal.parallelIssues?.count == 2)
    }

    @Test func repeatedObjectionsDoNotMultiplyPendingClaims() {
        let other = ResearchVersions.Item(id:"C1.2",section:1,kind:"观点",text:"核实",evidence:[1],dependencies:[],revision:1)
        #expect(Pipeline.pendingChapters([row,other,row]) == ["第1章有2项判断待核"])
    }

    @Test func onlyMissingRepairIsSentAgain() async throws {
        let p = try sample()
        let result = try await p.repair(["A","B"],job:"逐项修订",ids:[1],sources:.init(originals:p.tracePassages,bank:[1]),ask:{ input in
            if input.prompt.contains("覆盖 A、B") {
                return #"[{"id":"A","replacement":{"kind":"观点","text":"保留原判断。","evidence":[1]}},{"id":"B","replacement":{"kind":"观点","text":"错误。","evidence":[9]}}]"#
            }
            #expect(input.prompt.contains("覆盖 B。"))
            return #"[{"id":"B","replacement":{"kind":"观点","text":"修订后。","evidence":[1]}}]"#
        },progress:{_ in})
        #expect(result.count == 2)
        #expect(p.calls == 2)
    }
}

extension BrainTopicTests {
    @Test func blindListIsAssignedOnceAndNeverDroppedWhenSummaryIsShorter() async throws {
        let base = try sample()
        let p = Pipeline(question:"交付耗时",corpus:base.corpus,limit:6,tracking:true,policy:.evidenceSetsWithCounter)
        p.traceStart(base.corpus.batches.flatMap { $0 })
        var attempts = 0
        _ = try await p.collectBlind(batch:0,original:"运行八小时，另有两小时返工。",ask:{ task in
            #expect(!task.context.contains("作者提纲"))
            return #"[{"evidence":1,"basis":"两小时返工","issue":"仅计算"运行时间"会漏掉返工"}]"#
        },progress:{_ in})
        let objections = try await p.objections(outline:"作者提纲",chapters:[1,2],ask:{ task in
            #expect(task.stage == .adjudicate)
            #expect(task.context.contains("两小时返工"))
            #expect(task.context.contains(#"仅计算"运行时间"会漏掉返工"#))
            attempts += 1
            return attempts == 1 ? "[]" : #"[{"index":1,"chapters":[2,1]}]"#
        },progress:{_ in})
        #expect(attempts == 2)
        #expect(objections.map(\.chapter) == [1,2])
        #expect(objections.allSatisfy { $0.evidence == 1 })
        p.registerObjections(objections)
        let item = try note(p,status:.draft)
        let topic = try #require(BrainTopicPage(viewing:item.id,confirmed:nil,readable:[item]))
        #expect(topic.counterpoints.count == 2)
        #expect(topic.counterpoints.allSatisfy { $0.outcome == .pending && $0.basis == "两小时返工" })
        #expect(topic.questions.last == objections[0].issue)
        #expect(p.calls == 3)
    }

    @Test func blindReaderUsesOnlyVerbatimSpansFromItsOwnEvidence() async throws {
        let text = "效率提升了 **3.2 倍**，但没有披露基线和运行时间。"
        let corpus = try ResearchCorpus([
            .init(title:"报道",paragraphs:[text]),
            .init(title:"补充",paragraphs:["未做独立的对照实验。"])
        ])
        let p = Pipeline(question:"效率提升",corpus:corpus,limit:4,tracking:true,policy:.evidenceSetsWithCounter)
        let rows = try await p.collectBlind(batch:0,original:text,ask:{ request in
            #expect(request.context.contains("E1.1 效率提升了 **3.2 倍**"))
            return #"[{"evidence":1,"basis":"E1.1","issue":"缺少比较基线"}]"#
        },progress:{_ in})
        #expect(rows.map(\.basis) == [text])
        #expect(p.blindObjections?.first?.basis == text)
    }

    @Test func denseBlindReviewKeepsAllPassagesAndTheLastLocator() async throws {
        let line = String(repeating:"测",count:23) + "。"
        let paragraphs = (0..<5).map { String(repeating:line,count:98) + "第\($0)批结束。" }
        let corpus = try ResearchCorpus([.init(title:"记录",paragraphs:paragraphs)])
        let batch = try #require(corpus.batches.first)
        let original = batch.map(\.citation).joined(separator:"\n")
        #expect(Pipeline.quoteMenu(batch).guide.count + original.count > 24000)
        let p = Pipeline(question:"检查",corpus:corpus,limit:4,tracking:true,policy:.evidenceSetsWithCounter)
        let rows = try await p.collectBlind(batch:0,original:original,ask:{ request in
            #expect(request.context.hasPrefix(original))
            #expect(request.context.contains("E5.99 第4批结束。"))
            return #"[{"evidence":5,"basis":"E5.99","issue":"第五段末句"}]"#
        },progress:{_ in})
        #expect(rows.first?.basis == "第4批结束。")
    }

    @Test func blindReaderCannotBorrowOtherSpansOrAlterFormatting() async throws {
        let text = "只有 **八小时**，未计算返工。编号 E1.99 无效。"
        let corpus = try ResearchCorpus([
            .init(title:"原始记录",paragraphs:[text]),
            .init(title:"别的记录",paragraphs:["等待十小时，已计入审核。"])
        ])
        for value in ["E2.1", "E1.99", "只有八小时", "原始记录"] {
            let p = Pipeline(question:"工时",corpus:corpus,limit:3,tracking:true,policy:.evidenceSetsWithCounter)
            do {
                _ = try await p.collectBlind(batch:0,original:text,ask:{ _ in
                    #"[{"evidence":1,"basis":"\#(value)","issue":"口径不可比"}]"#
                },progress:{_ in})
                Issue.record("接受了错引")
            } catch is ResearchFailure {}
            #expect(p.blindObjections == nil)
            #expect(p.calls == 2)
        }
    }

    @Test func writingWindowNeverAuthorizesEvidenceFromNotesAlone() async throws {
        let p = try sample()
        let sources = Pipeline.Sources(originals:p.tracePassages,bank:[1,2,3])
        let window = Pipeline.WritingWindow(job:.init(title:"比较",task:"核对口径",evidence:[1]),
                                            number:1,ids:[1,3],base:"笔记提及 [E2]\n原文\n")
        var calls = 0
        let result = try await p.writeWindow(window,sources:sources,revision:1,ask:{ request in
            calls += 1
            #expect(request.prompt.contains("可用编号为 [1,3]"))
            #expect(request.context.contains("笔记提及 [E2]"))
            if calls == 1 {
                return #"{"title":"两组均为十小时","rows":[{"kind":"事实","text":"转载已经证实。","evidence":[2]}]}"#
            }
            return #"{"title":"两组均为十小时","rows":[{"kind":"事实","text":"同口径总计十小时。","evidence":[3]}]}"#
        },progress:{_ in})
        #expect(calls == 2)
        #expect(result.items.first?.evidence == [3])
    }

}
