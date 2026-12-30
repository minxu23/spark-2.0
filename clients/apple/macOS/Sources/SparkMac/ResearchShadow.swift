import Foundation
import SQLite3

extension ResearchIndex {
  /// Opt-in benchmark over the same immutable, permission-filtered passage snapshot.
  /// Every leg has the same candidate cap. No vector model downloads or persistent index.
  nonisolated func shadow(_ queries: [String], limit: Int = 80) throws -> [[Hit]] {
    guard limit > 0, !queries.isEmpty else { return queries.map { _ in [] } }
    var db: OpaquePointer?
    guard sqlite3_open(":memory:", &db) == SQLITE_OK else {
      sqlite3_close(db)
      throw ShadowError.unavailable
    }
    defer { sqlite3_close(db) }
    func check(_ result: Int32) throws {
      guard result == SQLITE_OK else { throw ShadowError.unavailable }
    }
    try check(sqlite3_exec(db, """
      PRAGMA temp_store=MEMORY;
      CREATE VIRTUAL TABLE pages USING fts5(title,body,content='',detail=full);
      BEGIN;
      """, nil, nil, nil))
    var insert: OpaquePointer?
    try check(sqlite3_prepare_v2(db, "INSERT INTO pages(title,body) VALUES(?,?)", -1, &insert, nil))
    defer { sqlite3_finalize(insert) }
    func bind(_ stmt: OpaquePointer?, _ i: Int32, _ value: String) throws {
      try check(sqlite3_bind_text(stmt, i, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
    }
    var references = [(Int,Int)]()
    for (i,s) in segments.enumerated() {
      func words(_ text:String) -> String {
        var line = ""
        Self.tokenize(text) { line += $0+" " }
        return line
      }
      let titles = s.items.map { words($0.title) }
      for (j,p) in s.pages.enumerated() {
        try Task.checkCancellation()
        try bind(insert,1,titles[p.document])
        try bind(insert,2,words(p.prose))
        guard sqlite3_step(insert) == SQLITE_DONE else { throw ShadowError.unavailable }
        try check(sqlite3_reset(insert))
        references.append((i,j))
      }
    }
    try check(sqlite3_exec(db, "COMMIT",nil,nil,nil))
    var select: OpaquePointer?
    try check(sqlite3_prepare_v2(db, """
      SELECT rowid,bm25(pages,3,1) FROM pages WHERE pages MATCH ? ORDER BY 2,1
      """,-1,&select,nil))
    defer { sqlite3_finalize(select) }
    return try queries.map { query in
      let tokens = Self.tokens(query).sorted()
      guard !tokens.isEmpty else { return [] }
      try bind(select,1,tokens.map { "\""+$0+"\"" }.joined(separator:" OR "))
      var found = [Hit](), used = Set<String>()
      while found.count < limit {
        try Task.checkCancellation()
        let step = sqlite3_step(select)
        if step == SQLITE_DONE { break }
        guard step == SQLITE_ROW else { throw ShadowError.unavailable }
        let ref = Int(sqlite3_column_int64(select,0))-1
        guard references.indices.contains(ref) else { throw ShadowError.unavailable }
        let (i,j) = references[ref]
        let s = segments[i], p = s.pages[j]
        let work = s.works[p.document]
        guard used.insert(work).inserted else { continue }
        found.append(Hit(article:s.items[p.document],passage:p.passage,
                         score:-sqlite3_column_double(select,1),similarity:nil,matched:[],work:work))
      }
      try check(sqlite3_reset(select))
      return found
    }
  }

  enum ShadowError: Error { case unavailable }

  /// Interleave one previously unseen work per lane. This is a challenger
  /// for the offline benchmark only, with the same final reading budget.
  static func interleave(_ lanes:[[Hit]], limit:Int = 80) -> [Hit] {
    guard limit > 0 else { return [] }
    var positions = Array(repeating:0,count:lanes.count)
    var seen = Set<String>(), result = [Hit]()
    while result.count < limit {
      let before = result.count
      for i in lanes.indices {
        let lane = lanes[i]
        while positions[i] < min(limit,lane.count) {
          let hit = lane[positions[i]]
          positions[i] += 1
          guard seen.insert(hit.work).inserted else { continue }
          result.append(hit)
          if result.count == limit { return result }
          break
        }
      }
      if before == result.count { break }
    }
    return result
  }

  /// Reciprocal rank fusion, with a single vote per work per leg.
  static func fuse(_ lanes:[[Hit]], limit:Int = 80) -> [Hit] {
    var scores = [String:Double](), first = [String:Hit](), order = [String]()
    for lane in lanes {
      var seen = Set<String>()
      for (position,hit) in lane.prefix(max(0,limit)).enumerated() where seen.insert(hit.work).inserted {
        if first[hit.work] == nil { first[hit.work] = hit; order.append(hit.work) }
        scores[hit.work,default:0] += 1 / Double(61+position)
      }
    }
    return order.sorted { scores[$0,default:0] > scores[$1,default:0] }
      .prefix(max(0,limit)).compactMap { first[$0] }
  }
}
