import Foundation

/// A second copy of what a person read, marked and chose in one library, which so far lies only in the preferences of the app.
/// The preferences stay what the app goes by. Nothing in the app reads this copy by itself.
public struct RecordMirror: Sendable {
    private static let schema = "CREATE TABLE IF NOT EXISTS record(name TEXT PRIMARY KEY, value BLOB NOT NULL, at INTEGER NOT NULL) WITHOUT ROWID;"
    private let file: URL
    public init(_ file: URL) { self.file = file }

    public enum Refusal: Error { case emptied }
    /// So many copies from before a great loss are kept.
    static let keptAside = 3

    /// Lost preferences are soon filled with a little that is new. So when most is gone, what was there before is set aside first.
    private func setAside(_ before: [String: Data], _ records: [String: Data], _ now: Date) throws {
        // Where the files lie is found again by itself and would hide how little is left.
        func size(_ all: [String: Data]) -> Int { all.reduce(0) { $0 + ($1.key == ".bindings" ? 0 : $1.value.count) } }
        guard size(records) * 2 < size(before) else { return }
        let manager = FileManager.default, folder = file.deletingLastPathComponent(), stem = file.deletingPathExtension().lastPathComponent + ".before-"
        let target = folder.appendingPathComponent(stem + String(format: "%012lld", Int64(now.timeIntervalSince1970)) + ".sqlite3")
        guard !manager.fileExists(atPath: target.path) else { return }
        try manager.copyItem(at: file, to: target)
        let copies = try manager.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(stem) }.sorted()
        for name in copies.dropLast(Self.keptAside) { try? manager.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// Writes what is different and answers how many that were. Refuses to follow when everything is gone at once,
    /// because that is how lost preferences look.
    @discardableResult public func follow(_ records: [String: Data], at now: Date = .now) throws -> Int {
        let database: SmallDatabase
        do {
            database = try SmallDatabase(file, schema: Self.schema)
            _ = try Self.read(database)
        } catch let failure as SmallDatabase.Failure where failure.isDamaged {
            // The records themselves are in the preferences. What is left of the copy stays beside the new one.
            let aside = URL(filePath: file.path + ".damaged"), manager = FileManager.default
            try? manager.removeItem(at: aside)
            try manager.moveItem(at: file, to: aside)
            return try follow(records, at: now)
        }
        return try database.together {
            let before = try Self.read(database)
            guard !records.isEmpty || before.isEmpty else { throw Refusal.emptied }
            // Nothing of this transaction is written yet, so the file is as the last one left it.
            try setAside(before, records, now)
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
