import Foundation
import Testing
@testable import SparkCore

/// Five domain-independent micro-benchmarks replacing single-topic RSI overfitting.
@MainActor struct BrainMicroBenchTests {
    typealias P = ResearchPipeline

    // 1. 医药冷链定量对照：局部压缩机能效提升 vs 全程断链损耗率
    @Test func pharmaColdChainPrunesUnusedCitationAndAutoNarrowsInference() async throws {
        let corpus = try ResearchCorpus([
            .init(title: "制冷压缩机测试", paragraphs: ["新型变频压缩机在稳态实验室环境下能效提升 18%。"]),
            .init(title: "冷链全程监控", paragraphs: ["装卸与中转环节造成全程断链损耗率仍为 6.5%，压缩机改造未改变装卸时长。"]),
            .init(title: "背景介绍", paragraphs: ["医药冷链需全年持续供电。"])
        ])
        let p = P(question: "冷链压缩机能效提升能否降低全程断链损耗", corpus: corpus, limit: 24, chapterLimit: 2, tracking: true, policy: .convergent)
        p.traceStart(corpus.batches.flatMap { $0 })
        let sources = P.Sources(originals: p.tracePassages, bank: [1, 2, 3])
        // C1.1 carries an unused background citation [3] and mixes an observation with a reasonable inference.
        let claim = P.Unit(
            id: "C1.1", section: 1, kind: "事实",
            text: "变频压缩机稳态能效提升 18%。单靠压缩机难以消除中转环节 6.5% 的断链损耗。",
            evidence: [1, 2, 3], dependencies: [], revision: 1
        )
        let row = P.CheckRow(
            id: "C1.1", status: "pass", reason: "数据来自原段，末句为合理综合推断。",
            support: nil, basis: nil,
            clauseSupport: [
                .init(clause: 1, basis: "原文", evidence: [1]),
                .init(clause: 2, basis: "推断", evidence: [2])
            ]
        )
        let result = try #require(P.convergentProof(row: row, item: claim, sources: sources))
        #expect(result.unit.kind == "观点")
        #expect(result.unit.evidence == [1, 2])
        #expect(result.unit.revision == 2)
        #expect(result.note?.contains("E3") == true)
        #expect(result.note?.contains("收窄为观点") == true)
    }

    // 2. 临床试验多篇同源转载：1 篇原始试验 + 3 篇媒体转述 + 1 篇共享对照组扩展分析
    @Test func clinicalTrialSyndicationCountsSingleObservationAndSharedControl() throws {
        let orig = ResearchTrace.Origin(document: "trial-orig", work: "nct-901", passage: "p1", observation: "obs-901", sharedSample: "cohort-A")
        let repost1 = ResearchTrace.Origin(document: "news-1", work: "nct-901", passage: "p1", observation: "obs-901", sharedSample: "cohort-A")
        let repost2 = ResearchTrace.Origin(document: "news-2", work: "news-w2", passage: "p2", observation: "obs-901", sharedSample: "cohort-A")
        let repost3 = ResearchTrace.Origin(document: "news-3", work: "nct-901", passage: "p3", observation: nil, sharedSample: nil)
        let sharedExt = ResearchTrace.Origin(document: "ext-study", work: "ext-w", passage: "p4", observation: "obs-902", sharedSample: "cohort-A")
        let independent = ResearchTrace.Origin(document: "ind-study", work: "ind-w", passage: "p5", observation: "obs-903", sharedSample: "cohort-B")

        #expect(orig.relation(to: repost1) == .repeated)
        #expect(orig.relation(to: repost2) == .repeated)
        #expect(orig.relation(to: repost3) == .relatedWork)
        #expect(orig.relation(to: sharedExt) == .sharedSample)
        #expect(orig.relation(to: independent) == .separateObservation)

        // Independent observation count across all 6 documents is 2 (obs-901, obs-903) excluding shared-sample ext or 3 distinct obs IDs, never 6.
        let distinctObs = Set([orig, repost1, repost2, repost3, sharedExt, independent].compactMap(\.observation))
        #expect(distinctObs.count == 3)
        let unshared = [orig, repost1, repost2, repost3, sharedExt, independent].filter {
            $0.relation(to: orig) == .separateObservation
        }
        #expect(unshared.count == 1)
    }

