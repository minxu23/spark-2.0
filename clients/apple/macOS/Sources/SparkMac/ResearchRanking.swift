import Foundation
import NaturalLanguage

extension ResearchIndex {
  private struct Match {
    let segment, page: Int
    let score: Double
    let article: Article
  }
  private struct Group {
    let key: String
    let weight: Double
    let core: Bool
  }
  private static let stop: Set<String> = [
    "关于", "如何", "什么", "面向", "研究", "以及", "有关", "哪些", "是否", "the", "and", "for", "of", "to", "with",
    "in", "on", "is", "an", "by",
  ]

  /// Infer expanded names from the collection, including queries without spaces at script boundaries.
  func names(_ query: String) -> [String: String] {
    var result = [String: String]()
    for key in query.split(whereSeparator: { !$0.isASCII || !$0.isLetter })
    where (2...5).contains(key.count) && key.allSatisfy(\.isUppercase) {
      let token = key.lowercased()
      let pattern = token.map { "\($0)[a-z]{1,24}" }.joined(separator: "[ -]")
      // Two initials alone match ordinary pairs of words throughout a long page.
      // For those, require the author to introduce the expansion explicitly.
      let definition = key.count == 2
        ? #"(?<![a-z0-9])(?:\#(token)\s*[(（]\s*(\#(pattern))\s*[)）]|(\#(pattern))\s*[(（]\s*\#(token)\s*[)）])"#
        : "(?<![a-z])(\(pattern))(?![a-z])"
      guard let regex = try? NSRegularExpression(pattern: definition) else {
        continue
      }
      var votes = [String: Set<String>]()
      for s in segments {
        for id in (s.postings[token] ?? []).prefix(120) {
          let page = s.pages[Int(id)]
          let doc = page.document
          let text = (s.items[doc].title + "\n" + page.prose).lowercased()
          for found in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let capture = found.range(at: 1).location == NSNotFound ? 2 : 1
            guard let range = Range(found.range(at: capture), in: text) else { continue }
            let name = text[range].replacingOccurrences(of: "-", with: " ")
            // The acronym itself followed by another word ("AI is", "AI in")
            // is not evidence for a long form, however often it is repeated.
            guard !name.split(separator: " ").contains(where: { $0 == token }) else { continue }
            votes[name, default: []].insert(s.works[doc])
          }
        }
      }
      let ordered = votes.sorted {
        $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
      }
      if let best = ordered.first, best.value.count >= 2,
        best.value.count > (ordered.dropFirst().first?.value.count ?? 0)
      {
        result[token] = best.key
      }
    }
    // A short form may be the beginning of a longer word. Require a clear corpus majority.
    for key in query.split(whereSeparator: { !$0.isASCII || !$0.isLetter })
    where (4...8).contains(key.count) && !key.allSatisfy(\.isUppercase) {
      let token = key.lowercased()
      var counts = [String: Int]()
      for s in segments {
        for (word, posts) in s.postings where word.hasPrefix(token) && word.count > token.count + 2
        {
          counts[word, default: 0] += posts.count
        }
      }
      let sorted = counts.sorted {
        $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
      }
      if let first = sorted.first,
        first.value > max(10, 2 * (sorted.dropFirst().first?.value ?? 0)),
        first.value > frequency(token)
      {
        result[token] = first.key
      }
    }
    return result
  }

  private func frequency(_ word: String) -> Int {
    segments.reduce(0) { $0 + ($1.postings[word]?.count ?? 0) }
  }

  private func groups(_ query: String, terms: [String], aliases: [String: String]) -> [Group] {
    var base = Self.tokens(query)
    if base.isEmpty { base = [query.lowercased()] }
    if !base.subtracting(Self.stop).isEmpty { base.subtract(Self.stop) }
    let focus = Set(terms.flatMap { Self.tokens($0) }).subtracting(Self.stop).subtracting(base)
    var groups = [Group]()
    for token in base.sorted().prefix(18) + focus.sorted().prefix(40) {
      let df = frequency(token)
      let weight = min(7.5, max(1.0, log(Double(stats.passages + 1) / Double(df + 1))))
      let core = base.contains(token)
      groups.append(
        .init(key: token, weight: weight * (core && !terms.isEmpty ? 1.2 : 1), core: core))
      if let name = aliases[token] {
        let expanded = Self.tokens(name).sorted()
        for word in expanded where !focus.contains(word) {
          groups.append(
            .init(key: word, weight: weight * 0.80 / Double(max(1, expanded.count)), core: false))
        }
      }
    }
    return groups
  }

  /// A sparse relevance-feedback vector. Only terms shared across distinct works may
  /// retrieve additional passages. Do not learn from a single long article or its copies.
  private func neighbours(_ seed: [Match], excluding: Set<String>) -> [String] {
    var works = Set<String>()
    var counts = [String: Int]()
    for x in seed {
      let s = segments[x.segment]
      let page = s.pages[x.page]
      guard works.insert(s.works[page.document]).inserted else { continue }
      for word in Self.tokens(page.prose) where !excluding.contains(word) {
        if word.utf8.count >= 4 && !word.contains(where: \.isNumber) {
          counts[word, default: 0] += 1
        }
      }
      if works.count == 14 { break }
    }
    guard works.count >= 4 else { return [] }
    var pairs = [(String, Double)]()
    for (word, n) in counts where n >= 3 {
      let freq = frequency(word)
      if freq < stats.passages / 12 {
        pairs.append((word, Double(n) * log(Double(stats.passages + 1) / Double(1 + freq))))
      }
    }
    pairs.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
    return pairs.prefix(10).map(\.0)
  }

  private struct Signals: Sendable {
    let phrase: String?
    let longPhrase: Bool
    let phraseWeight: Double
    let anchors: Set<String>
    let anchorNames: Set<String>
    let equivalents: [[String]]
    let hints: [String: Set<String>]

    init(query: String, groups: [Group], aliases: [String: String], focused: Bool,
         hints: [String: Set<String>]) {
      let core = groups.filter(\.core)
      let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      // Don't make follow-up questions compete with a verbatim copy of the seed.
      phrase = !focused && core.count >= 2 && (4...96).contains(text.count) ? text : nil
      longPhrase = text.count >= 12 && core.count >= 3
      phraseWeight = longPhrase ? max(60, core.reduce(0) { $0 + $1.weight } * 2) : 9
      // Preserve the subject in compound searches. Only trust a short form
      // supported by a multi-word expansion across different works.
      let keys = Set(core.map(\.key).filter { aliases[$0]?.contains(" ") == true })
      anchors = !focused && keys.count < core.count ? keys : []
      anchorNames = Set(anchors.compactMap { aliases[$0] })
      self.hints = hints
      let alternatives = ResearchConcept.matches(query)
      equivalents = alternatives.keys.sorted().compactMap { alternatives[$0] }
    }
  }

  private static func rank(
    _ s: Segment, segment n: Int, groups: [Group], signals: Signals,
    names: [String], related: [String]
  ) throws -> [Match] {
    try Task.checkCancellation()
    var scores = [Int: Double]()
    var extras = [Int: Int]()
    var coreHits = [Int: Int]()
    var anchored = Set<Int>()
    var matches = [Match]()
    for g in groups {
      for id in s.postings[g.key] ?? [] {
        let i = Int(id)
        scores[i, default: 0] += g.weight
        if g.core { coreHits[i, default: 0] += 1 }
        if signals.anchors.contains(g.key) { anchored.insert(i) }
      }
    }
    for word in related {
      for id in s.postings[word] ?? [] { extras[Int(id), default: 0] += 1 }
    }
    for (page, count) in extras where count >= 2 || scores[page] != nil {
      scores[page, default: 0] += Double(min(count, 3))
    }
    var best = [Int: (Int, Double)]()
    for (i, score) in scores {
      let page = s.pages[i]
      let doc = page.document
      // Choose where to read before applying any title boost. A hit in the title
      // cannot substitute for two concepts occurring together in the body.
      var value = score + ((coreHits[i] ?? 0) >= 2 ? 7 : 0)
      var subject = anchored.contains(i)
      if !names.isEmpty {
        let text = page.prose.lowercased().replacingOccurrences(of: "-", with: " ")
        for name in names where text.contains(name) {
          value += 4
          if signals.anchorNames.contains(name) { subject = true }
        }
      }
      if subject { value += 10 }
      if !signals.equivalents.isEmpty {
        // Reward co-occurrence of complete concepts in this passage. A lone
        // translated token (e.g. "long" or "data") is a weak discovery signal.
        let raw = page.prose.lowercased().replacingOccurrences(of:"-",with:" ")
        let words = " " + raw.split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }.joined(separator:" ") + " "
        let concepts = signals.equivalents.filter { forms in
          forms.contains { form in
            form.first?.isASCII == true ? words.contains(" " + form + " ") : raw.contains(form)
          }
        }.count
        if concepts > 0 { value += 18 + 32 * Double(concepts - 1) }
        else if coreHits[i] == nil { value *= 0.35 }
      }
      // A one-byte difference should not cost a paragraph a third of its score.
      if page.prose.utf8.count < 80 {
        value *= 0.65 + 0.35 * Double(page.prose.utf8.count) / 80
      }
      if let phrase = signals.phrase, let hits = coreHits[i],
        (hits >= 2 || signals.longPhrase), page.prose.lowercased().contains(phrase)
      {
        value += signals.phraseWeight
      }
      if let prior = best[doc], prior.1 > value || (prior.1 == value && prior.0 < i) { continue }
      best[doc] = (i, value)
    }
    for (doc, page) in s.first {
      let title = s.titles[doc]
      let titleHits = groups.filter { title.contains($0.key) }
      let (idx, body) = best[doc] ?? (page, 0)
      guard !titleHits.isEmpty || body > 0 else { continue }
      let t = s.items[doc].title.lowercased().replacingOccurrences(of: "-", with: " ")
      let exact = names.contains { t.contains($0) }
      var score = body + titleHits.reduce(0.0) { $0 + $1.weight * 1.1 }
      if !signals.anchors.isEmpty && (!title.isDisjoint(with: signals.anchors)
          || signals.anchorNames.contains(where: { t.contains($0) })) {
        score += 7
      }
      if coreHits[idx] != nil, let hints = signals.hints[s.items[doc].id],
        groups.contains(where: { $0.core && hints.contains($0.key) }) {
        score += min(1.5, body * 0.10)
      }
      if exact { score += 5 }
      if titleHits.filter(\.core).count >= 2 { score += 7 }
      if coreHits[idx] == nil && !titleHits.contains(where: \.core) && !exact && !names.isEmpty {
        score *= 0.8
      }
      matches.append(.init(segment: n, page: idx, score: score, article: s.items[doc]))
    }
    return matches
  }

  private func retrieve(_ groups: [Group], signals: Signals, names: [String: String], related: [String]) async throws
    -> [Match]
  {
    let segments = segments
    // Prefix completions already have a posting weight. Reserve the additional
    // phrase bonus for genuine multi-word names.
    let aliases = names.values.filter { $0.contains(" ") }.sorted()
    let matches = try await withThrowingTaskGroup(of: [Match].self) { tasks in
      let width = min(8, segments.count)
      for lane in 0..<width {
        tasks.addTask {
          var batch = [Match]()
          for n in stride(from: lane, to: segments.count, by: width)
          where !segments[n].pages.isEmpty {
            batch += try Self.rank(
              segments[n], segment: n, groups: groups, signals: signals, names: aliases, related: related)
          }
          return batch
        }
      }
      return try await tasks.reduce(into: [Match]()) { $0 += $1 }
    }
    return matches.sorted {
      $0.score == $1.score ? $0.article.id < $1.article.id : $0.score > $1.score
    }
  }

  private func vector(_ text: String, language: NLLanguage) -> [Double]? {
    let key = language.rawValue + "|" + text
    if let value = vectors[key] { return value }
    if models[language] == nil { models[language] = NLEmbedding.sentenceEmbedding(for: language) }
    guard let v = models[language]?.vector(for: text) else { return nil }
    let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
    guard norm > 0 else { return nil }
    if vectors.count >= 2048 { vectors.removeAll(keepingCapacity: true) }
    let unit = v.map { $0 / norm }
    vectors[key] = unit
    embedded += 1
    return unit
  }

  /// Combine passage/title IDF with corpus feedback and local sentence similarity.
  /// Never compare vectors across different language models.
  func search(_ query: String, terms: [String] = [], limit: Int = 80, rerank: Int = 48, explicitTerms:Bool = false) async throws
    -> [Hit]
  {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, limit > 0 else {
      return []
    }
    let aliases: [String: String]
    // The directed planner already supplied bilingual expansions. Re-expanding
    // every token of a long probe scans the whole dictionary for each prefix.
    // The original topic and beneficiary still receive full feedback.
    if explicitTerms {
      aliases = [:]
    } else if let cached = expansions[query] {
      aliases = cached
    } else {
      aliases = names(query)
      if expansions.count >= 32 { expansions.removeAll() }
      expansions[query] = aliases
    }
    let equivalents = ResearchConcept.matches(query).values.flatMap { $0 }.sorted()
    let groups = groups(query, terms: terms + equivalents, aliases: aliases)
    let signals = Signals(query: query, groups: groups, aliases: aliases,
                          focused: !terms.isEmpty, hints: hints)
    let seed = try await retrieve(groups, signals: signals, names: aliases, related: [])
    let extra = explicitTerms ? [] : neighbours(seed, excluding: Set(groups.map(\.key)))
    let candidates =
      extra.isEmpty ? seed : try await retrieve(groups, signals: signals, names: aliases, related: extra)
    let expanded = ([query] + aliases.values.sorted() + terms + equivalents).joined(separator: " ")
    let english = expanded.split(whereSeparator: { !$0.isASCII || !$0.isLetter }).joined(
      separator: " ")
    var result = [Hit]()
    var seen = Set<String>()
    var titles = Set<String>()
    var bodies = Set<String>()
    for candidate in candidates {
      try Task.checkCancellation()
      let s = segments[candidate.segment]
      let page = s.pages[candidate.page]
      let d = page.document
      let work = s.works[d]
      let title = s.identities[d]
      let signature = s.signatures[d]
      guard !seen.contains(work), title.isEmpty || !titles.contains(title),
        !bodies.contains(signature)
      else { continue }
      seen.insert(work)
      if !title.isEmpty { titles.insert(title) }
      bodies.insert(signature)
      var similarity: Double?
      if result.count < rerank {
        let body = String(page.prose.prefix(240))
        let lang: NLLanguage =
          body.unicodeScalars.filter { (0x3400...0x9fff).contains($0.value) }.count > 8
          ? .simplifiedChinese : .english
        let prompt = lang == .english ? english : expanded
        if !prompt.isEmpty, let q = vector(prompt, language: lang),
          let p = vector(body, language: lang), q.count == p.count
        {
          similarity = zip(q, p).reduce(0) { $0 + $1.0 * $1.1 }
        }
      }
      let score = candidate.score * (1 + 0.75 * max(0, similarity ?? 0))
      let words = Self.tokens(page.prose)
      let matched =
        groups.map(\.key).filter { words.contains($0) || s.titles[d].contains($0) }
        + extra.filter { words.contains($0) }
      result.append(
        .init(
          article: candidate.article, passage: page.passage, score: score,
          similarity: similarity, matched: matched, work: work))
      if result.count >= max(limit, rerank) { break }
    }
    return Array(
      result.sorted { $0.score == $1.score ? $0.article.id < $1.article.id : $0.score > $1.score }
        .prefix(limit))
  }
}
