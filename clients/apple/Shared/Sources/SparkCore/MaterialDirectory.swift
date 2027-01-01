import Foundation

/// What material there is, and what changed in which order. It can be made anew from the files at any time and holds none of their text.
/// It is compared with each scan of the folder. The scan stays what the app goes by.
public struct MaterialDirectory: Sendable {
    public struct Entry: Sendable, Equatable {
        public let material: Material
        /// What the entry was made from. While it is the same, the material need not be looked at again.
        public let stamp: String
        public init(_ material: Material, stamp: String) { (self.material, self.stamp) = (material, stamp) }
    }

    /// Nobody reads changes that are older than so many.
    static let kept: Int64 = 20_000
    private static let schema = """
        CREATE TABLE IF NOT EXISTS about(name TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS material(id TEXT PRIMARY KEY, stamp TEXT NOT NULL, entry BLOB NOT NULL, gone INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS change(sequence INTEGER PRIMARY KEY AUTOINCREMENT, material TEXT NOT NULL, kind TEXT NOT NULL, revision TEXT, at INTEGER NOT NULL);
        """

    private let file: URL
    public init(_ file: URL) { self.file = file }

    private func open<Result>(_ work: (SmallDatabase) throws -> Result) throws -> Result {
        func attempt() throws -> Result {
            let database = try SmallDatabase(file, schema: Self.schema)
            try database.write("INSERT OR IGNORE INTO about VALUES('epoch', ?)", [.text(UUID().uuidString)])
            return try work(database)
        }
        do { return try attempt() } catch where (error as? SmallDatabase.Failure)?.isDamaged == true || error is DecodingError {
            // Also one that another version of Spark filled with something else. Nothing is lost with it. Everybody who read it is told to look at everything once.
            for suffix in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(at: URL(filePath: file.path + suffix)) }
            return try attempt()
        }
    }

    private static func stored(_ database: SmallDatabase, where condition: String = "") throws -> [(entry: Entry, isGone: Bool)] {
        try database.query("SELECT stamp, entry, gone FROM material " + condition) { row in
            guard let stamp = row.text(0) else { throw CocoaError(.fileReadCorruptFile) }
            return (Entry(try JSONDecoder().decode(Material.self, from: row.bytes(1)), stamp: stamp), row.number(2) != 0)
        }
    }

    /// Everything that is there now, by the name it has in the library.
    public func entries() throws -> [String: Entry] {
        try open { database in
            Dictionary(try Self.stored(database, where: "WHERE gone = 0").map { ($0.entry.material.local, $0.entry) }, uniquingKeysWith: { one, _ in one })
        }
    }

    /// Takes a complete list of the material and answers what changed. The first list is where everything starts and changes nothing.
    @discardableResult public func update(_ entries: [Entry], at now: Date = .now) throws -> [MaterialChange] {
        guard Set(entries.map(\.material.id)).count == entries.count else { throw CocoaError(.fileReadCorruptFile) }
        return try open { database in
            try database.together {
                let isFirst = try database.query("SELECT 1 FROM about WHERE name = 'filled'") { _ in true }.isEmpty
                let before = Dictionary(uniqueKeysWithValues: try Self.stored(database).map { ($0.entry.material.id, $0) })
                let at = Int64(now.timeIntervalSince1970)
                var changes = [MaterialChange]()
                func note(_ kind: MaterialChange.Kind, _ id: String, _ revision: String?) throws {
                    guard !isFirst else { return }
                    let sequence = try database.query("INSERT INTO change(material, kind, revision, at) VALUES(?, ?, ?, ?) RETURNING sequence",
                                                      [.text(id), .text(kind.rawValue), .text(revision), .number(at)]) { $0.number(0) }
                    changes.append(MaterialChange(sequence: sequence[0], material: id, kind: kind, revision: revision, at: at))
                }
                let encoder = JSONEncoder(), present = Set(entries.map(\.material.id))
                // A file that is moved, or that gets its number only now, goes on under another name. That makes it nothing new either.
                let left = before.values.filter { !present.contains($0.entry.material.id) }
                let places = Dictionary(left.filter { !$0.isGone }.map { ($0.entry.material.local, $0) }, uniquingKeysWith: { one, _ in one })
                let texts = Dictionary(left.map { ($0.entry.material.revision, $0) }, uniquingKeysWith: { one, _ in one })
                for entry in entries {
                    let new = entry.material, old = before[new.id]
                    if let old, !old.isGone, old.entry == entry { continue }
                    try database.write("INSERT OR REPLACE INTO material VALUES(?, ?, ?, 0)",
                                       [.text(new.id), .text(entry.stamp), .bytes(try encoder.encode(new))])
                    guard let old = old ?? texts[new.revision] ?? places[new.local] else { try note(.added, new.id, new.revision); continue }
                    let was = old.entry.material
                    // A file can be away for a while, as with a disk that was not connected. That makes it nothing new.
                    if old.isGone || was.id != new.id {
                        if was.revision != new.revision { try note(.revised, new.id, new.revision) }
                        else if new.isOpen { try note(.granted, new.id, new.revision) }
                        if !new.isOpen { try note(.withdrawn, new.id, new.revision) }
                        continue
                    }
                    if was.revision != new.revision { try note(.revised, new.id, new.revision) }
                    if was.isOpen != new.isOpen || was.permission != new.permission {
                        let isLess = was.isOpen && !new.isOpen || was.isOpen == new.isOpen && was.permission == .cloudModel
                        try note(isLess ? .withdrawn : .granted, new.id, new.revision)
                    }
                }
                for id in before.keys.sorted() where !present.contains(id) && before[id]?.isGone == false {
                    try database.write("UPDATE material SET gone = 1 WHERE id = ?", [.text(id)])
                    try note(.removed, id, nil)
                }
                if isFirst { try database.write("INSERT INTO about VALUES('filled', ?)", [.text(String(at))]) }
                try database.write("DELETE FROM change WHERE sequence <= (SELECT MAX(sequence) FROM change) - ?", [.number(Self.kept)])
                return changes
            }
        }
    }

    public func changes(after cursor: MaterialCursor?, limit: Int = 500) throws -> MaterialChanges {
        try open { database in
            // One view of the database, though another window may be writing.
            try database.together {
                let epoch = try database.query("SELECT value FROM about WHERE name = 'epoch'") { $0.text(0) ?? "" }[0]
                // The newest number ever given, even after the change itself was cleared away.
                let last = try database.query("SELECT seq FROM sqlite_sequence WHERE name = 'change'") { $0.number(0) }.first ?? 0
                let now = MaterialCursor(epoch: epoch, sequence: last)
                guard let cursor else { return .init(changes: [], next: now, hasMore: false, isReset: false) }
                let first = try database.query("SELECT MIN(sequence) FROM change") { $0.number(0) }[0]
                guard cursor.epoch == epoch, (0...last).contains(cursor.sequence), cursor.sequence == last || cursor.sequence >= first - 1 else {
                    return .init(changes: [], next: now, hasMore: false, isReset: true)
                }
                let limit = max(1, limit)
                var changes = try database.query("SELECT sequence, material, kind, revision, at FROM change WHERE sequence > ? ORDER BY sequence LIMIT ?",
                                                 [.number(cursor.sequence), .number(Int64(limit) + 1)]) { row in
                    guard let id = row.text(1), let kind = row.text(2).flatMap(MaterialChange.Kind.init) else { throw CocoaError(.fileReadCorruptFile) }
                    return MaterialChange(sequence: row.number(0), material: id, kind: kind, revision: row.text(3), at: row.number(4))
                }
                let hasMore = changes.count > limit
                if hasMore { changes.removeLast() }
                return .init(changes: changes, next: .init(epoch: epoch, sequence: changes.last?.sequence ?? last), hasMore: hasMore, isReset: false)
            }
        }
    }
}
