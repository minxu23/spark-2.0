import Accelerate
import CryptoKit
import Darwin
import Foundation
import NaturalLanguage
import SparkCore
import SQLite3

/// Pluggable local embedding backend. Default runs fully offline with zero downloads.
protocol BrainEmbedder: Sendable {
    var modelKey: String { get }
    func embed(_ text: String, language: NLLanguage) async -> [Float]?
}

/// Offline hybrid embedder: uses Apple's `NLEmbedding` when available and falls back to
/// deterministic concept-hashed bag vectors so cross-lingual concept aliases share dimensions.
actor LocalBrainEmbedder: BrainEmbedder {
    private var models = [NLLanguage:NLEmbedding]()
    private var unavailable = Set<NLLanguage>()

    private func model(_ language: NLLanguage) -> NLEmbedding? {
        if let existing = models[language] { return existing }
        guard !unavailable.contains(language) else { return nil }
        guard let loaded = NLEmbedding.sentenceEmbedding(for:language) else {
            unavailable.insert(language)
            return nil
        }
        models[language] = loaded
        return loaded
    }

    let modelKey = "local-concept-v1"
    static let conceptDim = 128

    func embed(_ text: String, language: NLLanguage) async -> [Float]? {
        var vector = [Float](repeating: 0, count: Self.conceptDim)
        let concepts = ResearchConcept.matches(text)
        for key in concepts.keys.sorted() {
            let h = Self.bucket("concept:" + key, mod: Self.conceptDim)
            vector[h] += 2.5
        }
        // Add word/bigram hash features for lexical overlap in the same dense space.
        var tokenCount = 0
        ResearchIndex.tokenize(text) { token in
            let h = Self.bucket("tok:" + token, mod: Self.conceptDim)
            vector[h] += 1.0
            tokenCount += 1
        }
        if let sentence = model(language),
           let dense = sentence.vector(for: String(text.prefix(240))), !dense.isEmpty {
            // Project system sentence vector deterministically into the same bucket width so
            // all stored vectors remain comparable with `vDSP_dotpr`.
            for (i, v) in dense.enumerated() {
                vector[i % Self.conceptDim] += Float(v)
            }
        }
        guard tokenCount > 0 || !concepts.isEmpty else { return nil }
        return Self.normalize(vector)
    }

    private static func bucket(_ text: String, mod: Int) -> Int {
        var hash: UInt64 = 14695981039346656037
        for b in text.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        return Int(hash % UInt64(mod))
    }

    static func normalize(_ input: [Float]) -> [Float]? {
        var normSq: Float = 0
        vDSP_dotpr(input, 1, input, 1, &normSq, vDSP_Length(input.count))
        let norm = sqrt(normSq)
        guard norm > 0 else { return nil }
        var scale = 1.0 / norm
        var out = [Float](repeating: 0, count: input.count)
        vDSP_vsmul(input, 1, &scale, &out, 1, vDSP_Length(input.count))
        return out
    }
}

/// Optional local Ollama embedding backend (e.g. `qwen3-embedding`).
struct OllamaBrainEmbedder: BrainEmbedder {
    let model: String
    var modelKey: String { "ollama:" + model }

    func embed(_ text: String, language: NLLanguage) async -> [Float]? {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !model.lowercased().contains("cloud"),
              let url = URL(string: "http://127.0.0.1:11434/api/embed") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONSerialization.data(withJSONObject: ["model": model, "input": String(text.prefix(1000))]) else {
            return nil
        }
        req.httpBody = body
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let embeddings = json["embeddings"] as? [[Double]],
              let first = embeddings.first, !first.isEmpty else { return nil }
        return LocalBrainEmbedder.normalize(first.map(Float.init))
    }
}

