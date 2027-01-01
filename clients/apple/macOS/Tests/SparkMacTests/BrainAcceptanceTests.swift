import Foundation
import SparkCore
import Testing
@testable import SparkMac

/// Frozen public synthetic data. Real index, selection, pipeline and archive;
/// the only test double is the transport. No model quality or SLA inference.
@MainActor struct BrainAcceptanceTests {
    struct Case {
        let topic, claim, boundary: String
        var document: Article {
            Article(id: topic, kind: "剪藏", source: "合成", title: topic, summary: claim, sections: [claim,boundary])
        }
    }

    @Test func fiveDomainsTwoOrdersThroughTheSameNativeEngine() async throws {
        let fixtures = [
            Case(topic:"冷链压缩机", claim:"冷链压缩机稳态能效提升 18%。", boundary:"冷链转运损耗未下降。"),
            Case(topic:"双盲试验", claim:"双盲试验纳入 400 人。", boundary:"长期随访尚未结束。"),
            Case(topic:"乐观锁争用", claim:"乐观锁争用令尾延迟升高 3 倍。", boundary:"读密集场景未见退化。"),
            Case(topic:"固态电池", claim:"固态电池台架测试完成 300 次循环。", boundary:"尚无真实装车记录。"),
            Case(topic:"分布式追踪", claim:"分布式追踪覆盖 80% 请求。", boundary:"异步链路尚未纳入统计。")
        ]
        var runs = 0, calls = 0
        for pool in [fixtures,Array(fixtures.reversed())] {
            let index = try await ResearchIndex.build(pool.map(\.document))
            for sample in fixtures {
                let selection = try await ResearchRetrieval.select(sample.topic, index: index, limit: 1)
                let item = try #require(selection.selected.first?.article)
                #expect(item.id == sample.topic)
                let corpus = try ResearchCorpus([.init(title:item.title, paragraphs:item.sections)])
                let p = ResearchPipeline(question:sample.topic,corpus:corpus,limit:12,chapterLimit:2,tracking:true,policy:.atomic)
                let report = try await p.runTeam(.init(research:"r",author:"a",critic:"c",editor:"e"),
                                                sourceIDs:[item.id], send:{ _, request in
                    switch request.stage {
                    case .read:
                        #expect(request.context.contains(sample.claim) && request.context.contains(sample.boundary))
                        return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"研究者","metricOrScope":"测量","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":2,"actor":"研究者","metricOrScope":"边界","evidenceKind":"一手陈述"}]}"#
                    case .challenge:
                        return #"{"counters":[{"passage":2,"sentences":[1],"relation":"bounds","summary":"适用边界"}]}"#
                    case .write:
                        let first = request.prompt.contains("只写第1章")
                        let n = first ? 1 : 2
                        let statement = first ? sample.claim : sample.boundary
                        #expect(request.context.contains(statement))
                        return #"{"chapter":\#(n),"title":"\#(statement)","paragraphs":[{"kind":"事实","observations":[{"text":"\#(statement)","cardIDs":["F\#(n)"]}],"analysis":null,"dependsOn":[]}]}"#
                    case .review:
                        #expect(request.context.contains(sample.boundary) && request.context.contains("X1"))
                        return #"{"reviews":[{"id":"C1.1","observationsSupported":true,"reason":"观测限于原样本","counterStatus":[{"cardID":"X1","status":"addressed","reason":"第二章保留边界"}]},{"id":"C2.1","observationsSupported":true,"reason":"边界原文","counterStatus":[{"cardID":"X1","status":"addressed","reason":"明示条件"}]}]}"#
                    case .summary:
                        return #"{"titles":["结果只适用于样本","外推仍需验证"],"summary":[{"kind":"观点","text":"结果限于已观察的条件。","claims":["C1.1","C2.1"]}],"insights":[{"title":"外推需要复验","kind":"观点","text":"更换条件时应复测。","claims":["C2.1"]}]}"#
                    case .crossCheck:
                        let checks = ["H1","H2","S1","I1"].map { id in
                            #"{"id":"\#(id)","pass":true,"reason":"未扩大结论"}"#
                        }
                        return "{\"checks\":[" + checks.joined(separator:",") + "]}"
                    default: throw ResearchFailure("出现未计划的步骤")
                    }
                })
                let source = ResearchEvidence.Source(id:item.id,carrier:nil,paragraphs:item.sections)
                let graph = try ResearchEvidence(corpus:corpus,sources:[source],claims:report.claims, versions:report.versions)
                let root = UUID()
                let inputs = ResearchArchive.Inputs(ids:[item.id],references:[],chapters:2,separate:false,parent:root,tracking:true)
                var archive = ResearchArchive(question:sample.topic,markdown:report.markdown,claims:report.claims,
                    baseline:[], inputs:inputs, versions:report.versions,evidence:graph)
                archive.trace = p.trace
                let access = [source.document:item.sections]
                let version = BrainEditionContract(archive,permitted:access)
                #expect(version.state == .published && version.supported.count == 2)
                #expect(version.parent != nil && version.id == p.stream.event?.latest)
                let member = SparkBrain.Scope(space:"synthetic", member:"reader")
                var history = SparkBrain.Decisions(scope:member,root:root)
                let proposal = SparkBrain.Proposal(id:"new",document:source.document,revision:source.revision,report:root,
                    direct:["C1.1"],dependent:[],reason:"新增测量",changedCitation:false)
                #expect(throws:ResearchFailure.self) { try history.decide(proposal,in:member,permitted:[:],accepting:archive) }
                try history.decide(proposal,in:member,permitted:[source.document:source.revision],accepting:archive)
                #expect(history.active == archive.id)
                try history.restore(root,in:member,accessible:[root,archive.id])
                #expect(history.active == root && history.entries.count == 2)
                #expect(BrainEditionContract(archive,permitted:[:]).state != .published)
                let proof = BrainEvidenceContract(archive,claim:"C1.1",permitted:access)
                let card = try #require(proof.cards.first)
                #expect(proof.quote(card,in:archive,permitted:access,sentence:1) == sample.claim)
                #expect(p.calls == 7 && p.trace.deliveries.count == p.calls)
                calls += p.calls
                runs += 1
            }
        }
        print("BRAIN_MATRIX topics=\(fixtures.count) orders=2 runs=\(runs) synthetic_requests=\(calls)")
    }
}
