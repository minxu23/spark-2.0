import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Fetches the pictures that a page shows, so that the article keeps them without the network.
/// They are asked for without cookies. Only a site that refuses learns on which site they were seen.
struct PagePictures: Sendable {
    /// The text names the stored pictures. One that is missing keeps its address there.
    struct Taken: Sendable {
        var text: String
        var files = [(name: String, data: Data)]()
        var missing = 0
        /// Icons of an article that is there already.
        var tiny = 0
        var note: String? {
            if missing > 0 { return "有 \(missing) 张图片没有取到，可以在浏览器里看。" }
            return tiny > 0 && files.isEmpty ? "网页里只有图标大小的图片，没有存下。" : nil
        }
    }

    /// A picture in Markdown and where it stands.
    struct Reference {
        /// With the link around it, because a stored picture opens in Spark.
        var range: Range<String.Index>
        let alt, address: String
        /// Nothing else stands on its line but the marks of a quote, which are these.
        let isAlone: Bool
        let quote: String
    }

    private enum Answer: Sendable {
        case picture(Data, String)
        /// Marks that count visitors, and icons.
        case tiny
        case missing
    }

    static let most = 24
    /// Below the limit of the service for one article, because the text and its pictures travel in one request.
    static let mostBytes = 8 * 1024 * 1024
    /// What one page may load in all, because the network may be a paid one.
    static let mostLoaded = 40 * 1024 * 1024
    /// A file up to this size stays as it came.
    static let plain = 600_000
    static let moving = 3_000_000

    let load: Subscriptions.Load
    var patience = Duration.seconds(45)

    /// In a text that `isNew`, icons leave it and a picture in the middle of a line gets a place of its own, where the reader draws it.
    /// In an article that is there already the notes count the paragraphs, so only pictures that stand alone take part.
    func take(_ text: String, of page: String? = nil, beside files: [LocalLibrary.Entry.File], isNew: Bool) async -> Taken {
        let original = text, plain = text.contains("![") ? text.replacing("\r\n", with: "\n") : text
        let text = isNew ? Self.apart(plain) : plain
        let references = Self.references(in: text).filter { isNew || $0.isAlone }
        var addresses = [String](), known = Set<String>()
        for reference in references where known.insert(reference.address).inserted { addresses.append(reference.address) }
        let found = await load(Array(addresses.prefix(max(0, min(Self.most, InboxFolder.maxFiles - files.count)))), of: page)

        var taken = Taken(text: text), names = [String: String?]()
        var used = Set(files.map { $0.name.lowercased() }), number = 0
        var room = min(Self.mostBytes, InboxFolder.maxBytes - files.reduce(0) { $0 + $1.size })
        for address in addresses {
            // One after the other, because an open picture is many times as large as its file.
            switch found[address].map(Self.fitting) ?? .missing {
            case .picture(let data, let ending) where data.count <= room:
                repeat { number += 1 } while used.contains("图片-\(number).\(ending)")
                let name = "图片-\(number).\(ending)"
                used.insert(name)
                names[address] = name
                taken.files.append((name, data))
                room -= data.count
            case .tiny: if isNew { names[address] = .some(nil) } else { taken.tiny += 1 }
            default: taken.missing += 1
            }
        }
        if !isNew, names.isEmpty { taken.text = original }
        for reference in references.reversed() {
            guard let name = names[reference.address] else { continue }
            let picture = name.map { "![\(reference.alt)](<\($0)>)" }
            if let picture, !reference.isAlone {
                // Below the paragraph, the list or the table, and in the same quote.
                let end = Self.end(of: reference, in: taken.text)
                taken.text.insert(contentsOf: "\n\(reference.quote)\n\(reference.quote)\(picture)", at: end)
                taken.text.replaceSubrange(reference.range, with: "")
            } else { taken.text.replaceSubrange(reference.range, with: picture ?? "") }
        }
        return taken
    }

    private func load(_ addresses: [String], of page: String?) async -> [String: Data] {
        var found = [String: Data](), loaded = 0, rest = addresses[...]
        let end = ContinuousClock.now + patience
        while !rest.isEmpty, ContinuousClock.now < end, !Task.isCancelled {
            // Each of them may be as large as the limit of one.
            let count = min(4, (Self.mostLoaded - loaded) / FeedSource.limit)
            guard count > 0 else { break }
            await withTaskGroup(of: (String, Data?, Int)?.self) { group in
                for address in rest.prefix(count) {
                    group.addTask {
                        do {
                            let data = try await fetch(address, of: page)
                            return (address, data, data.count)
                        } catch { return (address, nil, (error as? URLError)?.code == .dataLengthExceedsMaximum ? FeedSource.limit : 0) }
                    }
                }
                group.addTask { try? await Task.sleep(until: end); return nil }
                for _ in rest.prefix(count) {
                    guard let answer = await group.next(), let (address, data, size) = answer else { break }
                    found[address] = data
                    loaded += size
                }
                group.cancelAll()
            }
            rest = rest.dropFirst(count)
        }
        return found
    }