/// Persistent SQLite FTS5 + Accelerate dense vector hybrid index for Spark Brain.
/// Enforces immediate cascading purge whenever a document is deleted, folded, or loses permission.
actor BrainPersistentIndex {
    struct SyncReport: Sendable, Equatable {
        let added: Int
        let updated: Int
        let reused: Int
        let purged: Int
        let totalDocuments: Int
        let totalPassages: Int
    }

    struct HybridHit: Sendable, Equatable {
        let docID: String
        let title: String
        let workKey: String
        let originKey: String?
        let section: Int
        let endSection: Int
        let charOffset: Int
        let snippet: String
        let score: Double
        let lanes: [String]
        let relatedDocIDs: [String]
        let provenance: BrainDocumentProvenance
    }

    let folder: URL
    let databaseName: String
    private let embedder: any BrainEmbedder
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static let schema = """
        CREATE TABLE IF NOT EXISTS brain_sync(id INTEGER PRIMARY KEY, epoch INTEGER);
        INSERT OR IGNORE INTO brain_sync VALUES (1,0);
        CREATE TABLE IF NOT EXISTS documents(
          doc_id TEXT PRIMARY KEY,
          revision TEXT NOT NULL,
          work_key TEXT NOT NULL,
          origin_key TEXT,
          title TEXT NOT NULL,
          provenance_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS docs_origin ON documents(origin_key);
        CREATE INDEX IF NOT EXISTS docs_work ON documents(work_key);
        CREATE TABLE IF NOT EXISTS passages(
          passage_id INTEGER PRIMARY KEY AUTOINCREMENT,
          doc_id TEXT NOT NULL,
          section INTEGER NOT NULL,
          end_section INTEGER NOT NULL,
          char_offset INTEGER NOT NULL,
          prose TEXT NOT NULL,
          raw_text TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS passages_doc ON passages(doc_id);
        CREATE VIRTUAL TABLE IF NOT EXISTS passages_fts USING fts5(
          title_tokens, body_tokens, tokenize='unicode61'
        );
        CREATE TABLE IF NOT EXISTS passage_vectors(
          passage_id INTEGER PRIMARY KEY,
          lang TEXT NOT NULL,
          dim INTEGER NOT NULL,
          vector BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS checked_events(
          scope_space TEXT NOT NULL,
          archive_id TEXT NOT NULL,
          doc_id TEXT NOT NULL,
          revision TEXT NOT NULL,
          proposal_json TEXT,
          checked_at REAL NOT NULL,
          PRIMARY KEY(scope_space, archive_id, doc_id, revision)
        ) WITHOUT ROWID;
        """

    init(folder: URL, databaseName: String = "brain_hybrid.sqlite3", embedder: any BrainEmbedder = LocalBrainEmbedder()) {
        self.folder = folder
        self.databaseName = databaseName
        self.embedder = embedder
    }

    private func open<T>(_ action: (OpaquePointer) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard folder.isFileURL, let resolved = realpath(folder.path, nil) else {
            throw ResearchFailure("持久混合索引目录不可用。")
        }
        defer { free(resolved) }
        let path = String(cString: resolved) + "/" + databaseName
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        defer { if let handle { sqlite3_close(handle) } }
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw ResearchFailure("无法打开持久混合索引数据库。")
        }
        chmod(path, 0o600)
        sqlite3_busy_timeout(handle, 2000)
        try Self.exec(handle, Self.schema)
        return try action(handle)
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            let message = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown"
            throw ResearchFailure("混合索引执行失败：\(message)")
        }
    }

    private static func prepare<T>(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        defer { if let stmt { sqlite3_finalize(stmt) } }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let message = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown"
            throw ResearchFailure("混合索引预处理失败：\(message)")
        }
        return try body(stmt)
    }

    private static func bind(_ stmt: OpaquePointer, index: Int32, text: String?) {
        if let text {
            sqlite3_bind_text(stmt, index, text, -1, transient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private static func bindBlob(_ stmt: OpaquePointer, index: Int32, floats: [Float]) {
        _ = floats.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(raw.count), transient)
        }
    }

    private static func readFloats(stmt: OpaquePointer, column: Int32, dim: Int) -> [Float]? {
        guard let ptr = sqlite3_column_blob(stmt, column) else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, column))
        guard byteCount == dim * MemoryLayout<Float>.size else { return nil }
        var values = [Float](repeating: 0, count: dim)
        values.withUnsafeMutableBytes { dest in
            dest.copyMemory(from: UnsafeRawBufferPointer(start: ptr, count: byteCount))
        }
        return values
    }

    static func ftsTokens(_ text: String, aliases: Bool = true) -> String {
        var items = [String]()
        var seen = Set<String>()
        ResearchIndex.tokenize(text) { token in
            if seen.insert(token).inserted { items.append(token) }
        }
        guard aliases else { return items.joined(separator: " ") }
        let matches = ResearchConcept.matches(text)
        for key in matches.keys.sorted() {
            guard let group = matches[key] else { continue }
            for form in group {
                ResearchIndex.tokenize(form) { token in
                    if seen.insert(token).inserted { items.append(token) }
                }
            }
        }
        return items.joined(separator: " ")
    }

    private static func detectLanguage(_ text: String) -> NLLanguage {
        let han = text.unicodeScalars.filter { (0x3400...0x9fff).contains($0.value) }.count
        return han > 4 ? .simplifiedChinese : .english
    }

    private static func purgeDoc(_ db: OpaquePointer, docID: String) throws {
        var ids = [Int64]()
        try prepare(db, "SELECT passage_id FROM passages WHERE doc_id = ?") { stmt in
            bind(stmt, index: 1, text: docID)
            while sqlite3_step(stmt) == SQLITE_ROW { ids.append(sqlite3_column_int64(stmt, 0)) }
        }
        for pid in ids {
            try prepare(db, "DELETE FROM passages_fts WHERE rowid = ?") { stmt in
                sqlite3_bind_int64(stmt, 1, pid)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("撤销索引失败。") }
            }
            try prepare(db, "DELETE FROM passage_vectors WHERE passage_id = ?") { stmt in
                sqlite3_bind_int64(stmt, 1, pid)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("撤销索引失败。") }
            }
        }
        try prepare(db, "DELETE FROM passages WHERE doc_id = ?") { stmt in
            bind(stmt, index: 1, text: docID)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("撤销索引失败。") }
        }
        try prepare(db, "DELETE FROM documents WHERE doc_id = ?") { stmt in
            bind(stmt, index: 1, text: docID)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("撤销索引失败。") }
        }
        try prepare(db, "DELETE FROM checked_events WHERE doc_id = ?") { stmt in
            bind(stmt, index: 1, text: docID)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("撤销索引失败。") }
        }
    }

    enum SyncMode { case snapshot, delta }
    enum Recall { case literal, expanded, vector, hybrid }

    private static func epoch(_ db: OpaquePointer) throws -> Int64 {
        try prepare(db, "SELECT epoch FROM brain_sync WHERE id=1") { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw ResearchFailure("无法读取索引代次。") }
            return sqlite3_column_int64(stmt, 0)
        }
    }

    /// Missing IDs expire only on a full snapshot. Explicit denials win even on a page.
    func sync(articles: [Article], hidden: Set<String> = [], mode: SyncMode = .snapshot) async throws -> SyncReport {
        let counts = Dictionary(grouping: articles, by: \.id)
        let allowed = articles.filter {
            counts[$0.id]?.count == 1 && !hidden.contains($0.id)
                && TopicSearch.eligible($0, includingGuides: false)
                && ReviewPermission.forArticle($0, localLibrary: true) == .modelAllowed
                && ResearchInspection.access($0) == .normal
        }.sorted { $0.id < $1.id }
        let allowedIDs = Set(allowed.map(\.id))
        let (existingRevs, generation, removed) = try open { db in
            try Self.exec(db, "BEGIN IMMEDIATE")
            defer { if sqlite3_get_autocommit(db) == 0 { try? Self.exec(db, "ROLLBACK") } }
            var map = [String: String]()
            try Self.prepare(db, "SELECT doc_id, revision FROM documents") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let id = sqlite3_column_text(stmt, 0),
                          let rev = sqlite3_column_text(stmt, 1) else { continue }
                    map[String(cString: id)] = String(cString: rev)
                }
                guard sqlite3_errcode(db) == SQLITE_DONE || sqlite3_errcode(db) == SQLITE_OK else {
                    throw ResearchFailure("索引范围读取不完整。")
                }
            }
            let expired = map.keys.filter {
                !allowedIDs.contains($0) && (mode == .snapshot || hidden.contains($0) || counts[$0] != nil)
            }
            for id in expired { try Self.purgeDoc(db, docID: id) }
            try Self.exec(db, "UPDATE brain_sync SET epoch=epoch+1 WHERE id=1")
            let generation = try Self.epoch(db)
            try Self.exec(db, "COMMIT")
            return (map, generation, expired.count)
        }
        var added = 0
        var updated = 0
        var reused = 0

        struct PreparedPassage {
            let section: Int
            let endSection: Int
            let charOffset: Int
            let prose: String
            let rawText: String
            let titleTokens: String
            let bodyTokens: String
            let lang: String
            let vector: [Float]?
        }
        struct PreparedDoc {
            let prov: BrainDocumentProvenance
            let title: String
            let revision: String
            let provJSON: String
            let passages: [PreparedPassage]
            let isUpdate: Bool
        }

        var toWrite = [PreparedDoc]()
        let encoder = JSONEncoder()
        for article in allowed {
            try Task.checkCancellation()
            let rev = ResearchArchive.fingerprint("index-v2", [
                embedder.modelKey, article.title, article.meta.speaker, ResearchIndex.work(article),
                ResearchOrigin.address(article)?.absoluteString ?? ""
            ] + article.sections)
            if existingRevs[article.id] == rev {
                reused += 1
                continue
            }
            let prov = BrainDocumentProvenance.extract(from: article)
            let provJSON = String(decoding: try encoder.encode(prov), as: UTF8.self)
            let titleTokens = Self.ftsTokens(article.title, aliases: false)
            let windows = try ResearchIndex.passages(article)
            var preparedPassages = [PreparedPassage]()
            for w in windows {
                let prose = ResearchIndex.prose(w.text)
                guard !prose.isEmpty else { continue }
                let lang = Self.detectLanguage(prose)
                let vec = await embedder.embed(article.title + " " + prose, language: lang)
                preparedPassages.append(PreparedPassage(
                    section: w.section,
                    endSection: w.endSection,
                    charOffset: w.offset,
                    prose: prose,
                    rawText: w.text,
                    titleTokens: titleTokens,
                    bodyTokens: Self.ftsTokens(prose, aliases: false),
                    lang: lang.rawValue,
                    vector: vec
                ))
            }
            let isUpdate = existingRevs[article.id] != nil
            if isUpdate { updated += 1 } else { added += 1 }
            toWrite.append(PreparedDoc(prov: prov, title: article.title, revision: rev, provJSON: provJSON, passages: preparedPassages, isUpdate: isUpdate))
        }

        let (totalDocs, totalPassages): (Int, Int) = try open { db in
            try Self.exec(db, "BEGIN IMMEDIATE")
            do {
                try Task.checkCancellation()
                guard try Self.epoch(db) == generation else {
                    throw ResearchFailure("索引已刷新，舍弃过期的写入。")
                }
                for doc in toWrite {
                    if doc.isUpdate { try Self.purgeDoc(db, docID: doc.prov.docID) }
                    try Self.prepare(db, "INSERT INTO documents(doc_id, revision, work_key, origin_key, title, provenance_json) VALUES(?,?,?,?,?,?)") { stmt in
                        Self.bind(stmt, index: 1, text: doc.prov.docID)
                        Self.bind(stmt, index: 2, text: doc.revision)
                        Self.bind(stmt, index: 3, text: doc.prov.workKey)
                        Self.bind(stmt, index: 4, text: doc.prov.originKey)
                        Self.bind(stmt, index: 5, text: doc.title)
                        Self.bind(stmt, index: 6, text: doc.provJSON)
                        guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("写入文档元数据失败。") }
                    }
                    for p in doc.passages {
                        var pid: Int64 = 0
                        try Self.prepare(db, "INSERT INTO passages(doc_id, section, end_section, char_offset, prose, raw_text) VALUES(?,?,?,?,?,?)") { stmt in
                            Self.bind(stmt, index: 1, text: doc.prov.docID)
                            sqlite3_bind_int(stmt, 2, Int32(p.section))
                            sqlite3_bind_int(stmt, 3, Int32(p.endSection))
                            sqlite3_bind_int(stmt, 4, Int32(p.charOffset))
                            Self.bind(stmt, index: 5, text: p.prose)
                            Self.bind(stmt, index: 6, text: p.rawText)
                            guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("写入原段失败。") }
                            pid = sqlite3_last_insert_rowid(db)
                        }
                        try Self.prepare(db, "INSERT INTO passages_fts(rowid, title_tokens, body_tokens) VALUES(?,?,?)") { stmt in
                            sqlite3_bind_int64(stmt, 1, pid)
                            Self.bind(stmt, index: 2, text: p.titleTokens)
                            Self.bind(stmt, index: 3, text: p.bodyTokens)
                            guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("写入 FTS5 索引失败。") }
                        }
                        if let vec = p.vector, !vec.isEmpty {
                            try Self.prepare(db, "INSERT INTO passage_vectors(passage_id, lang, dim, vector) VALUES(?,?,?,?)") { stmt in
                                sqlite3_bind_int64(stmt, 1, pid)
                                Self.bind(stmt, index: 2, text: p.lang)
                                sqlite3_bind_int(stmt, 3, Int32(vec.count))
                                Self.bindBlob(stmt, index: 4, floats: vec)
                                guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("写入向量失败。") }
                            }
                        }
                    }
                }
                var docsCount = 0
                var passCount = 0
                try Self.prepare(db, "SELECT COUNT(*) FROM documents") { stmt in
                    if sqlite3_step(stmt) == SQLITE_ROW { docsCount = Int(sqlite3_column_int(stmt, 0)) }
                }
                try Self.prepare(db, "SELECT COUNT(*) FROM passages") { stmt in
                    if sqlite3_step(stmt) == SQLITE_ROW { passCount = Int(sqlite3_column_int(stmt, 0)) }
                }
                try Self.exec(db, "COMMIT")
                return (docsCount, passCount)
            } catch {
                try? Self.exec(db, "ROLLBACK")
                throw error
            }
        }
        return SyncReport(added: added, updated: updated, reused: reused, purged: removed,
                          totalDocuments: totalDocs, totalPassages: totalPassages)
    }

    func hybridSearch(_ query: String, limit: Int = 24, recall: Recall = .hybrid) async throws -> [HybridHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let queryLang = Self.detectLanguage(trimmed)
        let queryVec = (recall == .hybrid || recall == .vector) ? await embedder.embed(trimmed, language: queryLang) : nil
        let ftsQueryTokens = Self.ftsTokens(trimmed, aliases: recall != .literal).split(separator: " ").prefix(24).map { "\"\($0)\"" }
        let ftsExpr = ftsQueryTokens.joined(separator: " OR ")

        let rawIDs = trimmed.matches(of: /10\.[0-9]{4,9}\/[^\s\)\]\>,;，。；：、”’」】（）]+/).map { "doi:" + String($0.0).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".\"'):")) }
            + trimmed.matches(of: /(?i)(?:arXiv:\s*)([0-9]{4}\.[0-9]{4,5})/).map { "arxiv:" + String($0.1) }

        struct PassageMeta {
            let passageID: Int64
            let docID: String
            let title: String
            let workKey: String
            let originKey: String?
            let section: Int
            let endSection: Int
            let charOffset: Int
            let rawText: String
            let prov: BrainDocumentProvenance
        }

        let (ftsHits, vecHits, originHits, metaByID): ([(Int64, Double)], [(Int64, Float)], [Int64], [Int64: PassageMeta]) = try open { db in
            let decoder = JSONDecoder()
            var meta = [Int64: PassageMeta]()
            func loadMeta(for pid: Int64) throws -> PassageMeta? {
                if let cached = meta[pid] { return cached }
                return try Self.prepare(db, """
                    SELECT p.passage_id, p.doc_id, d.title, d.work_key, d.origin_key, p.section, p.end_section, p.char_offset, p.raw_text, d.provenance_json
                    FROM passages p JOIN documents d ON p.doc_id = d.doc_id WHERE p.passage_id = ?
                    """) { stmt in
                    sqlite3_bind_int64(stmt, 1, pid)
                    guard sqlite3_step(stmt) == SQLITE_ROW,
                          let docID = sqlite3_column_text(stmt, 1),
                          let title = sqlite3_column_text(stmt, 2),
                          let workKey = sqlite3_column_text(stmt, 3),
                          let rawText = sqlite3_column_text(stmt, 8),
                          let provStr = sqlite3_column_text(stmt, 9),
                          let prov = try? decoder.decode(BrainDocumentProvenance.self, from: Data(String(cString: provStr).utf8)) else {
                        return nil
                    }
                    let origin = sqlite3_column_text(stmt, 4).map { String(cString: $0) }
                    let row = PassageMeta(
                        passageID: pid,
                        docID: String(cString: docID),
                        title: String(cString: title),
                        workKey: String(cString: workKey),
                        originKey: origin,
                        section: Int(sqlite3_column_int(stmt, 5)),
                        endSection: Int(sqlite3_column_int(stmt, 6)),
                        charOffset: Int(sqlite3_column_int(stmt, 7)),
                        rawText: String(cString: rawText),
                        prov: prov
                    )
                    meta[pid] = row
                    return row
                }
            }

            // Lane 1: FTS5 BM25
            var fts = [(Int64, Double)]()
            if recall != .vector && !ftsExpr.isEmpty {
                try Self.prepare(db, "SELECT rowid, bm25(passages_fts, 2.5, 1.0) AS rank FROM passages_fts WHERE passages_fts MATCH ? ORDER BY rank, rowid LIMIT 80") { stmt in
                    Self.bind(stmt, index: 1, text: ftsExpr)
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let pid = sqlite3_column_int64(stmt, 0)
                        let rank = sqlite3_column_double(stmt, 1)
                        fts.append((pid, rank))
                    }
                }
            }

            // Lane 2: Accelerate vDSP_dotpr dense vector scan across ALL passages
            var vecScored = [(Int64, Float)]()
            if let qVec = queryVec, !qVec.isEmpty {
                try Self.prepare(db, "SELECT passage_id, dim, vector FROM passage_vectors") { stmt in
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let pid = sqlite3_column_int64(stmt, 0)
                        let dim = Int(sqlite3_column_int(stmt, 1))
                        guard dim == qVec.count, let stored = Self.readFloats(stmt: stmt, column: 2, dim: dim) else { continue }
                        var dot: Float = 0
                        vDSP_dotpr(qVec, 1, stored, 1, &dot, vDSP_Length(dim))
                        if dot > 0.12 { vecScored.append((pid, dot)) }
                    }
                }
                vecScored.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
                if vecScored.count > 80 { vecScored = Array(vecScored.prefix(80)) }
            }

            // Lane 3: Explicit provenance / identifier match
            var originMatches = [Int64]()
            if recall == .hybrid && !rawIDs.isEmpty {
                try Self.prepare(db, "SELECT p.passage_id, d.provenance_json FROM passages p JOIN documents d ON p.doc_id = d.doc_id") { stmt in
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let pid = sqlite3_column_int64(stmt, 0)
                        guard let provText = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }) else { continue }
                        if rawIDs.contains(where: { provText.contains($0) }) { originMatches.append(pid) }
                    }
                }
            }

            let needed = Set(fts.map(\.0) + vecScored.map(\.0) + originMatches)
            for pid in needed { _ = try loadMeta(for: pid) }
            return (fts, vecScored, originMatches, meta)
        }

        // Reciprocal Rank Fusion (k = 30) across the 3 lanes
        let k = 30.0
        var scores = [Int64: Double]()
        var laneTags = [Int64: Set<String>]()
        for (rank, entry) in ftsHits.enumerated() {
            scores[entry.0, default: 0] += 1.0 / (k + Double(rank + 1))
            laneTags[entry.0, default: []].insert("fts5")
        }
        for (rank, entry) in vecHits.enumerated() {
            scores[entry.0, default: 0] += 1.0 / (k + Double(rank + 1))
            laneTags[entry.0, default: []].insert("vector")
        }
        for (rank, pid) in originHits.prefix(40).enumerated() {
            scores[pid, default: 0] += 1.2 / (k + Double(rank + 1))
            laneTags[pid, default: []].insert("origin")
        }

        let ordered = scores.sorted { a, b in
            a.value == b.value ? a.key < b.key : a.value > b.value
        }

        // Collapse syndicated copies by origin_key ?? work_key so 10 reposts occupy 1 primary slot.
        var grouped = [String: (best: PassageMeta, score: Double, lanes: Set<String>, docs: Set<String>)]()
        var order = [String]()
        for (pid, score) in ordered {
            guard let row = metaByID[pid] else { continue }
            let groupKey = row.originKey ?? row.workKey
            if var existing = grouped[groupKey] {
                existing.docs.insert(row.docID)
                existing.lanes.formUnion(laneTags[pid] ?? [])
                grouped[groupKey] = existing
            } else {
                grouped[groupKey] = (row, score, laneTags[pid] ?? [], [row.docID])
                order.append(groupKey)
            }
        }

        return order.prefix(limit).compactMap { key -> HybridHit? in
            guard let entry = grouped[key] else { return nil }
            let related = entry.docs.filter { $0 != entry.best.docID }.sorted()
            return HybridHit(
                docID: entry.best.docID,
                title: entry.best.title,
                workKey: entry.best.workKey,
                originKey: entry.best.originKey,
                section: entry.best.section,
                endSection: entry.best.endSection,
                charOffset: entry.best.charOffset,
                snippet: entry.best.rawText,
                score: entry.score,
                lanes: entry.lanes.sorted(),
                relatedDocIDs: related,
                provenance: entry.best.prov
            )
        }
    }

    func documentIDs() throws -> Set<String> {
        try open { db in
            var ids = Set<String>()
            try Self.prepare(db, "SELECT doc_id FROM documents") { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let c = sqlite3_column_text(stmt, 0) { ids.insert(String(cString: c)) }
                }
            }
            return ids
        }
    }

    func hasChecked(scopeSpace: String, archiveID: UUID, docID: String, revision: String) throws -> Bool {
        try open { db in
            try Self.prepare(db, "SELECT 1 FROM checked_events WHERE scope_space = ? AND archive_id = ? AND doc_id = ? AND revision = ?") { stmt in
                Self.bind(stmt, index: 1, text: scopeSpace)
                Self.bind(stmt, index: 2, text: archiveID.uuidString)
                Self.bind(stmt, index: 3, text: docID)
                Self.bind(stmt, index: 4, text: revision)
                return sqlite3_step(stmt) == SQLITE_ROW
            }
        }
    }

    func recordCheck(scopeSpace: String, archiveID: UUID, docID: String, revision: String, proposalJSON: String? = nil, at date: Date = .now) throws {
        try open { db in
            try Self.prepare(db, """
                INSERT OR REPLACE INTO checked_events(scope_space, archive_id, doc_id, revision, proposal_json, checked_at)
                VALUES(?,?,?,?,?,?)
                """) { stmt in
                Self.bind(stmt, index: 1, text: scopeSpace)
                Self.bind(stmt, index: 2, text: archiveID.uuidString)
                Self.bind(stmt, index: 3, text: docID)
                Self.bind(stmt, index: 4, text: revision)
                Self.bind(stmt, index: 5, text: proposalJSON)
                sqlite3_bind_double(stmt, 6, date.timeIntervalSince1970)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("记录增量核对回执失败。") }
            }
        }
    }

    /// IDs only. Reopen and reauthorize before returning any persisted proposal.
    func pendingDocuments(scopeSpace: String, archiveIDs: Set<UUID>) throws -> Set<String> {
        try open { db in
            var ids = Set<String>()
            try Self.prepare(db, "SELECT scope_space, archive_id, doc_id FROM checked_events WHERE proposal_json IS NOT NULL AND scope_space LIKE ?") { stmt in
                let prefix = ResearchArchive.fingerprint("scope", [scopeSpace]) + "/"
                Self.bind(stmt, index: 1, text: prefix + "%")
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let owner = sqlite3_column_text(stmt, 0).map({ String(cString:$0) }),
                          owner.hasPrefix(prefix),
                          let uuid = sqlite3_column_text(stmt, 1).flatMap({ UUID(uuidString:String(cString:$0)) }),
                          archiveIDs.contains(uuid), let value = sqlite3_column_text(stmt, 2) else { continue }
                    ids.insert(String(cString:value))
                }
            }
            return ids
        }
    }

    func storedProposals(scopeSpace: String, archiveIDs: Set<UUID>) throws -> [(docID: String, json: String)] {
        guard !archiveIDs.isEmpty else { return [] }
        return try open { db in
            var rows = [(String, String)]()
            try Self.prepare(db, "SELECT archive_id, doc_id, proposal_json FROM checked_events WHERE scope_space = ? AND proposal_json IS NOT NULL") { stmt in
                Self.bind(stmt, index: 1, text: scopeSpace)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let aid = sqlite3_column_text(stmt, 0).flatMap({ UUID(uuidString: String(cString: $0)) }),
                          archiveIDs.contains(aid),
                          let docID = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }),
                          let json = sqlite3_column_text(stmt, 2).map({ String(cString: $0) }) else { continue }
                    rows.append((docID, json))
                }
            }
            return rows
        }
    }
}
