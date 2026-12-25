import CryptoKit
import Darwin
import Foundation
import SparkMobile

/// The vault of Spark 1.0 in its library, read only. Nothing here writes to its folder. `VaultFormat` knows the files.
struct VaultBox: Equatable, Sendable {
    typealias Issue = VaultIssue

    static let folderName = VaultFormat.folderName
    static let header = VaultFormat.header
    static let suffix = VaultFormat.suffix

    let folder: URL

    /// Finds the vault in the folder a person means: the library, its `Spark` folder, or the vault itself.
    init?(near url: URL) {
        guard url.isFileURL, let canonical = realpath(url.path, nil) else { return nil }
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let places = [root.appendingPathComponent("Spark/" + Self.folderName, isDirectory: true),
                      root.appendingPathComponent(Self.folderName, isDirectory: true), root]
        guard let found = places.first(where: { place in
            var info = stat()
            return lstat(place.appendingPathComponent(Self.header).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }) else { return nil }
        folder = found
    }

    /// Where plain copies must not go: the vault, and the library around it that 1.0 indexes and syncs.
    var surroundings: [URL] {
        guard folder.lastPathComponent == Self.folderName else { return [folder] }
        let parent = folder.deletingLastPathComponent()
        guard parent.lastPathComponent == "Spark" else { return [parent] }
        let root = parent.deletingLastPathComponent()
        // A library placed right in the home folder would otherwise rule out every place.
        return root.path == NSHomeDirectory() ? [parent, root.appendingPathComponent("output", isDirectory: true)] : [root]
    }

    private func read(_ name: String, limit: Int) throws -> Data {
        let fd = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.unreadable }
        defer { close(fd) }
        do { return try LibraryWriter.read(fd, name, limit: limit) } catch { throw Issue.unreadable }
    }

    /// Slow on purpose: call it away from the main thread. `weakest` is only lowered by tests.
    func unlock(_ password: String, weakest: Int = VaultFormat.weakest) throws -> SymmetricKey {
        try VaultFormat.unlock(read(Self.header, limit: VaultFormat.headerLimit), password, weakest: weakest)
    }

    /// The articles by file name, and how many are still only in iCloud.
    func list() throws -> (ids: [String], waiting: Int) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { throw Issue.unreadable }
        let waiting = names.count { $0.hasPrefix(".") && $0.hasSuffix(Self.suffix + ".icloud") }
        return (names.compactMap { name in
            guard name.hasSuffix(Self.suffix) else { return nil }
            let id = String(name.dropLast(Self.suffix.count))
            return VaultFormat.isID(id) ? id : nil
        }.sorted(), waiting)
    }

    func open(_ id: String, key: SymmetricKey) throws -> VaultItem {
        try VaultItem(id: id, package: decrypt(id, key: key))
    }

    func decrypt(_ id: String, key: SymmetricKey) throws -> Data {
        guard VaultFormat.isID(id) else { throw Issue.damaged }
        return try VaultFormat.decrypt(read(id + Self.suffix, limit: VaultFormat.articleLimit), id: id, key: key)
    }
}

extension VaultItem {
    /// Writes the original files into a new folder. An existing file is never replaced.
    func export(to parent: URL, outside libraries: [URL]) throws -> URL {
        guard let canonical = realpath(parent.path, nil) else { throw LibraryIssue.unavailable }
        defer { free(canonical) }
        let place = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        for library in libraries {
            guard let root = realpath(library.path, nil) else { continue }
            defer { free(root) }
            let inside = URL(fileURLWithPath: String(cString: root), isDirectory: true).pathComponents
            guard !place.pathComponents.starts(with: inside) else {
                throw LibraryWriter.Failure("请选资料库以外的文件夹。放进资料库的文件会被索引、备份和导出。")
            }
        }
        let clean = summary.title.replacing(/[\\\/:*?"<>|\p{Cc}]+/, with: " ").trimmingCharacters(in: .whitespaces.union(.init(charactersIn: ".")))
        var title = clean.isEmpty ? "保险箱文章" : clean
        while title.utf8.count > 180 { title.removeLast() }
        let base = Array((files[0].path as NSString).deletingLastPathComponent.split(separator: "/").map(String.init))
        let targets = try files.map { file -> [String] in
            var parts = file.path.split(separator: "/").map(String.init)
            if parts.starts(with: base) { parts.removeFirst(base.count) } else { parts = Array(parts.suffix(1)) }
            guard !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") || $0.contains("\0") }) else { throw VaultBox.Issue.damaged }
            return parts
        }
        let manager = FileManager.default
        var folder: URL?
        for number in 1...200 where folder == nil {
            let candidate = place.appendingPathComponent(number == 1 ? title : "\(title) \(number)", isDirectory: true)
            if mkdir(candidate.path, 0o700) == 0 { folder = candidate } else if errno != EEXIST { throw LibraryIssue.unavailable }
        }
        guard let folder else { throw LibraryIssue.unavailable }
        do {
            for (file, parts) in zip(files, targets) {
                let target = parts.reduce(folder) { $0.appendingPathComponent($1) }
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.bytes.write(to: target, options: .withoutOverwriting)
            }
            let notes = (remark.map { ["## 备注\n\n" + $0] } ?? []) + excerpts
            if !notes.isEmpty {
                try Data(("# 备注与摘录\n\n" + notes.joined(separator: "\n\n") + "\n").utf8)
                    .write(to: folder.appendingPathComponent("备注与摘录 \(id.prefix(4)).md"), options: .withoutOverwriting)
            }
        } catch {
            // This call made the folder, so nothing of anyone else is in it.
            try? manager.removeItem(at: folder)
            throw error
        }
        return folder
    }
}
