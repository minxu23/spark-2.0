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
    let title = editionTitle(weekly: weekly, stamp: stamp), earlier = earlierTitle(weekly: weekly, stamp: stamp)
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
    for issue in library.articles where issue.kind == kind {
      guard let issueStamp = editionStamp(issue.title, weekly: weekly) else {continue}
      for (candidate, original) in issue.originals {
        let text = issueStamp == stamp ? try? LibraryWriter.latest(library.location, path: candidate) : original
        guard let text, let edition = periodEdition(text, titled: issue.title, weekly: weekly, at: candidate, in: library,
                                                   stamp: issueStamp, calendar: calendar) else {continue}
        if issueStamp == stamp {return .alreadyExists}
        includePrior(edition.through ?? legacyCutoff(issue, stamp: issueStamp), items: edition.items)
      }
    }
    // The list may not know an edition under the old name yet, and the new name would not run into it.
    if let old = try? LibraryWriter.latest(library.location, path: LibraryWriter.earlierPeriodPath(library, weekly: weekly, stamp: stamp)),
       periodEdition(old, titled: earlier, weekly: weekly, at: LibraryWriter.earlierPeriodPath(library, weekly: weekly, stamp: stamp),
                     in: library, stamp: stamp, calendar: calendar) != nil {
      return .alreadyExists
    }
    let carryStart = previous.flatMap { issue in
      issue.hasCoverage ? calendar.dateInterval(of:weekly ? .weekOfYear : .day,for:issue.through)?.start : nil
    }
    let items = library.articles.compactMap { article -> (Article, Date)? in
      // As on the phone, what was written about a programme or a meeting is no news of the day.
      guard !folded.contains(article.id), !["简报", "报告"].contains(article.kind), weekly || !article.isAbout,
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
    let stem = String(path.dropLast(3)), folder = String(path[..<path.lastIndex(of: "/")!])
    let name = String(stem.dropFirst(folder.count + 1))
    func isEdition(_ candidate: String) -> Bool {
      guard let existing = try? LibraryWriter.latest(library.location, path: candidate) else { return false }
      return periodEdition(existing, titled: title, weekly: weekly, at: candidate, in: library, stamp: stamp, calendar: calendar) != nil
    }
    // One made before may bear any of the names of this edition, also one with `_2` from an earlier build.
    let there = (try? FileManager.default.contentsOfDirectory(atPath: library.location.folder.appendingPathComponent(folder).path)) ?? []
    if there.sorted().contains(where: { DistinctName.matches($0, stem: name) && isEdition(folder + "/" + $0) }) { return .alreadyExists }
    for candidate in DistinctName.candidates(stem, time: now, identity: text) {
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
      if isEdition(candidate) { return .alreadyExists }
      try checkAuthorization()
    }
    throw DistinctName.taken()
  }

  /// 「今日简报：2026年12月26日」, or 「周复盘：2026年12月21日」 for the week that begins that day.
  static func editionTitle(weekly: Bool, stamp: String) -> String {
    let d = stamp.split(separator: "-").compactMap { Int($0) }
    let name = weekly ? "周复盘：" : "今日简报："
    return d.count == 3 ? name + "\(d[0])年\(d[1])月\(d[2])日" : name + stamp
  }

  private static func earlierTitle(weekly: Bool, stamp: String) -> String {
    (weekly ? "本周复盘 " : "今日简报 ") + stamp
  }

  /// The day of an edition, as 2026-12-26, from a title of either form. Nil for any other title.
  static func editionStamp(_ title: String, weekly: Bool) -> String? {
    let old = weekly ? "本周复盘 " : "今日简报 "
    if title.hasPrefix(old) {
      let stamp = String(title.dropFirst(old.count))
      return stamp.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil ? stamp : nil
    }
    let new = weekly ? "周复盘：" : "今日简报："
    guard title.hasPrefix(new), let d = title.dropFirst(new.count).wholeMatch(of: /([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日/),
          let month = Int(d.2), let day = Int(d.3) else {return nil}
    return "\(d.1)-" + String(format: "%02d-%02d", month, day)
  }

  private static func periodStamp(_ start: Date, calendar: Calendar) -> String {
    let d = calendar.dateComponents([.year, .month, .day], from: start)
    return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
  }

  private static func periodEdition(
    _ original: String, titled title: String, weekly: Bool, at path: String, in library: LocalLibrary, stamp: String, calendar: Calendar
  ) -> (through: Date?, items: Substring?)? {
    let old = LibraryWriter.priorPeriodPath(library, weekly: weekly, title: earlierTitle(weekly: weekly, stamp: stamp))
    let legacy = path == old || (weekly && path == "output/复盘/" + (old as NSString).lastPathComponent)
    let current = [LibraryWriter.periodPath(library, weekly: weekly, stamp: stamp),
                   LibraryWriter.earlierPeriodPath(library, weekly: weekly, stamp: stamp)].contains { canonical in
      let name = ((canonical as NSString).lastPathComponent as NSString).deletingPathExtension
      return (path as NSString).deletingLastPathComponent == (canonical as NSString).deletingLastPathComponent
        && DistinctName.matches((path as NSString).lastPathComponent, stem: name)
    }
    guard legacy || current else {return nil}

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
    let carrier = ResearchCarrier.identity(focus)
    let others = items.filter {
      $0.id != focus.id && !ContentRelations.isMeetingPaper(focus, $0)
        && TopicSearch.eligible($0) && ResearchInspection.access($0) != .withheld
        && ($0.documents.isEmpty || ReviewPermission.forArticle($0,localLibrary:true) == .modelAllowed)
        && (carrier == nil || ResearchCarrier.identity($0) != carrier)
    }
    let seeds = await LocalTasks.evidence(query, items: others)
    let topics = ResearchConcept.keys(focus)
    var shared = [String:[String]]()
    if !topics.isEmpty {
      for item in others {
        if Task.isCancelled { return [] }
        let common = topics.intersection(ResearchConcept.keys(item)).sorted()
        if !common.isEmpty { shared[item.id] = common }
      }
    }
    let matches = others.filter { shared[$0.id] != nil }.sorted {
      let a = shared[$0.id]?.count ?? 0, b = shared[$1.id]?.count ?? 0
      return a == b ? $0.id < $1.id : a > b
    }
    func unique(_ candidates: [Article], semantic: Bool) -> [Related] {
      var seen = Set<String>(), output = [Related]()
      for item in candidates {
        guard seen.insert(ResearchCarrier.identity(item) ?? item.id).inserted else { continue }
        let reason = shared[item.id].map { "共同概念 " + $0.prefix(3).joined(separator:"、") }
          ?? (semantic ? "标题与摘要语义相近" : "标题或正文含共同关键词")
        output.append(Related(item:item, reason:reason))
        if output.count == 5 { break }
      }
      return output
    }
    let fallback = unique(matches + seeds, semantic:false)
    guard semantic, let lang = NLLanguageRecognizer.dominantLanguage(for: query),
      let model = NLEmbedding.sentenceEmbedding(for: lang),
      let v = model.vector(for: query)
    else { return fallback }
    var ranked = [(Article, Double)]()
    let pool = Array(matches.prefix(40)) + seeds + others.prefix(250).filter { item in !seeds.contains { $0.id == item.id } }
    for item in pool {
      if Task.isCancelled { return [] }
      guard let u = model.vector(for: String((item.title + " " + item.summary).prefix(400))) else {
        continue
      }
      let score = zip(u, v).reduce(0.0) { $0 + $1.0 * $1.1 }
      let norm = sqrt(u.reduce(0) { $0 + $1 * $1 } * v.reduce(0) { $0 + $1 * $1 })
      if norm > 0 && score / norm > 0.35 && (shared[item.id] != nil || seeds.contains { $0.id == item.id } || score / norm > 0.65) {
        ranked.append((item, score / norm + (shared[item.id] == nil ? 0 : 0.2)))
      }
    }
    return ranked.isEmpty
      ? fallback : unique(ranked.sorted { $0.1 > $1.1 }.map(\.0) + matches, semantic:true)
  }
}
