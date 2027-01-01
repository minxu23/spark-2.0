import Foundation
import NaturalLanguage

/// A snapshot belongs to one research window. No vault text or vectors are persisted.
/// Segments are immutable so refreshes and cancelled searches never expose a half-built index.
actor ResearchIndex {
  struct Passage: Sendable, Codable, Equatable {
    let section: Int  // 1-based paragraph number in the original Article
    let offset: Int  // character offset within that paragraph
    let endSection: Int
    let text: String
  }
  struct Hit: Sendable {
    let article: Article
    let passage: Passage
    let score: Double
    let similarity: Double?
    let matched: [String]
    let work: String
  }
  struct Statistics: Sendable, Codable {
    let documents, passages, postings, reused: Int
  }
  struct Page: Sendable {
    let document: Int
    let passage: Passage
    let prose: String
  }
  struct Segment: Sendable {
    let items: [Article]
    let pages: [Page]
    let first: [Int: Int]
    let postings: [String: [Int32]]
    let titles: [Set<String>]
    let works: [String]
    let identities: [String]
    let signatures: [String]

    init(_ items: [Article]) throws {
      var first = [Int: Int]()
      var pages = [Page]()
      var postings = [String: [Int32]]()
      for (n, item) in items.enumerated() {
        try Task.checkCancellation()
        for p in try ResearchIndex.passages(item) {
          let prose = ResearchIndex.prose(p.text)
          guard !prose.isEmpty else { continue }
          if first[n] == nil { first[n] = pages.count }
          let index = Int32(pages.count)
          pages.append(Page(document: n, passage: p, prose: prose))
          for term in ResearchIndex.tokens(prose) {
            postings[term, default: []].append(index)
          }
        }
      }
      self.items = items
      self.pages = pages
      self.first = first
      self.postings = postings
      titles = items.map { ResearchIndex.tokens($0.title) }
      works = items.map { ResearchIndex.work($0) }
      identities = items.map(ResearchCarrier.titleKey)
      signatures = items.map { ResearchIndex.signature($0) }
    }
  }

  nonisolated let relations: ResearchRelations
  nonisolated let catalog: ResearchCatalog
  nonisolated let stats: Statistics
  nonisolated let segments: [Segment]
  nonisolated let guideCount: Int
  nonisolated let hints: [String: Set<String>]
  var vectors = [String: [Double]]()
  var expansions = [String: [String: String]]()
  var models = [NLLanguage: NLEmbedding]()
  var embedded = 0
  private init(_ segments: [Segment], catalog: ResearchCatalog, reused: Int, guides: Int, hints: [String: Set<String>]) {
    relations = ResearchRelations(segments.flatMap(\.items), catalog: catalog)
    self.catalog = catalog
    self.segments = segments
    self.guideCount = guides
    self.hints = hints
    stats = .init(
      documents: segments.reduce(0) { $0 + $1.items.count },
      passages: segments.reduce(0) { $0 + $1.pages.count },
      postings: segments.reduce(0) { n, s in n + s.postings.values.reduce(0) { $0 + $1.count } },
      reused: reused)
  }

  static func build(_ input: [Article], previous: ResearchIndex? = nil,
                    inspection: ResearchInspection = .init(),
                    confirmations: [ResearchCatalog.Confirmation] = []) async throws
    -> ResearchIndex
  {
    var buckets = Array(repeating: [Article](), count: 128)
    var seen = Set<String>()
    var guides = [Article]()
    let visible = input.filter { TopicSearch.eligible($0, includingGuides: true) && seen.insert($0.id).inserted }
    let catalog = try await ResearchCatalog.build(visible, source: inspection, confirmations: confirmations)
    for var item in visible {
      if ResearchNavigation.isGuide(item) {
        guides.append(item)
        continue
      }
      if let record = catalog.records[item.id] {
        // Only derived metadata changes. Keep the numbering of the original paragraphs.
        for i in record.omitted { item.sections[i - 1] = "" }
        if item.meta.subject.isEmpty, let subject = record.subject { item.meta.subject = subject }
        if let name = record.speaker { item.meta.speaker = name }
        if record.state == .blocked || record.state == .review { continue }
      }
      // Stable partition independent of scan order and Swift's per-process hash seed.
      let bucket =
        item.id.utf8.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) } % UInt32(buckets.count)
      buckets[Int(bucket)].append(item)
    }
    var built = [Int: Segment]()
    var reused = 0
    try await withThrowingTaskGroup(of: (Int, Segment).self) { group in
      var running = 0
      for i in buckets.indices {
        try Task.checkCancellation()
        let items = buckets[i].sorted { $0.id < $1.id }
        if let old = previous?.segments[i], old.items.count == items.count,
          zip(old.items, items).allSatisfy({ a, b in
            a.id == b.id && a.title == b.title && a.sections == b.sections && a.kind == b.kind
              && a.source == b.source && a.modified == b.modified
              && a.documents.map(\.path) == b.documents.map(\.path)
              && a.meta.episodeURL == b.meta.episodeURL && a.meta.agendaOrder == b.meta.agendaOrder
          })
        {
          // Reuse the postings only. Notes, permissions and other metadata must stay current.
          built[i] = Segment(reusing: old, items: items)
          reused += items.count
          continue
        }
        if running >= 8, let (key, value) = try await group.next() {
          built[key] = value
          running -= 1
        }
        group.addTask { (i, try Segment(items)) }
        running += 1
      }
      for try await (key, value) in group { built[key] = value }
    }
    try Task.checkCancellation()
    // A changed guide or permission must take effect even if every segment was reused.
    let hints = try ResearchNavigation.hints(guides, articles: buckets.flatMap { $0 })
    return ResearchIndex(buckets.indices.compactMap { built[$0] }, catalog: catalog, reused: reused,
                         guides: guides.count, hints: hints)
  }

  // The vault snapshot has already discarded YAML. Reuse its inspection and
  // the catalog's paragraph omissions rather than trusting blank Markdown.
  nonisolated var persistentCandidates: [Article] {
    segments.flatMap(\.items).filter { item in
      guard let record = catalog.records[item.id] else { return false }
      return !record.findings.contains(.limited) && record.role != .digest && record.role != .notes
    }
  }

  /// Keep only queryable text in the research window. Originals are reopened at approval time.
  static func vault(_ location: LibraryLocation, excluding hidden: Set<String>) async throws
    -> [Article]
  {
    try await vaultSnapshot(location, excluding: hidden).items
  }

  static func vaultSnapshot(_ location: LibraryLocation, excluding hidden: Set<String>) async throws
    -> (items: [Article], coverage: TopicSearch.Coverage)
  {
    var items = [Article]()
    let coverage = try await TopicSearch.visit(location, excluding: hidden, inspect: true) { item in
      guard TopicSearch.eligible(item, includingGuides: true) else { return }
      var copy = item
      copy.originals = [:]
      for n in copy.documents.indices { copy.documents[n].markdown = "" }
      items.append(copy)
    }
    return (items, coverage)
  }

  static func normalTitle(_ s: String) -> String {
    String(s.lowercased().filter { $0.isLetter || $0.isNumber })
  }
  static func work(_ a: Article) -> String {
    if let carrier = ResearchCarrier.identity(a) { return carrier }
    if let url = a.meta.episodeURL, let host = url.host(), !url.path.isEmpty {
      var key = host.lowercased() + url.path
      if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
        for part in components.queryItems ?? [] where !part.name.lowercased().hasPrefix("utm_") {
          key += "|" + part.name + "=" + (part.value ?? "")
        }
      }
      return key
    }
    let value = normalTitle(a.title)
    return value.isEmpty ? a.id : value
  }
  static func signature(_ item: Article) -> String {
    let sample = item.sections.prefix(12).joined(separator: " ").prefix(600)
    let s = normalTitle(String(sample))
    return s.count >= 160 ? s : item.id
  }

  /// Preserve section boundaries. Split long runs near sentence ends and overlap both sides.
  static func passages(_ item: Article) throws -> [Passage] {
    var parts = [Passage]()
    var start = 0
    var end = 0
    var buffer = ""
    func flush() {
      if !buffer.isEmpty {
        parts.append(.init(section: start, offset: 0, endSection: end, text: buffer))
      }
      buffer = ""
    }
    for (i, section) in item.sections.enumerated() {
      if section.isEmpty { flush(); continue }
      let size = section.count
      if !buffer.isEmpty && (buffer.count + size > 560 || section.hasPrefix("#")) { flush() }
      if size <= 560 {
        if buffer.isEmpty { start = i + 1 } else { buffer += "\n\n" }
        buffer += section
        end = i + 1
        continue
      }
      var tail = section[...]
      var offset = 0
      while !tail.isEmpty {
        try Task.checkCancellation()
        var prefix = tail.prefix(560)
        if prefix.endIndex < tail.endIndex,
          let boundary = prefix.dropFirst(320).lastIndex(where: { "。！？.!?\n".contains($0) })
        {
          prefix = prefix[...boundary]
        }
        parts.append(.init(section: i + 1, offset: offset, endSection: i + 1, text: String(prefix)))
        if prefix.endIndex == tail.endIndex { break }
        let step = prefix.count - 64
        tail = tail.dropFirst(step)
        offset += step
      }
    }
    flush()
    return parts
  }

  // A URL slug, an image caption or a transcript header must not win the passage ranking.
  // Keep the source unchanged so the reader can still inspect the original context.
  private static let markup = try! NSRegularExpression(
    pattern: #"!\[[^\]\n]*\]\([^)\n]*\)|\]\([^)\n]*\)|https?://[^\s]+|\[\[[^\]\n]+\]\]"#
  )
  static func prose(_ text: String) -> String {
    if !text.utf8.contains(91) && !text.utf8.contains(58) && !text.contains("：") { return text }
    let plain = markup.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    return plain.split(separator: "\n").filter { line in
      let head = line.prefix(24).trimmingCharacters(in: .whitespaces)
      return ![
        "- 所属会议", "- 视频链接", "- 所属播客", "- 原始链接", "- 发布时间", "- 字幕来源",
        "- 时长", "- 发言人", "- 收录时间", "- 议题小结与整理", "- 视频文件", "- 音频文件",
      ].contains { head.hasPrefix($0) }
    }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Latin words are matched on boundaries. Contiguous Han text also has overlapping bigrams.
  static func tokens(_ text: String) -> Set<String> {
    var terms = Set<String>()
    tokenize(text) { terms.insert($0) }
    return terms
  }

  static func tokenize(_ text: String, emit: (String) -> Void) {
    var word = ""
    var last: Unicode.Scalar?
    func finish() {
      if word.utf8.count >= 2 && word.utf8.count <= 64 { emit(word) }
      word = ""
    }
    for scalar in text.lowercased().unicodeScalars {
      switch scalar.value {
      case 0x3400...0x9fff, 0x20000...0x2fa1f, 0x3040...0x30ff:
        if !word.isEmpty { finish() }
        if let previous = last { emit(String(previous) + String(scalar)) }
        last = scalar
      case 97...122, 48...57:
        word.unicodeScalars.append(scalar)
        last = nil
      default:
        if scalar.value > 127 && scalar.properties.isAlphabetic {
          word.unicodeScalars.append(scalar)
        } else if !word.isEmpty {
          finish()
        }
        last = nil
      }
    }
    finish()
  }
}

extension ResearchIndex.Segment {
  init(reusing old: Self, items: [Article]) {
    self.items = items
    pages = old.pages
    first = old.first
    postings = old.postings
    titles = old.titles
    works = old.works
    identities = old.identities
    signatures = old.signatures
  }
}
