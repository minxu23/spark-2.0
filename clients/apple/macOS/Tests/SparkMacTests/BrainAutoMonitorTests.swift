import Foundation
import Testing
@testable import SparkCore
@testable import SparkMac

struct BrainAutoMonitorTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spark-brain-mon-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    private func article(_ id: String, _ title: String, _ body: String, url: String? = nil) -> Article {
        var item = Article(id: id, kind: "剪藏", source: "测试", title: title, summary: body, sections: [body])
        item.documents = [.init(path: "notes/\(id).md", markdown: body)]
        item.meta.episodeURL = url.flatMap(URL.init(string:))
        return item
    }

    @Test func sixDayContinuousScenarioRepostSilencedCorrectionSurfacedAndRevocationPurged() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = BrainPersistentIndex(folder: dir)

        let baseDoc = article(
            "d1", "并行实验基准",
            "在并行度 8 下，端到端周期缩短 20%，来源 doi:10.1000/exp2026。",
            url: "https://doi.org/10.1000/exp2026"
        )
        let mat = ReviewScope.Material(baseDoc, localLibrary: true)
        let corpus = try ResearchCorpus([.init(title: baseDoc.title, paragraphs: mat.paragraphs)])
        let claim = ResearchArchive.Claim(id: "C1.1", chapter: "并行度收益", paragraph: "【观点】增加并行度可能缩短完整实验周期 20%。 [E1]", pending: false)
        let evidence = try ResearchEvidence(corpus: corpus, sources: [mat.evidenceSource], claims: [claim])
        let archive = ResearchArchive(
            question: "增加并行度能否缩短完整实验周期",
            markdown: claim.text,
            claims: [claim],
            baseline: [ResearchArchive.fingerprint(mat.id, mat.paragraphs)],
            inputs: .init(ids: [baseDoc.id], references: [], chapters: 2, separate: false, parent: nil, tracking: true),
            evidence: evidence
        )

        // Day 1: Syndicated repost with the same DOI and same 20% figure -> silently merged!
        let repost = article(
            "d2", "科技媒体转载并行实验",
            "据 https://doi.org/10.1000/exp2026 报道，并行度 8 下端到端周期缩短 20%。"
        )
        let day1 = try await BrainAutoMonitor.run(
            scopeSpace: "personal", articles: [baseDoc, repost], hidden: [], baselines: [archive], index: index
        )
        #expect(day1.proposals.isEmpty)
        #expect(day1.silencedReposts == 1)

        // Day 2: Refresh with no changes -> 100% cache hit in checked_events!
        let day2 = try await BrainAutoMonitor.run(
            scopeSpace: "personal", articles: [baseDoc, repost], hidden: [], baselines: [archive], index: index
        )
        #expect(day2.proposals.isEmpty)
        #expect(day2.scannedNew == 0 && day2.skippedCached == 2)

        // Day 3: Same-origin erratum changing 20% -> 5% -> surfaces immediately as changedCitation proposal!
        let erratum = article(
            "d3", "并行实验更正说明",
            "更新 https://doi.org/10.1000/exp2026：计入返工后，端到端周期仅缩短 5%。"
        )
        let day3 = try await BrainAutoMonitor.run(
            scopeSpace: "personal", articles: [baseDoc, repost, erratum], hidden: [], baselines: [archive], index: index
        )
        #expect(day3.proposals.count == 1)
        #expect(day3.proposals[0].sourceID == "d3")
        #expect(day3.proposals[0].changedCitation == true)

        // The old source is outside the recent window. A reversal without numbers
        // must not disappear just because it cites the same paper.
        let negative = article("d4", "反例", "据 https://doi.org/10.1000/exp2026 报道，端到端周期并未缩短。")
        let challenge = try await BrainAutoMonitor.run(scopeSpace:"personal", articles:[negative],
            hidden:[], baselines:[archive], index:index, originals:[baseDoc])
        #expect(challenge.silencedReposts == 0 && challenge.proposals.first?.direct == ["C1.1"])
        #expect(!challenge.incomplete)
        let pending = try await index.pendingDocuments(scopeSpace:"personal",archiveIDs:[archive.id])
        #expect(pending.contains("d4"))
        #expect(try await index.pendingDocuments(scopeSpace:"other",archiveIDs:[archive.id]).isEmpty)
        var denied = baseDoc
        denied.documents[0].markdown = "---\n资料体检: 暂缓引用\n---\n原文"
        let revoked = try await BrainAutoMonitor.run(scopeSpace:"personal", articles:[negative],
            hidden:[], baselines:[archive], index:index, originals:[denied])
        #expect(try await !index.documentIDs().contains("d1"))
        #expect(revoked.incomplete && revoked.scannedNew == 1)
        #expect(revoked.proposals.allSatisfy { !$0.changedCitation })
        let missing = try await BrainAutoMonitor.run(scopeSpace:"personal", articles:[negative],
            hidden:["d1"], baselines:[archive], index:index, missing:["d1"])
        #expect(missing.incomplete && missing.skippedCached == 1 && missing.proposals == revoked.proposals)
        #expect(missing.proposals.allSatisfy { !$0.changedCitation })
        // Day 5: Revoke/fold d3 -> proposal immediately disappears!
        let day5 = try await BrainAutoMonitor.run(
            scopeSpace: "personal", articles: [baseDoc, repost, erratum], hidden: ["d3"], baselines: [archive], index: index
        )
        #expect(day5.proposals.isEmpty)
    }
}
