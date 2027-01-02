import AppKit
import Foundation
import SparkMobile
import SwiftUI

/// The person takes a picture out of an article, such as an advertisement that was collected with it.
struct ArticlePictureTrash {
    /// What brings it back.
    struct Removed {
        let location: LibraryLocation
        let articleID, path, before, after: String
        /// Where the file was and where it lies now.
        var file: (was: URL, now: URL)?
    }

    static func system(_ file: URL) throws -> URL {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: file, resultingItemURL: &trashed)
        guard let trashed = trashed as URL? else { throw LibraryIssue.unavailable }
        return trashed
    }

    /// Takes the picture out of one text, and moves its file to the trash when no other text of the library names it.
    static func remove(_ target: String, path: String, original: String, articleID: String, location: LibraryLocation,
                       discard: (URL) throws -> URL = system) throws -> Removed {
        guard let text = PictureRemoval.removing(target, from: original) else { throw LibraryIssue.changed }
        try LibraryWriter.write(location, path: path, text: text, expected: original)
        var removed = Removed(location: location, articleID: articleID, path: path, before: original,
                              after: try LibraryWriter.latest(location, path: path))
        // A file that cannot be moved stays, which loses nothing. Data cleanup finds it later.
        guard let file = unused(target, path: path, location: location), let trashed = try? discard(file) else { return removed }
        removed.file = (file, trashed)
        return removed
    }

    /// The file of a picture that was taken out, when no text names it any more.
    static func unused(_ target: String, path: String, location: LibraryLocation) -> URL? {
        guard let picture = LibraryAsset.resolve(PictureRemoval.plain(target), from: path) ?? LibraryAsset.resolve(target, from: path),
              LibraryAsset.types[(picture as NSString).pathExtension.lowercased()]?.hasPrefix("image/") == true,
              (try? folder(of: picture, location: location, create: false)) != nil else { return nil }
        let file = location.folder.appendingPathComponent(picture)
        guard FileManager.default.fileExists(atPath: file.path), !isNamed(file.lastPathComponent, under: location.folder) else { return nil }
        return file
    }

    /// Checks the way to a picture as the way to a note is checked, and makes it again when asked.
    private static func folder(of picture: String, location: LibraryLocation, create: Bool) throws {
        // The check takes only the name of a note, so one beside the picture stands in for it.
        let beside = ((picture as NSString).deletingLastPathComponent as NSString).appendingPathComponent("note.md")
        try LibraryWriter.directory(location, beside, create: create).0.close()
    }

    /// Whether any note names a file of this name. Names alone are compared, so that a doubt keeps the file.
    static func isNamed(_ name: String, under folder: URL) -> Bool {
        var spellings = [name, name.precomposedStringWithCanonicalMapping, name.decomposedStringWithCanonicalMapping]
        spellings += spellings.compactMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }
        let wanted = Set(spellings).map { Data($0.utf8) }
        var isUnsure = false
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [], errorHandler: { _, _ in isUnsure = true; return true }) else { return true }
        for case let file as URL in walk where ["md", "markdown", "canvas", "html", "htm"].contains(file.pathExtension.lowercased()) {
            guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else { return true }
            if wanted.contains(where: { bytes.range(of: $0) != nil }) { return true }
        }
        return isUnsure
    }

    /// False when the text was changed since, which is then left as it is.
    static func restore(_ removed: Removed) throws -> Bool {
        guard try LibraryWriter.latest(removed.location, path: removed.path) == removed.after else { return false }
        if let file = removed.file, !FileManager.default.fileExists(atPath: file.was.path) {
            try folder(of: String(file.was.path.dropFirst(removed.location.folder.path.count + 1)), location: removed.location, create: true)
            try FileManager.default.moveItem(at: file.now, to: file.was)
        }
        try LibraryWriter.write(removed.location, path: removed.path, text: removed.before, expected: removed.after)
        return true
    }
}

extension Workspace {
    func canRemovePicture(of article: Article) -> Bool { canTrash(article) }

    func removePicture(_ target: String, part: Int, of article: Article) async {
        guard let library = local, canRemovePicture(of: article), article.documents.indices.contains(part) else { return }
        let path = article.documents[part].path, location = library.location
        guard let original = article.originals[path] else { return }
        do {
            let removed = try await Task.detached {
                try ArticlePictureTrash.remove(target, path: path, original: original, articleID: article.id, location: location)
            }.value
            removedPicture = removed
            pictureProblem = nil
            try await readAgain(location, editedPath: path)
        } catch { pictureProblem = "图片没有删掉，文章可能刚刚改过。请再试一次。" }
    }

    func restoreRemovedPicture() async {
        guard let removed = removedPicture, local?.location == removed.location else { return }
        removedPicture = nil
        do {
            guard try await Task.detached(operation: { try ArticlePictureTrash.restore(removed) }).value else {
                pictureProblem = "这篇之后又改过，不能撤销。图片文件在废纸篓里。"
                return
            }
            try await readAgain(removed.location, editedPath: removed.path)
        } catch { pictureProblem = "没有撤销成功。图片文件在废纸篓里。" }
    }

    private func readAgain(_ location: LibraryLocation, editedPath: String) async throws {
        guard let library = local, library.location == location else { return }
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(location), replacing: library)
        reload(fresh, editedPath: editedPath)
    }
}

/// A moment to take the removal back.
struct RemovedPictureBar: ViewModifier {
    @Bindable var workspace: Workspace
    let articleID: String

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let removed = workspace.removedPicture, removed.articleID == articleID {
                bar {
                    Text("已删除图片")
                    Button("撤销") { Task { await workspace.restoreRemovedPicture() } }.keyboardShortcut("z", modifiers: .command)
                }
                .task(id: removed.after) {
                    guard (try? await Task.sleep(for: .seconds(15))) != nil else { return }
                    if workspace.removedPicture?.after == removed.after { workspace.removedPicture = nil }
                }
            } else if let problem = workspace.pictureProblem {
                bar { Text(problem) }.task(id: problem) {
                    guard (try? await Task.sleep(for: .seconds(6))) != nil else { return }
                    workspace.pictureProblem = nil
                }
            }
        }
    }

    private func bar(@ViewBuilder _ words: () -> some View) -> some View {
        HStack(spacing: 14, content: words)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule()).padding(.bottom, 16)
    }
}
