import Foundation

/// Derived records live only in the research snapshot. Never edit a source or a journal.
struct ResearchCatalog: Sendable {
  enum Finding: String, Sendable, Codable, Hashable {
    case withheld = "原稿暂缓引用"
    case limited = "原稿部分可读"
    case resolvedLink = "同名查找唯一定位"
    case ambiguousLink = "链接存在多个目标"
    case unresolvedLink = "链接在可见范围内未定位"
    case captionsFound = "字幕校验通过"
    case pdfFound = "整理稿关联 PDF"
    case missingPDF = "原件未定位"
    case badCaptions = "字幕校验失败"
    case badTime = "时间码异常"
    case truncated = "上游转录截断"
    case shortDescription = "节目简介截断"
    case summaryOnly = "仅有节目摘要与观点"
    case damaged = "异常段落已隔离"
    case visual = "正文以图片为主"
    case missingImages = "部分图片未定位"
    case placeholder = "原文仅有页面残留"
    case empty = "缺少可检索正文"
    case editions = "同源稿件已关联"
    case fallback = "缺整理稿可回查字幕"
    case inconsistentName = "自动字幕姓名与明确署名不同"
    case confirmedName = "已采用本场确认署名"
    case authorityConflict = "同场单人演讲存在不同署名"
    case identityConflict = "文档标识关联不同来源"
    case unassigned = "主题依据不足"
    case sourceMissing = "未识别外部来源"
    case ambiguousSubject = "多个主题接近"
  }
  enum State: String, Codable, Sendable {
    case ready = "可用"
    case partial = "部分可读"
    case blocked = "暂缓引用"
    case review = "待核"
  }
  enum Role: String, Codable, Sendable {
    case notes = "摘要"
    case transcript = "字幕"
    case speech = "整理稿"
    case guide = "导航"
    case digest = "综述"
    case document = "正文"
  }
  struct Record: Sendable {
    let role: Role
    let medium: String
    var format: String
    let family: String
    var speaker: String?
    var candidates: [ResearchSubjects.Candidate]
    var subject: String?
    var findings: Set<Finding>
    var omitted: [Int]
    var state: State {
      if !findings.isDisjoint(with: [.empty, .visual, .placeholder, .withheld]) { return .blocked }
      if !findings.isDisjoint(with: [.authorityConflict, .identityConflict]) { return .review }
      if !findings.isDisjoint(with: [
        .limited, .truncated, .shortDescription, .damaged, .badCaptions, .badTime, .missingPDF, .missingImages,
      ]) {
        return .partial
      }
      return .ready
    }

    var statusDetail: String? {
      switch state {
      case .ready:
        if role == .notes { return "摘要线索" }
        if role == .digest { return "综述线索" }
        return nil
      case .review: return "待核"
      case .blocked: return "暂缓引用"
      case .partial:
        return findings.filter {
          [.limited, .truncated, .shortDescription, .damaged, .badCaptions, .badTime, .missingPDF, .missingImages].contains(
            $0)
        }
        .map(\.rawValue).sorted().joined(separator: "、")
      }
    }

    /// Semantic property values for a future, explicit export. An existing note is never rewritten.
    var properties: [String: String] {
      var values = ["资料分类": format, "资料体检": state.rawValue]
      values["subject"] = subject
      values["speaker"] = speaker
      if state == .review {
        values["待核项"] = findings.filter { $0 == .authorityConflict || $0 == .identityConflict }
          .map(\.rawValue).sorted().joined(separator: "、")
      }
      return values
    }
  }
  /// A human decision is scoped to a specific source and session, never a global text replacement.
  struct Confirmation: Sendable {
    let family: String
    let speaker: String
  }
  struct Question: Sendable {
    let reason: Finding
    let ids: [String]
  }
  var records = [String: Record]()
  var questions = [Question]()
  var unreadable = Set<String>()
  private(set) var partialCount = 0
  private(set) var blockedCount = 0

