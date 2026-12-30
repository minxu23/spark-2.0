import Foundation
import Testing

@testable import SparkMac

struct ResearchRetrievalTests {
  func article(_ id: String, _ title: String, _ text: String) -> Article {
    Article(id: id, kind: "论文", source: "fixture", title: title, summary: "", sections: [text])
  }

  @Test func resolvesAcronymsWithoutWhitespaceAndDoesNotMatchSubstrings() async throws {
    let examples = [
      article("one", "Specification", "RAG (Retrieval-Augmented Generation) with search"),
      article("two", "Trial", "Retrieval augmented generation (RAG) validation"),
      article("three", "Controls", "Retrieval augmented generation needs evaluation"),
      article("four", "Drag", "dragging a table"),
    ]
    let index = try await ResearchIndex.build(examples)
    let names = await index.names("面向RAG的评估")
    #expect(names["rag"] == "retrieval augmented generation")
    let hits = try await index.search("面向RAG的评估", rerank: 0)
    #expect(Set(hits.map(\.article.id)) == ["one", "two", "three"])
  }

  @Test func exactWindowsAndDeletedOrEditedNotes() async throws {
    var doc = article("a", "日记", String(repeating: "🍋测。", count: 510) + "归档凭证")
    doc.sections.append("小结")
    let old = try await ResearchIndex.build([doc, article("b", "实例", "测试记录")])
    let windows = try ResearchIndex.passages(doc)
    #expect(windows.count > 3)
    for p in windows {
      #expect(doc.sections[p.section - 1].dropFirst(p.offset).hasPrefix(p.text))
    }
    let found = try await old.search("归档凭证", rerank: 0)
    #expect(found.first?.passage.text.contains("归档凭证") == true)
    let same = try await ResearchIndex.build([doc, article("b", "实例", "测试记录")], previous: old)
    #expect(same.stats.reused == 2)
    doc.sections = ["新入库"]
    let refreshed = try await ResearchIndex.build([doc], previous: same)
    #expect(try await refreshed.search("归档凭证", rerank: 0).isEmpty)
    #expect(try await refreshed.search("测试记录", rerank: 0).isEmpty)
    #expect(try await refreshed.search("新入库", rerank: 0).count == 1)
  }

  @Test func deduplicatesWorkAndFiltersHiddenNotes() async throws {
    let root = try WorkflowTests().root()
    defer { try? FileManager.default.removeItem(at: root) }
    for (path, text) in [("a", "首发"), ("b", "转录版"), ("c", "另一篇")] {
      let md =
        "---\ntitle: \(text)\nurl: https://example.org/\(path == "c" ? "else" : "work")\n---\n风电工程日志"
      try md.write(to: root.appendingPathComponent(path + ".md"), atomically: true, encoding: .utf8)
    }
    let items = try await ResearchIndex.vault(LibraryLocation(root), excluding: ["local:c.md"])
    let index = try await ResearchIndex.build(items)
    #expect(index.stats.documents == 2)
    #expect(try await index.search("风电工程", rerank: 0).count == 1)
  }

  @Test func laterCheckCanReplaceSeedAndPreserveOriginalPassage() async throws {
    let index = try await ResearchIndex.build([
      article("a", "海上风电", "本月海上风电已完工"),
      article("b", "复核材料", "调试及交接记录"),
      article("c", "反例", "延期整改清单"),
    ])
    let r = try await ResearchRetrieval.select("海上风电", index: index) { prompt, context in
      if prompt.contains("辨别缩写") {
        return #"[{"question":"有交接记录吗","terms":["交接记录"]}]"#
      }
      if prompt.contains("专找") {
        #expect(context.contains("调试及交接记录"))
        return #"[{"question":"是否存在延期","terms":["整改清单"]}]"#
      }
      #expect(context.contains("延期整改清单"))
      return #"[{"id":3,"type":"反证","reason":"出现整改记录"}]"#
    }
    #expect(r.initial.count == 1)
    #expect(r.selected.map(\.article.id) == ["c"])
    #expect(r.selected.first?.passage.text == "延期整改清单")
    #expect(r.suggestions.count == 3)
    #expect(r.decisions.first?.type == "反证")
  }

  @Test func rejectsFabricatedIDs() async throws {
    let index = try await ResearchIndex.build([article("a", "gauge", "water level")])
    do {
      _ = try await ResearchRetrieval.select("water", index: index) { prompt, _ in
        if prompt.contains("辨别缩写") { return #"[{"question":"level","terms":["level"]}]"# }
        if prompt.contains("专找") { return "[]" }
        return #"[{"id":37,"type":"实测","reason":"unseen"}]"#
      }
      Issue.record("越界编号未被拒绝")
    } catch is LibraryWriter.Failure {}
  }
}

extension ResearchRetrievalTests {
  @Test func linkSlugDoesNotDisplaceEvidenceWithBothTerms() async throws {
    var doc = article(
      "a", "Scale and Thermals",
      String(repeating: "unrelated background ", count: 20)
        + "[paper](https://example.org/scale-and-thermals)")
    doc.sections += [
      "## Overview",
      "We forecast demand. The scale was set by testing the thermals during the experiment and measuring changes.",
    ]
    let index = try await ResearchIndex.build([doc])
    let hit = try #require(try await index.search("Scale Thermals", rerank: 0).first)
    #expect(hit.passage.section > 1)
    #expect(hit.passage.text.contains("experiment"))
    #expect(ResearchIndex.prose("![cover](img/photo.jpg)").isEmpty)
  }
}
