import CoreGraphics
import Foundation

/// A picture that an article shows from the local library.
struct ArticlePicture: Identifiable, Equatable, Sendable {
    let url: URL
    /// How the text refers to this picture.
    var written: [String] = []
    var id: URL { url }
    var name: String { url.lastPathComponent }

    /// Pictures in the order they appear in the text that will be sent. A picture that only occurs in
    /// private notes is left out, because the notes are left out as well.
    static func shown(in article: Article, library: LocalLibrary) -> [ArticlePicture] {
        let body = ServiceSync.Outgoing(article).body
        guard body.contains("![") || body.range(of: "<img", options: .caseInsensitive) != nil else { return [] }
        var positions = [String: Int]()
        var result = [ArticlePicture]()
        for document in article.documents {
            for reference in references(in: ServiceSync.Outgoing.publicText(document.markdown)) where body.contains(reference.written) {
                guard let path = LibraryAsset.resolve(reference.link, from: document.path),
                      let asset = library.asset(path), asset.mime.hasPrefix("image/") else { continue }
                if let index = positions[path] {
                    result[index].written.append(reference.written)
                } else {
                    positions[path] = result.count
                    result.append(.init(url: library.location.folder.appendingPathComponent(path), written: [reference.written]))
                }
            }
        }
        return result
    }

    /// The text for the service. Each sent picture points to its attachment, and one that stays here disappears.
    static func placed(_ body: String, pictures: [ArticlePicture], names: [URL: String]) -> String {
        var targets = [String: String]()
        for picture in pictures {
            for written in picture.written where targets[written] == nil { targets[written] = names[picture.url] ?? "" }
        }
        return rewriting(body) { reference in
            targets[reference.written].map { $0.isEmpty ? "" : "![\(reference.label)](<\(AttachmentText.address($0))>)" }
        }
    }

    /// Replaces picture references outside code. Nil keeps what was written.
    static func rewriting(_ text: String, _ change: (Reference) -> String?) -> String {
        let source = NSMutableString(string: text)
        for reference in references(in: text).reversed() {
            if let new = change(reference) { source.replaceCharacters(in: reference.range, with: new) }
        }
        return source as String
    }

    struct Reference {
        let written, link, label: String
        let range: NSRange
    }

    static func references(in text: String) -> [Reference] {
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        let code = ServiceSync.Outgoing.code.matches(in: text, range: full).map(\.range)
        return pattern.matches(in: text, range: full).compactMap { match in
            guard !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let link = (1..<match.numberOfRanges).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound })
            else { return nil }
            let written = source.substring(with: match.range)
            let label = if written.hasPrefix("![[") {
                written.dropFirst(3).dropLast(2).split(separator: "|").dropFirst().first.map(String.init) ?? ""
            } else if written.hasPrefix("!") {
                String(written.dropFirst(2).prefix { $0 != "]" })
            } else { "" }
            return Reference(written: written, link: source.substring(with: link).trimmingCharacters(in: .whitespaces),
                             label: label, range: match.range)
        }
    }

    /// The forms that the reader draws: Markdown, wiki embeds and HTML images.
    private static let pattern = try! NSRegularExpression(
        pattern: #"!\[[^\]\n]{0,1000}\]\([ \t]*(?:<([^>\n]{1,2000})>|([^\s()<>]{1,2000}(?:\([^\s()]{0,500}\)[^\s()<>]{0,500}){0,4}))(?:[ \t]+(?:"[^"\n]{0,500}"|'[^'\n]{0,500}'))?[ \t]*\)"#
            + #"|!\[\[([^\]|\n]{1,1000})(?:\|[^\]\n]{0,500})?\]\]"#
            + #"|(?i:<img\b[^<>]{0,2000}?\ssrc[ \t]*=[ \t]*(?:"([^"<>\n]{1,2000})"|'([^'<>\n]{1,2000})')[^<>]{0,2000}>)"#
    )
}

/// The article's pictures and the files that the person added, ready to be sent together.
struct ArticleParcel: Sendable {
    /// CGImage is immutable.
    struct Thumbnail: @unchecked Sendable { let image: CGImage }