  static func role(_ a: Article) -> Role {
    if ResearchNavigation.isGuide(a) { return .guide }
    let path = (a.documents.first?.path ?? "").split(separator: "/")
    if path.contains("transcripts") || path.contains("_transcripts") { return .transcript }
    if path.first == "Podcast" && a.sections.contains("## 摘要") {
      return a.sections.contains("## 详细内容") ? .speech : .notes
    }
    if path.contains("speech") || path.contains("speech_en") { return .speech }
    if path.contains("notes") && (a.kind == "播客" || path.contains("Podcast")) { return .notes }
    let lead = a.sections.prefix(4).joined(separator: "\n")
    if lead.contains("由 summit2md") || lead.contains("## 节目总结") || lead.contains("## 大会总结") {
      return .digest
    }
    if a.sections.contains("## 整理稿") || a.sections.contains("## 演讲稿") { return .speech }
    return .document
  }

  static func medium(_ a: Article) -> String {
    if let path = a.documents.first?.path, path.hasPrefix("Podcast/") { return "播客" }
    if a.documents.first?.path.hasPrefix("高价值论文/") == true { return "论文" }
    return a.kind
  }

  /// Require turns from separate voices. Ignore narration, time markers and unattributed text.
  private static func hasDialogue(_ article: Article) -> Bool {
    var previous = ""
    var changes = 0
    for section in article.sections.prefix(120) where section.hasPrefix("**") {
      guard let end = section.dropFirst(2).range(of: "**") else { continue }
      let name = String(section[section.index(section.startIndex, offsetBy: 2)..<end.lowerBound])
      guard !name.isEmpty, name.count <= 48, !name.contains("["), !name.contains("未知"),
        !["旁白", "解说", "Narrator", "Unknown"].contains(name),
        section[end.upperBound...].hasPrefix(":") || section[end.upperBound...].hasPrefix("：")
      else { continue }
      if !previous.isEmpty && name != previous && !previous.hasSuffix(" " + name)
        && !name.hasSuffix(" " + previous) && !previous.hasPrefix(name + " ")
        && !name.hasPrefix(previous + " ")
      {
        changes += 1
      }
      if changes >= 2 { return true }
      previous = name
    }
    return false
  }

  static func format(_ a: Article, medium: String, role: Role) -> String {
    if role == .guide || role == .digest { return role.rawValue }
    let title = a.title.lowercased()
    let opening = a.sections.prefix(5).joined(separator: "\n").prefix(850)
    switch medium {
    case "会议":
      if ["panel", "fireside", "圆桌", "对谈", "对话"].contains(where: title.contains)
        || opening.contains("多人讨论")
      {
        return "圆桌与对谈"
      }
      return opening.contains("单人演讲") || agendaSpeaker(a.title) != nil ? "演讲" : "会议发言"
    case "播客":
      if ["独白", "单口", "|solo", "solo episode"].contains(where: title.contains) { return "个人讲述" }
      // Older "participants" fields also list people merely mentioned by a host.
      let lead = a.sections.prefix(16).joined(separator: "\n").prefix(3000)
      let people = lead.split(separator: "\n").first { $0.hasPrefix("- 参与人物：") } ?? ""
      let hasHost = ["主持人", "主播", "主理人", "主持、"].contains(where: people.contains)
      let namedGuest = [
        "本期嘉宾", "节目嘉宾", "节目的嘉宾", "主持人和嘉宾", "访谈中", "本期邀请", "这期节目邀请",
        "本期节目邀请", "这期节目请到", "本期的嘉宾", "担任采访者", "本期作为嘉宾", "主要嘉宾", "受访嘉宾", "主要受访者",
        "这期节目对话", "节目采访了", "本期播客采访", "对话最后", "这期节目是一次对谈",
      ].contains(where: lead.contains)
      let joint =
        hasHost
        && (people.ranges(of: "主持人").count >= 2
          || (people.contains("）、") && !people.contains("预告嘉宾") && !people.contains("被提")
            && ["采访", "引导", "对话", "提问", "讨论了", "两人", "分享了"].contains(where: people.contains))
          || ["节目中分享", "节目里分享", "主要分享者", "负责引导", "参与讨论", "节目中介绍", "节目中解释", "参与对话", "他在本期", "她在本期"]
            .contains(where: people.contains))
      if ["interview", "访谈", "对谈", "对话", "专访", "talks with"].contains(where: title.contains)
        || namedGuest || joint || (a.meta.speaker.contains("主持") && a.meta.speaker.contains("嘉宾"))
        || Self.hasDialogue(a)
      {
        return "访谈与对谈"
      }
      return "播客节目"
    case "论文": return "研究论文"
    case "信息", "剪藏":
      if ["announcing", "introducing ", "launches ", "发布", "正式推出"].contains(where: title.contains) {
        return "发布公告"
      }
      if ["interview", "访谈", "专访", "对谈"].contains(where: title.contains) { return "访谈与对谈" }
      return "文章"
    default: return "笔记"
    }
  }

