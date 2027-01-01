import Foundation
import SparkCore
import Testing
@testable import SparkMac

/// Opt-in live verification against a local Ollama server (`qwen3.8:27b-mlx`).
/// Never runs in default CI/test passes.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SPARK_LIVE_OLLAMA"] == "1"))
struct BrainLiveOllamaTests {
    private actor CallCounter {
        var count = 0
        func next() -> Int {
            count += 1
            return count
        }
    }

    private func elapsedSeconds(_ start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    @MainActor @Test func atomicAndLightweightLiveTrial() async throws {
        let model = ProcessInfo.processInfo.environment["SPARK_LIVE_MODEL"] ?? "qwen3.8:27b-mlx"
        let corpus = try ResearchCorpus([
            .init(
                title: "分布式数据库乐观锁基准测试",
                paragraphs: [
                    "在低争用读写比例 9:1 的稳态测试中，乐观锁将吞吐量提升 22%，平均延迟维持在 12 ms。",
                    "然而在高争用热键写负载下，乐观锁重试风暴使 P99 尾延迟恶化 3.1 倍，达到 148 ms。"
                ]
            ),
            .init(
                title: "悲观行锁对照实验",
                paragraphs: [
                    "相同热键写负载下，悲观行锁 P99 尾延迟为 46 ms，吞吐量比乐观锁高 19%。",
                    "当跨分片事务占比超过 15% 时，悲观锁出现死锁回滚率上升至 4.2%。"
                ]
            ),
            .init(
                title: "生产集群季度复盘",
                paragraphs: [
                    "线上促销峰值期间 hot key 争用集中于库存表，纯乐观锁重试导致 6.8% 请求超时。"
                ]
            ),
            .init(
                title: "混合锁策略评估",
                paragraphs: [
                    "对热键表启用悲观锁、对普通表保留乐观锁后，P99 尾延迟下降 58%，但目前缺少跨月长期稳定性数据。"
                ]
            )
        ])
        let question = "高争用写负载下乐观锁与悲观锁如何影响 P99 尾延迟"

        // 1. Lightweight 2-3 call topic bootstrapping
        let lightCounter = CallCounter()
        let lightStart = ContinuousClock.now
        let lightReport = try await ResearchPipeline.buildTopicCards(
            question: question,
            corpus: corpus,
            maxCards: 6,
            ask: { req in
                _ = await lightCounter.next()
                return try await LocalTasks.ask(req.prompt, context: req.context, model: model, long: req.output > 2048, reportOutput: req.output, jsonSchema: req.jsonSchema)
            }
        )
        let lightCalls = await lightCounter.count
        let lightSecs = elapsedSeconds(lightStart)
        print(String(format: "LIVE_LIGHTWEIGHT model=%@ calls=%d elapsed_s=%.2f claims=%d status=%@",
                     model, lightCalls, lightSecs, lightReport.claims.count,
                     lightReport.versions?.current?.status.rawValue ?? "none"))
        #expect(lightCalls <= 3)
        #expect(!lightReport.claims.isEmpty)

        // 2. Full .atomic pipeline with JSON Schema constrained decoding and inline ConfidenceGrade
        let team = ResearchPipeline.Team(research: model, author: model, critic: model, editor: model)
        let engine = ResearchPipeline(question: question, corpus: corpus, limit: 24, chapterLimit: 2, tracking: true, policy: .atomic)
        let atomicStart = ContinuousClock.now
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spark-live-atomic-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = try await engine.runTeam(
            team,
            directory: dir,
            identity: "live-ollama-atomic",
            sourceIDs: ["db-1", "db-2", "db-3", "db-4"],
            send: { _, req in
                try await LocalTasks.ask(req.prompt, context: req.context, model: model, long: req.output > 2048, reportOutput: req.output, jsonSchema: req.jsonSchema)
            }
        )
        let atomicSecs = elapsedSeconds(atomicStart)
        let items = report.versions?.current?.sections.flatMap(\.items) ?? []
        let verifiedCount = items.filter { $0.confidence == .verified }.count
        let conditionalCount = items.filter { $0.confidence == .conditional }.count
        let contestedCount = items.filter { $0.confidence == .contested }.count
        let status = report.versions?.current?.status
        print(String(format: "LIVE_ATOMIC model=%@ calls=%d elapsed_s=%.2f status=%@ claims=%d verified=%d conditional=%d contested=%d",
                     model, engine.calls, atomicSecs, status?.rawValue ?? "none",
                     report.claims.count, verifiedCount, conditionalCount, contestedCount))
        #expect(status == .published)
        #expect(!report.claims.isEmpty)
    }
}
