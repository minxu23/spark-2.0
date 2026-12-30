import Foundation

/// A static, human-readable concordance. Compile from an authorised snapshot.
/// No model, passage retrieval, ranking, generated answers or persistent cache.
enum ResearchConcordance {
  struct Entry: Sendable, Codable, Equatable {
    let id: String
    let title: String
    let source: String?
    let section: Int  // one-based in the parsed article
    let labels: [String]
  }
  struct Link: Sendable, Codable, Equatable {
    let names: [String]
    let from: [Entry]
    let to: [Entry]
  }
  struct Catalogue: Sendable, Codable {
    let abbreviation: String
    let forms: [String]
    let witnesses: [String: Int]
    let direct: [Entry]
    let connections: [Link]
    let inspected: Int
  }

  private static let markup = try! NSRegularExpression(
    pattern: #"!\[[^\]\n]*\]\([^)\n]*\)|\]\([^)\n]*\)|https?://\S+|\[\[[^\]\n]+\]\]"#)
  private static let names = try! NSRegularExpression(
    pattern: #"(?<![A-Za-z0-9])(?:[A-Z]{3,12}|[A-Z][a-z][a-zA-Z]{3,21})(?![A-Za-z0-9])"#)

  private static func clean(_ text: String) -> String {
    guard text.contains("[") || text.contains("http") else { return text }
    return markup.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                            withTemplate: " ")
  }

  private static func values(_ re: NSRegularExpression, _ text: String, capture: Int = 0) -> [String] {
    re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
      guard let r = Range($0.range(at: capture), in: text) else { return nil }
      return String(text[r])
    }
  }

  /// Parallel copies of a source cannot provide independent votes. The title
  /// is a conservative fallback for voting only, never a reason to hide a file.
  private struct Votes {
    var ids = Set<String>(), titles = Set<String>()
    mutating func add(_ a: Article) {
      let id = ResearchOrigin.source(a) ?? a.id
      let title = a.title.lowercased().filter { $0.isLetter || $0.isNumber }
      guard !ids.contains(id), !titles.contains(title) else { return }
      ids.insert(id)
      titles.insert(title)
    }
    var count: Int { ids.count }
  }

  private static func winner(_ counts: [String: Votes]) -> String? {
    let best = counts.values.map(\.count).max() ?? 0
    guard best >= 2 else { return nil }
    let contenders = counts.keys.filter { counts[$0]!.count * 4 >= best * 3 }
    guard let longest = contenders.max(by: { $0.count < $1.count }),
          contenders.allSatisfy({ longest.hasSuffix($0) }) else { return nil }
    return longest
  }

