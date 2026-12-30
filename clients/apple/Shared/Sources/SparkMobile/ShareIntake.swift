import Foundation
import ImageIO
import SparkCore
import UniformTypeIdentifiers

/// What another app hands over to the share sheet. The phone and the Mac read it the same way.
public struct ShareIntake: Sendable {
    public var title = ""
    public var address: String?
    public var text = ""
    public var visiblePage: VisiblePage?
    /// What stood beside the address and is not the title.
    public var remark = ""
    public var files = [(name: String, data: Data)]()
    public var missed = 0
    /// Files left out because of the limits of the service.
    public var tooLarge = 0, tooMany = 0
    /// Files of a kind that the library cannot keep.
    public var refused = 0

    public init() {}

    public var isEmpty: Bool { address == nil && files.isEmpty && !SparkText.hasVisibleText(text) }

    /// A PDF alone is kept as a paper. The same rule as in the library.
    public var isPaper: Bool { address == nil && text.isEmpty && files.count == 1 && files[0].name.lowercased().hasSuffix(".pdf") }

    public static func isPicture(_ name: String) -> Bool {
        UTType(filenameExtension: URL(filePath: name).pathExtension)?.conforms(to: .image) == true
    }

    /// A small picture for the card. The whole one would not fit into the memory of an extension.
    public static func thumbnail(_ data: Data, size: Int = 240) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
    }

    /// A file that `keeps` turns down is not read, so it takes no room from the others.
    @MainActor public static func read(_ items: [NSExtensionItem], readsVisiblePage: Bool = false,
                                       keeps: (String) -> Bool = { _ in true }) async -> ShareIntake {
        var result = ShareIntake(), size = 0
        var seen = Set<ObjectIdentifier>(), snippets = [String]()
        var rejectedPage = false
        result.title = items.lazy.compactMap { $0.attributedTitle?.string ?? $0.attributedContentText?.string }.first { !$0.isEmpty } ?? ""
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            guard !Task.isCancelled else { return result }
            guard seen.insert(ObjectIdentifier(provider)).inserted else { continue }
            let offersPage = readsVisiblePage && provider.registeredTypeIdentifiers.contains(UTType.propertyList.identifier)
            if offersPage, result.visiblePage?.kind != .selection, let payload = await pagePayload(provider) {
                if let page = VisiblePage(json: payload) {
                    if result.visiblePage == nil || page.kind == .selection || (result.visiblePage?.kind == .link && page.kind != .link) {
                        result.visiblePage = page
                    }
                } else {
                    rejectedPage = true
                }
            }

            // A file also offers itself as an address, so files come first.
            // Safari's property list can also be advertised as generic data or text.
            if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) || $0.conforms(to: .pdf) || $0.conforms(to: .movie) })
                ?? (!offersPage && provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    ? provider.registeredContentTypes.first { $0.conforms(to: .data) && !$0.conforms(to: .url) } : nil) {
                // Some apps give no name, or one without an ending. The kind of the content then decides.
                guard keeps(named(provider.suggestedName ?? "file", ending: type.preferredFilenameExtension)) else { result.refused += 1; continue }
                guard result.files.count < InboxFolder.maxFiles else { result.tooMany += 1; continue }
                switch await file(provider, type, room: InboxFolder.maxBytes - size) {
                case .success(let file):
                    size += file.data.count
                    result.files.append(file)
                case .failure(.tooLarge): result.tooLarge += 1
                case .failure: result.missed += 1
                }
            } else if provider.canLoadObject(ofClass: URL.self), let url = await object(provider, URL.self),
                      ArticleBlock.webAddress(url.absoluteString) != nil {
                result.address = url.absoluteString
            } else if !offersPage, let text = await words(provider) {
                snippets.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            } else if !offersPage {
                result.missed += 1
            }
        }
        // Safari may also offer the original URL, a login prompt and an unfiltered
        // page title as separate providers. None may replace the vetted snapshot.
        if let page = result.visiblePage {
            result.title = page.title
            result.address = page.address
            result.text = ""
            result.remark = ""
        } else if rejectedPage {
            result.title = ""
            result.address = (result.address ?? snippets.lazy.compactMap(Self.bareAddress).first).flatMap(VisiblePage.source)
            result.missed += 1
        } else {
            result.merge(snippets)
        }
        result.settle()
        return result
    }

    @MainActor private static func pagePayload(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier) { value, _ in
                let envelope = value as? [String: Any]
                let fields = envelope?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any]
                done.resume(returning: fields?["spark"] as? String)
            }
        }
    }

    /// Combine the providers after the page and its fallback URL are known.
    private mutating func merge(_ snippets: [String]) {
        let sourceTitle = title
        let fallback = address ?? snippets.lazy.compactMap(Self.bareAddress).first
        address = fallback
        let fallbackKey = fallback.map(LinkText.identity)
        if let link = Self.sharedLink(in: title), matches(link.address, fallbackKey: fallbackKey) {
            title = String(link.rest.prefix(120))
        }
        var seenText = Set<String>(), seenRemarks = Set<String>()
        for snippet in snippets {
            let compact = snippet.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !compact.isEmpty, seenText.insert(snippet).inserted else { continue }
            let titles = [title, sourceTitle].map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            if let link = Self.sharedLink(in: snippet) {
                if address == nil {
                    // Many apps share a title, the address and an invitation as one text.
                    address = link.address
                    if title.isEmpty || title == snippet { title = String(link.rest.prefix(120)) }
                    if !link.rest.isEmpty, link.rest != title, seenRemarks.insert(link.rest).inserted {
                        remark += (remark.isEmpty ? "" : "\n\n") + link.rest
                    }
                    continue
                }
                if matches(link.address, fallbackKey: fallbackKey) {
                    if link.rest.isEmpty || titles.contains(link.rest) { continue }
                    let note = Self.withoutTitle(link.rest, titles: titles)
                    if note != link.rest {
                        if !note.isEmpty, seenRemarks.insert(note).inserted {
                            remark += (remark.isEmpty ? "" : "\n\n") + note
                        }
                        continue
                    }
                }
            }
            if !titles.contains(compact) { text += (text.isEmpty ? "" : "\n\n") + snippet }
        }
    }

    private func matches(_ incoming: String, fallbackKey: String?) -> Bool {
        let incomingKey = LinkText.identity(incoming)
        let addressKey = address.map(LinkText.identity)
        return incomingKey == addressKey || incomingKey == fallbackKey
    }

    private static func sharedLink(in text: String) -> (address: String, rest: String)? {
        bareAddress(text).map { (address: $0, rest: "") } ?? LinkText.only(in: text)
    }

    private static func bareAddress(_ text: String) -> String? {
        guard !text.contains(where: \.isWhitespace) else { return nil }
        return ArticleBlock.webAddress(text)?.absoluteString
    }

    private static func withoutTitle(_ text: String, titles: [String]) -> String {
        for title in titles where !title.isEmpty {
            if text.hasPrefix(title + " ") { return String(text.dropFirst(title.count + 1)) }
            if text.hasSuffix(" " + title) { return String(text.dropLast(title.count + 1)) }
        }
        return text
    }

    /// The title, when the other app gave none or too much of one.
    mutating func settle() {
        let first = Optional(DefaultTitle.note(text)).flatMap { $0.isEmpty ? nil : $0 }
        if title.count > 120 {
            // Some apps put the whole text where the title belongs.
            if text.isEmpty, visiblePage == nil { text = title }
            title = String(title.split(separator: "\n").first?.prefix(60) ?? "")
        }
        let given = !title.isEmpty
        if title.isEmpty { title = first ?? files.first?.name ?? address.flatMap(DefaultTitle.link) ?? "未命名" }
        // A title that came alone is what was shared, but not when files were left out.
        if given, address == nil, files.isEmpty, text.isEmpty, missed + tooLarge + tooMany + refused == 0 { text = title }
    }

    /// The name of a file with an ending that says its kind. A dot in a name, as in a time of day, is no ending.
    static func named(_ name: String, ending: String?) -> String {
        guard let ending, !ending.isEmpty, UTType(filenameExtension: URL(filePath: name).pathExtension)?.isDeclared != true else { return name }
        return name + "." + ending
    }

    @MainActor private static func file(_ provider: NSItemProvider, _ type: UTType, room: Int) async -> Result<(name: String, data: Data), InboxFolder.Problem> {
        let suggested = provider.suggestedName
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(for: type) { url, _, _ in
                // The file is gone when this closure ends. A large one would end the extension, so its size is asked first.
                guard let url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return done.resume(returning: .failure(.disk)) }
                guard size <= room else { return done.resume(returning: .failure(.tooLarge)) }
                guard let data = try? Data(contentsOf: url) else { return done.resume(returning: .failure(.disk)) }
                var name = suggested ?? url.lastPathComponent
                name = named(name, ending: url.pathExtension)
                done.resume(returning: .success((name, data)))
            }
        }
    }

    /// Safari names selected words only plain text, without an encoding, and then the system reads no string from them.
    @MainActor private static func words(_ provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: String.self), let text = await object(provider, String.self) { return text }
        guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else { return nil }
        return await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { value, _ in
                let text: String? = switch value {
                case let text as String: text
                case let text as NSAttributedString: text.string
                case let data as Data: String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                default: nil
                }
                done.resume(returning: text)
            }
        }
    }

    @MainActor private static func object<T: _ObjectiveCBridgeable & Sendable>(_ provider: NSItemProvider, _ type: T.Type) async -> T?
        where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: type) { value, _ in done.resume(returning: value) }
        }
    }
}