    /// Where the lines end that belong together with this one.
    private static func end(of reference: Reference, in text: String) -> String.Index {
        var place = reference.range.upperBound
        while let next = text[place...].firstIndex(of: "\n") {
            let line = text[text.index(after: next)...].prefix { $0 != "\n" }
            if line.allSatisfy({ " >\t".contains($0) }) { return next }
            place = line.endIndex
        }
        return text.endIndex
    }

    /// Lines that show only pictures become paragraphs of their own, without the marks of a list, a heading or bold words.
    static func apart(_ text: String) -> String {
        var references = references(in: text)[...], lines = [String](), isAfter = false
        guard !references.isEmpty else { return text }
        func isBlank(_ line: some StringProtocol) -> Bool { line.allSatisfy { " >\t".contains($0) } }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let here = references.prefix { $0.range.lowerBound < line.endIndex }
            references = references.dropFirst(here.count)
            var rest = "", place = line.startIndex
            for reference in here { rest += line[place..<reference.range.lowerBound]; place = reference.range.upperBound }
            rest += line[place...]
            let isOnly = !here.isEmpty && rest.replacing(/^[\s>]*\d+[.)]\s/, with: "").allSatisfy { " \t>-*+#_".contains($0) }
            if isAfter || isOnly, let last = lines.last, !isBlank(last), !isBlank(line) { lines.append(here.first?.quote ?? "") }
            if isOnly {
                for (index, reference) in here.enumerated() {
                    if index > 0 { lines.append(reference.quote) }
                    lines.append(reference.quote + text[reference.range])
                }
            } else { lines.append(String(line)) }
            isAfter = isOnly
        }
        return lines.joined(separator: "\n")
    }

    /// The pictures on the web that the text shows. Code only speaks of them.
    static func references(in text: String) -> [Reference] {
        var found = [Reference](), isCode = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.drop(while: { $0 == " " || $0 == ">" }).hasPrefix("```") { isCode.toggle(); continue }
            guard !isCode, line.contains("![") else { continue }
            // No part goes on over the beginning of another picture, so text that is made to look like many costs little.
            var ticks = 0, place = line.startIndex, end = line.startIndex
            let quote = line.prefix { $0 == " " || $0 == ">" }
            for match in line.matches(of: /!\[([^\[\]]{0,2000})\]\((?:<(https?:[^<>]{1,4000})>|(https?:[^)\s\[\]]{1,4000}))(?:\s{1,8}"[^"\[\]]{0,1000}")?\)/) {
                ticks += line[place..<match.range.lowerBound].count { $0 == "`" }
                place = match.range.lowerBound
                // The address of a link can look like the next picture.
                guard ticks.isMultiple(of: 2), place >= end else { continue }
                var range = match.range
                if line[..<range.lowerBound].last == "[", let link = line[range.upperBound...].prefixMatch(of: /\]\((?:<[^<>]{0,8000}>|[^)\s]{0,8000})\)/) {
                    range = line.index(before: range.lowerBound)..<link.range.upperBound
                }
                end = range.upperBound
                let isAlone = line[quote.endIndex..<max(quote.endIndex, range.lowerBound)].allSatisfy(\.isWhitespace) && line[range.upperBound...].allSatisfy(\.isWhitespace)
                found.append(.init(range: range, alt: String(match.1), address: String(match.2 ?? match.3 ?? ""), isAlone: isAlone, quote: quote.contains(">") ? String(quote) : ""))
            }
        }
        return found
    }

    private func fetch(_ address: String, of page: String?) async throws -> Data {
        guard let url = URL(string: address).flatMap(FeedSource.encrypted) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        do { return try await load(request).data } catch let refused as FeedSource.Refused where [401, 403].contains(refused.status) {
            // Some sites show their pictures only on their own pages. They learn the name of the site and not which article it was.
            guard let host = page.flatMap({ URL(string: $0) })?.host() else { throw refused }
            request.setValue("https://\(host)/", forHTTPHeaderField: "Referer")
            return try await load(request).data
        }
    }

    /// Large pictures get smaller. What cannot be read counts as missing.
    private static func fitting(_ data: Data) -> Answer {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete, let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return .missing }
        guard width >= 40, height >= 40 else { return .tiny }
        // A small file can claim to be huge.
        guard width <= 30_000, height <= 30_000, width * height <= 40_000_000 else { return .missing }
        let endings: [UTType: String] = [.jpeg: "jpg", .png: "png", .gif: "gif", .webP: "webp"]
        // Only the first picture of a moving one could be made smaller.
        if data.count <= (CGImageSourceGetCount(source) > 1 ? moving : plain), let ending = endings[type] { return .picture(data, ending) }
        // A long picture keeps its width, or its words could not be read.
        let scale = min(1, 1600 / Double(min(width, height)), (10_000_000 / Double(width * height)).squareRoot())
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(1, Int(Double(max(width, height)) * scale))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), let smaller = jpeg(image) else { return .missing }
        return .picture(smaller, "jpg")
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height), result = NSMutableData()
        guard let page = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // JPEG knows no clear places, which would turn black.
        page.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        page.fill(whole)
        page.draw(image, in: whole)
        guard let flat = page.makeImage(), let target = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, flat, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(target) ? result as Data : nil
    }
}
