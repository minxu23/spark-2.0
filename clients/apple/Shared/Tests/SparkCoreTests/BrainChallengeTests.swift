import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainChallengeTests {
    private func create() throws -> ResearchPipeline {
        let corpus = try ResearchCorpus([.init(title:"实测",paragraphs:["运行缩短三小时，返工增加三小时。"])])
        let engine = ResearchPipeline(question:"周期变化",corpus:corpus,limit:8,tracking:true,policy:.combined)
        engine.traceStart(corpus.batches.flatMap { $0 })
        return engine
    }
    @Test func missingChaptersAndInventedQuotesCannotPass() async throws {
        let p = try create()
        let objections = try await p.objections(outline:"1 周期",chapters:[1],ask:{ request in
            #expect(request.context.contains("返工增加三小时"))
            return #"[{"evidence":1,"chapter":1,"issue":"计算全周期"}]"#
        },progress:{_ in})
        let s = ResearchPipeline.Sources(originals:p.tracePassages,bank:[])
        let closed = try await p.resolveObjections(objections,parts:[],sources:s,ask:{_ in ""},progress:{_ in})
        #expect(closed.first?.outcome == .pending)
        #expect(closed.first?.chapter == 1)
        #expect(closed.first?.issue == "计算全周期")
        let item = ResearchVersions.Item(id:"C1.1",section:1,kind:"事实",text:"周期缩短",evidence:[1],dependencies:[],revision:1)
        let part = ResearchVersions.Section(number:1,task:"周期",title:"周期",items:[item])
        do {
            _ = try await p.resolveObjections(objections,parts:[part],sources:s,ask:{_ in
                #"{"evidence":1,"claim":"C1.1","outcome":"addressed","basis":"无需返工","reason":"无变化"}"#
            },progress:{_ in})
            Issue.record("接受了虚构引文")
        } catch { #expect(p.calls == 3) }
    }

    @Test func cacheAndFailedTransportDoNotProveDelivery() async throws {
        let p = try create()
        for _ in 0..<2 {
            _ = try await p.objections(outline:"1",chapters:[1],ask:{ _ in "[]" },progress:{ _ in })
        }
        #expect(p.trace.deliveries.count == 1)
        #expect(p.trace.deliveries.first?.answered == true)
        do {
            _ = try await p.objections(outline:"2",chapters:[2],ask:{ _ in throw CancellationError() },progress:{ _ in })
            Issue.record("取消未生效")
        } catch {
            #expect(p.trace.deliveries.count == 2)
            #expect(p.trace.deliveries.last?.answered == false)
        }
    }

    @Test func checkAllClausesAndRejectMissingRows() async throws {
        let p = try create()
        let s = ResearchPipeline.Sources(originals:p.tracePassages,bank:[1])
        let row = ResearchVersions.Item(id:"C1.1",section:1,kind:"事实",text:"运行缩短三小时。周期缩短三天。",evidence:[1],dependencies:[],revision:1)
        let verdict = try await p.checkPropositions([row],sources:s,ask:{ req in
            if !req.prompt.contains("前次") && p.calls == 1 { return "[]" }
            return #"[{"claim":"C1.1","part":1,"verdict":"pass","reason":"运行记录"},{"claim":"C1.1","part":2,"verdict":"revise","reason":"混淆天和小时"}]"#
        },progress:{_ in})
        #expect(p.calls == 2)
        #expect(verdict.first?.reason == "混淆天和小时")
    }
}

struct BrainOriginScopeTests {
    @Test func oneSpanCanSupportDifferentObservationsAndBeWithdrawn() throws {
        let text = ["甲实验三天。乙实验四天。"]
        let corpus = try ResearchCorpus([.init(title:"研究",paragraphs:text)])
        let source = ResearchEvidence.Source(id:"one",carrier:nil,paragraphs:text)
        let claims = ["甲","乙"].map { ResearchArchive.Claim(id:$0,chapter:"",paragraph:"【事实】\($0)实验[E1]",pending:false) }
        let graph = try ResearchEvidence(corpus:corpus,sources:[source],claims:claims)
        var reviews = try graph.anchors.map { a in
            try ObservationReview(source:source,anchor:a,origin:a.claim,sample:"",conditions:"周期",reason:"分组",action:.verified,specific:true)
        }
        let result = graph.applying(reviews)
        #expect(result.observations(for:"甲") != result.observations(for:"乙"))
        reviews.append(try ObservationReview(source:source,anchor:graph.anchors[0],origin:"",sample:"",conditions:"",reason:"作者撤下",action:.retracted))
        #expect(graph.applying(reviews).anchors.allSatisfy { $0.observation == nil })
    }
}

@MainActor struct BrainIntegrationTests {
    @Test func malformedQuoteFailsThenResumesWithSourceSpan() async throws {
        let input = try ResearchCorpus([.init(title:"原始节目",paragraphs:["节目谈及迭代。","来源为青山，发布日期为周五。"]),
                                        .init(title:"观察",paragraphs:["尚缺少对照。"],assessments:[1:"不应给反方看"])])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        var failures = 0
        let send:ResearchPipeline.SendRequest = { _,step in
            if step.stage == .challenge {
                #expect(!step.context.contains("不应给反方看"))
                if step.prompt.contains("逐段质疑") { return #"[{"chapter":2,"evidence":3,"issue":"未有对照"}]"# }
            }
            if step.prompt.contains("逐项复核反证") {
                if failures < 2 {
                    failures += 1
                    return #"{"evidence":3,"claim":"C2.1","basis":"主编意见冒充原文","outcome":"addressed","reason":"无法核实"}"#
                }
                return #"{"evidence":3,"claim":"C2.1","span":1,"outcome":"addressed","reason":"正文保留缺少对照的限制"}"#
            }
            return try ResearchVersionsTests().reply(step)
        }
        func pipeline() -> ResearchPipeline {
            ResearchPipeline(question:"进展",corpus:input,limit:48,chapterLimit:2,tracking:true,policy:.counter)
        }
        let interrupted = pipeline()
        do {
            _ = try await interrupted.runTeam(ResearchVersionsTests.team,directory:root,send:send)
            Issue.record("不应采纳没有片号的裁决")
        } catch { #expect(failures == 2) }
        #expect(interrupted.savedDraft != nil)
        let resumed = pipeline()
        let report = try await resumed.runTeam(ResearchVersionsTests.team,directory:root,send:send)
        #expect(report.versions?.current?.status == .published)
        #expect(resumed.calls == interrupted.calls + 1)
        #expect(resumed.trace.resolutions?.first?.basis == "尚缺少对照。")
        #expect(resumed.trace.deliveries.last?.inclusion(3) == .full)
        #expect(resumed.trace.deliveries.filter { $0.target.hasPrefix("反证复读") }.count == 1)
    }
}
