import CryptoKit
import Foundation

// Cache parsed source documents only. Reassemble tags and manifests on every scan.
enum LibraryIndex {
  static let documentCachePrefix = "doc5:"
  struct Record: Sendable {
    let inode:UInt64
    let digest: SHA256.Digest
    let date: Date
    let article: Article
  }

}

// Two-character grams cover short Chinese keywords. Always confirm actual matches.
// Long documents fall back to a scan rather than expanding the index without bound.
struct TextIndex: Sendable {
  private var postings = [UInt64: [Int]]()
  private var overflow = [Int]()
  private static func grams(_ text: String) -> Set<UInt64> {
    let scalars = text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current
    ).unicodeScalars
    var previous: UInt64?
    var keys = Set<UInt64>()
    for c in scalars {
      let n = UInt64(c.value)
      if let previous { keys.insert((previous << 32) | n) }
      previous = n
    }
    return keys
  }
  private var entries = [String: ([String], Set<UInt64>)]()
  private(set) var reused = 0
  init(_ articles: [Article], previous: TextIndex? = nil, disk:LibraryDiskIndex? = nil) throws {
    var budget = 4_000_000
    for (i, a) in articles.enumerated() {
      try Task.checkCancellation()
      guard budget > 0, a.sections.reduce(0, { $0 + $1.utf8.count }) < 65536 else {
        overflow.append(i)
        continue
      }
      let fields = a.searchableFields
      let grams: Set<UInt64>
      if let old = previous?.entries[a.id], old.0 == fields {
        grams = old.1
        reused += 1
      } else if let disk {
        let text=fields.joined(separator:"\n")
        let result=disk.cached("grams:"+text) { Self.grams(text) }
        grams=result.0
        if result.1 {reused+=1}
      } else {
        grams = Self.grams(fields.joined(separator: "\n"))
      }
      entries[a.id] = (fields, grams)
      budget -= grams.count
      for g in grams { postings[g, default: []].append(i) }
    }
  }
  func candidates(_ query: String) -> Set<Int>? {
    let keys = Self.grams(query)
    guard let rare = keys.min(by: { (postings[$0]?.count ?? 0) < (postings[$1]?.count ?? 0) })
    else { return nil }
    return Set(postings[rare] ?? []).union(overflow)
  }
}
