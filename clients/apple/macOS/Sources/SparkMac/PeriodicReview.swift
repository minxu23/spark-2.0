import Foundation
import NaturalLanguage

enum PeriodicReview {
  static func generate(
    _ library: LocalLibrary, weekly: Bool, now: Date = Date(), folded: Set<String> = []
  ) throws -> Bool {
    let calendar = Calendar.current
    guard let period = calendar.dateInterval(of: weekly ? .weekOfYear : .day, for: now) else {
      return false
    }
    let items = library.articles.filter { article in
      guard !folded.contains(article.id), !["简报", "报告"].contains(article.kind),
        let date = article.modified
      else { return false }
      return date >= period.start && date <= now
    }
    guard !items.isEmpty else { return false }
    let kind = weekly ? "报告" : "简报"
    let d = calendar.dateComponents([.year, .month, .day], from: period.start)
    let stamp = String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
    let title = (weekly ? "本周复盘 " : "今日简报 ") + stamp
    let path = LibraryWriter.path(library, kind: kind, title: title, key: "period." + title)
    let groups = Dictionary(grouping: items, by: \.kind)
    let sections = groups.keys.sorted().map { key in
      let entries = (groups[key] ?? []).prefix(30).map { x in
        "### " + String(x.title.prefix(160)) + "\n\n" + String(x.summary.prefix(300)) + "\n\n来源　"
          + (x.documents.first?.path ?? x.source)
      }
      return "## " + key + "\n\n" + entries.joined(separator: "\n\n")
    }
    let text = LibraryWriter.document(
      title, kind: kind, source: "本机摘录",
      body: "本期共 \(items.count) 篇，每类列出最近 30 篇。\n\n" + sections.joined(separator: "\n\n"))
    return try LibraryWriter.write(library.location, path: path, text: text, deduplicate: true)
  }

  struct Related: Identifiable,Sendable {
    let item:Article
    let reason:String
    var id:String {item.id}
  }
  static func related(_ focus: Article, in items: [Article],semantic:Bool=true) async -> [Related] {
    let query = String((focus.title + " " + focus.summary).prefix(400))
    let others = items.filter { $0.id != focus.id }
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