  static func family(_ a: Article) -> String {
    guard let source = ResearchOrigin.source(a) else { return a.id }
    let title = ResearchIndex.normalTitle(a.title)
    if medium(a) == "会议" {
      // A single conference replay may cover many talks. Keep agenda slots distinct.
      let name = ((a.documents.first?.path ?? "") as NSString).lastPathComponent
      let order = a.meta.agendaOrder ?? Int(name.prefix(while: \.isNumber))
      return source + "/session/" + (order.map(String.init) ?? (title.isEmpty ? a.id : title))
    }
    return source + "/" + (title.isEmpty ? a.id : title)
  }

  /// A track or a company is not a person's name. For titles split by a pipe require
  /// an attribution marker, since both sides may be programme or session titles.
  private static func agendaSpeaker(_ title: String) -> String? {
    guard !title.lowercased().contains("panel") else { return nil }
    let heading = title.components(separatedBy: " - ")
    if heading.count > 1, let name = heading.first, isName(name) { return name }
    let fields = title.components(separatedBy: " | ")
    guard fields.count >= 2 else { return nil }
    for prefix in [
      "Talk by ", "Dr. ", "Dr ", "Prof. ", "The Honorable ", "Congressman ", "Congresswoman ",
    ] where fields[0].hasPrefix(prefix) {
      let name = String(fields[0].dropFirst(prefix.count).prefix { $0 != "," })
      if isName(name) { return name }
    }
    for separator in [", ", " at "] {
      let parts = fields[1].components(separatedBy: separator)
      if parts.count == 2, !parts[1].isEmpty, isName(parts[0]) { return parts[0] }
    }
    return nil
  }
  private static func isName(_ name: String) -> Bool {
    let parts = name.split(separator: " ")
    let generic = [
      "The", "Of", "For", "AI", "Building", "Design", "Infrastructure", "Data", "How", "Open",
      "Your", "Future", "Panel", "Startup", "Spotlight", "Keynote", "Remarks", "Ceremony",
      "Workshop", "Opening", "Closing", "Session", "Roundtable", "Forum", "Summit", "Track",
    ]
    return !parts.contains(where: { generic.contains(String($0)) }) && (2...5).contains(parts.count)
      && name.count <= 70
      && parts.allSatisfy {
        $0.first?.isUppercase == true
          && (($0.count == 2 && $0.last == ".")
            || $0.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" })
      }
  }

  private static let introduction = try! NSRegularExpression(
    pattern:
      #"(?:I'm |I’m |I am |My name is |my name is )([A-Z][A-Za-z'-]+(?: [A-Z][A-Za-z'-]+){1,4})(?=[,.\s])"#
  )

  private static func variant(_ a: Article, of name: String) -> Bool {
    guard isName(name) else { return false }
    let lead = String(a.sections.prefix(18).joined(separator: "\n").prefix(2800))
    guard let m = introduction.firstMatch(in: lead, range: NSRange(lead.startIndex..., in: lead)),
      let r = Range(m.range(at: 1), in: lead)
    else { return false }
    let spoken = ResearchIndex.normalTitle(String(lead[r]))
    let printed = ResearchIndex.normalTitle(name)
    return printed != spoken && printed.prefix(3) == spoken.prefix(3)
      && spoken.count >= 6 && spoken.difference(from: printed).count <= max(3, printed.count / 3)
  }

  static func inspect(_ a: Article, source: ResearchInspection, links: Links) -> Record {
    let role = role(a)
    let medium = medium(a)
    let format = source.declared[a.id] ?? format(a, medium: medium, role: role)
    var issues = source.problems[a.id] ?? []
    switch ResearchInspection.access(a) {
    case .withheld: issues.insert(.withheld)
    case .limited: issues.insert(.limited)
    case .normal: break
    }
    issues.formUnion(links.inspect(a))
    if role == .transcript {
      var previous = -1
      for section in a.sections where section.hasPrefix("**[") {
        guard let end = section.prefix(18).firstIndex(of: "]") else { continue }
        let fields = section[..<end].dropFirst(3).split(
          separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count) else { continue }
        let values = fields.compactMap { $0.count <= 4 ? Int($0) : nil }
        guard values.count == fields.count else { continue }
        let seconds = values.reduce(0) { $0 * 60 + $1 }
        if seconds < previous || values.dropFirst().contains(where: { !(0..<60).contains($0) }) {
          issues.insert(.badTime)
          break
        }
        previous = seconds
      }
      for section in a.sections where section.contains("上游采集时被截断") {
        if section.contains("此转录在上游采集时被截断") { issues.insert(.truncated) }
        if section.contains("此简介在上游采集时被截断") { issues.insert(.shortDescription) }
      }
    }
    if role == .notes && a.documents.first?.path.hasPrefix("Podcast/") == true {
      issues.insert(.summaryOnly)
    }
    var omitted = [Int]()
    var content = false
    for (i, s) in a.sections.enumerated() {
      if s.isEmpty || s.utf8.contains(where: { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 13 })
        || s.contains("\u{fffd}")
      {
        omitted.append(i + 1)
      } else if !content && !s.hasPrefix("#")
        && !ResearchIndex.prose(s).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        content = true
      }
    }
    if !omitted.isEmpty || source.partial.contains(a.id) { issues.insert(.damaged) }
    if !content && role != .guide { issues.insert(.empty) }
    if let problem = sourceBodyIssue(a, ignored: Set(omitted)) { issues.insert(problem) }
    if ResearchOrigin.source(a) == nil && !issues.contains(.pdfFound) && medium != "随手记"
      && role != .guide
    {
      issues.insert(.sourceMissing)
    }
    let agenda = medium == "会议" && format != "圆桌与对谈" ? agendaSpeaker(a.title) : nil
    let name: String? =
      medium == "会议" && format != "圆桌与对谈"
      ? (a.meta.speaker.isEmpty ? agenda : a.meta.speaker) : nil
    if medium == "会议", format.hasSuffix("演讲"), let name, !a.meta.speaker.isEmpty,
      let agenda, isName(name),
      ResearchIndex.normalTitle(name) != ResearchIndex.normalTitle(agenda)
    {
      issues.insert(.authorityConflict)
    }
    if let name, variant(a, of: name) { issues.insert(.inconsistentName) }
    var clean = a
    for i in omitted { clean.sections[i - 1] = "" }
    let topics = role == .guide ? [] : ResearchSubjects.rank(clean)
    return Record(
      role: role, medium: medium, format: format, family: family(a), speaker: name,
      candidates: Array(topics.prefix(3)), subject: source.explicitTopics[a.id],
      findings: issues, omitted: omitted)
  }

