import Foundation

/// Maps of content can route a query to an original. They never supply evidence,
/// corpus statistics or acronym votes. Resolve only explicit, in-scope wiki paths.
enum ResearchNavigation {
  static func isGuide(_ article: Article) -> Bool {
    guard article.documents.count == 1, let path = article.documents.first?.path else { return false }
    let file = (path as NSString).lastPathComponent.lowercased()
    guard ["readme.md", "index.md", "目录.md", "索引.md"].contains(file) else { return false }
    let opening = article.sections.prefix(5).joined(separator: "\n")
    if file == "readme.md" {
      // A conventional README can contain original research. Recognise only
      // the generated episode tables or their channel directory.
      return opening.contains("共 ") && opening.contains(" 期")
        && (opening.contains("| 日期") || (opening.contains("频道") && opening.contains("每期一个文件")))
    }
    let labeled = article.tags.contains { $0.lowercased() == "moc" }
      || article.title.lowercased() == "index" || article.title.contains("索引")
      || article.title.contains("目录") || opening.contains("## 导航")
    guard labeled else { return false }
    var count = 0
    for section in article.sections {
      count += section.ranges(of: "[[").count + section.ranges(of: "](").count
      if count >= 3 { return true }
    }
    return false
  }

  private static let wiki = try! NSRegularExpression(
    pattern: #"(?<!!)\[\[([^\]#|\n]+)(?:#[^\]|\n]*)?\|([^\]|\n]{2,96})\]\]"#)

  /// Keep only terms from link labels. A label is a weak tie-breaker and is
  /// never copied into a passage, sent to a model or used to add new documents.
  static func hints(_ guides: [Article], articles: [Article]) throws -> [String: Set<String>] {
    guard !guides.isEmpty else { return [:] }
    var paths = [String: Set<String>]()
    for item in articles {
      for doc in item.documents where !doc.path.isEmpty {
        paths[doc.path, default: []].insert(item.id)
      }
    }
    var result = [String: Set<String>]()
    for guide in guides {
      for section in guide.sections where section.contains("[[") {
        try Task.checkCancellation()
        guard !section.hasPrefix("```"), !section.hasPrefix("~~~") else { continue }
        for match in wiki.matches(in: section, range: NSRange(section.startIndex..., in: section)) {
          guard let link = Range(match.range(at: 1), in: section),
            let label = Range(match.range(at: 2), in: section) else { continue }
          let path = String(section[link])
          // No fuzzy filename resolution, filesystem access or cross-vault links.
          guard path.contains("/"), !path.hasPrefix("/"), !path.contains(".."),
            !path.contains(":"), !path.contains("\\") else { continue }
          let candidates = [path, path + ".md", path + ".markdown"]
          let ids = Set(candidates.flatMap { paths[$0] ?? [] })
          guard ids.count == 1, let id = ids.first else { continue }
          result[id, default: []].formUnion(ResearchIndex.tokens(String(section[label])))
        }
      }
    }
    return result.filter { !$0.value.isEmpty }
  }
}
