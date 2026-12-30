import Foundation
import Testing

@testable import SparkMac

struct ResearchCatalogTests {
  private func note(_ path: String, _ title: String, _ text: String, kind: String = "会议") -> Article
  {
    var a = Article(
      id: "local:" + path, kind: kind, source: "Example", title: title, summary: "",
      sections: [text])
    a.documents = [.init(path: path, markdown: text)]
    a.meta.episodeURL = URL(string: "https://example.org/session")
    return a
  }

  @Test func noisyIntroductionDoesNotOverrideTheAgenda() async throws {
    let a = note(
      "speech/021_Talk.md", "Johann Schleier Smith - Durable execution",
      "Hi everyone, I'm Johan Schlersmith. Agentic software needs durable execution.")
    let index = try await ResearchIndex.build([a])
    let r = try #require(index.catalog.records[a.id])
    #expect(r.speaker == "Johann Schleier Smith")
    #expect(r.findings.contains(.inconsistentName))
    #expect(r.state == .ready)
    #expect(r.properties["待核项"] == nil)
    #expect(r.subject == "智能体与软件工程")
    #expect(index.catalog.questions.isEmpty)
    let hit = try #require(try await index.search("durable", rerank: 0).first)
    #expect(hit.article.meta.speaker == r.speaker)
    #expect(hit.passage.text == a.sections[0])
  }

  @Test func oneQuestionForConflictingAttributionAndDecisionScopedToSession() async throws {
    let a = note("speech/021_Talk.md", "Jane White - Memory", "主讲发言记录")
    let b = note("transcripts/021_Talk.md", "Jean Black - Memory", "开场嘉宾发言")
    let c = note("speech/022_Talk.md", "Jen Green - Inference", "另一个议题的内容")
    let old = try await ResearchIndex.build([a, b, c])
    #expect(old.catalog.questions.count == 1)
    #expect(old.stats.documents == 1)
    let decision = ResearchCatalog.Confirmation(
      family: ResearchCatalog.family(a), speaker: "Jane White")
    let resolved = try await ResearchIndex.build(
      [b, c, a], previous: old, confirmations: [decision])
    #expect(resolved.stats.documents == 3)
    #expect(resolved.catalog.records[b.id]?.speaker == "Jane White")
    #expect(resolved.catalog.records[c.id]?.speaker == "Jen Green")
    #expect(resolved.catalog.questions.isEmpty)
    let denied = try await ResearchIndex.build([b], previous: resolved)
    #expect(denied.catalog.records[b.id]?.speaker == "Jean Black")
    #expect(denied.catalog.records[a.id] == nil)
  }

  @Test func articleIdentityCollisionNeedsDifferentOrigins() async throws {
    var a = note("a.md", "A", "正文 A")
    a.sparkID = UUID().uuidString
    var b = note("b.md", "B", "正文 B")
    b.sparkID = a.sparkID
    #expect(try await ResearchIndex.build([a, b]).catalog.questions.isEmpty)
    b.meta.episodeURL = URL(string: "https://example.org/other")
    let idx = try await ResearchIndex.build([a, b])
    #expect(idx.catalog.questions.first?.reason == .identityConflict)
    #expect(idx.catalog.records[a.id]?.state == .review)
  }

  @Test func damagedAndIncompleteRemainLocalWithoutAsking() async throws {
    var a = note("Podcast/_transcripts/show/ep.md", "AI", "此转录在上游采集时被截断于 24,000 字。", kind: "随手记")
    a.sections += ["interruptedword\u{fffd}", "保留段落 sampletext"]
    let idx = try await ResearchIndex.build([a])
    let r = try #require(idx.catalog.records[a.id])
    #expect(r.role == .transcript && r.medium == "播客")
    #expect(r.state == .partial && r.findings.contains(.truncated))
    #expect(idx.catalog.questions.isEmpty)
    #expect(try await idx.search("interruptedword", rerank: 0).isEmpty)
    #expect(try await idx.search("sampletext", rerank: 0).first?.passage.section == 3)
    #expect(a.sections[1].hasSuffix("\u{fffd}"))
  }

  @Test func recomputePermissionsLinksAndWeakTopicsOnRefresh() async throws {
    let a = note("notes/x.md", "CEO", "[[paper]] [[elsewhere]]", kind: "剪藏")
    let b = note("A/paper.md", "甲", "记录一")
    let c = note("B/paper.md", "乙", "记录二")
    let before = try await ResearchIndex.build([a, b, c])
    #expect(before.catalog.records[a.id]?.findings.contains(.ambiguousLink) == true)
    #expect(before.catalog.records[a.id]?.subject == nil)
    let current = try await ResearchIndex.build([a, b], previous: before)
    let found = try #require(current.catalog.records[a.id])
    #expect(found.findings.contains(.resolvedLink))
    #expect(found.findings.contains(.unresolvedLink))
    #expect(!found.findings.contains(.ambiguousLink))
    #expect(current.catalog.questions.isEmpty)
  }

