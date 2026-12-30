import Foundation
import Testing

@testable import SparkMac

struct ResearchIndexQualityTests {
  private func note(_ path: String, _ title: String, _ text: String) -> Article {
    var doc = Article(id: "local:" + path, kind: "论文", source: "fixture",
                      title: title, summary: "", sections: [text])
    doc.documents = [.init(path: path, markdown: "")]
    return doc
  }

  @Test func navigationRoutesToVisibleSourcesOnlyAndExpires() async throws {
    let article = note("研究/实验.md", "原始记录", "在三种环境测量了吞吐量。")
    let guide = note("index.md", "Index", """
      ## 导航
      [[研究/实验|吞吐量与扩展性]] [[保险箱/隐私|某个密码]] [[实验|含糊别名]] [[目录/缺失|幽灵条目]]
      """)
    let channel = note("节目/README.md", "节目", "共 12 期逐字稿\n| 日期 | 单集 |")
    let other = note("项目/README.md", "研究说明", "压测日志和复现实验。")
    let old = try await ResearchIndex.build([article, guide, channel, other])
    #expect(old.guideCount == 2)
    #expect(old.stats.documents == 2)
    #expect(old.hints == [article.id: ResearchIndex.tokens("吞吐量与扩展性")])
    #expect(try await old.search("扩展性", rerank: 0).isEmpty)
    #expect(try await old.search("吞吐量", rerank: 0).first?.passage.text == article.sections[0])
    #expect(try await old.search("压测日志", rerank: 0).first?.article.id == other.id)
    #expect(await TopicSearch.recommend("扩展性", items: [guide]).isEmpty)
    let updated = try await ResearchIndex.build([article, other], previous: old)
    #expect(updated.stats.reused == 2)
    #expect(updated.hints.isEmpty)
    let revoked = try await ResearchIndex.build([guide, other], previous: old)
    #expect(revoked.hints.isEmpty)
    #expect(try await revoked.search("吞吐量", rerank: 0).isEmpty)
  }

  @Test func ambiguousLinksAndNamesAloneAreNotEvidence() async throws {
    let a = note("A/单篇.md", "摘要", "对照试验")
    let b = note("A/单篇.markdown", "原文", "观测记录")
    let c = note("B/index.md", "论文", "文中有文献 [[A/单篇|文献]] 的原始测量结果。")
    let guide = note("index.md", "Index", "[[A/单篇|数据中心]] [[A/单篇|供电]] [[A/单篇|冷却]]")
    let idx = try await ResearchIndex.build([a, b, c, guide])
    #expect(idx.hints.isEmpty)
    #expect(idx.stats.documents == 3)
    #expect(try await idx.search("原始测量", rerank: 0).first?.article.id == c.id)
  }

  @Test func originalPhraseBeatsScatteredWordsAndURL() async throws {
    let phrase = "a decline in sustained throughput under contention"
    let a = note("A.md", "Measurements", "We observed " + phrase + ".")
    let b = note("B.md", phrase, "A sustained decline in throughput. An unrelated test under contention.")
    let c = note("C.md", "See link", "[note](https://example.com/a decline in sustained throughput under contention)")
    let idx = try await ResearchIndex.build([a, b, c])
    let hits = try await idx.search(phrase, rerank: 0)
    #expect(hits.first?.article.id == a.id)
    #expect(hits.first?.passage.text.contains(phrase) == true)
    #expect(!hits.contains { $0.article.id == c.id })
  }

  @Test func expansionCannotVoteForItselfOrDisplaceSubject() async throws {
    let docs = [
      note("A.md", "First study", "AI is changing and it works. RAG (retrieval augmented generation) needs indexing."),
      note("B.md", "Second study", "AI is useful and it matters. RAG retrieval augmented generation needs storage."),
      note("C.md", "Storage", "Storage management and hardware procurement."),
    ]
    let idx = try await ResearchIndex.build(docs)
    #expect(await idx.names("AI")["ai"] == nil)
    #expect(await idx.names("RAG storage")["rag"] == "retrieval augmented generation")
    let hits = try await idx.search("RAG storage", rerank: 0)
    #expect(hits.first?.article.id == docs[1].id)
    #expect(hits.contains { $0.article.id == docs[2].id })
  }