  static func build(
    _ items: [Article], source: ResearchInspection = .init(),
    confirmations: [Confirmation] = []
  ) async throws -> ResearchCatalog {
    let links = Links(items: items, assets: source.assets)
    var result = ResearchCatalog(unreadable: source.failed)
    let chunks = stride(from: 0, to: items.count, by: 96)
    try await withThrowingTaskGroup(of: [(String, Record)].self) { group in
      var count = 0
      for start in chunks {
        if count >= 6, let batch = try await group.next() {
          for (id, r) in batch { result.records[id] = r }
          count -= 1
        }
        group.addTask {
          try items[start..<min(start + 96, items.count)].map { item in
            try Task.checkCancellation()
            return (item.id, inspect(item, source: source, links: links))
          }
        }
        count += 1
      }
      for try await batch in group {
        for (id, r) in batch { result.records[id] = r }
      }
    }
    try result.reconcile(items, confirmations: confirmations)
    for entry in result.records.values where entry.role != .guide {
      if entry.state == .blocked { result.blockedCount += 1 }
      if entry.state == .partial { result.partialCount += 1 }
    }
    return result
  }

  private mutating func reconcile(_ items: [Article], confirmations: [Confirmation]) throws {
    let groups = Dictionary(grouping: items) { records[$0.id]!.family }
    let choices = Dictionary(grouping: confirmations, by: \.family)
    for (key, group) in groups {
      try Task.checkCancellation()
      let ids = group.map(\.id).sorted()
      let members = ids.compactMap { records[$0] }
      let roles = Set(members.map(\.role))
      let hasSpeech = members.contains {
        ($0.role == .speech || $0.role == .document) && $0.state != .blocked
      }
      let informativeFormat =
        members.first { $0.format == "个人讲述" }?.format
        ?? members.first { $0.format == "访谈与对谈" }?.format
      let authorities = Set(
        members.compactMap(\.speaker).filter(Self.isName).map(ResearchIndex.normalTitle))
      let chosen = Set((choices[key] ?? []).map(\.speaker).filter { !$0.isEmpty })
      let confirmed = chosen.count == 1 ? chosen.first : nil
      let conflict =
        confirmed == nil
        && (members.contains { $0.findings.contains(.authorityConflict) }
          || (authorities.count > 1
            && members.allSatisfy { $0.medium == "会议" && $0.format.hasSuffix("演讲") }))
      if conflict { questions.append(.init(reason: .authorityConflict, ids: ids)) }
      // A summary and transcript of one programme must not outvote its primary document.
      let ranked =
        members.filter { $0.state != .blocked && $0.role != .guide && !$0.candidates.isEmpty }
        .sorted {
          let x = Self.priority($0)
          let y = Self.priority($1)
          if x != y { return x > y }
          if $0.candidates[0].score != $1.candidates[0].score {
            return $0.candidates[0].score > $1.candidates[0].score
          }
          if $0.candidates[0].subject != $1.candidates[0].subject {
            return $0.candidates[0].subject < $1.candidates[0].subject
          }
          return $0.candidates.map { $0.matches.joined() }.lexicographicallyPrecedes(
            $1.candidates.map { $0.matches.joined() })
        }.first?.candidates ?? []
      for id in ids {
        guard var r = records[id], r.role != .guide else { continue }
        if roles.count > 1 {
          r.findings.insert(.editions)
          if r.format == "播客节目", let informativeFormat { r.format = informativeFormat }
        }
        if !hasSpeech && r.role == .transcript { r.findings.insert(.fallback) }
        if conflict {
          r.findings.insert(.authorityConflict)
          r.speaker = nil
        }
        if let confirmed, r.medium == "会议" && r.format != "圆桌与对谈" {
          r.findings.remove(.authorityConflict)
          r.speaker = confirmed
          r.findings.insert(.confirmedName)
        }
        if r.subject == nil {
          if !conflict && (roles.count > 1 || r.candidates.isEmpty) { r.candidates = ranked }
          if let first = r.candidates.first {
            if r.candidates.count > 1 && first.score - r.candidates[1].score < 2 {
              r.findings.insert(.ambiguousSubject)
            } else {
              r.subject = first.subject
            }
          } else {
            r.findings.insert(.unassigned)
          }
        }
        records[id] = r
      }
    }
    let entries = items.filter { $0.sparkID != nil }
    for group in Dictionary(grouping: entries, by: \.sparkID).values where group.count > 1 {
      guard Set(group.compactMap(ResearchOrigin.source)).count > 1 else { continue }
      let ids = group.map(\.id).sorted()
      questions.append(.init(reason: .identityConflict, ids: ids))
      for id in ids { records[id]?.findings.insert(.identityConflict) }
    }
    questions.sort { ($0.ids.first ?? "") < ($1.ids.first ?? "") }
  }

  private static func priority(_ record: Record) -> Int {
    switch record.role {
    case .speech, .document, .notes: 3
    default: 1
    }
  }
}
