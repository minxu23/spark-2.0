import Foundation


/// Store only translated text. Source text always comes from the current, authorized file.
struct TranslationStore: Sendable {
    private let directory: URL
    let parts: [String]

    init(root: URL, location: LibraryLocation, path: String, model: String, notes: EpisodeNotes) {
        parts = notes.translationParts
        let hash = LibraryWriter.hash
        directory = root.appendingPathComponent(hash(location.storageID),isDirectory:true)
            .appendingPathComponent(hash(path),isDirectory:true)
            .appendingPathComponent(hash("v1\n" + model),isDirectory:true)
            .appendingPathComponent(hash(parts.joined(separator:"\n\n")),isDirectory:true)
    }

    private func file(_ index: Int) -> URL {
        directory.appendingPathComponent(String(index) + "-" + LibraryWriter.hash(parts[index]) + ".txt")
    }

    func restore() throws -> [TranslatedTurn] {
        var result = [TranslatedTurn]()
        for i in parts.indices {
            let url = file(i)
            guard FileManager.default.fileExists(atPath:url.path) else { break }
            let attributes = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {throw LibraryIssue.changed}
            guard let size = attributes.fileSize, (66...131137).contains(size),
                  let saved = try? String(contentsOf:url,encoding:.utf8),
                  let split = saved.firstIndex(of:"\n") else {break}
            let text = String(saved[saved.index(after:split)...])
            guard saved[..<split] == LibraryWriter.hash(text) else {break}
            result.append(TranslatedTurn(id:i,original:parts[i],translation:text))
        }
        return result
    }

    func save(_ turn: TranslatedTurn) throws {
        guard parts.indices.contains(turn.id), parts[turn.id] == turn.original,
              (1...131072).contains(turn.translation.utf8.count) else {throw LibraryIssue.changed}
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
        let payload = LibraryWriter.hash(turn.translation) + "\n" + turn.translation
        try Data(payload.utf8).write(to:file(turn.id),options:.atomic)
    }
}
