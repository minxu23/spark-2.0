import Foundation
import SQLite3
import Darwin

/// Rebuildable reverse index. The archive owns versions and reviews. This store
/// contains opaque identifiers and locations only, never text or access grants.
public enum ResearchEvidenceStore {
    private static let schema = """
        CREATE TABLE IF NOT EXISTS citation(
          report TEXT NOT NULL, claim TEXT NOT NULL, document TEXT NOT NULL,
          revision TEXT NOT NULL, carrier TEXT, observation TEXT, evidence INTEGER NOT NULL,
          paragraph INTEGER NOT NULL, position INTEGER NOT NULL, length INTEGER NOT NULL,
          fragment TEXT NOT NULL, limited INTEGER NOT NULL,
          PRIMARY KEY(report,claim,evidence)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS by_document ON citation(document,revision);
        CREATE INDEX IF NOT EXISTS by_observation ON citation(observation);
        CREATE INDEX IF NOT EXISTS by_carrier ON citation(carrier);
        """
    public struct Reference: Equatable, Sendable {
        public let report: UUID
        public let claim: String
    }

    private static func open<T>(_ folder:URL, _ action:(OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        // Darwin exposes temporary and app containers through /var aliases.
        // Resolve the trusted parent only. Never follow a linked database.
        guard folder.isFileURL, let path = realpath(folder.path, nil) else {
            throw ResearchFailure("证据索引目录不可用。")
        }
        defer { free(path) }
        let filename = String(cString:path) + "/evidence.sqlite3"
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        defer { if let handle { sqlite3_close(handle) } }
        guard sqlite3_open_v2(filename,&handle,flags,nil) == SQLITE_OK, let handle else {
            throw ResearchFailure("无法打开证据索引。")
        }
        sqlite3_busy_timeout(handle,2000)
        try execute(handle,schema)
        return try action(handle)
    }

    private static func execute(_ db:OpaquePointer,_ sql:String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else {
            throw ResearchFailure("无法更新证据索引。")
        }
    }

    private static func query<T>(_ db:OpaquePointer, _ sql:String, _ values:[String?],
                                 _ body:(OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        defer { if let stmt { sqlite3_finalize(stmt) } }
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK, let stmt else {
            throw ResearchFailure("无法准备证据查询。")
        }
        for (n,value) in values.enumerated() {
            let rc: Int32
            if let value {
                rc = sqlite3_bind_text(stmt,Int32(n+1),value,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
            } else {
                rc = sqlite3_bind_null(stmt,Int32(n+1))
            }
            guard rc == SQLITE_OK else { throw ResearchFailure("无法绑定证据标识。") }
        }
        return try body(stmt)
    }

    private static func write(_ db:OpaquePointer, _ sql:String, _ values:[String?]) throws {
        try query(db,sql,values) { stmt in
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw ResearchFailure("无法保存证据关系。") }
        }
    }

    public static func index(_ archives:[ResearchArchive], in folder:URL, rebuilding:Bool = false) throws {
        try open(folder) { db in
            try execute(db,"BEGIN IMMEDIATE")
            do {
                if rebuilding { try execute(db,"DELETE FROM citation") }
                for archive in archives {
                    let id = archive.id.uuidString
                    try write(db,"DELETE FROM citation WHERE report = ?",[id])
                    guard let graph = archive.evidence else { continue }
                    for a in graph.anchors {
                        guard a.source > 0, a.source <= graph.sources.count else {
                            throw ResearchFailure("无法定位证据来源。")
                        }
                        let s = graph.sources[a.source-1]
                        try write(db,"INSERT INTO citation VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                                  [id, a.claim, s.document, s.revision, s.carrier, a.observation,
                                   String(a.evidence), String(a.paragraph), String(a.offset),
                                   String(a.length), a.digest, s.restricted ? "1" : "0"])
                    }
                }
                try execute(db,"COMMIT")
            } catch {
                try? execute(db,"ROLLBACK")
                throw error
            }
        }
    }

    /// Callers must still re-open the permitted source and validate its current anchor.
    public static func references(to source:ResearchEvidence.Source, in folder:URL) throws -> [Reference] {
        try lookup(in:folder,where:"document=? OR carrier=?",values:[source.document,source.carrier])
    }

    public static func references(observation:String, in folder:URL) throws -> [Reference] {
        try lookup(in:folder,where:"observation=? AND limited=0",values:[observation])
    }

    private static func lookup(in folder:URL, where predicate:String, values:[String?]) throws -> [Reference] {
        try open(folder) { db in
            try query(db,"SELECT DISTINCT report,claim FROM citation WHERE "+predicate+" ORDER BY report,claim",values) { stmt in
                var result = [Reference]()
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_DONE { return result }
                    guard rc == SQLITE_ROW, let code = sqlite3_column_text(stmt,0),
                          let report = UUID(uuidString:String(cString:code)),
                          let claim = sqlite3_column_text(stmt,1) else {
                        throw ResearchFailure("证据索引损坏，需从研究档案重建。")
                    }
                    result.append(Reference(report:report,claim:String(cString:claim)))
                }
            }
        }
    }
}
