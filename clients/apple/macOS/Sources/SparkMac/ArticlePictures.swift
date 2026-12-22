import CoreGraphics
import Foundation

/// A picture that an article shows from the local library.
struct ArticlePicture: Identifiable, Equatable, Sendable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }

    /// Pictures in the order they appear in the text that will be sent. A picture that only occurs in
    /// private notes is left out, because the notes are left out as well.
    static func shown(in article: Article, library: LocalLibrary) -> [ArticlePicture] {
        let body = ServiceSync.Outgoing(article).body
        guard body.contains("![") || body.range(of: "<img", options: .caseInsensitive) != nil else { return [] }
        var seen = Set<String>()
        var result = [ArticlePicture]()
        for document in article.documents {
            for reference in references(in: ServiceSync.Outgoing.publicText(document.markdown)) where body.contains(reference.written) {
                guard let path = LibraryAsset.resolve(reference.link, from: document.path), !seen.contains(path),
                      let asset = library.asset(path), asset.mime.hasPrefix("image/") else { continue }
                seen.insert(path)
                result.append(.init(url: library.location.folder.appendingPathComponent(path)))
            }
        }
        return result
    }

    private static func references(in text: String) -> [(written: String, link: String)] {
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        let code = ServiceSync.Outgoing.code.matches(in: text, range: full).map(\.range)
        return pattern.matches(in: text, range: full).compactMap { match in
            guard !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let link = (1..<match.numberOfRanges).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound })
            else { return nil }
            return (source.substring(with: match.range), source.substring(with: link).trimmingCharacters(in: .whitespaces))
        }
    }

    /// The forms that the reader draws: Markdown, wiki embeds and HTML images.
    private static let pattern = try! NSRegularExpression(
        pattern: #"!\[[^\]\n]{0,1000}\]\([ \t]*(?:<([^>\n]{1,2000})>|([^\s()<>]{1,2000}(?:\([^\s()]{0,500}\)[^\s()<>]{0,500}){0,4}))(?:[ \t]+(?:"[^"\n]{0,500}"|'[^'\n]{0,500}'))?[ \t]*\)"#
            + #"|!\[\[([^\]|\n]{1,1000})(?:\|[^\]\n]{0,500})?\]\]"#
            + #"|(?i:<img\b[^<>]{0,2000}?\ssrc[ \t]*=[ \t]*(?:"([^"<>\n]{1,2000})"|'([^'<>\n]{1,2000})'))"#
    )
}

/// The article's pictures and the files that the person added, ready to be sent together.
struct ArticleParcel: Sendable {
    /// CGImage is immutable.
    struct Thumbnail: @unchecked Sendable { let image: CGImage }

    let photos: ServicePhotos
    let pictures: [ArticlePicture]
    let thumbnails: [URL: Thumbnail]

    /// Pictures that cannot be read or do not fit are left out, so that they never hold up the text.
    /// A problem with a file that the person added is reported instead.
    static func pack(_ pictures: [ArticlePicture], adding extras: [URL], converts: Bool) throws -> ArticleParcel {
        var thumbnails = [URL: Thumbnail]()
        var usable = [ArticlePicture]()
        for picture in pictures.prefix(ServiceAttachments.maximumCount) {
            try Task.checkCancellation()
            guard let image = ServicePhotos.thumbnail(picture.url) else { continue }
            thumbnails[picture.url] = Thumbnail(image: image)
            usable.append(picture)
        }
        while true {
            try Task.checkCancellation()
            do {
                return .init(photos: try prepare(usable, extras, converts), pictures: usable, thumbnails: thumbnails)
            } catch ServiceAttachments.Rejection.capacity where !usable.isEmpty {
                usable.removeLast(max(1, usable.count / 8))
            }
        }
    }

    private static func prepare(_ pictures: [ArticlePicture], _ extras: [URL], _ converts: Bool) throws -> ServicePhotos {
        guard pictures.count + extras.count <= ServiceAttachments.maximumCount else { throw ServiceAttachments.Rejection.capacity }
        var taken = Set<String>()
        // Added files go first, so that they keep their own names.
        let files = (extras.map { ($0, false) } + pictures.map { ($0.url, true) }).map { url, automatic in
            ServicePhotos.Source(url: url, name: label(url, taken: &taken), dropsLocation: automatic)
        }
        if converts { return try ServicePhotos.prepare(files) }
        var remaining = ServiceAttachments.maximumBytes
        let originals = try files.map { file in
            let bytes = try ServiceAttachments.readSelection(file.url, limit: remaining)
            remaining -= bytes.count
            return (name: file.name, bytes: bytes)
        }
        return .init(attachments: try .init(prepared: originals), converted: 0)
    }

    /// Attachment names are labels. Pictures from two folders may have the same one.
    private static func label(_ url: URL, taken: inout Set<String>) -> String {
        let stem = url.deletingPathExtension().lastPathComponent.map { ":\\/".contains($0) ? "-" : String($0) }.joined()
        return ServicePhotos.unused(String(stem.prefix(80)), url.pathExtension, taken: &taken)
    }
}
