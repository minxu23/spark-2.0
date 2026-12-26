import Foundation
import ImageIO
import SparkCore
import UniformTypeIdentifiers

/// What another app hands over to the share sheet. The phone and the Mac read it the same way.
public struct ShareIntake: Sendable {
    public var title = ""
    public var address: String?
    public var text = ""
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
    @MainActor public static func read(_ items: [NSExtensionItem], keeps: (String) -> Bool = { _ in true }) async -> ShareIntake {
        var result = ShareIntake(), size = 0
        result.title = items.lazy.compactMap { $0.attributedTitle?.string ?? $0.attributedContentText?.string }.first { !$0.isEmpty } ?? ""
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            // A file also offers itself as an address, so files come first.
            if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) || $0.conforms(to: .pdf) || $0.conforms(to: .movie) })
                ?? (provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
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
            } else if provider.canLoadObject(ofClass: URL.self), let url = await object(provider, URL.self), ["http", "https"].contains(url.scheme?.lowercased()) {
                result.address = url.absoluteString
            } else if let text = await words(provider) {
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.address == nil, let url = URL(string: words), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil {
                    result.address = words
                } else if result.address == nil, let link = LinkText.only(in: words) {
                    // Many apps share a title, the address and an invitation as one text.
                    result.address = link.address
                    if result.title.isEmpty || result.title == words { result.title = String(link.rest.prefix(120)) }
                    if !link.rest.isEmpty, link.rest != result.title { result.remark = link.rest }
                } else if words != result.title {
                    result.text += (result.text.isEmpty ? "" : "\n\n") + words
                }
            } else {
                result.missed += 1
            }
        }
        result.settle()
        return result
    }

    /// The title, when the other app gave none or too much of one.
    mutating func settle() {
        let first = text.split(separator: "\n").first.map { String($0.prefix(60)) }
        if title.count > 120 {
            // Some apps put the whole text where the title belongs.
            if text.isEmpty { text = title }
            title = String(title.split(separator: "\n").first?.prefix(60) ?? "")
        }
        let given = !title.isEmpty
        if title.isEmpty { title = first ?? files.first?.name ?? address.flatMap { URL(string: $0)?.host() } ?? "未命名" }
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
