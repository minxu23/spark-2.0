import Foundation

/// Only exists during a local scan. Keep attachment paths and raw YAML out of the search index.
struct ResearchInspection: Sendable {
  var failed = Set<String>()
  var partial = Set<String>()
  var problems = [String: Set<ResearchCatalog.Finding>]()
  var declared = [String: String]()
  var explicitTopics = [String: String]()
  var assets = Set<String>()
  var excluded = 0

  enum Access: Sendable {
    case normal, limited, withheld
  }

  static func access(_ article: Article) -> Access {
    var result = Access.normal
    for doc in article.documents {
      let raw = article.originals[doc.path] ?? doc.markdown
      guard raw.hasPrefix("---"), let end = raw.prefix(32768).range(of:"\n---") else { continue }
      for line in raw[..<end.lowerBound].split(separator:"\n") {
        if line.hasPrefix("资料体检:") {
          if line.contains("暂缓引用") || line.contains("待核") { return .withheld }
          if line.contains("部分可读") { result = .limited }
        }
        if line.hasPrefix("材料完整性:") {
          let value = line.dropFirst("材料完整性:".count).trimmingCharacters(in: .init(charactersIn:" \"'\t\r"))
          if value.contains("仅摘要") || value == "摘要与观点" || value == "摘要与详细内容" {
            result = .limited
          }
        }
      }
    }
    return result
  }

  mutating func observe(_ article: Article, in library: LocalLibrary? = nil) {
    let id = article.id
    guard TopicSearch.eligible(article, includingGuides: true) else {
      excluded += 1
      return
    }
    switch Self.access(article) {
    case .withheld: problems[id, default: []].insert(.withheld)
    case .limited: problems[id, default: []].insert(.limited)
    case .normal: break
    }
    for doc in article.documents {
      if let pdf = doc.pdf {
        if let path = LibraryAsset.resolve(pdf, from: doc.path), assets.contains(path) {
          problems[id, default: []].insert(.pdfFound)
        } else {
          problems[id, default: []].insert(.missingPDF)
        }
      }
      guard let raw = article.originals[doc.path], raw.hasPrefix("---"),
        let end = raw.prefix(32_768).range(of: "\n---")
      else { continue }
      for line in raw[..<end.lowerBound].split(separator: "\n") {
        let pair = line.split(separator: ":", maxSplits: 1)
        guard pair.count == 2 else { continue }
        let value = pair[1].trimmingCharacters(in: .init(charactersIn: " \"'\t\r"))
        switch pair[0] {
        case "资料分类" where !value.isEmpty && value.count <= 48:
          declared[id] = value
        case "subject", "topic", "主题":
          if !value.isEmpty && value.count <= 120 { explicitTopics[id] = value }
        case "资料体检" where value == "暂缓引用" || value == "待核":
          problems[id, default: []].insert(.withheld)
        case "资料体检" where value == "部分可读":
          problems[id, default: []].insert(.limited)
        case "体检说明":
          // A migrated episode may keep its transcript and programme description
          // outside the article body. Carry forward only specific integrity warnings.
          if let reasons = try? JSONDecoder().decode([String].self, from: Data(value.utf8)) {
            for finding in [ResearchCatalog.Finding.truncated, .shortDescription, .damaged, .badTime, .badCaptions, .missingImages]
            where reasons.contains(finding.rawValue) {
              problems[id, default: []].insert(finding)
            }
          }
        case "spark_transcript":
          guard let link = TranscriptEvidence.reference(raw),
            let path = LibraryAsset.resolve(link, from: doc.path), assets.contains(path),
            let asset = library?.asset(path),
            let text = TranscriptEvidence.verifiedText(asset)
          else {
            problems[id, default: []].insert(.badCaptions)
            continue
          }
          problems[id, default: []].insert(.captionsFound)
          if text.prefix(1024).contains("此转录在上游采集时被截断") {
            problems[id, default: []].insert(.truncated)
          }
          if Self.badTime(text, duration: article.meta.seconds > 0 ? article.meta.seconds : nil) {
            problems[id, default: []].insert(.badTime)
          }
        default: break
        }
      }
    }
  }

