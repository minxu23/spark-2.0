import CoreGraphics
import Foundation
import SparkCore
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
            if missing > 0 { return "有\(missing)张图片没有取到，可以在浏览器里看。" }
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
    /// Advertisements stay away when an article is collected, not when one of the library goes to a phone.
    var skipsAds = true
    /// Fingerprints of pictures that the person took out before. Compared as they come from the web,
    /// because a large one is made smaller before it is kept.
    var unwanted = Set<String>()

    /// In a text that `isNew`, icons leave it and a picture in the middle of a line gets a place of its own, where the reader draws it.
    /// In an article that is there already the notes count the paragraphs, so only pictures that stand alone take part.
    func take(_ text: String, of page: String? = nil, beside files: [LocalLibrary.Entry.File], isNew: Bool,
              embedded: [String: Data] = [:], allowPageReload: Bool = true) async -> Taken {
        let original = text, plain = text.contains("![") ? text.replacing("\r\n", with: "\n") : text
        let text = isNew ? Self.apart(plain) : plain
        let references = Self.references(in: text).filter { isNew || $0.isAlone }
        var keys = [String](), variants = [String: [String]]()
        for reference in references {
            let key = PagePictureSource.key(reference.address)
            if variants[key] == nil { keys.append(key) }
            // Keep a bounded set of alternatives for each picture.
            if variants[key, default: []].count < 8, !variants[key, default: []].contains(reference.address) {
                variants[key, default: []].append(reference.address)
            }
        }
        let chosen = keys.prefix(max(0, min(Self.most, InboxFolder.maxFiles - files.count)))
        var found = Self.loaded(embedded)
        let missing = chosen.filter { found[$0]?.useful != true }
        let fetched = await collect(missing.map { ($0, variants[$0] ?? []) }, of: page, allowPageReload: allowPageReload)
        found.merge(fetched) { _, new in new }
        return Self.attach(original: original, text: text, references: references, keys: keys, found: found, files: files, isNew: isNew, page: page, skipsAds: skipsAds,
                           unwanted: unwanted)
    }

    /// The share extension has no network. Use exactly the same validation and file naming as the app.
    static func embedded(_ text: String, data: [String: Data], beside files: [LocalLibrary.Entry.File], page: String? = nil) -> Taken {
        let plain = apart(text)
        let refs = references(in: plain)
        var seen = Set<String>()
        let keys = refs.map { PagePictureSource.key($0.address) }.filter { seen.insert($0).inserted }
        return attach(original: text, text: plain, references: refs, keys: keys, found: loaded(data), files: files, isNew: true, page: page, skipsAds: true, unwanted: [])
    }

    private static func loaded(_ data: [String: Data]) -> [String: Loaded] {
        var images = [String: Loaded]()
        for address in data.keys.sorted() {
            guard let bytes = data[address] else { continue }
            let key = PagePictureSource.key(address)
            if images[key]?.useful != true { images[key] = Loaded(original: bytes, answer: fitting(bytes, privateCopy: true)) }
        }
        return images
    }

    private static func attach(original: String, text: String, references: [Reference], keys: [String], found: [String: Loaded],
                               files: [LocalLibrary.Entry.File], isNew: Bool, page: String?, skipsAds: Bool,
                               unwanted: Set<String>) -> Taken {
        let chosen = keys.prefix(max(0, min(Self.most, InboxFolder.maxFiles - files.count)))
        let aliases = isNew ? PagePictureSource.duplicates(keys: Array(chosen), data: found.filter { $0.value.useful }.mapValues(\.original)) : [:]

        var alternatives = [String: [String]]()
        for key in chosen {
            if let canonical = aliases[key] { alternatives[canonical, default: []].append(key) }
        }

        var taken = Taken(text: text), names = [String: String?]()
        // Only a text that is new here: one that is there already stays as the person has seen it.
        var advertisements = isNew && skipsAds ? Set(AdPictures.places(in: text, of: page.flatMap { URL(string: $0) }) { found[PagePictureSource.key($0)]?.original }
            .map { PagePictureSource.key($0) }) : []
        if isNew && skipsAds && !unwanted.isEmpty {
            advertisements.formUnion(found.filter { unwanted.contains(SparkTransport.fingerprint($0.value.original)) }.keys)
            advertisements.formUnion(references.filter { unwanted.contains(PictureRemoval.plain($0.address)) }.map { PagePictureSource.key($0.address) })
        }
        var used = Set(files.map { $0.name.lowercased() }), number = 0
        var room = min(Self.mostBytes, InboxFolder.maxBytes - files.reduce(0) { $0 + $1.size })
        var written = Set<String>()
        for key in keys {
            let canonical = aliases[key] ?? key
            guard written.insert(canonical).inserted else { continue }
            if advertisements.contains(key) { names[canonical] = .some(nil); continue }
            guard taken.files.count < chosen.count else { taken.missing += 1; continue }
            let answer = found[canonical]?.answer ?? .missing
            let fitting = ([canonical] + (alternatives[canonical] ?? [])).lazy.compactMap { candidate -> (Data, String)? in
                guard case .picture(let data, let ending) = found[candidate]?.answer ?? .missing,
                      data.count <= room else { return nil }
                return (data, ending)
            }.first
            if let (data, ending) = fitting {
                repeat { number += 1 } while used.contains("图片-\(number).\(ending)")
                let name = "图片-\(number).\(ending)"
                used.insert(name)
                names[canonical] = name
                taken.files.append((name, data))
                room -= data.count
            } else if case .tiny = answer {
                if isNew { names[canonical] = .some(nil) } else { taken.tiny += 1 }
            } else {
                taken.missing += 1
            }
        }
        guard !names.isEmpty else { taken.text = original; return taken }
        var duplicateLines = Set<String.Index>()
        var previous: (Reference, String)?
        if isNew {
            for reference in references {
                let key = PagePictureSource.key(reference.address)
                let canonical = aliases[key] ?? key
                if let name = names[canonical] ?? nil, reference.isAlone {
                    if let (last, lastName) = previous, lastName == name, last.quote == reference.quote,
                       text[last.range.upperBound..<reference.range.lowerBound].allSatisfy({ $0.isWhitespace || $0 == ">" }) {
                        duplicateLines.insert(reference.range.lowerBound)
                    }
                    previous = (reference, name)
                } else { previous = nil }
            }
        }
        for reference in references.reversed() {
            let key = PagePictureSource.key(reference.address)
            guard let name = names[aliases[key] ?? key] else { continue }
            if duplicateLines.contains(reference.range.lowerBound) {
                let line = reference.range.lowerBound
                let start = text[..<line].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
                let end = text[reference.range.upperBound...].firstIndex(of: "\n").map { text.index(after: $0) } ?? text.endIndex
                taken.text.removeSubrange(start..<end)
                continue
            }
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

    private struct Loaded: Sendable {
        let original: Data
        let answer: Answer
        var useful: Bool { if case .picture = answer { true } else { false } }
    }

    private func collect(_ groups: [(String, [String])], of page: String?, allowPageReload: Bool) async -> [String: Loaded] {
        var found = [String: Loaded](), loaded = 0
        let end = ContinuousClock.now + patience
        let candidates = groups.map { key, urls in (key, PagePictureSource.candidates(urls)) }
        for round in 0..<(candidates.map { $0.1.count }.max() ?? 0) {
            let pending = candidates.compactMap { key, urls -> (String, String)? in
                (found[key]?.useful != true && round < urls.count) ? (key, urls[round]) : nil
            }
            await loadRound(pending, page: page, end: end, found: &found, loaded: &loaded)
        }
        let expired = Set(groups.map(\.0).filter { $0.hasPrefix("xhs/") && found[$0]?.useful != true })
        if allowPageReload, !expired.isEmpty, let page, let url = URL(string: page), PagePictureSource.isRedNote(url),
           let url = FeedSource.encrypted(url), Self.mostLoaded - loaded >= FeedSource.limit,
           ContinuousClock.now < end, !Task.isCancelled {
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue(PagePictureSource.mobileAgent, forHTTPHeaderField: "User-Agent")
            let fresh: Subscriptions.Answer? = await withTaskGroup(of: Subscriptions.Answer?.self) { group in
                let request = request
                group.addTask { try? await load(request) }
                group.addTask { try? await Task.sleep(until: end); return nil }
                let result = await group.next() ?? nil
                group.cancelAll()
                return result
            }
            if let fresh {
                loaded += fresh.data.count
                let urls = PagePictureSource.redNotePictures(fresh.data, at: fresh.address)
                let pending = groups.compactMap { key, old -> (String, String)? in
                    guard expired.contains(key), let url = urls[key], !old.contains(url.absoluteString) else { return nil }
                    return (key, url.absoluteString)
                }
                await loadRound(pending, page: page, end: end, found: &found, loaded: &loaded)
            }
        }
        return found
    }

    private func loadRound(_ pending: [(String, String)], page: String?, end: ContinuousClock.Instant,
                           found: inout [String: Loaded], loaded: inout Int) async {
        var rest = pending[...]
        while !rest.isEmpty, ContinuousClock.now < end, !Task.isCancelled {
            let count = min(4, (Self.mostLoaded - loaded) / FeedSource.limit)
            guard count > 0 else { break }
            let batch = rest.prefix(count)
            await withTaskGroup(of: (String, Data?, Int)?.self) { group in
                for (key, address) in batch {
                    group.addTask {
                        do {
                            let data = try await fetch(address, of: page)
                            return (key, data.count <= FeedSource.limit ? data : nil, data.count)
                        } catch {
                            let size = (error as? URLError)?.code == .dataLengthExceedsMaximum ? FeedSource.limit : 0
                            return (key, nil, size)
                        }
                    }
                }
                group.addTask { try? await Task.sleep(until: end); return nil }
                for _ in batch {
                    guard let next = await group.next(), let (key, data, size) = next else { break }
                    loaded += size
                    guard let data else { continue }
                    let answer = Self.fitting(data)
                    if case .missing = answer { continue }
                    found[key] = Loaded(original: data, answer: answer)
                }
                group.cancelAll()
            }
            rest = rest.dropFirst(count)
        }
    }

    /// Where the lines end that belong together with this one.
    static func end(of reference: Reference, in text: String) -> String.Index {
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
        try Task.checkCancellation()
        guard let url = URL(string: address).flatMap(FeedSource.encrypted), url.host?.lowercased() != "spark.invalid",
              page.map({ LinkText.identity($0) != LinkText.identity(address) }) ?? true else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        // FeedSource consumes this locally before starting the request.
        request.mainDocumentURL = page.flatMap(URL.init(string:))
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        do { return try await load(request).data } catch let refused as FeedSource.Refused where [401, 403].contains(refused.status) {
            // Some sites show their pictures only on their own pages. They learn the name of the site and not which article it was.
            guard let host = page.flatMap({ URL(string: $0) })?.host() else { throw refused }
            request.setValue("https://\(host)/", forHTTPHeaderField: "Referer")
            return try await load(request).data
        }
    }

    /// Large pictures get smaller. What cannot be read counts as missing.
    private static func fitting(_ data: Data, privateCopy: Bool = false) -> Answer {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete, let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return .missing }
        guard width >= 40, height >= 40 else { return .tiny }
        // A small file can claim to be huge.
        guard width <= 30_000, height <= 30_000, width * height <= 40_000_000 else { return .missing }
        let endings: [UTType: String] = [.jpeg: "jpg", .png: "png", .gif: "gif", .webP: "webp"]
        // Only the first picture of a moving one could be made smaller.
        if !privateCopy, data.count <= (CGImageSourceGetCount(source) > 1 ? moving : plain), let ending = endings[type] { return .picture(data, ending) }
        // A long picture keeps its width, or its words could not be read.
        let scale = min(1, 1600 / Double(min(width, height)), (10_000_000 / Double(width * height)).squareRoot())
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(1, Int(Double(max(width, height)) * scale))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return .missing }
        if privateCopy, type == .png {
            let pixels = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(pixels, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, image, nil)
                if CGImageDestinationFinalize(dest), pixels.length <= plain { return .picture(pixels as Data, "png") }
            }
        }
        guard let smaller = jpeg(image) else { return .missing }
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