  @Test func twoLetterExpansionRequiresIndependentDefinitions() async throws {
    let idx = try await ResearchIndex.build([
      note("a.md", "Trial one", "AI (Artificial Intelligence) for design"),
      note("b.md", "Trial two", "Applying artificial intelligence（AI）to fabrication"),
      note("c.md", "Trial three", "Assessing artificial intelligence in practice"),
    ])
    #expect(await idx.names("AI")["ai"] == "artificial intelligence")
    #expect(try await idx.search("AI", rerank: 0).contains { $0.article.id == "local:c.md" })
  }

  @Test func readingFailuresAreSeparateFromAccessAndNavigation() async throws {
    let root = try WorkflowTests().root()
    defer { try? FileManager.default.removeItem(at: root) }
    for (path, body) in [
      ("index.md", "# Index\n\n[[notes/source|证据]] [[notes/a]] [[notes/b]]"),
      ("notes/source.md", "原文材料"), ("private.md", "不应出现"),
      ("报告/earlier.md", "已写报告"), ("malformed.md", "x\0y"),
      ("保险箱/ignored.md", "忽略这份笔记"),
    ] {
      let url = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                              withIntermediateDirectories: true)
      try body.write(to: url, atomically: true, encoding: .utf8)
    }
    let scope = try LibraryLocation(root)
    let snapshot = try await ResearchIndex.vaultSnapshot(scope, excluding: ["local:private.md"])
    let index = try await ResearchIndex.build(snapshot.items)
    #expect(snapshot.coverage.scanned == 5)
    #expect(snapshot.coverage.unreadable == 1)
    #expect(index.stats.documents == 1)
    #expect(index.guideCount == 1)
    #expect(index.hints.count == 1)
    #expect(try await index.search("证据", rerank: 0).isEmpty)
  }

  @Test func onlyKnownPapersCanBePartiallyReadAndRangesNeverBridgeHoles() async throws {
    let root = try WorkflowTests().root()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("Spark/论文")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let md = """
      ---
      title: Test paper
      pdf: "attachments/test.pdf"
      ---
      ## 摘要

      一篇测试论文

      ## 正文

      \(String(repeating: "无异常的实验记录。", count: 230))

      前一段的对照组

      可疑公式 \0 不能使用 \u{1}

      后一段的测量值
      """
    for (name, contents) in [
      ("paper", md), ("noLink", md.replacingOccurrences(of: "pdf:", with: "other:")),
      ("metadata", md.replacingOccurrences(of: "Test paper", with: "Bad\0")),
      ("binary", md + String(repeating: "\0", count: 512)),
    ] {
      try contents.write(to: folder.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
    }
    let location = try LibraryLocation(root)
    let id = "local:Spark/论文/paper.md"
    let snapshot = try await ResearchIndex.vaultSnapshot(location, excluding: [])
    #expect(snapshot.coverage.partial == 1)
    #expect(snapshot.coverage.unreadable == 3)
    #expect(snapshot.items.map(\.id) == [id])
    let doc = try #require(snapshot.items.first)
    #expect(doc.sections.suffix(3) == ["前一段的对照组", "", "后一段的测量值"])
    let hits = try await ResearchIndex.build([doc]).search("测量值", rerank: 0)
    #expect(hits.first?.passage.section == doc.sections.count)
    #expect(hits.first?.passage.text == "后一段的测量值")
    #expect(LocalLibrary.researchNote(id, at: location)?.sections == doc.sections)
    #expect(try await ResearchIndex.vault(location, excluding: [id]).isEmpty)
    #expect(try String(contentsOf: folder.appendingPathComponent("paper.md"), encoding: .utf8) == md)
    let normal = try await LocalLibrary.scan(location)
    await #expect(throws: LibraryIssue.self) { try await LocalLibrary.load(normal) }
  }
}
