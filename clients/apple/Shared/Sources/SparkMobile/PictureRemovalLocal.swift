import Foundation
import SparkCore

/// What is needed to bring a removed picture back.
public struct RemovedPicture: Sendable {
    public let id: String
    let before, after: String
    /// The attachment that left the article. Its bytes stay in the folder until it comes back or the article goes.
    let file: LocalLibrary.Entry.File?
    let title: String
    public let rev: Int
}

extension LocalLibrary {
    /// Takes a picture of an article out of its text, and its file with it when the text names it nowhere else.
    /// Nil when the article is gone or the picture stands no longer in it.
    func removePicture(_ id: String, _ source: String) throws -> RemovedPicture? {
        try load()
        guard let entry = entries[id], !entry.archived else { return nil }
        let old = try text(entry)
        guard let new = PictureRemoval.removing(source, from: old) else { return nil }
        let name = ArticleBlock.attachment(source)
        let left = PictureRemoval.references(in: new).contains { ArticleBlock.attachment($0.target) == name }
        let gone = left ? nil : entry.files.first { $0.name == name }
        // A translation or a summary that stands beside the text keeps to the text. The person worked on it, and it does not become newer.
        let changed = try replace(entry, title: entry.title, body: new) {
            ($0.updated, $0.summary, $0.request) = (entry.updated, entry.summary, Self.worked(entry))
            if let gone { $0.files.removeAll { $0 == gone } }
        }
        return RemovedPicture(id: id, before: old, after: new, file: gone, title: changed.title, rev: changed.rev)
    }

    /// Nil when the article was changed since, which is then left as it is.
    func restorePicture(_ removed: RemovedPicture) throws -> (title: String, rev: Int)? {
        try load()
        guard let entry = entries[removed.id], !entry.archived, try text(entry) == removed.after else { return nil }
        let changed = try replace(entry, title: entry.title, body: removed.before) {
            ($0.updated, $0.summary, $0.request) = (entry.updated, entry.summary, Self.worked(entry))
            if let file = removed.file, !$0.files.contains(where: { $0.name == file.name }) { $0.files.append(file) }
        }
        return (changed.title, changed.rev)
    }
}
