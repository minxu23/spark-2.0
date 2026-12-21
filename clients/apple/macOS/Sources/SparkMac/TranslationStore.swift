import Foundation
import Darwin

/// Store only translated text. Source text always comes from the current, authorized file.
struct TranslationStore: Sendable {
    private static let textLimit = 131072
    private static let payloadLimit = textLimit + 68
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    private let root: URL
    private let components: [String]
    let parts: [String]

    init(root: URL, location: LibraryLocation, path: String, model: String, notes: EpisodeNotes) {
        self.init(root:root,location:location,path:path,model:model,parts:notes.translationParts)
    }

    init(root:URL, location:LibraryLocation, path:String, model:String, parts:[String]) {
        self.root = root
        self.parts = parts
        let hash = LibraryWriter.hash
        components = [hash(location.storageID), hash(path), hash("v1\n" + model), hash(parts.joined(separator: "\n\n"))]
    }

    private func key(_ index: Int) -> String {
        String(index) + "-" + LibraryWriter.hash(parts[index])
    }

    private func filename(_ index: Int, in folder: Int32) -> String {
        let name = key(index) + ".txt"
        var info = stat()
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT != S_IFREG {
            // Keep an unexpected directory or link intact and recover beside it.
            return key(index) + "-recovered.txt"
        }
        return name
    }

    private func signature(_ index: Int, _ text: String) -> String {
        let context = components.joined(separator: "/")
        return "v2 " + LibraryWriter.hash(context + "/" + key(index) + "\n" + text)
    }

    private func openDirectory(create: Bool) throws -> FileHandle? {
        // Resolve the supplied root (for example /var → /private/var), then walk its cache entries without links.
        var resolved = realpath(root.path, nil)
        if create && resolved == nil && errno == ENOENT {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            resolved = realpath(root.path, nil)
        }
        guard let canonical = resolved else {
            if !create && errno == ENOENT { return nil }
            throw LibraryIssue.changed
        }
        defer { free(canonical) }
        let rootFD = open(canonical, Self.directoryFlags)
        guard rootFD >= 0 else { throw LibraryIssue.changed }
        var directory = FileHandle(fileDescriptor: rootFD, closeOnDealloc: true)
        for component in components {
            let parent = directory.fileDescriptor
            if create && mkdirat(parent, component, 0o700) != 0 && errno != EEXIST { throw LibraryIssue.changed }
            let fd = openat(parent, component, Self.directoryFlags)
            guard fd >= 0 else {
                if !create && errno == ENOENT { return nil }
                throw LibraryIssue.changed
            }
            directory = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        return directory
    }

    func restore() throws -> [TranslatedTurn] {
        guard let directory = try openDirectory(create: false) else { return [] }
        defer { try? directory.close() }
        let folder = directory.fileDescriptor
        var result = [TranslatedTurn]()
        for i in parts.indices {
            try Task.checkCancellation()
            guard let data = try? LibraryWriter.read(folder, filename(i, in: folder), limit: Self.payloadLimit),
                  let saved = String(data: data, encoding: .utf8),
                  let split = saved.firstIndex(of: "\n") else { break }
            let text = String(saved[saved.index(after:split)...])
            let turn = TranslatedTurn(id: i, original: parts[i], translation: text)
            guard turn.hasText, text.utf8.count <= Self.textLimit else { break }
            guard saved[..<split] == signature(i, text) else { break }
            result.append(turn)
        }
        return result
    }

    private func preserveLegacyCheckpoint(_ name: String, in folder: Int32) throws {
        guard let data = try? LibraryWriter.read(folder, name, limit: Self.payloadLimit),
              data.firstIndex(of: 10) == 64,
              data.prefix(64).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let saved = String(data: data, encoding: .utf8) else { return }
        // The legacy digest covers the text alone, so retain the bytes outside the resumable slots.
        try write(data, to: name + "." + LibraryWriter.hash(saved) + ".legacy", in: folder)
    }

    private func write(_ data: Data, to name: String, in folder: Int32) throws {
        let temporary = ".spark2-" + UUID().uuidString + ".part"
        let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LibraryIssue.changed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            if LibraryWriter.ownsStage(folder, temporary, file: fd) { _ = unlinkat(folder, temporary, 0) }
            try? file.close()
        }
        try file.write(contentsOf: data)
        try Task.checkCancellation()
        guard LibraryWriter.ownsStage(folder, temporary, file: fd),
              renameat(folder, temporary, folder, name) == 0 else { throw LibraryIssue.changed }
    }

    func save(_ turn: TranslatedTurn) throws {
        guard parts.indices.contains(turn.id), parts[turn.id].utf8.elementsEqual(turn.original.utf8) else { throw LibraryIssue.changed }
        guard turn.hasText, turn.translation.utf8.count <= Self.textLimit else {
            throw LibraryWriter.Failure("本机译文为空或超出缓存上限，可以从已保存的段落继续。")
        }
        try Task.checkCancellation()
        guard let directory = try openDirectory(create: true) else { throw LibraryIssue.changed }
        defer { try? directory.close() }
        let folder = directory.fileDescriptor
        let name = filename(turn.id, in: folder)
        try preserveLegacyCheckpoint(name, in: folder)
        let payload = signature(turn.id, turn.translation) + "\n" + turn.translation
        try write(Data(payload.utf8), to: name, in: folder)
    }
}
