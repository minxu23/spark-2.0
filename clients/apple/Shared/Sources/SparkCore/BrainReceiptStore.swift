import Foundation
import SQLite3
import Darwin

extension SparkBrain {
    /// Local dry-run service. Two processes sharing this database cannot
    /// reserve the same reminder or spend the same remaining allowance.
    public struct ReceiptStore: Sendable {
        private let url:URL
        public init(folder:URL) { url = folder.appendingPathComponent("brain-preview.sqlite") }

        public func claim(_ brief:Tracking.Brief, using state:Tracking, grants:[String:String],
                          enabled:Bool, device:String, executor:String, at date:Date,
                          zone:TimeZone, quietStart:Int, quietEnd:Int, allowance:Int,
                          cost:Int, spacing:TimeInterval = 0) throws -> [String] {
            guard (0...23).contains(quietStart), (0...23).contains(quietEnd),
                  cost >= 0, allowance >= cost, spacing.isFinite, spacing >= 0,
                  !state.scope.space.isEmpty, !state.scope.member.isEmpty,
                  brief.cards.allSatisfy({ grants[$0.source] == $0.revision }) else { return [] }
            var test = state
            let ids = test.simulate(brief,enabled:enabled,device:device,executor:executor,at:date,
                                    zone:zone,quietStart:quietStart,quietEnd:quietEnd,remaining:allowance,cost:cost)
            guard !ids.isEmpty else { return [] }
            let owner = ResearchArchive.fingerprint("dry-run",[state.scope.space,state.scope.member])
            var connection:OpaquePointer?
            guard url.isFileURL, let parent = realpath(url.deletingLastPathComponent().path,nil) else {
                throw ResearchFailure("本机预演目录不可用。")
            }
            defer { free(parent) }
            let result = sqlite3_open_v2(String(cString:parent)+"/brain-preview.sqlite",&connection,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW,nil)
            defer { sqlite3_close(connection) }
            let failure = ResearchFailure("未能取得提醒回执，本次预演已取消。")
            guard result == SQLITE_OK, let db = connection else { throw failure }
            sqlite3_busy_timeout(db,3000)
            func exec(_ sql:String) throws {
                guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw failure }
            }
            try exec("BEGIN IMMEDIATE")
            do {
                try exec("""
                    CREATE TABLE IF NOT EXISTS receipt (
                        owner TEXT NOT NULL, card TEXT NOT NULL, at REAL NOT NULL, cost INTEGER NOT NULL,
                        PRIMARY KEY(owner,card)) WITHOUT ROWID;
                    """)
                var calendar = Calendar(identifier:.gregorian)
                calendar.timeZone = zone
                guard let day = calendar.dateInterval(of:.day,for:date) else { throw failure }
                var query:OpaquePointer?
                let sql = "SELECT COALESCE(SUM(CASE WHEN at >= ? AND at < ? THEN cost ELSE 0 END),0),MAX(at) FROM receipt WHERE owner=?"
                let copy = unsafeBitCast(-1,to:sqlite3_destructor_type.self)
                guard sqlite3_prepare_v2(db,sql,-1,&query,nil) == SQLITE_OK else { throw failure }
                defer { sqlite3_finalize(query) }
                guard sqlite3_bind_double(query,1,day.start.timeIntervalSince1970) == SQLITE_OK,
                      sqlite3_bind_double(query,2,day.end.timeIntervalSince1970) == SQLITE_OK,
                      sqlite3_bind_text(query,3,owner,-1,copy) == SQLITE_OK,
                      sqlite3_step(query) == SQLITE_ROW else { throw failure }
                let used = sqlite3_column_int64(query,0)
                let now = date.timeIntervalSince1970
                let tooSoon = sqlite3_column_type(query,1) != SQLITE_NULL && now - sqlite3_column_double(query,1) < spacing
                guard sqlite3_step(query) == SQLITE_DONE else { throw failure }
                if tooSoon || used > allowance-cost {
                    try exec("ROLLBACK")
                    return []
                }
                var statement:OpaquePointer?
                guard sqlite3_prepare_v2(db,"INSERT OR IGNORE INTO receipt VALUES (?,?,?,?)",-1,&statement,nil) == SQLITE_OK
                    else { throw failure }
                defer { sqlite3_finalize(statement) }
                var delivered = [String]()
                // One batch is one simulated send. Only its first new card is charged.
                for id in ids {
                    guard sqlite3_reset(statement) == SQLITE_OK,
                          sqlite3_bind_text(statement,1,owner,-1,copy) == SQLITE_OK,
                          sqlite3_bind_text(statement,2,id,-1,copy) == SQLITE_OK,
                          sqlite3_bind_double(statement,3,now) == SQLITE_OK,
                          sqlite3_bind_int64(statement,4,delivered.isEmpty ? Int64(cost) : 0) == SQLITE_OK,
                          sqlite3_step(statement) == SQLITE_DONE else { throw failure }
                    if sqlite3_changes(db) == 1 { delivered.append(id) }
                }
                try exec("COMMIT")
                return delivered
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }
}
