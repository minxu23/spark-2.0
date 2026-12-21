import Darwin
import Foundation
import NaturalLanguage

enum PeriodicReview {
  enum Outcome { case published, alreadyExists, noContent }

  static func generate(
    _ library: LocalLibrary, weekly: Bool, now: Date = Date(), folded: Set<String> = [],
    through: Date? = nil, calendar: Calendar = .current,
    checkAuthorization: @escaping () throws -> Void = {}
  ) throws -> Bool {
    try generateIssue(library, weekly: weekly, now: now, folded: folded, through: through,
                      calendar: calendar, checkAuthorization: checkAuthorization) == .published
  }

  static func generateIssue(
    _ library: LocalLibrary, weekly: Bool, now: Date, folded: Set<String>,
    through: Date? = nil, calendar: Calendar,
    checkAuthorization: @escaping () throws -> Void
  ) throws -> Outcome {
    try checkAuthorization()
    let cutoff = through ?? now
    guard let period = calendar.dateInterval(of: weekly ? .weekOfYear : .day, for: cutoff) else {
      return .noContent
    }
    let kind = weekly ? "报告" : "简报"
    let stamp = periodStamp(period.start, calendar: calendar)
    let titlePrefix = weekly ? "本周复盘 " : "今日简报 "
    let title = titlePrefix + stamp
    let path = LibraryWriter.periodPath(library, weekly: weekly, stamp: stamp)
    var covered = Set<String>()
    var previous: (through: Date, hasCoverage: Bool)?
    func includePrior(_ through: Date?, items: Substring?) {
      guard let through, through < period.start else {return}
      if let items {covered.formUnion(items.split(separator: " ").map(String.init))}
      if through > (previous?.through ?? .distantPast) {previous = (through,items != nil)}
    }
    func legacyCutoff(_ issue: Article, stamp: String) -> Date? {
      Article.contentDate(["date":stamp],"").flatMap { day in
        guard let collected = BriefScope.arrival(issue),
              calendar.dateInterval(of:weekly ? .weekOfYear : .day,for:day)?.contains(collected) == true
        else {return nil}
        return collected
      }
    }
    for issue in library.articles where issue.kind == kind && issue.title.hasPrefix(titlePrefix) {
      let issueStamp = String(issue.title.dropFirst(titlePrefix.count))
      guard issueStamp.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else {continue}
      for (candidate, original) in issue.originals {
        let text = issueStamp == stamp ? try? LibraryWriter.latest(library.location, path: candidate) : original
        guard let text, let edition = periodEdition(text, weekly: weekly, at: candidate, in: library, stamp: issueStamp,
                                                   calendar: calendar) else {continue}
        if issueStamp == stamp {return .alreadyExists}
        includePrior(edition.through ?? legacyCutoff(issue, stamp: issueStamp), items: edition.items)
      }
    }
    let carryStart = previous.flatMap { issue in
      issue.hasCoverage ? calendar.dateInterval(of:weekly ? .weekOfYear : .day,for:issue.through)?.start : nil
    }
    let items = library.articles.compactMap { article -> (Article, Date)? in
      guard !folded.contains(article.id), !["简报", "报告"].contains(article.kind),
        let date = BriefScope.arrival(article), date <= cutoff else {return nil}
      let eligible = carryStart.map {date >= $0} ?? previous.map {date > $0.through} ?? (date >= period.start)
      guard eligible, !covered.contains(LibraryWriter.hash(article.id)) else {return nil}
      return (article,date)
    }.sorted { $0.1 > $1.1 }.map(\.0)
    guard !items.isEmpty else { return .noContent }
    let groups = Dictionary(grouping: items, by: \.kind)
    var listed = [String]()
    let sections = groups.keys.sorted().map { key in
      let entries = (groups[key] ?? []).prefix(30).map { x in
        listed.append(LibraryWriter.hash(x.id))
        let source = x.documents.first.map { ReviewReport.link(to:$0.path,from:path) } ?? x.source
        return "### " + String(x.title.prefix(160)) + "\n\n" + String(x.summary.prefix(300)) + "\n\n" + source
      }
      return "## " + key + "\n\n" + entries.joined(separator: "\n\n")
    }
    let generated = calendar.dateComponents([.year,.month,.day,.hour,.minute],from:now)
    let time = String(format:"%d年%d月%d日 %02d:%02d",generated.year ?? 0,generated.month ?? 0,
                      generated.day ?? 0,generated.hour ?? 0,generated.minute ?? 0)
    let document = LibraryWriter.document(
      title, kind: kind, source: "本机摘录",
      body: "生成时间：\(time)。本期共 \(items.count) 篇，每类列出最近 30 篇。\n\n" + sections.joined(separator: "\n\n"),
      published: now.ISO8601Format())
    let text = "---\nspark_period_through: \(cutoff.timeIntervalSince1970)\nspark_period_items: "
      + listed.joined(separator:" ") + "\n" + document.dropFirst(4)
    let stem = String(path.dropLast(3))
    var number = 1
    while true {
      let candidate = number == 1 ? path : "\(stem)_\(number).md"
      var nameTaken = false
      do {
        if try LibraryWriter.write(library.location, path: candidate, text: text, deduplicate: true,
                                   rename: .init { directory, stage, destination in
          try checkAuthorization()
          let result = try LibraryWriter.Exchange.exclusive.perform(directory,stage,destination)
          nameTaken = result != 0 && errno == EEXIST
          return result
        }) {return .published}
      } catch is LibraryWriter.Failure where nameTaken || LibraryWriter.occupied(library.location, candidate) {
        // An occupied path may also be a directory or a link. Never follow it.
      }
      if let existing = try? LibraryWriter.latest(library.location, path: candidate),
         periodEdition(existing, weekly: weekly, at: candidate, in: library, stamp: stamp, calendar: calendar) != nil {
        return .alreadyExists
      }
      try checkAuthorization()
      number += 1
    }
  }

