import Foundation
import SQLite3

/// One SQLite file, opened for a few statements and closed again.
final class SmallDatabase {
    struct Failure: LocalizedError {
        let code: Int32
        /// The file is not a database, or a damaged one. It has to be made anew.
        var isDamaged: Bool { code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
        var errorDescription: String? { "无法读写本机目录（\(code)）。" }
    }

    private let handle: OpaquePointer

    init(_ file: URL, schema: String) throws {
        let manager = FileManager.default, folder = file.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let handle else { sqlite3_close(handle); throw Failure(code: code) }
        self.handle = handle
        sqlite3_busy_timeout(handle, 2000)
        try run(schema)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    deinit { sqlite3_close(handle) }

    func run(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw Failure(code: code) }
    }

    enum Value { case text(String?), number(Int64), bytes(Data) }

    struct Row {
        fileprivate let statement: OpaquePointer
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
        func number(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func bytes(_ column: Int32) -> Data {
            guard let start = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: start, count: Int(sqlite3_column_bytes(statement, column)))
        }
    }

    @discardableResult func query<Result>(_ sql: String, _ values: [Value] = [], _ read: (Row) throws -> Result) throws -> [Result] {
        var statement: OpaquePointer?
        var code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard code == SQLITE_OK, let statement else { throw Failure(code: code) }
        let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let place = Int32(index + 1)
            code = switch value {
            case .text(let text?): sqlite3_bind_text(statement, place, text, -1, copied)
            case .text(nil): sqlite3_bind_null(statement, place)
            case .number(let number): sqlite3_bind_int64(statement, place, number)
            // Without a pointer SQLite would bind NULL.
            case .bytes(let data): data.isEmpty ? sqlite3_bind_zeroblob(statement, place, 0)
                : data.withUnsafeBytes { sqlite3_bind_blob(statement, place, $0.baseAddress, Int32($0.count), copied) }
            }
            guard code == SQLITE_OK else { throw Failure(code: code) }
        }
        var results = [Result]()
        while true {
            code = sqlite3_step(statement)
            if code == SQLITE_DONE { return results }
            guard code == SQLITE_ROW else { throw Failure(code: code) }
            results.append(try read(Row(statement: statement)))
        }
    }

    func write(_ sql: String, _ values: [Value]) throws { try query(sql, values) { _ in } }

    /// All or nothing.
    func together<Result>(_ work: () throws -> Result) throws -> Result {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }
}
