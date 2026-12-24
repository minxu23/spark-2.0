import Foundation

/// Which reading records and marks belong to which file. One entry for each document takes several megabytes in a large
/// library, and macOS warns about preferences above 4 MB, so they lie in files. The preferences keep only the name.
struct BindingFiles {
    private static let area = "spark2.reading."
    private static let suffix = ".bindings"

    let defaults: UserDefaults
    var folder: URL

    init(_ defaults: UserDefaults, folder: URL? = nil) {
        self.defaults = defaults
        self.folder = folder ?? (defaults === UserDefaults.standard ? Self.own : Self.temporary)
    }

    /// Each copy of the app has its own preferences, so it gets its own files as well.
    private static let own = URL.applicationSupportDirectory
        .appendingPathComponent("SparkMac/ReadingBindings", isDirectory: true)
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true)
    /// Preferences of a test.
    private static let temporary = FileManager.default.temporaryDirectory
        .appendingPathComponent("SparkReadingBindings-\(UUID().uuidString)", isDirectory: true)

    /// Not below the key of the library: Spark up to build 51 refuses a backup with a name there that it does not know.
    static func pointer(_ key: String) -> String { "spark2.readingFile." + key.dropFirst(area.count) }

    func exist(_ key: String) -> Bool {
        defaults.object(forKey: Self.pointer(key)) != nil || defaults.object(forKey: key + Self.suffix) != nil
    }

    static func isMissing(_ error: any Error) -> Bool { (error as? CocoaError)?.code == .fileReadNoSuchFile }

    /// Nil when there are none. Throws when they are there but cannot be read now, or are gone.
    func read(_ key: String) throws -> Data? {
        let kept = defaults.data(forKey: key + Self.suffix)
        guard let file = file(key) else { return kept }
        do { return try Data(contentsOf: file) } catch where Self.isMissing(error) && kept != nil { return kept }
    }

    /// `replacing` is false when the stored ones could not be understood. That file then stays as it is.
    func write(_ bytes: Data, _ key: String, replacing: Bool = true) {
        let target = (replacing ? file(key) : nil) ?? folder.appendingPathComponent(UUID().uuidString + ".json")
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try bytes.write(to: target, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            guard try Data(contentsOf: target) == bytes else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            // As before. The next save tries again.
            defaults.set(bytes, forKey: key + Self.suffix)
            defaults.removeObject(forKey: Self.pointer(key))
            return
        }
        // The old place is emptied last, so at any moment one of the two holds them.
        if defaults.string(forKey: Self.pointer(key)) != target.lastPathComponent {
            defaults.set(target.lastPathComponent, forKey: Self.pointer(key))
        }
        if defaults.object(forKey: key + Self.suffix) != nil { defaults.removeObject(forKey: key + Self.suffix) }
    }

    /// Also those of libraries that are not open. They take room in the same preferences.
    /// `merging` gets the file and what an older Spark has written since, and answers nil when the file makes no sense.
    func moveOut(merging: (_ file: Data, _ newer: Data) -> Data?) {
        for (name, value) in defaults.dictionaryRepresentation() where name.hasPrefix(Self.area) && name.hasSuffix(Self.suffix) {
            guard let bytes = value as? Data else { continue }
            let key = String(name.dropLast(Self.suffix.count))
            guard let file = file(key) else { write(bytes, key); continue }
            do {
                let stored = try Data(contentsOf: file)
                if stored == bytes { defaults.removeObject(forKey: name) }
                else if let merged = merging(stored, bytes) { write(merged, key) }
                else { write(bytes, key, replacing: false) }
            } catch where Self.isMissing(error) { write(bytes, key) } catch { /* Both stay until the file can be read. */ }
        }
    }

    private func file(_ key: String) -> URL? {
        guard let name = defaults.string(forKey: Self.pointer(key)),
              name.wholeMatch(of: /[0-9A-F-]{36}\.json/) != nil else { return nil }
        return folder.appendingPathComponent(name)
    }
}