  private static func periodStamp(_ start: Date, calendar: Calendar) -> String {
    let d = calendar.dateComponents([.year, .month, .day], from: start)
    return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
  }

  private static func periodEdition(
    _ original: String, weekly: Bool, at path: String, in library: LocalLibrary, stamp: String, calendar: Calendar
  ) -> (through: Date?, items: Substring?)? {
    let title = (weekly ? "本周复盘 " : "今日简报 ") + stamp
    let old = LibraryWriter.priorPeriodPath(library, weekly: weekly, title: title)
    let legacy = path == old || (weekly && path == "output/复盘/" + (old as NSString).lastPathComponent)
    let canonical = LibraryWriter.periodPath(library, weekly: weekly, stamp: stamp)
    let stem = String(canonical.dropLast(3))
    let numbered = path.hasPrefix(stem) && path.dropFirst(stem.count).wholeMatch(of: /_[0-9]+\.md/) != nil
    guard legacy || path == canonical || numbered else {return nil}

    let text = original.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
      .replacingOccurrences(of: "\r\n", with: "\n")
    guard text.hasPrefix("---\n"), let end = text.dropFirst(3).range(of: "\n---\n") else {return nil}
    let header = text[..<end.lowerBound].split(separator: "\n")
    func field(_ key: String) -> Substring? {
      let prefix = key + ":"
      return header.first { $0.hasPrefix(prefix) }.map {
        $0.dropFirst(prefix.count).drop(while: \.isWhitespace)
      }
    }
    guard field("title") == "\"\(title)\"", field("kind") == (weekly ? "\"报告\"" : "\"简报\""),
          field("source") == "\"本机摘录\"" else {return nil}
    let items = field("spark_period_items")
    if let raw = field("spark_period_through") {
      guard let seconds = Double(raw), seconds.isFinite, items != nil else {return nil}
      let through = Date(timeIntervalSince1970: seconds)
      guard let issue = calendar.dateInterval(of: weekly ? .weekOfYear : .day, for: through),
            periodStamp(issue.start, calendar: calendar) == stamp else {return nil}
      return (through, items)
    }
    // The hashed legacy edition predates both period fields.
    let intro = text[end.upperBound...].drop(while: \.isNewline)
    guard legacy, items == nil,
          intro.hasPrefix("# \(title)\n\n本期共 "),
          intro.contains(" 篇，每类列出最近 30 篇。") else {return nil}
    return (nil, nil)
  }

  struct Related: Identifiable,Sendable {
    let item:Article
    let reason:String
    var id:String {item.id}
  }
  static func related(_ focus: Article, in items: [Article],semantic:Bool=true) async -> [Related] {
    let query = String((focus.title + " " + focus.summary).prefix(400))
    let others = items.filter { $0.id != focus.id && !ContentRelations.isMeetingPaper(focus, $0) }
    let seeds = await LocalTasks.evidence(query, items: others)
    let fallback = seeds.prefix(5).map { Related(item:$0,reason:"标题或正文含共同关键词") }
    guard semantic, let lang = NLLanguageRecognizer.dominantLanguage(for: query),
      let model = NLEmbedding.sentenceEmbedding(for: lang),
      let v = model.vector(for: query)
    else { return fallback }
    var ranked = [(Article, Double)]()
    let pool = seeds + others.prefix(250).filter { item in !seeds.contains { $0.id == item.id } }
    for item in pool {
      if Task.isCancelled { return [] }
      guard let u = model.vector(for: String((item.title + " " + item.summary).prefix(400))) else {
        continue
      }
      let score = zip(u, v).reduce(0.0) { $0 + $1.0 * $1.1 }
      let norm = sqrt(u.reduce(0) { $0 + $1 * $1 } * v.reduce(0) { $0 + $1 * $1 })
      if norm > 0 && score / norm > 0.35 { ranked.append((item, score / norm)) }
    }
    return ranked.isEmpty
      ? fallback : ranked.sorted { $0.1 > $1.1 }.prefix(5).map { Related(item:$0.0,reason:"标题与摘要语义相近") }
  }
}