    let photos: ServicePhotos
    let pictures: [ArticlePicture]
    let thumbnails: [URL: Thumbnail]
    /// The attachment name of each picture.
    var names: [URL: String] {
        Dictionary(zip(pictures.map(\.url), photos.names.suffix(pictures.count)), uniquingKeysWith: { first, _ in first })
    }

    /// Pictures that cannot be read or do not fit are left out, so that they never hold up the text.
    /// A problem with a file that the person added is reported instead.
    static func pack(_ pictures: [ArticlePicture], adding extras: [URL], converts: Bool,
                     limit: Int = ServiceAttachments.maximumBytes) throws -> ArticleParcel {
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
                return .init(photos: try prepare(usable, extras, converts, limit), pictures: usable, thumbnails: thumbnails)
            } catch ServiceAttachments.Rejection.capacity where !usable.isEmpty {
                usable.removeLast(max(1, usable.count / 8))
            }
        }
    }

    private static func prepare(_ pictures: [ArticlePicture], _ extras: [URL], _ converts: Bool,
                                _ limit: Int) throws -> ServicePhotos {
        guard pictures.count + extras.count <= ServiceAttachments.maximumCount else { throw ServiceAttachments.Rejection.capacity }
        var taken = Set<String>()
        // Added files go first, so that they keep their own names.
        let files = (extras.map { ($0, false) } + pictures.map { ($0.url, true) }).map { url, automatic in
            ServicePhotos.Source(url: url, name: label(url, taken: &taken), dropsLocation: automatic)
        }
        if converts { return try ServicePhotos.prepare(files, limit: limit) }
        var remaining = limit
        let originals = try files.map { file in
            let bytes = try ServiceAttachments.readSelection(file.url, limit: remaining)
            remaining -= bytes.count
            return (name: file.name, bytes: bytes)
        }
        return .init(attachments: try .init(prepared: originals), converted: 0, names: files.map(\.name))
    }

    /// Attachment names are labels. Pictures from two folders may have the same one.
    private static func label(_ url: URL, taken: inout Set<String>) -> String {
        let stem = url.deletingPathExtension().lastPathComponent.map { ":\\/".contains($0) ? "-" : String($0) }.joined()
        return ServicePhotos.unused(String(stem.prefix(80)), url.pathExtension, taken: &taken)
    }
}

/// A PDF, recording or video that belongs to an article. The person decides whether it goes along.
struct ArticleFile: Identifiable, Equatable, Sendable {
    let url: URL
    let mime: String
    let bytes: Int
    var id: URL { url }
    var name: String { url.lastPathComponent }
    var kind: String { mime == "application/pdf" ? "PDF" : mime.hasPrefix("audio/") ? "音频" : "视频" }
    var size: String { Int64(bytes).formatted(.byteCount(style: .file)) }

    static func attached(to article: Article, library: LocalLibrary) -> [ArticleFile] {
        var seen = Set<String>()
        var result = [ArticleFile]()
        func add(_ link: String, from source: String) {
            guard let path = LibraryAsset.resolve(link, from: source), let asset = library.asset(path),
                  asset.mime == "application/pdf" || asset.mime.hasPrefix("audio/") || asset.mime.hasPrefix("video/"),
                  seen.insert(path).inserted else { return }
            let url = library.location.folder.appendingPathComponent(path)
            guard let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, bytes > 0 else { return }
            result.append(.init(url: url, mime: asset.mime, bytes: bytes))
        }
        for document in article.documents {
            for link in [document.pdf, article.meta.audio, document.video].compactMap({ $0 }) where !link.isEmpty {
                add(link, from: document.path)
            }
            let text = ServiceSync.Outgoing.publicText(document.markdown)
            for match in text.matches(of: /\]\((?:<([^>\n]{1,2000})>|([^\s()<>]{1,2000}))[^)\n]{0,500}\)|\[\[([^\]|\n]{1,1000})/) {
                if let link = match.1 ?? match.2 ?? match.3 { add(String(link), from: document.path) }
            }
        }
        return result
    }
}