/// URL policy shared by new Apple clips and Mac's Spark 1.0 backfill.
public enum PagePictureSource {
    private static func belongs(_ host: String, to domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    public static func isRedNote(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return RedNote.hosts.contains { belongs(host, to: $0) }
    }

    private static func weChat(_ url: URL) -> String? {
        let host = url.host()?.lowercased() ?? ""
        return ["qpic", "qlogo"].first { belongs(host, to: "mmbiz.\($0).cn") }
    }

    public static func fileID(_ url: URL) -> String? {
        let host = url.host()?.lowercased() ?? ""
        guard ["rednotecdn.com", "xhscdn.com"].contains(where: { belongs(host, to: $0) }),
              let id = url.lastPathComponent.split(separator: "!", omittingEmptySubsequences: false).first,
              id.wholeMatch(of: /[A-Za-z0-9_-]{20,}/) != nil else { return nil }
        return String(id)
    }

    /// Only useful files participate. Tiny placeholders are filtered before grouping.
    public static func duplicates(keys: [String], data: [String: Data]) -> [String: String] {
        var byBytes = [Data: [String]]()
        var looks = [(key: String, look: PictureLook)]()
        for key in keys {
            guard let item = data[key] else { continue }
            byBytes[item, default: []].append(key)
        }
        var aliases = [String: String]()
        for key in keys {
            guard let item = data[key], let same = byBytes[item], same.first == key else { continue }
            for copy in same.dropFirst() { aliases[copy] = key }
            if let look = PictureLook(item) { looks.append((key, look)) }
        }
        var winners = [(key: String, look: PictureLook)](), details = PictureDetails(data: data)
        for item in looks.enumerated().sorted(by: {
            let a = $0.element.look.area, b = $1.element.look.area
            return a == b ? $0.offset < $1.offset : a > b
        }).map(\.element) {
            if let winner = winners.first(where: {
                $0.look.matches(item.look) && details.same($0.key, item.key, at: item.look)
            }) { aliases[item.key] = winner.key }
            else { winners.append(item) }
        }
        for key in keys {
            if let parent = aliases[key], let winner = aliases[parent] { aliases[key] = winner }
        }
        return aliases
    }

    /// X serves post images from a separate host. Never extend this to a generic remote image proxy.
    public static func postImage(_ url: URL, from origin: URL) -> Bool {
        guard origin.scheme == "https", SitePages.isPost(origin), origin.user == nil, origin.password == nil,
              (origin.port ?? 443) == 443, url.scheme == "https", url.host?.lowercased() == "pbs.twimg.com",
              (url.port ?? 443) == 443, url.user == nil, url.password == nil,
              url.absoluteString.utf8.count <= 2048 else { return false }
        return url.path().wholeMatch(of: /\/(?:media|tweet_video_thumb|amplify_video_thumb|ext_tw_video_thumb)\/(?:\d+\/)?(?:[a-zA-Z0-9_-]+\/)?[a-zA-Z0-9_-]+(?:\.(?:jpg|jpeg|png|webp|gif))?/) != nil
    }

    public static func acceptsPicture(_ url: URL, from origin: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              let host = url.host, let source = origin.host, origin.scheme == "https" else { return false }
        if host.lowercased() == source.lowercased() { return url.port == origin.port }
        guard (url.port ?? 443) == 443 else { return false }
        if source.lowercased() == "mp.weixin.qq.com" { return weChat(url) != nil }
        return postImage(url, from: origin) || isRedNote(origin) && fileID(url) != nil
    }

    public static func key(_ address: String) -> String {
        guard let url = URL(string: address) else { return address }
        if let id = fileID(url) { return "xhs/" + id }
        let path = url.path().split(separator: "/")
        if let kind = weChat(url), path.count >= 2 { return "\(kind)/\(path[0])/\(path[1])" }
        return address
    }

    public static func weChatThumbnail(_ url: URL) -> URL? {
        guard weChat(url) != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var path = parts.percentEncodedPath.split(separator: "/").map(String.init)
        guard path.count >= 2 else { return nil }
        if path.count == 2 { path.append("640") }
        else if path[2] == "0" { path[2] = "640" }
        else { return nil }
        parts.percentEncodedPath = "/" + path.joined(separator: "/")
        return parts.url
    }

    private static func preference(_ address: String) -> Int {
        guard let url = URL(string: address) else { return 0 }
        let size = url.path().split(separator: "/").dropFirst(2).first.flatMap { Int($0) }
        let query = url.query()?.lowercased() ?? ""
        let compressed = ["tp=webp", "wx_fmt=webp", "format/webp", "format=webp", "imageview2", "imagemogr2", "thumbnail"]
        let format = compressed.contains(where: query.contains) ? 0 : 2
        guard weChat(url) != nil else { return format }
        // The original comes first, then the largest explicit version. Format breaks same-size ties.
        return (size == nil || size == 0 ? 10_001 : max(0, min(10_000, size ?? 0))) * 4 + format
    }

    public static func candidates(_ urls: [String]) -> [String] {
        let ordered = urls.enumerated().sorted {
            let a = preference($0.element), b = preference($1.element)
            return a == b ? $0.offset < $1.offset : a > b
        }.map(\.element)
        var seen = Set<String>()
        return (ordered + ordered.compactMap { URL(string: $0).flatMap(weChatThumbnail)?.absoluteString }).filter { seen.insert($0).inserted }
    }

    public static let mobileAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Parse the same note state used for initial capture, without a browser or cookies.
    public static func redNotePictures(_ data: Data, at page: URL) -> [String: URL] {
        guard isRedNote(page), data.count <= FeedSource.limit else { return [:] }
        let html = String(decoding: data, as: UTF8.self)
        var addresses = [String]()
        if let state = html.range(of: "window.__INITIAL_STATE__"),
           let end = html.range(of: "</script", options: .caseInsensitive, range: state.upperBound..<html.endIndex),
           let note = try? RedNote.page([String(html[state.lowerBound..<end.lowerBound]), "", "", ""], at: page) {
            addresses = PagePictures.references(in: note.text).map(\.address)
        }
        addresses += PagePictures.references(in: FeedText.markdown(html, base: page)).map(\.address)
        var result = [String: URL]()
        for address in addresses {
            guard let url = URL(string: address).flatMap(FeedSource.encrypted), let id = fileID(url) else { continue }
            let key = "xhs/" + id
            if result[key] == nil { result[key] = url }
        }
        return result
    }
}

/// Compare a small oriented luminance image. Flat and animated pictures cannot be matched this way.
/// Tables, charts and formulas on white look alike at this size, so a match is only a candidate for `PictureDetails`.
private struct PictureLook {
    let area: Int
    let width: Int
    let height: Int
    let aspect: Double
    let pixels: [UInt8]

    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              (40...30_000).contains(width), (40...30_000).contains(height), width * height <= 40_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256
              ] as CFDictionary),
              let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let buffer = context.data else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        let pixels = Array(UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: 4096))
        let mean = Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count)
        let variance = pixels.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / Double(pixels.count)
        guard variance >= 4 else { return nil }
        self.pixels = pixels
        area = width * height
        // The facts describe the stored picture, the thumbnail the one that is shown.
        let turned = (width > height) != (image.width > image.height) && image.width != image.height
        (self.width, self.height) = turned ? (height, width) : (width, height)
        aspect = Double(image.width) / Double(image.height)
    }

    func matches(_ other: Self) -> Bool {
        guard abs(aspect - other.aspect) / max(aspect, other.aspect) <= 0.01 else { return false }
        let distance = zip(pixels, other.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return distance < pixels.count * 3
    }
}

