import CryptoKit
import Darwin
import Foundation

/// Disposable search buckets. No article text, paths, bindings or reading state.
/// Each shard is independently validated and replaced. Interrupted work can reuse finished shards.
struct SearchSnapshot: Sendable {
    let file: URL
    private static let limit = 3 * 1024 * 1024
    private static let shards = 16

    init(location: LibraryLocation, root: URL) {
        let scope = location.storageID + "|" + location.readingStorageID + "|" + Locale.current.identifier
        let name = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        // Foundation also returns /var and /tmp on macOS. Expand only these system aliases.
        let base = root.path.hasPrefix("/var/") || root.path.hasPrefix("/tmp/")
            ? URL(fileURLWithPath: "/private" + root.path, isDirectory: true) : root
        file = base.appendingPathComponent("Spark2-Search-v2").appendingPathComponent(name)
    }

    static func key(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    private func directory() -> Int32 {
        let parent = file.deletingLastPathComponent()
        let root = parent.deletingLastPathComponent()
        // Caller supplies an existing, private cache root. Refuse redirection at any level.
        let base = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard base >= 0 else { return -1 }
        defer { close(base) }
        let name = parent.lastPathComponent
        if mkdirat(base, name, 0o700) != 0 && errno != EEXIST { return -1 }
        let fd = openat(base, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return -1 }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    private func name(_ index: Int) -> String { file.lastPathComponent + "-\(index)" }

    func read() -> [String: Data] {
        let dir = directory()
        guard dir >= 0 else { return [:] }
        defer { close(dir) }
        var result = [String: Data]()
        for i in 0..<Self.shards where !Task.isCancelled {
            let fd = openat(dir, name(i), O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 32, info.st_size <= Self.limit,
                  let data = try? handle.read(upToCount: Self.limit + 1), data.count == info.st_size,
                  data.suffix(32).elementsEqual(SHA256.hash(data: data.dropLast(32))),
                  let rows = try? PropertyListDecoder().decode([String: Data].self, from: data.dropLast(32))
            else { continue }
            result.merge(rows) { _, new in new }
        }
        return result
    }

    func write(_ rows: [String: Data], replacing old: [String: Data]) {
        let dir = directory()
        guard dir >= 0 else { return }
        defer { close(dir) }
        func shard(_ key: String) -> Int { Int(key.utf8.first ?? 0) % Self.shards }
        var changed = Set<Int>()
        for key in rows.keys where old[key] == nil { changed.insert(shard(key)) }
        for key in old.keys where rows[key] == nil { changed.insert(shard(key)) }
        guard !changed.isEmpty else { return }
        var groups = Array(repeating: [String: Data](), count: Self.shards)
        for (key, bytes) in rows where changed.contains(shard(key)) { groups[shard(key)][key] = bytes }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        for i in changed where !Task.isCancelled {
            guard groups[i].count <= 20_000, var data = try? encoder.encode(groups[i]),
                  data.count <= Self.limit - 32 else { continue }
            data.append(contentsOf: SHA256.hash(data: data))
            let tmp = UUID().uuidString
            let fd = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { continue }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: data)
                try handle.close()
                if renameat(dir, tmp, dir, name(i)) == 0 { continue }
            } catch { try? handle.close() }
            unlinkat(dir, tmp, 0)
        }
    }
}