  private static func definition(_ key: String, _ articles: [Article]) throws -> [String: Int] {
    let words = key.lowercased().map { "\($0)[a-z]{1,25}" }.joined(separator: #"[ ‐‑–-]"#)
    let english = try NSRegularExpression(
      pattern: #"(?<![a-z])(\#(words))[\s(（,，:：]{1,5}\#(key)(?![a-z0-9])"#, options: .caseInsensitive)
    let chinese = try NSRegularExpression(pattern: #"(\p{Han}{3,10})\s*[(（]\s*\#(key)\s*[)）]"#)
    var en = [String: Votes](), zh = [String: Votes]()
    for a in articles {
      try Task.checkCancellation()
      let start = a.sections.firstIndex(of: "## 正文").map { $0 + 1 } ?? 0
      for section in a.sections.dropFirst(start) where section.contains(key) {
        let text = clean(section)
        for name in values(english, text, capture: 1) {
          let label = name.lowercased().split { !$0.isLetter }.joined(separator: " ")
          if !label.split(separator: " ").contains(Substring(key.lowercased())) {
            en[label, default: Votes()].add(a)
          }
        }
        for name in values(chinese, text, capture: 1) {
          for length in 3...name.count { zh[String(name.suffix(length)), default: Votes()].add(a) }
        }
      }
    }
    var output = [String: Int]()
    if let label = winner(en) { output[label] = en[label]?.count }
    if let label = winner(zh) { output[label] = zh[label]?.count }
    return output
  }

  private struct Pair: Hashable {
    let code, name: String
    var labels: [String] { [code, name] }
  }

  /// Only a pair present in the headline AND together in the body may point
  /// to a related file. Both names must also occur together in two direct works.
  /// A pair is a co-mention, never an assertion of support, criticism or identity.
  static func compile(_ key: String, from input: [Article]) throws -> Catalogue {
    guard (2...6).contains(key.count), key.allSatisfy({ $0.isASCII && $0.isUppercase })
    else { throw CocoaError(.validationMissingMandatoryProperty) }
    var known = Set<String>()
    let articles = input.filter { TopicSearch.eligible($0) && known.insert($0.id).inserted }
      .sorted { $0.id < $1.id }
    let votes = try definition(key, articles)
    let forms = [key] + votes.keys.sorted()
    let patterns = try forms.map { name in
      let pattern = name.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
        .joined(separator: #"[ \t‐‑–-]+"#)
      let ascii = name.first?.isASCII == true
      return try NSRegularExpression(pattern: ascii ? "(?<![a-z0-9])" + pattern + "(?![a-z0-9])" : pattern,
                                     options: .caseInsensitive)
    }
    var direct = [Entry](), subjects = [Article]()
    var others = [Pair: [Entry]]()
    for a in articles {
      try Task.checkCancellation()
      let start = a.sections.firstIndex(of: "## 正文").map { $0 + 1 } ?? 0
      let sections = a.sections.indices.dropFirst(start)
      let text = clean(a.sections.dropFirst(start).joined(separator: "\n"))
      let hits = patterns.indices.filter {
        patterns[$0].firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
      }
      // Retain the real paragraph position, never build a hit across sections.
      if !hits.isEmpty, let index = sections.first(where: { i in
        let section = clean(a.sections[i])
        return hits.contains { patterns[$0].firstMatch(in: section, range: NSRange(section.startIndex..., in: section)) != nil }
      }) {
        direct.append(Entry(id: a.id, title: a.title, source: ResearchOrigin.source(a),
                            section: index + 1, labels: hits.map { forms[$0] }))
        subjects.append(a)
        continue
      }
      let words = Set(values(names, a.title))
      let codes = words.filter { $0 == $0.uppercased() && $0 != key }
      let otherNames = words.filter { $0 != $0.uppercased() }
      guard !codes.isEmpty, !otherNames.isEmpty else { continue }
      for code in codes where text.contains(code) {
        for name in otherNames where text.contains(name) {
          guard let n = sections.first(where: {
            let line = a.sections[$0]
            return line.contains(code) && line.contains(name) &&
              Set(values(names, clean(line))).isSuperset(of: [code, name])
          }) else { continue }
          let pair = Pair(code: code, name: name)
          others[pair, default: []].append(Entry(id: a.id, title: a.title, source: ResearchOrigin.source(a),
                                                section: n + 1, labels: pair.labels))
        }
      }
    }
    let vocabulary = Set(others.keys.flatMap(\.labels))
    var witnesses = [Pair: Votes](), pointers = [Pair: [Entry]]()
    for a in subjects {
      try Task.checkCancellation()
      var taken = Set<Pair>()
      let start = a.sections.firstIndex(of: "## 正文").map { $0 + 1 } ?? 0
      for n in a.sections.indices.dropFirst(start) {
        let line = clean(a.sections[n])
        guard patterns.contains(where: {
          $0.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
        }) else { continue }
        let words = Set(values(names, line)).intersection(vocabulary)
        guard words.count > 1 else { continue }
        for code in words where code == code.uppercased() {
          for name in words where name != name.uppercased() {
            let pair = Pair(code: code, name: name)
            guard others[pair] != nil, taken.insert(pair).inserted else { continue }
            witnesses[pair, default: Votes()].add(a)
            pointers[pair, default: []].append(Entry(id: a.id, title: a.title, source: ResearchOrigin.source(a),
                                                    section: n + 1, labels: pair.labels))
          }
        }
      }
    }
    let links = others.keys.sorted { $0.labels.lexicographicallyPrecedes($1.labels) }.compactMap {
      pair -> Link? in
      guard (witnesses[pair]?.count ?? 0) >= 2 else { return nil }
      return Link(names: pair.labels, from: pointers[pair] ?? [], to: others[pair] ?? [])
    }
    return Catalogue(abbreviation: key, forms: forms, witnesses: votes, direct: direct,
                     connections: links, inspected: articles.count)
  }
}
