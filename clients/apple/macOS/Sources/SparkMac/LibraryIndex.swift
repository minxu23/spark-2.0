import CryptoKit
import Foundation

// Keeps parsed source documents while the app runs. Tags and manifests are assembled again on every scan.
enum LibraryIndex {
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
      if let previous {
        // Lossy buckets hide literal character pairs. Collisions only add candidates:
        // LocalLibrary.matching always checks the current text.
        keys.insert((((previous << 32) | n) &* 0x9E3779B97F4A7C15) >> 48)
      }
      previous = n
    }
    return keys
  }
  private var entries = [String: ([String], Set<UInt64>)]()
  private(set) var reused = 0
  init(_ articles: [Article], previous: TextIndex? = nil, snapshot: SearchSnapshot? = nil) throws {
    let stored = snapshot?.read() ?? [:]
    var next = [String: Data]()
    var dirty = false
    var budget = 4_000_000
    for (i, a) in articles.enumerated() {
      try Task.checkCancellation()
      guard budget > 0, a.sections.reduce(0, { $0 + $1.utf8.count }) < 65536 else {
        overflow.append(i)
        continue
      }
      let fields = a.searchableFields
      let text = fields.joined(separator: "\n")
      let key = snapshot.map { _ in SearchSnapshot.key(text) }
      let grams: Set<UInt64>
      if let old = previous?.entries[a.id], old.0 == fields {
        grams = old.1
        reused += 1
      } else if let key, let bytes = stored[key], bytes.count.isMultiple(of: 8), bytes.count <= 4_000_000 * 8 {
        grams = bytes.withUnsafeBytes { buffer in
          Set(stride(from: 0, to: buffer.count, by: 8).map { buffer.loadUnaligned(fromByteOffset: $0, as: UInt64.self) })
        }
        reused += 1
      } else {
        grams = Self.grams(text)
      }
      if let key {
        if let existing = stored[key] { next[key] = existing }
        else {
          next[key] = Array(grams).withUnsafeBytes { Data($0) }
          dirty = true
        }
      }
      entries[a.id] = (fields, grams)
      budget -= grams.count
      for g in grams { postings[g, default: []].append(i) }
    }
    if dirty || stored.count != next.count { snapshot?.write(next, replacing: stored) }
  }
  func candidates(_ query: String) -> Set<Int>? {
    let keys = Self.grams(query)
    guard let rare = keys.min(by: { (postings[$0]?.count ?? 0) < (postings[$1]?.count ?? 0) })
    else { return nil }
    return Set(postings[rare] ?? []).union(overflow)
  }
}