  @Test func timeOrderAndOverrun() {
    #expect(ResearchInspection.badTime("[1:32] next\n[1:20] before", duration: nil))
    #expect(ResearchInspection.badTime("00:10:00,000 --> 00:10:01,100", duration: 90))
    #expect(!ResearchInspection.badTime("[0:09] A\n[0:09] B", duration: 10))
  }

  @Test func recoverLegacyPaperOnlyWhenStructureAndTextAreIntact() async throws {
    let root = try WorkflowTests().root()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("高价值论文/Signals")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let content = """
      ## Paper heading

      ### Author

      ABSTRACT Measurement methods.

      \(String(repeating: "documented measurements. ", count: 230))

      untrustedformula \0 x

      retainedmeasurement

      REFERENCES
      """
    let file = folder.appendingPathComponent("study.md")
    try content.write(to: file, atomically: true, encoding: .utf8)
    try content.replacingOccurrences(of: "ABSTRACT", with: "link")
      .write(to: folder.appendingPathComponent("invalid.md"), atomically: true, encoding: .utf8)
    let snapshot = try await ResearchIndex.vaultSnapshot(LibraryLocation(root), excluding: [])
    #expect(snapshot.coverage.unreadable == 1)
    #expect(snapshot.coverage.partial == 1)
    let id = "local:高价值论文/Signals/study.md"
    let index = try await ResearchIndex.build(snapshot.items, inspection: snapshot.coverage.inspection)
    #expect(index.catalog.records[id]?.state == .partial)
    #expect(try await index.search("untrustedformula", rerank: 0).isEmpty)
    #expect(try await index.search("retainedmeasurement", rerank: 0).count == 1)
    #expect(try String(contentsOf: file, encoding: .utf8) == content)
  }

  @Test func readOnlyVaultRespectsAuthoredPropertiesAndBadAttachments() async throws {
    let root = try WorkflowTests().root()
    defer { try? FileManager.default.removeItem(at: root) }
    let md = """
      ---
      kind: "播客"
      资料分类: "人物访谈"
      subject: "产品设计"
      spark_transcript: "../notes/secret.txt"
      ---
      # How to design
      ## 本期要点
      本期讨论交互设计和产品团队。
      """
    let file = root.appendingPathComponent("test.md")
    try md.write(to: file, atomically: true, encoding: .utf8)
    try md.write(to: root.appendingPathComponent("private.md"), atomically: true, encoding: .utf8)
    let snapshot = try await ResearchIndex.vaultSnapshot(
      LibraryLocation(root), excluding: ["local:private.md"])
    let index = try await ResearchIndex.build(
      snapshot.items, inspection: snapshot.coverage.inspection)
    let entry = try #require(index.catalog.records["local:test.md"])
    #expect(entry.subject == "产品设计")
    #expect(entry.format == "人物访谈")
    #expect(entry.state == .partial && entry.findings.contains(.badCaptions))
    #expect(index.catalog.records.count == 1)
    #expect(snapshot.coverage.inspection.declared.count == 1)
    #expect(try String(contentsOf: file, encoding: .utf8) == md)
  }

  @Test func headingsDoNotTurnExtractionFailuresIntoEvidence() async throws {
    var bad = note("bad.md", "Title", "", kind: "信息")
    bad.sections = ["## 小结", "无从判断。抓取失败，没有知识正文。", "## 原文", "### Title", "Learn more"]
    var visual = note("picture.md", "Photo", "", kind: "剪藏")
    visual.sections = ["## 摘要", "图文介绍", "## 正文", "![](attachments/a.jpg)"]
    var short = note("brief.md", "一行数据", "", kind: "信息")
    short.sections = ["## 正文", "销量增长 8%"]
    let index = try await ResearchIndex.build([bad, visual, short])
    #expect(index.catalog.records[bad.id]?.findings.contains(.placeholder) == true)
    #expect(index.catalog.records[visual.id]?.findings.contains(.visual) == true)
    #expect(index.catalog.blockedCount == 2)
    #expect(index.stats.documents == 1)
    #expect(index.catalog.records[short.id]?.state == .ready)
    #expect(try await index.search("抓取失败", rerank: 0).isEmpty)
    #expect(index.catalog.questions.isEmpty)
  }

