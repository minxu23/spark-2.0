import ImageIO
import SwiftUI

/// A piece of an article in reading order.
enum TextPart: Equatable {
    case text(String), picture(String)

    static func words(_ text: Substring) -> [TextPart] {
        let text = text.trimmingCharacters(in: .newlines)
        return text.allSatisfy(\.isWhitespace) ? [] : [.text(text)]
    }
}

/// References from a stored text to its own attachments.
enum AttachmentText {
    static let folder = "attachments/"

    static func address(_ name: String) -> String {
        folder + name.replacing("%", with: "%25").replacing("<", with: "%3C").replacing(">", with: "%3E")
            .replacing("#", with: "%23").replacing("?", with: "%3F")
    }

    /// The attachment that a picture reference means, if it uses the shared folder name.
    static func name(_ link: String) -> String? {
        guard link.hasPrefix(folder) else { return nil }
        return String(link.dropFirst(folder.count)).removingPercentEncoding
    }

    /// Splits a stored text at the pictures among its attachments.
    static func parts(_ text: String, names: Set<String>) -> [TextPart] {
        guard !names.isEmpty else { return [.text(text)] }
        let source = text as NSString
        var parts = [TextPart]()
        var start = 0
        func words(to end: Int) {
            parts += TextPart.words(Substring(source.substring(with: NSRange(location: start, length: end - start))))
        }
        for reference in ArticlePicture.references(in: text) {
            guard let name = name(reference.link), names.contains(name) else { continue }
            words(to: reference.range.location)
            parts.append(.picture(name))
            start = NSMaxRange(reference.range)
        }
        words(to: source.length)
        return parts
    }

    /// Small copies for reading. Attachments that are not pictures are left out.
    static func pictures(_ attachments: ServiceAttachments) -> [String: ArticleParcel.Thumbnail] {
        var result = [String: ArticleParcel.Thumbnail]()
        for item in attachments.items {
            guard let source = CGImageSourceCreateWithData(item.bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 1400,
                  ] as CFDictionary) else { continue }
            result[item.name] = .init(image: image)
        }
        return result
    }
}

/// Markers in public text. Number 1 stands for the first published picture.
enum PublicPlaces {
    private static var marker: Regex<(Substring, Substring)> { /［图片 ?(\d{1,3})］/ }

    static func numbers(in text: String) -> Set<Int> { Set(text.matches(of: marker).compactMap { Int($0.1) }) }

    /// Numbers the chosen pictures again and removes the places of the others.
    static func renumbered(_ text: String, chosen: [Int]) -> String {
        let result = text.replacing(marker) { match in
            guard let number = Int(match.1), let position = chosen.firstIndex(of: number - 1) else { return "" }
            return "［图片 \(position + 1)］"
        }
        return result.replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parts(_ text: String, count: Int) -> [TextPart] {
        var parts = [TextPart]()
        var start = text.startIndex
        for match in text.matches(of: marker) {
            guard let number = Int(match.1), (1...max(count, 1)).contains(number), count > 0 else { continue }
            parts += TextPart.words(text[start..<match.range.lowerBound])
            parts.append(.picture(String(number)))
            start = match.range.upperBound
        }
        return parts + TextPart.words(text[start...])
    }
}

/// Text with its pictures where the author put them.
struct PlacedText<Picture: View>: View {
    let parts: [TextPart]
    var lazy = false
    @ViewBuilder let picture: (String) -> Picture

    var body: some View {
        if lazy { LazyVStack(alignment: .leading, spacing: 8) { content } } else { VStack(alignment: .leading, spacing: 8) { content } }
    }

    private var content: some View {
        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
            switch part {
            case .text(let text): LongText(text: text, lazy: lazy)
            case .picture(let key): picture(key)
            }
        }
    }
}

struct PlacedPicture: View {
    let image: CGImage
    let label: String

    var body: some View {
        Image(decorative: image, scale: 2).resizable().scaledToFit()
            .frame(maxWidth: min(CGFloat(image.width), 640), maxHeight: 480, alignment: .leading)
            .accessibilityHidden(false).accessibilityLabel(Text(verbatim: label))
    }
}

/// A copy stored at a service, as its readers see it.
struct StoredText: View {
    let document: ServiceConnection.Document
    @State private var pictures = [String: ArticleParcel.Thumbnail]()
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if failed { Text("图片没有通过校验，未显示。").foregroundStyle(Theme.muted) }
            PlacedText(parts: AttachmentText.parts(document.body ?? "", names: Set(pictures.keys)), lazy: true) { name in
                if let picture = pictures[name] { PlacedPicture(image: picture.image, label: name) }
            }
        }
        .task(id: "\(document.id)-\(document.rev)") {
            guard let wire = document.attachments, !wire.isEmpty else { return }
            let found = await Task.detached(priority: .userInitiated) {
                (try? ServiceAttachments(received: wire)).map(AttachmentText.pictures)
            }.value
            guard !Task.isCancelled else { return }
            pictures = found ?? [:]
            failed = found == nil
        }
    }
}
