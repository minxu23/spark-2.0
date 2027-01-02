import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainV76Tests {
    typealias P = ResearchPipeline
    let team = P.Team(research:"r",author:"a",critic:"c",editor:"e")
    enum Stop: Error { case verified }

    @Test func legacyAnalysisHasNoPathToFact() throws {
        func decode(_ text:String) throws -> String? {
            try JSONDecoder().decode(P.AtomicParagraphInput.self,from:Data(text.utf8)).classification
        }
        #expect(try decode(#"{"kind":"事实","observations":[],"analysis":"应当扩大。"}"#) == "观点")
        #expect(try decode(#"{"analysisKind":"无","observations":[],"analysis":"应当扩大。"}"#) == nil)
        #expect(try decode(#"{"analysisKind":"假设","observations":[],"analysis":"或适用。"}"#) == "假设")
        #expect(try decode(#"{"analysisKind":"观点","observations":[],"analysis":null}"#) == nil)
    }

    @Test func numberedPassageMustBeComplete() throws {
        let p = ResearchCorpus.Passage(id:1,source:1,paragraph:2,offset:0,title:"实验",text:"单机达标。集群失败。",assessment:"待查")
        let sent = P.SentenceBank([p]).formatted([p],includeAssessment:false)
        func recorded(_ text:String) -> ResearchTrace.Inclusion {
            ResearchTrace.Delivery(stage:P.Stage.challenge.rawValue,target:"盲读",context:text,passages:[1:p]).inclusion(1)
        }
        #expect(recorded(sent) == .full)
        #expect(recorded(sent.replacingOccurrences(of:"集群失败。",with:"")) != .full)
        #expect(recorded("[E1]") != .full)
    }

    @Test func aMalformedParagraphRepairsOnlyThatPosition() async throws {
        let corpus = try ResearchCorpus([.init(title:"运行记录",paragraphs:["风机功耗下降。","并机效果未知。"])])
        let p = P(question:"能耗",corpus:corpus,limit:16,chapterLimit:2,tracking:true,policy:.atomic)
        var targeted = 0
        do {
            _ = try await p.runTeam(team,send:{ _,req in
                switch req.stage {
                case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风机","metricOrScope":"单机","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":2,"actor":"风机","metricOrScope":"双机","evidenceKind":"实测"}]}"#
                case .challenge: return #"{"counters":[]}"#
                case .write:
                    if req.prompt.contains("只修复第2段") {
                        targeted += 1
                        #expect(req.prompt.contains("cardIDs") && !req.context.contains("完好段"))
                        return #"{"chapter":1,"title":"能耗","paragraphs":[{"analysisKind":"无","observations":[{"text":"风机功耗下降。","cardIDs":["F1"]}]}]}"#
                    }
                    if req.prompt.contains("只写第1章") {
                        return #"{"chapter":1,"title":"单机功耗下降","paragraphs":[{"analysisKind":"观点","observations":[{"text":"风机功耗下降。","cardIDs":["F1"]}],"analysis":"完好段。"},{"analysisKind":"无","observations":[{"text":"错引。","cardIDs":["F2"]}]}]}"#
                    }
                    return #"{"chapter":2,"title":"并机效果未知","paragraphs":[{"analysisKind":"无","observations":[{"text":"并机效果未知。","cardIDs":["F2"]}]}]}"#
                case .review:
                    let items = try #require(p.savedDraft?.sections.first?.items)
                    #expect(items.map(\.id) == ["C1.1","C1.2"])
                    #expect(items.first?.analysis == "完好段。" && items.last?.evidence == [1])
                    throw Stop.verified
                default: throw ResearchFailure("意外调用")
                }
            })
            Issue.record("missing review")
        } catch Stop.verified { #expect(targeted == 1) }
    }

    @Test func malformedRowCannotBorrowCardsFromFreeText() async throws {
        let corpus = try ResearchCorpus([.init(title:"测量",paragraphs:["单机运行。","双机运行。"])])
        let p = P(question:"负载",corpus:corpus,limit:12,chapterLimit:1,tracking:true,policy:.atomic)
        do {
            _ = try await p.runTeam(team,send:{ _,req in
                switch req.stage {
                case .read: return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"风机","metricOrScope":"单机","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":1,"actor":"风机","metricOrScope":"双机","evidenceKind":"实测"}]}"#
                case .challenge: return #"{"counters":[]}"#
                case .write:
                    if req.prompt.contains("只修复第2段") {
                        let cards = try #require(req.context.components(separatedBy:"仅可使用以下事实卡").last)
                        #expect(cards.contains("单机运行") && !cards.contains("双机运行"))
                        throw Stop.verified
                    }
                    return #"{"chapter":1,"title":"样本有限","paragraphs":[{"analysisKind":"无","observations":[{"text":"双机运行。","cardIDs":["F2"]}]},{"analysisKind":"观点","analysis":"F2","observations":[{"text":42,"cardIDs":["F1"]}]}]}"#
                default: throw ResearchFailure("意外调用")
                }
            })
            Issue.record("未触发定向修复")
        } catch Stop.verified {}
    }

    @Test func largeCounterSetNeverDisappearsAndBadRoutingBroadensReview() async throws {
        let corpus = try ResearchCorpus([.init(title:"质量",paragraphs:["失败条件待复验。"])])
        let passages = corpus.batches.flatMap { $0 }
        let bank = P.SentenceBank(passages)
        let facts = (1...10).map { P.AtomicFactCard(id:"F\($0)",passage:1,sentences:[1],chapter:1,actor:"设备",metricOrScope:"功率",evidenceKind:"实测") }
        let cards = (1...60).map { P.AtomicCounterCard(id:"X\($0)",passage:1,sentences:[1],relation:.bounds,summary:String(repeating:"大负载下未复现。",count:30)) }
        let packets = try P.writingPackets(facts,counters:cards,bank:bank)
        #expect(packets.count > 1)
        #expect(Set(packets.flatMap(\.counters).map(\.id)) == Set(cards.map(\.id)))
        #expect(Set(packets.flatMap(\.facts).map(\.id)) == Set(facts.map(\.id)))
        let engine = P(question:"验收",corpus:corpus,limit:20,tracking:true,policy:.atomic)
        let items = (1...4).map { P.Unit(id:"C1.\($0)",section:1,kind:"事实",text:"记录",evidence:[],dependencies:[],revision:1) }
        let routes = try await engine.routeCounters(cards,to:items,bank:bank,ask:{ _ in
            #"{"routes":[{"cardID":"X1","claims":["C7.1"]}]}"#
        },progress:{ _ in })
        #expect(routes.count == 60 && routes.values.allSatisfy { $0.count == 4 })
    }

    @Test func laterBlindEvidenceCanBlockTheEarlyDraft() async throws {
        let text = (1...13).map { n in "样本\(n)在风场内测得节能。"+String(repeating:"背景资料",count:500) }
        let corpus = try ResearchCorpus([.init(title:"实测",paragraphs:text,assessments:[1:"仅供初筛"])])
        let p = P(question:"风电",corpus:corpus,limit:30,chapterLimit:2,tracking:true,policy:.atomic)
        var reads = 0, blind = 0
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read:
                reads += 1
                let ids = req.context.matches(of:/\[E(\d+)\] 资料/).compactMap { Int($0.1) }
                let lines = ids.map { i in
                    #"{"passage":\#(i),"sentences":[1],"chapter":\#(reads),"actor":"风场","metricOrScope":"功率","evidenceKind":"实测"}"#
                }
                return "{\"cards\":["+lines.joined(separator:",")+"]}"
            case .challenge:
                blind += 1
                #expect(!req.context.contains("仅供初筛") && !req.context.contains("作者观点"))
                if blind == 1 { return #"{"counters":[]}"# }
                #expect(p.savedDraft?.lead.count == 2)
                return #"{"counters":[{"passage":13,"sentences":[1],"relation":"contradicts","summary":"样本有限"}]}"#
            case .write:
                let first = req.prompt.contains("只写第1章")
                if first { #expect(reads == 1) }
                let card = first ? "F1" : "F13"
                return #"{"chapter":\#(first ? 1 : 2),"title":"节能边界","paragraphs":[{"analysisKind":"观点","observations":[{"text":"风场内测得节能。","cardIDs":["\#(card)"]}],"analysis":"作者观点需限定。"}]}"#
            case .summary:
                return #"{"titles":["风场内有收益","跨场复现待测"],"summary":[{"kind":"观点","text":"本批节能。","claims":["C1.1"]}],"insights":[{"title":"跨场外推存在风险","kind":"观点","text":"须另行验证。","claims":["C2.1"]}]}"#
            case .review:
                #expect(req.context.contains("[X1]") && blind == 2)
                return #"{"reviews":[{"id":"C1.1","observationsSupported":true,"reason":"范围需限制","counterStatus":[{"cardID":"X1","status":"unclosed","reason":"不同环境"}]},{"id":"C2.1","observationsSupported":true,"reason":"范围一致","counterStatus":[{"cardID":"X1","status":"addressed","reason":"已限定"}]}]}"#
            case .revise:
                #expect(req.context.contains("不同环境") || req.context.contains("样本有限"))
                return #"{"edits":[]}"#
            default: throw ResearchFailure("出现未授权的签发或补写")
            }
        })
        #expect(report.versions?.directPending == ["C1.1"])
        #expect(report.versions?.current?.status == .partial)
        #expect(p.stream.milestones.publishedMS == nil)
    }


    @Test func atomicArchiveRequiresTheValidatedSourceOrder() async throws {
        let corpus = try ResearchCorpus([.init(title:"同题",paragraphs:["样本甲。"]),.init(title:"同题",paragraphs:["样本乙。"])])
        let scope = ResearchFollowUp(snapshot:"snapshot",permits:["b","a"],works:["b":"work"]) { _ in [] }
        func run(_ ids:[String]) async throws -> P {
            let p = P(question:"来源",corpus:corpus,limit:2,chapterLimit:2,tracking:true,policy:.atomic,followUp:scope)
            do {
                _ = try await p.runTeam(team,sourceIDs:ids,send:{ _,_ in throw Stop.verified })
                Issue.record("不应得到完整报告")
            } catch Stop.verified {}
            return p
        }
        let p = try await run(["b","a"])
        let claim = ResearchArchive.Claim(id:"C1.1",chapter:"出处",paragraph:"样本甲。[E1]",pending:true)
        let graph = try p.expandedEvidence(for:[claim])
        #expect(graph.sources.first == ResearchEvidence.Source(id:"b",carrier:"work",paragraphs:["样本甲。"]))
        #expect(graph.anchors.first?.source == 1 && graph.unlocated.isEmpty)
        #expect(p.trace.origins?[1]?.document == graph.sources.first?.document)
        for invalid in [["b"],["b","b"],["a","forbidden"]] {
            await #expect(throws:ResearchFailure.self) { _ = try await run(invalid) }
        }
    }

    @Test func aNeighbourObjectionSurvivesRebatchAfterRepair() async throws {
        let corpus = try ResearchCorpus([.init(title:"实验",paragraphs:["单机节能。","集群节能。","跨场未知。","不同负载无效。"])])
        let p = P(question:"耗电",corpus:corpus,limit:30,chapterLimit:2,tracking:true,policy:.atomic)
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read:
                let values = (1...3).map { n in
                    #"{"passage":\#(n),"sentences":[1],"chapter":\#(n == 3 ? 2 : 1),"actor":"甲","metricOrScope":"能耗","evidenceKind":"实测"}"#
                }
                return "{\"cards\":["+values.joined(separator:",")+"]}"
            case .challenge:
                let rows = (1...4).map { n in
                    #"{"passage":4,"sentences":[1],"relation":"bounds","summary":"约束\#(n)"}"#
                }
                return "{\"counters\":["+rows.joined(separator:",")+"]}"
            case .write:
                if req.prompt.contains("只写第1章") {
                    return #"{"chapter":1,"title":"单机节能","paragraphs":[{"analysisKind":"无","observations":[{"text":"单机节能。","cardIDs":["F1"]}]},{"analysisKind":"无","observations":[{"text":"集群节能。","cardIDs":["F2"]}]}]}"#
                }
                return #"{"chapter":2,"title":"跨场未知","paragraphs":[{"analysisKind":"无","observations":[{"text":"跨场未知。","cardIDs":["F3"]}]}]}"#
            case .consistency:
                let rows = (1...4).map { #"{"cardID":"X\#($0)","claims":["C1.1"]}"# }
                return "{\"routes\":["+rows.joined(separator:",")+"]}"
            case .review:
                let rows = ["C1.1","C1.2","C2.1"].map { id in
                    let statuses = (1...4).map { n in
                        let state = id=="C1.2" && n==1 ? "unclosed" : "irrelevant"
                        return #"{"cardID":"X\#(n)","status":"\#(state)","reason":"原批次的负载差异"}"#
                    }
                    return #"{"id":"\#(id)","observationsSupported":true,"reason":"测量记录","counterStatus":[\#(statuses.joined(separator:","))]}"#
                }
                return "{\"reviews\":["+rows.joined(separator:",")+"]}"
            case .revise:
                return #"{"edits":[{"id":"C1.2","analysisKind":"观点","observations":[{"text":"本批集群节能。","cardIDs":["F2"]}],"analysis":"负载影响待测。"}]}"#
            case .recheck:
                #expect(req.context.contains("[X1]") && req.context.contains("原批次的负载差异"))
                // Deliberate omission. The missing response must block publication.
                return #"{"reviews":[{"id":"C1.2","observationsSupported":true,"reason":"本批可用","counterStatus":[]}]}"#
            default: throw ResearchFailure("不应进入签发")
            }
        })
        #expect(report.versions?.current?.status == .partial)
        #expect(report.versions?.current?.items.contains(where:{ $0.confidence == .verified }) == false)
        #expect(p.trace.deliveries.filter { $0.stage==P.Stage.recheck.rawValue }.allSatisfy { Set($0.counterIDs ?? []) == ["X1","X2","X3","X4"] })
        #expect(report.versions?.directPending == ["C1.2"])
    }

}
