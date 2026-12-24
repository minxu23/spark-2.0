import Foundation

/// Which reading records and marks belong to which file. One entry for each document takes several megabytes in a large
/// library, and macOS warns about preferences above 4 MB, so they lie in files. The preferences keep only the name.
struct BindingFiles {
    private static let suffix = ".bindings"
    private static let pointer = ".bindings.file"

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

    static func isPointer(_ key: String) -> Bool { key.hasSuffix(pointer) }

    func exist(_ key: String) -> Bool {
        defaults.object(forKey: key + Self.pointer) != nil || defaults.object(forKey: key + Self.suffix) != nil
    }

    /// Nil when there are none. Throws when they are there but cannot be read now.
    func read(_ key: String) throws -> Data? {
        if let file = file(key) {
            do { return try Data(contentsOf: file) } catch {
                // An older Spark, or a save that found no room, has left them in the preferences.
                if let bytes = defaults.data(forKey: key + Self.suffix) { return bytes }
                throw error
            }
        }
        return defaults.data(forKey: key + Self.suffix)
    }

    /// `replacing` is false when the stored ones could not be understood. That file then stays as it is.
    func write(_ bytes: Data, _ key: String, replacing: Bool = true) {
        let target = (replacing ? file(key) : nil) ?? folder.appendingPathComponent(UUID().uuidString + ".json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try bytes.write(to: target, options: .atomic)
            guard try Data(contentsOf: target) == bytes else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            // As before. The next save tries again.
            defaults.set(bytes, forKey: key + Self.suffix)
            defaults.removeObject(forKey: key + Self.pointer)
            return
        }
        // The old place is emptied last, so at any moment one of the two holds them.
        if defaults.string(forKey: key + Self.pointer) != target.lastPathComponent {
            defaults.set(target.lastPathComponent, forKey: key + Self.pointer)
        }
        if defaults.object(forKey: key + Self.suffix) != nil { defaults.removeObject(forKey: key + Self.suffix) }
    }

    /// Also those of libraries that are not open. They take room in the same preferences.
    func moveOut() {
        for (name, value) in defaults.dictionaryRepresentation() where name.hasPrefix("spark2.reading.") && name.hasSuffix(Self.suffix) {
            guard let bytes = value as? Data else { continue }
            let key = String(name.dropLast(Self.suffix.count))
            // An older Spark may have written this one after the move. The file knows more about renamed documents.
            if let file = file(key), (try? Data(contentsOf: file)) != nil { defaults.removeObject(forKey: name) } else {
                write(bytes, key, replacing: false)
            }
        }
    }

    private func file(_ key: String) -> URL? {
        guard let name = defaults.string(forKey: key + Self.pointer),
              name.wholeMatch(of: /[0-9A-F-]{36}\.json/) != nil else { return nil }
        return folder.appendingPathComponent(name)
    }
}
