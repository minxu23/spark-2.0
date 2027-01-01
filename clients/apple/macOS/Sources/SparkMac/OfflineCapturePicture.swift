import Foundation

extension OfflineCapture {
    /// Downloads one picture that a text still shows from the web, keeps it beside the text and points the text at it.
    /// Only an address that stands in the text, always encrypted, never in the own network and without cookies.
    static func keepPicture(_ address: String, in path: String, of article: Article, library: LocalLibrary,
                            load: MissingPicture.Load, permits: @MainActor @Sendable () -> Bool) async throws {
        guard let original = article.originals[path], let url = MissingPicture.allowed(address),
              original.contains("](" + address) || original.contains("](<" + address + ">") else { throw LibraryIssue.unavailable }
        let data = try await load(url)
        guard data.count <= MissingPicture.limit, let mime = LibraryAsset.pictureKind(data),
              let ext = LibraryAsset.types.keys.sorted().first(where: { LibraryAsset.types[$0] == mime }) else {
            throw LibraryIssue.unavailable
        }
        guard await permits(), !Task.isCancelled else { throw CancellationError() }
        let asset = Asset(data: data, ext: ext)
        try store(asset, at: path, library: library)
        var text = original
        for link in ["](<" + address + ">)", "](" + address + ")"] {
            text = text.replacingOccurrences(of: link, with: "](<" + asset.name + ">)", options: .literal)
        }
        // An address with a title after it is another form. The text then stays as it is.
        guard !text.utf8.elementsEqual(original.utf8) else { throw LibraryIssue.unavailable }
        try LibraryWriter.write(library.location, path: path, text: text, expected: original)
    }
}