    // 3. 数据库并发锁正反冲突 + 同模型 1 轮退修上限收敛
    @Test func databaseLockConflictCapsHomogeneousTeamAtOneRevisionPass() async throws {
        let corpus = try ResearchCorpus([
            .init(title: "读多写少基准", paragraphs: ["在 90% 读负载下，乐观锁使吞吐量提升 2.4 倍。"]),
            .init(title: "高争用写负载", paragraphs: ["在 80% 热点写负载下，乐观锁重试导致 P99 尾延迟恶化 3 倍。"])
        ])
        let p = P(question: "乐观锁是否优于悲观锁", corpus: corpus, limit: 24, chapterLimit: 2, tracking: true, policy: .convergent)
        var reviewPasses = 0
        let report = try await p.runTeam(.init(research: "local", author: "local", critic: "local", editor: "local"), send: { _, req in
            switch req.stage {
            case .read:
                return #"[{"id":1,"chapter":1,"note":"读多写少 +2.4x"},{"id":2,"chapter":2,"note":"高争用 P99 3x"}]"#
            case .write:
                let ch = req.prompt.contains("只写第1章") ? 1 : 2
                let rows = ch == 1
                    ? #"{"kind":"事实","text":"读多写少负载下吞吐提升 2.4 倍。","evidence":[1]}"#
                    : #"{"kind":"观点","text":"热点写负载尾延迟恶化 3 倍，不能无条件替代悲观锁。","evidence":[2]}"#
                return #"{"chapter":\#(ch),"title":"并发锁边界","paragraphs":[\#(rows),\#(rows),\#(rows)]}"#
            case .summary:
                return #"{"titles":["读负载收益显著","写争用存在退化"],"summary":[{"kind":"观点","text":"乐观锁收益依赖读写比例，热点写场景存在 P99 退化。","claims":["C1.1","C2.1"]}],"insights":[{"title":"需区分负载类型","kind":"观点","text":"仅在低冲突读多场景适合推广乐观锁。","claims":["C1.1","C2.1"]}]}"#
            case .challenge:
                return #"[{"evidence":2,"basis":"E2.1","issue":"热点写负载尾延迟恶化"}]"#
            case .review, .recheck:
                reviewPasses += 1
                let ids = ["C1.1","C1.2","C1.3","C2.1","C2.2","C2.3"].filter { req.context.contains($0) }
                return "[" + ids.map { id in
                    if id.hasPrefix("C1") {
                        return #"{"id":"\#(id)","status":"pass","reason":"直接支持","basis":["原文"],"support":[[1]]}"#
                    }
                    return #"{"id":"\#(id)","status":"pass","reason":"已纳入反例","support":[[2]]}"#
                }.joined(separator: ",") + "]"
            case .adjudicate:
                return #"[{"number":1,"claim":"C2.1","outcome":"addressed","reason":"已保留写争用恶化条件"}]"#
            case .crossCheck:
                return #"{"status":"pass","reason":"一致","chapters":[],"targets":[]}"#
            default:
                throw ResearchFailure("意外阶段 \(req.stage.rawValue)")
            }
        })
        #expect(p.isHomogeneousTeam)
        #expect(reviewPasses == 1)
        #expect(report.versions?.current?.status == .published)
        #expect(report.markdown.contains("3 倍"))
    }

    // 4. 固态电池寿命无实测缺口：缺证不可自动收窄为观点通过
    @Test func solidStateBatteryMissingEvidenceIsNotAutoNarrowed() throws {
        let corpus = try ResearchCorpus([
            .init(title: "加速老化模拟", paragraphs: ["阿伦尼乌斯模型外推固态电池循环寿命可达 3000 次，尚无三年真实装车实测。"])
        ])
        let p = P(question: "固态电池真实装车寿命", corpus: corpus, limit: 8, tracking: true, policy: .convergent)
        p.traceStart(corpus.batches.flatMap { $0 })
        let sources = P.Sources(originals: p.tracePassages, bank: [1])
        let claim = P.Unit(id: "C1.1", section: 1, kind: "事实", text: "固态电池装车寿命已达 3000 次。", evidence: [1], dependencies: [], revision: 1)
        let row = P.CheckRow(id: "C1.1", status: "pass", reason: "仅模拟外推，缺实测", support: [[1]], basis: ["缺证"])
        #expect(P.convergentProof(row: row, item: claim, sources: sources) == nil)
    }

    // 5. 跨中英文分布式追踪 P99 归因：方向识别领域无关
    @Test func distributedTracingDirectionIsDomainAgnostic() {
        let zh = ResearchDirection("面向微服务的分布式追踪")
        #expect(zh.subject == "分布式追踪")
        #expect(zh.beneficiary == "微服务")
        let en = ResearchDirection("Distributed Tracing for P99 Tail Latency")
        #expect(en.subject == "Distributed Tracing")
        #expect(en.beneficiary == "P99 Tail Latency")
        #expect(!zh.brief.contains("METR") && !en.brief.contains("METR"))
    }
}
