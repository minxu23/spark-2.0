import Foundation
import Testing
@testable import SparkMac

struct BrainPersistentIndexTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spark-brain-idx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    private func article(_ id: String, _ title: String, _ body: String, url: String? = nil) -> Article {
        var item = Article(id: id, kind: "剪藏", source: "测试", title: title, summary: body, sections: [body])
        item.documents = [.init(path: "notes/\(id).md", markdown: body)]
        item.meta.episodeURL = url.flatMap(URL.init(string:))
        return item
    }

    @Test func fts5ChineseBigramAndConceptVectorHybridRecall() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = BrainPersistentIndex(folder: dir)
        let docs = [
            article("a1", "算力预算规划", "本季度算力预算下降，训练任务需排队执行。"),
            article("a2", "Durable Execution Overview", "Using checkpointing and persistent task scheduling for reliable long horizon agent runs."),
            article("a3", "日常随笔", "今天去公园散步，天气晴朗。")
        ]
        let report = try await index.sync(articles: docs)
        #expect(report.added == 3 && report.totalDocuments == 3 && report.purged == 0)

        // Two-character Chinese word "预算" (previously missed by default SQLite FTS5 unicode61!)
        let zhHits = try await index.hybridSearch("预算", limit: 5)
        #expect(zhHits.first?.docID == "a1")
        #expect(zhHits.first?.lanes.contains("fts5") == true)

        // Cross-lingual concept match without shared literal words: Chinese query -> English doc
        let crossHits = try await index.hybridSearch("持久化执行 检查点", limit: 5)
        #expect(crossHits.first?.docID == "a2")

        // Second sync reuses unchanged documents with zero writes
        let reused = try await index.sync(articles: docs)
        #expect(reused.reused == 3 && reused.added == 0 && reused.updated == 0)
    }

    @Test func tenSyndicatedRepostsCollapseIntoSinglePrimarySlot() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = BrainPersistentIndex(folder: dir)
        let original = article(
            "orig", "Anthropic Infrastructure Noise Paper",
            "原始研究 10.1000/infra2026 测得基础设施错误率从 5.8% 降到 2.1%。",
            url: "https://doi.org/10.1000/infra2026"
        )
        let reposts = (1...10).map { i in
            article(
                "repost-\(i)", "媒体转载第\(i)篇",
                "据论文 https://doi.org/10.1000/infra2026 报道，基础设施错误率从 5.8% 降到 2.1%。"
            )
        }
        _ = try await index.sync(articles: [original] + reposts)
        let hits = try await index.hybridSearch("基础设施错误率 5.8%", limit: 10)
        #expect(hits.count == 1)
        #expect(hits[0].relatedDocIDs.count == 10)
    }

    @Test func revokedOrFoldedDocumentsAreImmediatelyPurgedFromPersistentStore() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = BrainPersistentIndex(folder: dir)
        let doc = article("secret", "机密性能测试", "内部数据库延迟降低 42%。")
        _ = try await index.sync(articles: [doc])
        #expect(try await index.documentIDs() == ["secret"])
        #expect((try await index.hybridSearch("内部数据库延迟")).count == 1)

        // Fold the document -> must disappear from documents, passages, FTS5, and vectors immediately!
        let report = try await index.sync(articles: [doc], hidden: ["secret"])
        #expect(report.purged == 1 && report.totalDocuments == 0 && report.totalPassages == 0)
        #expect(try await index.documentIDs().isEmpty)
        #expect((try await index.hybridSearch("内部数据库延迟")).isEmpty)
    }

    @Test func windowRefreshRetainsOtherDocsButHonorsDenialsAndUpdatesMetadata() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = BrainPersistentIndex(folder: dir)
        let a = article("a", "旧标题", "checkpointing for durable execution and scheduling.")
        let b = article("b", "全库保留", "窗口之外的计算资源。")
        _ = try await index.sync(articles: [b,a])
        let new = article("a", "新标题", a.sections[0], url: "https://doi.org/10.1023/841")
        let delta = try await index.sync(articles: [new], mode: .delta)
        #expect(delta.totalDocuments == 2 && delta.updated == 1 && delta.purged == 0)
        let literal = try await index.hybridSearch("持久化执行", recall: .literal)
        let expanded = try await index.hybridSearch("持久化执行", recall: .expanded)
        #expect(literal.isEmpty)
        #expect(expanded.first?.title == "新标题" && expanded.first?.provenance.doi == "doi:10.1023/841")
        let vector = try await index.hybridSearch("durable execution", recall: .vector)
        #expect(vector.first?.docID == "a" && vector.first?.lanes == ["vector"])
        var restricted = new
        restricted.documents[0].markdown = "---\n材料完整性: 仅摘要\n---\n正文"
        var inspection = ResearchInspection()
        inspection.observe(restricted)
        restricted.documents[0].markdown = ""
        let snapshot = try await ResearchIndex.build([restricted], inspection: inspection)
        #expect(snapshot.persistentCandidates.isEmpty)
        _ = try await index.sync(articles: [], hidden: ["a"], mode: .delta)
        #expect(try await index.documentIDs() == ["b"])
        _ = try await index.sync(articles: [])
        #expect(try await index.documentIDs().isEmpty)
    }

    @Test func independentBilingualControlsAndReorderedRefresh() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = BrainPersistentIndex(folder: dir)
        let pairs = [("持久化执行","durable execution"),("技能评估","skill evaluations"),
                     ("灾难性遗忘","catastrophic forgetting"),("定理证明","theorem proving"),
                     ("隐性知识","tacit knowledge"),("内存带宽","memory bandwidth"),
                     ("数据中心","data center"),("自动验证","automated verification")]
        let docs = pairs.enumerated().map { article("sample-\($0.offset)", $0.element.1, "Evidence for \($0.element.1).") }
        var scores = [Int](repeating: 0, count: 4)
        for input in [docs,Array(docs.reversed())] {
            _ = try await index.sync(articles: input)
            for (n,pair) in pairs.enumerated() {
                for (i,lane) in [BrainPersistentIndex.Recall.literal,.expanded,.vector,.hybrid].enumerated() {
                    let hits = try await index.hybridSearch(pair.0, limit: 3, recall: lane)
                    if hits.first?.docID == docs[n].id { scores[i] += 1 }
                    if lane == .hybrid || lane == .expanded { #expect(hits.first?.docID == docs[n].id) }
                }
            }
        }
        print("BRAIN_BILINGUAL n=16 order=literal,expanded,vector,hybrid rank1=\(scores)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INDEX_BENCH"] == "1"))
    func sixThousandDocumentHybridSearchBenchmark() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = BrainPersistentIndex(folder: dir)
        let domains: [(zh: String, en: String, metric: String)] = [
            ("算力预算", "compute budget scheduling", "吞吐提升"),
            ("持久化执行", "durable execution checkpointing", "恢复耗时"),
            ("冷链压缩机", "cold chain compressor efficiency", "损耗率"),
            ("临床试验", "clinical trial primary endpoint", "终点下降"),
            ("乐观锁争用", "optimistic locking tail latency", "P99 延迟"),
            ("固态电池", "solid state battery cycle life", "循环次数"),
            ("分布式追踪", "distributed tracing OpenTelemetry", "定位耗时"),
            ("向量检索", "hybrid vector search recall", "召回率"),
            ("编译缓存", "incremental build cache reuse", "编译时间"),
            ("语音转录", "streaming speech transcription", "字错率"),
            ("模型量化", "model quantization throughput", "显存占用"),
            ("网络拥塞", "congestion control packet loss", "丢包率")
        ]
        var docs = [Article]()
        docs.reserveCapacity(6000)
        for i in 0..<6000 {
            let d = domains[i % domains.count]
            let doi = (i % 10 == 0) ? " https://doi.org/10.1000/bench-\(i)" : ""
            let body = "第 \(i) 篇资料探讨\(d.zh)与 \(d.en)，观测到\(d.metric) \(10 + (i % 45))%，样本规模 \(200 + i)。\(doi)"
            docs.append(article("b-\(i)", "\(d.zh) 报告 \(i)", body, url: (i % 10 == 0) ? "https://doi.org/10.1000/bench-\(i)" : nil))
        }

        let clock = ContinuousClock()
        let t0 = clock.now
        let cold = try await index.sync(articles: docs)
        let coldMs = Double((clock.now - t0).components.seconds) * 1000.0 + Double((clock.now - t0).components.attoseconds) / 1e15
        #expect(cold.added == 6000 && cold.totalDocuments == 6000)

        let t1 = clock.now
        let warm = try await index.sync(articles: docs)
        let warmMs = Double((clock.now - t1).components.seconds) * 1000.0 + Double((clock.now - t1).components.attoseconds) / 1e15
        #expect(warm.reused == 6000 && warm.added == 0 && warm.updated == 0)

        let queries = [
            "算力预算", "持久化执行 检查点", "冷链压缩机 损耗率", "临床试验 endpoint",
            "乐观锁 P99 延迟", "固态电池 cycle life", "distributed tracing", "向量检索 召回率",
            "编译缓存 reuse", "语音转录 字错率", "模型量化 显存占用", "网络拥塞 丢包率",
            "10.1000/bench-120", "durable execution", "tail latency 30%", "OpenTelemetry",
            "cold chain", "solid state", "incremental build", "speech transcription"
        ]
        var latenciesMs = [Double]()
        for q in queries {
            let start = clock.now
            let hits = try await index.hybridSearch(q, limit: 24)
            let elapsed = Double((clock.now - start).components.seconds) * 1000.0 + Double((clock.now - start).components.attoseconds) / 1e15
            latenciesMs.append(elapsed)
            #expect(!hits.isEmpty)
        }
        latenciesMs.sort()
        let avgMs = latenciesMs.reduce(0, +) / Double(latenciesMs.count)
        let p50Ms = latenciesMs[latenciesMs.count / 2]
        let p95Ms = latenciesMs[min(latenciesMs.count - 1, Int(Double(latenciesMs.count) * 0.95))]

        let t2 = clock.now
        let purged = try await index.sync(articles: docs, hidden: ["b-42"])
        let purgeMs = Double((clock.now - t2).components.seconds) * 1000.0 + Double((clock.now - t2).components.attoseconds) / 1e15
        #expect(purged.purged == 1 && purged.totalDocuments == 5999)

        print(String(format: "INDEX_BENCH docs=6000 passages=%d cold_sync_ms=%.1f warm_sync_ms=%.1f purge_1_ms=%.1f query_avg_ms=%.2f query_p50_ms=%.2f query_p95_ms=%.2f",
                     cold.totalPassages, coldMs, warmMs, purgeMs, avgMs, p50Ms, p95Ms))
        #expect(avgMs < 150.0)
    }
}
