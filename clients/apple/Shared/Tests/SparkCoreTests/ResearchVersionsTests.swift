import Foundation
import Testing
@testable import SparkCore

@MainActor struct ResearchVersionsTests {
    typealias Engine = ResearchPipeline
    static let team = Engine.Team(research:"R",author:"W",critic:"C",editor:"E")
    func engine(limit:Int = 40, new:Bool = false) throws -> Engine {
        var docs = [ResearchCorpus.Source(title:"原始节目",paragraphs:["节目谈及迭代。","来源为青山，发布日期为周五。"]),
                    ResearchCorpus.Source(title:"观察",paragraphs:["尚缺少对照。"])]
        if new { docs.append(.init(title:"新文章",paragraphs:["新数据给出了对照。"])) }
        return Engine(question:"进展",corpus:try .init(docs),limit:limit,chapterLimit:2,tracking:true)
    }
    func reply(_ req:Engine.Request, blocked:Bool = false) throws -> String {
        switch req.stage {
        case .read,.challenge: return #"["核对 E1，寻找反例"]"#
        case .adjudicate:
            if req.prompt.contains("研究主编。先选定") {
                return #"[{"title":"事件","task":"核日期","evidence":[1]},{"title":"证据","task":"核对照","evidence":[3]}]"#
            }
            #expect(req.context.contains("来源为青山"))
            return #"[{"id":"C1.1","action":"narrow","reason":"可引 E2 或删除日期"}]"#
        case .write:
            if req.context.contains("本章：事件") {
                return #"{"title":"青山节目讨论迭代","rows":[{"kind":"事实","text":"青山节目于周五发布。","evidence":[1]}]}"#
            }
            return #"{"title":"尚缺少对照","rows":[{"kind":"观点","text":"尚缺少对照。","evidence":[3]}]}"#
        case .summary:
            let c = req.context.contains("C1.1") ? "C1.1":"C2.1"
            return #"{"title":"现有材料不足以验证效果","summary":[{"kind":"观点","text":"尚需核实。","claims":["\#(c)"]}],"insights":[{"title":"还须核对结论","kind":"观点","text":"仍须核实。","claims":["\#(c)"]}]}"#
        case .review:
            var replies = [String]()
            if req.context.contains("C1.1") { replies.append(#"{"id":"C1.1","verdict":"revise","reason":"单引 E1 未给发布日期"}"#) }
            if req.context.contains("C2.1") { replies.append(#"{"id":"C2.1","verdict":"pass","reason":"已核"}"#) }
            return "["+replies.joined(separator:",")+"]"
        case .revise:
            return #"[{"id":"C1.1","replacement":{"kind":"事实","text":"青山节目于周五发布。","evidence":[1,2]}}]"#
        case .recheck:
            #expect(req.context.contains("[E2] 资料1《原始节目》第2段：来源为青山"))
            #expect(req.context.contains("单引 E1"))
            return blocked ? #"[{"id":"C1.1","verdict":"revise","reason":"归属待核"}]"# : #"[{"id":"C1.1","verdict":"pass","reason":"原文补证成立"}]"#
        case .crossCheck: return #"{"status":"pass","reason":"本期范围可独立成立","chapters":[]}"#
        default: throw ResearchFailure("未预期的阶段")
        }
    }
    @Test func acceptsSupplementWithoutArtificialRewrite() async throws {
        let pipeline = try engine()
        let result = try await pipeline.runTeam(Self.team,send:{ model,step in
            #expect(model == Self.team.models[step.stage.role])
            if step.stage == .review { #expect(pipeline.savedDraft?.markdown.contains("## 洞见") == true) }
            return try reply(step)
        })
        let journal = try #require(result.versions)
        #expect(journal.current?.status == .published)
        #expect(journal.firstDraft?.status == .draft)
        #expect(journal.issues.first?.closed == true)
        #expect(journal.current?.affected(by:["C1.1"]) == ["C1.1","S1","I1"])
        #expect(result.markdown.contains("【事实】青山节目于周五发布。 [E1][E2]"))
        #expect(throws:ResearchFailure.self) { try ResearchVersions.checkTargets(["C2.3"],expected:["C2.3","C2.4","C2.5"]) }
    }

    @Test func separateScopeMustBeCertified() async throws {
        for allow in [true,false] {
            let result = try await engine().runTeam(Self.team,send:{ _,step in
                if step.stage == .crossCheck {
                    #expect(!step.context.contains("C1.1"))
                    if !allow { return #"{"status":"hold","reason":"缺基础判断","chapters":[]}"# }
                }
                return try reply(step,blocked:true)
            })
            #expect(result.versions?.current?.status == (allow ? .partial : .draft))
            #expect(!result.markdown.contains("青山节目于周五发布"))
            #expect(!result.unresolved.isEmpty)
        }
    }

    @Test func interruptedAfterCompleteDraftResumes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let first = try engine()
        do {
            _ = try await first.runTeam(Self.team,directory:dir,send:{ _,step in
                if step.stage == .review { throw CancellationError() }
                return try reply(step)
            })
            Issue.record("应中断")
        } catch is CancellationError {}
        #expect(first.savedDraft?.markdown.contains("## 摘要") == true)
        let next = try engine()
        let report = try await next.runTeam(Self.team,directory:dir,send:{ _,step in
            #expect(step.stage != .write)
            return try reply(step)
        })
        #expect(report.versions?.current?.status == .published)
    }
}

extension ResearchVersionsTests {
    @Test func updateRequiresUnchangedSourcesAndOnlyRewritesAffectedSection() async throws {
        let first = try engine()
        let initial = try await first.runTeam(Self.team,send:{ _,step in try reply(step) })
        let inputs = ResearchArchive.Inputs(ids:["x","y"],references:[],chapters:2,separate:true,parent:nil,tracking:true)
        var archive = ResearchArchive(question:"进展",markdown:initial.markdown,claims:initial.claims,baseline:[],notebook:initial.notebook,
                                      inputs:inputs,versions:initial.versions)
        let selected = initial.claims.filter { $0.id == "C2.1" }
        let extra = "新数据给出了对照。"
        let amendment = #"[{"claim":"C2.1","effect":"overturns","quote":"新数据给出了对照。","reason":"已新增对照","proposed":"存在新数据"}]"#
        try archive.record(amendment,selected:selected,passage:extra,key:ResearchArchive.fingerprint("z",[extra]),title:"新文章",model:"C")
        #expect(archive.affectedClaims == ["C2.1"])
        let previous = try JSONDecoder().decode(ResearchArchive.self,from:JSONEncoder().encode(archive))
        let next = try engine(new:true)
        var writes = 0
        let revised = try await next.runTeam(Self.team,updating:previous,sourceIDs:["x","y","z"],send:{ _,step in
            if step.stage == .write {
                writes += 1
                #expect(step.context.contains("新数据给出了对照"))
                return #"{"title":"研究新增了对照","rows":[{"kind":"事实","text":"新数据给出了对照。","evidence":[4]}]}"#
            }
            if step.stage == .review {
                #expect(!step.context.contains("C1.1"))
                return #"[{"id":"C2.1","verdict":"pass","reason":"新材料明确"}]"#
            }
            return try reply(step)
        })
        #expect(writes == 1)
        #expect(revised.versions?.current?.status == .published)
        #expect(revised.versions?.current?.sections[0].items == initial.versions?.current?.sections[0].items)
        #expect(revised.markdown.contains("新数据给出了对照。"))
        #expect(!previous.markdown.contains("新数据给出了对照。"))
        #expect(next.incrementalPlan(keys:["changed","y","z"]) == nil)
    }

    @Test func editorialDismissalCannotOverrideEvidenceCheck() async throws {
        let r = try await engine().runTeam(Self.team,send:{ _,step in
            if step.stage == .adjudicate && step.prompt.contains("裁决每条异议") {
                return #"[{"id":"C1.1","action":"reject","reason":"主编想保留"}]"#
            }
            if step.stage == .crossCheck {
                #expect(!step.context.contains("C1.1"))
            }
            return try reply(step,blocked:true)
        })
        #expect(r.versions?.current?.status == .partial)
        #expect(r.versions?.issues.first?.closed == false)
        #expect(!r.markdown.contains("青山节目于周五发布"))
    }
}

extension ResearchVersionsTests {
    @Test func proofReturnsOnlyAffectedChapterAndCannotLoop() async throws {
        for fixed in [true,false] {
            var proofs = 0, gates = 0
            let result = try await engine().runTeam(Self.team,send:{ _,req in
                if req.prompt.contains("终审校样。") {
                    proofs += 1
                    #expect(req.context.contains("C2.1"))
                    #expect(!req.context.contains("C1.1"))
                    return #"{"title":"摘录未提供对照","edits":[{"id":"C2.1","replacement":{"kind":"观点","text":"现有摘录缺少对照。","evidence":[3]}}]}"#
                }
                if req.stage == .recheck && req.context.contains("新章名") {
                    #expect(req.context.contains("局部校样"))
                    #expect(!req.context.contains("修改洞见标题"))
                    #expect(req.context.contains("[E3] 资料2"))
                    return #"[{"id":"C2.1","verdict":"pass","reason":"措辞已限定在摘录"}]"#
                }
                if req.stage == .crossCheck {
                    gates += 1
                    if gates == 1 || (!fixed && gates == 2) {
                        return #"{"status":"revise","reason":"请把范围限定在摘录，并修改洞见标题","targets":["缺少对照"],"chapters":[2]}"#
                    }
                    #expect(req.context.contains("修改洞见标题"))
                    if !fixed { #expect(!req.context.contains("C2.1")) }
                }
                return try reply(req)
            })
            #expect(proofs == 1)
            #expect(gates == (fixed ? 2 : 3))
            #expect(result.versions?.current?.status == (fixed ? .published : .partial))
            #expect(result.markdown.contains("现有摘录缺少对照。") == fixed)
            #expect(result.versions?.firstDraft?.markdown.contains("尚缺少对照。") == true)
        }
    }
}

extension ResearchVersionsTests {
    @Test func resumedPublicationCannotForgetEarlierChapterObjection() async throws {
        let e = try engine()
        _ = try await e.runTeam(Self.team,send:{ _,step in try reply(step) })
        // Simulate a narrower branch that rejected an unchanged statement before the full gate.
        e.snapshot.answers["earlier-review"] = #"{"status":"revise","reason":"上一个版本把摘录当作全文","chapters":[2]}"#
        var returned = false
        let next = try await e.runTeam(Self.team,send:{ _,step in
            if step.prompt.contains("终审校样。") {
                #expect(step.context.contains("上一个版本把摘录当作全文"))
                returned = true
                return #"{"title":"摘录缺少对照","edits":[{"id":"C2.1","replacement":{"kind":"观点","text":"就摘录看尚缺对照。","evidence":[3]}}]}"#
            }
            if step.stage == .recheck {
                return #"[{"id":"C2.1","verdict":"pass","reason":"已限定摘录"}]"#
            }
            return try reply(step)
        })
        #expect(returned)
        #expect(next.markdown.contains("就摘录看尚缺对照"))
        #expect(next.versions?.current?.status == .published)
    }
}