  static func badTime(_ text: String, duration: Int?) -> Bool {
    var previous = -1
    for line in text.split(separator: "\n") {
      let stamp: Substring
      if line.first == "[", let end = line.firstIndex(of: "]") {
        stamp = line[line.index(after: line.startIndex)..<end]
      } else if line.contains(" --> "), let first = line.split(separator: " ").first {
        stamp = first.prefix { $0 != "." && $0 != "," }
      } else {
        continue
      }
      let fields = stamp.split(separator: ":", omittingEmptySubsequences: false)
      guard (2...3).contains(fields.count),
        fields.allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isNumber) })
      else { continue }
      let parts = fields.compactMap { Int($0) }
      guard fields.count == parts.count else { continue }
      let seconds = parts.reduce(0) { $0 * 60 + $1 }
      if parts.dropFirst().contains(where: { $0 >= 60 }) || seconds < previous
        || (duration.map { seconds > $0 + 2 } ?? false)
      {
        return true
      }
      previous = seconds
    }
    return false
  }
}

extension ResearchCatalog {
  /// The generated summary of a failed fetch can be much longer than the source.
  /// Only inspect the designated original section and never infer content from an image.
  static func sourceBodyIssue(_ article: Article, ignored: Set<Int>) -> Finding? {
    guard ["剪藏", "信息"].contains(article.kind),
      let first = article.sections.firstIndex(where: { $0 == "## 正文" || $0 == "## 原文" })
    else { return nil }
    var images = 0
    var letters = 0
    for i in article.sections.indices where i > first && !ignored.contains(i + 1) {
      let block = article.sections[i]
      images += block.ranges(of: "![").count
      let prose = ResearchIndex.prose(block)
      for line in prose.split(separator: "\n") {
        let text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") || text.lowercased() == "learn more" || text == "了解更多" { continue }
        letters += text.filter { $0.isLetter || $0.isNumber }.count
        if letters >= 64 { return nil }
      }
    }
    if images > 0 && (letters == 0 || images >= 2) { return .visual }
    return letters == 0 ? .placeholder : nil
  }

  private static let localLink = try! NSRegularExpression(
    pattern:
      #"\[\[([^\]#|\n]+)(?:#[^\]|\n]*)?(?:\|[^\]\n]*)?\]\]|\]\(<?([^)<>\n]+?\.(?:md|markdown|pdf|png|jpg|jpeg|webp|vtt|srt|txt))(?:#[^)\n]*)?>?\)"#,
    options: [.caseInsensitive])

  /// Never open a link. Match only against permitted paths already in the snapshot.
  struct Links {
    private let paths: Set<String>
    private let names: [String: Int]
    init(items: [Article], assets: Set<String>) {
      paths = Set(items.flatMap { $0.documents.map(\.path) }).union(assets)
      var names = [String: Int]()
      for path in paths {
        names[(path as NSString).lastPathComponent, default: 0] += 1
      }
      self.names = names
    }
    func inspect(_ a: Article) -> Set<Finding> {
      guard let path = a.documents.first?.path else { return [] }
      var findings = Set<Finding>()
      for s in a.sections where s.utf8.contains(91) && !s.hasPrefix("~~~") && !s.hasPrefix("```") {
        for m in localLink.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
          let wiki = m.range(at: 1).location != NSNotFound
          guard let r = Range(m.range(at: wiki ? 1 : 2), in: s) else { continue }
          let raw = String(s[r])
          guard !raw.contains(":"), !raw.contains("?"), !raw.hasPrefix("/"),
            let target = LibraryAsset.resolve(raw, from: path)
          else { continue }
          let decoded = raw.removingPercentEncoding ?? raw
          let candidates = wiki ? [decoded, decoded + ".md", decoded + ".markdown"] : [decoded]
          let relative = wiki ? [target, target + ".md", target + ".markdown"] : [target]
          let matches = Set((relative + (wiki ? candidates : [])).filter(paths.contains))
          if matches.count == 1 { continue }
          if matches.count > 1 {
            findings.insert(.ambiguousLink)
            continue
          }
          if wiki && !decoded.contains("/") {
            let count = candidates.reduce(0) { $0 + (names[$1] ?? 0) }
            if count > 1 {
              findings.insert(.ambiguousLink)
              continue
            }
            if count == 1 {
              findings.insert(.resolvedLink)
              continue
            }
          }
          findings.insert(.unresolvedLink)
        }
      }
      return findings
    }
  }
}