  @Test func independentSourcesAndDifferentSessionNumbersStaySeparate() async throws {
    let a = note("speech/001_A.md", "文字标题", "电厂供电发生变化，数据中心部署受到影响。")
    let b = note("transcripts/001_A.md", "文字标题", "讨论了机器学习和模型训练以及多模态能力。")
    var c = note("speech/001_C.md", "文字标题", "讨论身体健康和医疗决策。")
    c.meta.episodeURL = URL(string: "https://example.org/another")
    let d = note("speech/002_D.md", "文字标题", "讨论模型训练与预训练。")
    let idx = try await ResearchIndex.build([a, b, c, d])
    #expect(idx.catalog.records[a.id]?.subject == "芯片与基础设施")
    #expect(idx.catalog.records[b.id]?.subject == idx.catalog.records[a.id]?.subject)
    #expect(idx.catalog.records[c.id]?.family != idx.catalog.records[a.id]?.family)
    #expect(idx.catalog.records[d.id]?.family != idx.catalog.records[a.id]?.family)
    let revoked = try await ResearchIndex.build([b], previous: idx)
    #expect(revoked.catalog.records[b.id]?.subject == "模型能力与学习")
    #expect(revoked.catalog.records[b.id]?.findings.contains(.fallback) == true)
  }

  @Test func incompatibleSingleSpeakerFieldsRequireResolutionButPanelsDoNot() async throws {
    var talk = note("speech/004_A.md", "Jane White - Data", "测试演讲")
    talk.meta.speaker = "John Green"
    let idx = try await ResearchIndex.build([talk])
    #expect(idx.catalog.questions.count == 1)
    #expect(idx.catalog.records[talk.id]?.properties["待核项"] != nil)
    var panel = note("speech/007_B.md", "Jane White - Panel discussion", "多人圆桌")
    panel.meta.speaker = "John Green"
    let next = try await ResearchIndex.build([panel])
    #expect(next.catalog.questions.isEmpty)
  }

  @Test func trackNamesAreNotSpeakersAndAttributionsNeedContext() async throws {
    let track = note("speech/001.md", "Startup Spotlight - Example", "短讲")
    let subject = note("speech/002.md", "Quantum Computing | Symposium", "技术介绍")
    let person = note("speech/003.md", "Talk by Susan A. Zhang, author | Research Forum", "主题演讲")
    let other = note("speech/004.md", "New Results | Chen Li, University", "演讲记录")
    let index = try await ResearchIndex.build([track, subject, person, other])
    #expect(index.catalog.records[track.id]?.speaker == nil)
    #expect(index.catalog.records[subject.id]?.speaker == nil)
    #expect(index.catalog.records[person.id]?.speaker == "Susan A. Zhang")
    #expect(index.catalog.records[other.id]?.speaker == "Chen Li")
    #expect(index.catalog.questions.isEmpty)
  }

  @Test func mentionedPeopleAreNotNecessarilyGuests() async throws {
    let solo = note("Podcast/show/a.md", "科技简报", "- 参与人物：甲（新闻中提及）、乙（作者引用了他的观点）", kind: "随手记")
    let interview = note("Podcast/show/b.md", "模型能力", "甲是本期嘉宾，与主持人讨论。", kind: "随手记")
    let idx = try await ResearchIndex.build([solo, interview])
    #expect(idx.catalog.records[solo.id]?.format == "播客节目")
    #expect(idx.catalog.records[interview.id]?.format == "访谈与对谈")
  }

  @Test func actualTurnsAfterLongOpeningAreStrongerThanAParticipantList() async throws {
    var episode = note("播客/speech/ep.md", "A short talk", "发言记录", kind: "播客")
    episode.sections += Array(repeating: "背景介绍", count: 15)
    episode.sections += ["**旁白**：导语", "**Robin**: Why?", "**Sam**: Because.", "**Robin**: Thanks."]
    let index = try await ResearchIndex.build([episode])
    #expect(index.catalog.records[episode.id]?.format == "访谈与对谈")
  }

  @Test func aliasAndOpinionPollAreNotInterviews() async throws {
    var single = note("播客/speech/solo.md", "一项调查", "本次民调中的受访者", kind: "播客")
    single.sections += ["**Alex Green**: A", "**Green**: B", "**Alex Green**: C"]
    var captions = note("会议/transcripts/009_Talk.md", "演讲", "文字记录")
    captions.sections += ["**[1:23](https://example.org)** A", "**[1:02](https://example.org)** B"]
    let index = try await ResearchIndex.build([single, captions])
    #expect(index.catalog.records[single.id]?.format == "播客节目")
    #expect(index.catalog.records[captions.id]?.findings.contains(.badTime) == true)
    #expect(index.catalog.questions.isEmpty)
  }
}