/// Tells two scales of one picture from two pictures that differ only in a few words or a line.
/// Merging drops the other address for good, so a doubt keeps both.
private struct PictureDetails {
    /// The mean difference of the colors in one window. The same picture after scaling and compression stays below,
    /// one other digit in ordinary text goes above.
    static let most = 11
    /// The windows overlap by half, so a small change cannot hide on a border.
    static let cell = 4
    static let side = 384.0
    /// Shrunk further, one digit of ordinary text no longer shows.
    static let smallest = 0.5
    static let mostPixels = 4_000_000

    let data: [String: Data]
    private var drawn = [String: [UInt8]]()

    init(data: [String: Data]) { self.data = data }

    mutating func same(_ winner: String, _ key: String, at look: PictureLook) -> Bool {
        let scale = min(1, max(Self.smallest, Self.side / Double(min(look.width, look.height))))
        let width = Int((Double(look.width) * scale).rounded()), height = Int((Double(look.height) * scale).rounded())
        // A very large picture costs too much to compare, so it stays.
        guard width * height <= Self.mostPixels,
              let one = kept(winner, width, height), let two = pixels(key, width, height) else { return false }
        let columns = (width + Self.cell - 1) / Self.cell, limit = Self.most * 4 * Self.cell * Self.cell
        var above = [Int](repeating: 0, count: columns)
        for top in stride(from: 0, to: height, by: Self.cell) {
            var row = [Int](repeating: 0, count: columns)
            for y in top..<min(height, top + Self.cell) {
                for x in 0..<width {
                    let at = (y * width + x) * 4
                    var most = 0
                    for color in at..<(at + 3) { most = max(most, abs(Int(one[color]) - Int(two[color]))) }
                    row[x / Self.cell] += most
                }
            }
            for x in 1..<columns where row[x - 1] + row[x] + above[x - 1] + above[x] > limit { return false }
            above = row
        }
        return true
    }

    /// Only the pictures that stay are compared again, so only they are held.
    private mutating func kept(_ key: String, _ width: Int, _ height: Int) -> [UInt8]? {
        let name = "\(width)x\(height) \(key)"
        if drawn[name] == nil { drawn[name] = pixels(key, width, height) }
        return drawn[name]
    }

    private func pixels(_ key: String, _ width: Int, _ height: Int) -> [UInt8]? {
        guard let data = data[key], let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2 * max(width, height)
              ] as CFDictionary),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let buffer = context.data else { return nil }
        let place = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(place)
        context.interpolationQuality = .high
        context.draw(image, in: place)
        return Array(UnsafeRawBufferPointer(start: buffer, count: width * height * 4))
    }
}
