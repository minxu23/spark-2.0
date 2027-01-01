import Foundation

/// A second copy of what a person read, marked and chose in one library, which so far lies only in the preferences of the app.
/// The preferences stay what the app goes by. Nothing in the app reads this copy by itself.
public struct RecordMirror: Sendable {
    private static let schema = "CREATE TABLE IF NOT EXISTS record(name TEXT PRIMARY KEY, value BLOB NOT NULL, at INTEGER NOT NULL) WITHOUT ROWID;"
    private let file: URL
    public init(_ file: URL) { self.file = file }

    public enum Refusal: Error { case emptied }

    /// Writes what is different and answers how many that were. Refuses to follow when everything is gone at once,
    /// because that is how lost preferences look.
    @discardableResult public func follow(_ records: [String: Data], at now: Date = .now) throws -> Int {
        let database = try SmallDatabase(file, schema: Self.schema)
        return try database.together {
            let before = try Self.read(database)
            guard !records.isEmpty || before.isEmpty else { throw Refusal.emptied }
            let at = Int64(now.timeIntervalSince1970)
            let changed = records.filter { before[$0.key] != $0.value }, gone = before.keys.filter { records[$0] == nil }
            for (name, value) in changed {
                try database.write("INSERT OR REPLACE INTO record VALUES(?, ?, ?)", [.text(name), .bytes(value), .number(at)])
            }
            for name in gone { try database.write("DELETE FROM record WHERE name = ?", [.text(name)]) }
            // Compared inside of the transaction: a copy that differs is not kept.
            guard try Self.read(database) == records else { throw CocoaError(.fileWriteUnknown) }
            return changed.count + gone.count
        }
    }

    public func records() throws -> [String: Data] { try Self.read(SmallDatabase(file, schema: Self.schema)) }

    private static func read(_ database: SmallDatabase) throws -> [String: Data] {
        Dictionary(uniqueKeysWithValues: try database.query("SELECT name, value FROM record") { ($0.text(0) ?? "", $0.bytes(1)) })
    }
}
