import Foundation
import Testing
@testable import SparkMac

struct BrainSearchMicroBenchTests {
    private func article(_ id: String, _ title: String, _ sections: [String], url: String? = nil) -> Article {
        var item = Article(id: id, kind: "剪藏", source: "基准", title: title, summary: sections.first ?? "", sections: sections)
        item.meta.episodeURL = url.flatMap(URL.init(string:))
        return item
    }

    @Test func expandedWindowsIncludesAdjacentQuantitativeSegment() throws {
        let p1 = String(repeating: "在研发迭代过程中我们记录了每一阶段的工程投入与实验安排。", count: 20)
        let p2 = "实际第二轮周期两周内有 12 天用于数据制作、标注审核与返工，只有 2 天在跑实验。"
        let item = article("doc1", "迭代耗时记录", [p1, p2])
        let passages = try ResearchIndex.passages(item)
        #expect(passages.count >= 2)
        let hit = ResearchIndex.Hit(article: item, passage: passages[0], score: 10, similarity: nil, matched: ["研发"], work: "w1")
        let expanded = try ResearchRetrieval.expandedWindows(hit, selected: [passages[0]])
        #expect(expanded.count == 2)
        #expect(expanded[1].text.contains("12 天"))
    }

    @Test func fiveDomainSearchRoutingIsDeterministicAcrossRuns() async throws {
        let docs = [
            article("pharma-1", "医药冷链压缩机能效", ["新型变频压缩机在稳态实验室环境能效提升 18%，中转装卸断链损耗率仍为 6.5%。"]),
            article("trial-1", "NCT-901 临床试验原稿", ["原始双盲试验纳入 400 名受试者，主要终点下降 14%。"], url: "https://doi.org/10.1000/nct901"),
            article("db-1", "数据库乐观锁与 P99 尾延迟", ["高争用写负载下乐观锁重试导致 P99 tail latency 恶化 3 倍。"]),
            article("bat-1", "固态电池阿伦尼乌斯模型外推", ["模型预测固态电池循环寿命 3000 次，尚无三年真实装车测试。"]),
            article("trace-1", "Distributed Tracing P99 Attribution", ["OpenTelemetry distributed tracing helps pinpoint P99 tail latency spans across microservices."])
        ]
        let idx1 = try await ResearchIndex.build(docs)
        let idx2 = try await ResearchIndex.build(docs)
        let queries = [
            ("冷链压缩机能效与断链损耗", "pharma-1"),
            ("临床试验 NCT-901 主要终点", "trial-1"),
            ("乐观锁 P99 尾延迟", "db-1"),
            ("固态电池 3000 次 寿命", "bat-1"),
            ("distributed tracing P99 tail latency", "trace-1")
        ]
        for (q, expected) in queries {
            let r1 = try await idx1.search(q, limit: 5, rerank: 0).map(\.article.id)
            let r2 = try await idx2.search(q, limit: 5, rerank: 0).map(\.article.id)
            #expect(r1 == r2)
            #expect(r1.first == expected)
        }
    }
}
