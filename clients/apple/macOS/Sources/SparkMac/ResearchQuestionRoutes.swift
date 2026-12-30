import Foundation

extension ResearchIndex {
  /// A question about the provenance or validity of a result may use none of
  /// the parent topic's vocabulary. Give it a title-only route. Admission
  /// still requires an actual passage from an eligible article.
  nonisolated func questionTitles(_ phrases: [String], limit: Int = 80) throws -> [Hit] {
    guard limit > 0 else { return [] }
    let noise: Set<String> = ["the","and","of","in","is","on","or","for","an","by","with","from","to","at","as","are","was","under","how"]
    let groups = phrases.map { Self.tokens($0).subtracting(noise) }.filter { !$0.isEmpty }
    let vocabulary = groups.reduce(into: Set<String>()) { $0.formUnion($1) }
    guard !vocabulary.isEmpty else { return [] }
    var counts = [String:Int]()
    var rows = [(Int,Int,Set<String>)]()
    for (i,s) in segments.enumerated() {
      try Task.checkCancellation()
      for (j,title) in s.titles.enumerated() where s.first[j] != nil {
        let shared = title.intersection(vocabulary)
        if shared.isEmpty { continue }
        rows.append((i,j,shared))
        for term in shared { counts[term,default:0] += 1 }
      }
    }
    let n = Double(stats.documents + 1)
    // A one-document library can still contain an exact title match.
    let weights = counts.mapValues { max(1/n,log(n / Double(1+$0))) }
    var result = [Hit]()
    for (i,j,shared) in rows {
      let segment = segments[i]
      guard let first = segment.first[j] else { continue }
      let best = groups.map { group in
        let overlap = group.intersection(shared)
        guard overlap.count >= 2 || (overlap.count == 1 && group.count == 1) else { return 0.0 }
        return overlap.sorted().reduce(0.0) { $0 + (weights[$1] ?? 0) } / sqrt(Double(group.count))
      }.max() ?? 0
      guard best > 0 else { continue }
      result.append(Hit(article:segment.items[j],passage:segment.pages[first].passage,score:best,
                        similarity:nil,matched:[],work:segment.works[j]))
    }
    result.sort { $0.score == $1.score ? $0.article.id < $1.article.id : $0.score > $1.score }
    var seen = Set<String>()
    var selected = [Hit]()
    for hit in result where seen.insert(hit.work).inserted {
      selected.append(hit)
      if selected.count == limit { break }
    }
    return selected
  }
}
