import CryptoKit
import Foundation
import SparkCore

/// One article or episode as its feed names it.
struct FeedItem: Sendable, Equatable {
    var title = ""
    var link = ""
    var text = ""
    /// False when the feed gives only the beginning, so the page itself has to be read.
    var isWhole = true
    var published: Date?
    var author = ""
    /// The mark that the feed itself gives the item.
    var key = ""
    var audio = ""
    var video = ""
    /// Where the podcast offers the words of the episode.
    var transcript = ""
    var seconds = 0
    /// False when the address belongs to the whole show or site and not to this item alone.
    var hasOwnLink = true

    var isEpisode: Bool { !audio.isEmpty || !video.isEmpty }
    var isShort: Bool { link.contains("youtube.com/shorts/") }

    /// Stays the same as long as the feed gives the item the same mark.
    var stamp: String { Self.stamp([video, key, hasOwnLink ? link : "", audio, title].first { !$0.isEmpty } ?? "") }
    /// The same item under its address, for feeds that change their marks.
    var stamps: [String] { [stamp] + (link.isEmpty || !hasOwnLink ? [] : [Self.stamp(link)]) }

    /// The beginning of its digest, as short as it is quick to make for many thousands of items.
    static func stamp(_ text: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: Data(text.utf8)).prefix(10).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }
}

/// Reads RSS and Atom. What came before a mistake in the file counts.
final class FeedReader: NSObject, XMLParserDelegate {
    private(set) var title = ""
    private(set) var items = [FeedItem]()
    /// No source has more. They would only keep the phone busy.
    static let most = 20_000
    private var isFeed = false
    private let source: URL
    private var path = [String]()
    /// How deep the open item lies.
    private var level: Int?
    private var fields = [String: String]()
    private var buffer = ""
    private var hasEntities = false
    /// What the addresses in all the texts may add to them.
    private var room = 8_000_000
    /// The same for the addresses of the items themselves.
    private var places = 8_000_000

    private init(source: URL) { self.source = source }

    /// Nil when this is no feed.
    static func read(_ data: Data, from source: URL) -> (title: String, items: [FeedItem])? {
        // Entities of a file's own can grow without end, and no feed needs them.
        guard data.count <= FeedSource.limit, data.range(of: Data("<!ENTITY".utf8)) == nil else { return nil }
        let reader = FeedReader(source: source), parser = XMLParser(data: mended(data))
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        let isComplete = parser.parse()
        guard reader.isFeed, !reader.hasEntities, isComplete || !reader.items.isEmpty else { return nil }
        let links = Dictionary(reader.items.map { ($0.link, 1) }, uniquingKeysWith: +)
        return (reader.title, reader.items.map { item in
            var item = item
            // Many shows name their own page for every episode, and an old one may be alone in the feed.
            item.hasOwnLink = item.audio.isEmpty && links[item.link] == 1 && ["", "/"].contains(URL(string: item.link)?.path() ?? "") == false
            return item
        })
    }

    /// Browsers and other readers forgive an empty line at the beginning, control characters and the names of HTML.
    static func mended(_ data: Data) -> Data {
        // Two bytes for a letter, where these rules do not hold.
        guard !data.prefix(4).contains(0) else { return data }
        var result = Data(), rest = data[...]
        if rest.starts(with: [0xEF, 0xBB, 0xBF]) { rest = rest.dropFirst(3) }
        rest = rest.drop { $0 == 0x20 || (0x09...0x0D).contains($0) }
        result.reserveCapacity(rest.count)
        var place = rest.startIndex
        while place < rest.endIndex {
            let byte = rest[place]
            if byte < 0x20, byte != 0x09, byte != 0x0A, byte != 0x0D { place += 1; continue }
            if byte == 0x26, let end = rest[place...].prefix(10).firstIndex(of: 0x3B), let name = String(data: rest[(place + 1)..<end], encoding: .ascii),
               !["amp", "lt", "gt", "quot", "apos"].contains(name), let text = FeedText.names[name] {
                for scalar in text.unicodeScalars { result.append(Data("&#\(scalar.value);".utf8)) }
                place = end + 1
                continue
            }
            result.append(byte)
            place += 1
        }
        return result
    }

    /// Also in an encoding that the search above does not see.
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { hasEntities = true; parser.abortParsing() }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        let name = element.lowercased()
        path.append(name)
        if path.count == 1 { isFeed = ["rss", "feed", "rdf:rdf"].contains(name) }
        guard let level else {
            buffer = ""
            if name == "item" || name == "entry" { (self.level, fields) = (path.count, [:]) }
            return
        }
        let depth = path.count - level
        if depth == 1 || depth == 2 && path[level] == "media:group" {
            buffer = ""
            switch name {
            case "link" where attributes["href"] != nil:
                let kind = attributes["rel"] ?? "alternate"
                if kind == "alternate" { keep("link", attributes["href"]!) }
                if kind == "enclosure", attributes["type"]?.hasPrefix("audio") == true { keep("audio", attributes["href"]!) }
            case "enclosure":
                if attributes["type"]?.hasPrefix("audio") == true || attributes["url"]?.contains(/\.(?:mp3|m4a)(?:\?|$)/) == true { keep("audio", attributes["url"] ?? "") }
            case "podcast:transcript":
                // The forms with times before the others.
                let type = attributes["type"]?.lowercased() ?? ""
                keep(type.contains("vtt") || type.contains("srt") || type.contains("subrip") || type.contains("json") ? "timed" : "words", attributes["url"] ?? "")
            default: break
            }
        } else {
            // Atom may write its text as marks of its own instead of hiding them.
            let address = attributes["href"].map { " href=\"" + $0.replacing("\"", with: "&quot;") + "\"" } ?? ""
            let picture = name == "img" ? ["src", "alt", "width", "height", "class"].compactMap { key in attributes[key].map { " \(key)=\"" + $0.replacing("\"", with: "&quot;") + "\"" } }.joined() : ""
            buffer += "<\(name)\(address)\(picture)>"
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { buffer += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { buffer += String(decoding: data, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let name = element.lowercased()
        defer { if !path.isEmpty { path.removeLast() } }
        guard let level else {
            if name == "title", title.isEmpty, path.count >= 2, ["channel", "feed"].contains(path[path.count - 2]) { title = Self.line(buffer) }
            return
        }
        let depth = path.count - level
        if depth == 0 { finish(); self.level = nil }
        else if depth == 1 || depth == 2 && path[level] == "media:group" { keep(name, buffer) }
        else { buffer += "</\(name)>" }
    }

    /// The first one counts.
    private func keep(_ name: String, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, fields[name] == nil { fields[name] = text }
    }

    private func finish() {
        guard items.count < Self.most else { return }
        var item = FeedItem()
        item.key = fields["guid"] ?? fields["id"] ?? ""
        let link = fields["link"] ?? (ArticleBlock.webAddress(item.key) == nil ? nil : item.key)
        item.link = link.flatMap(address) ?? ""
        item.audio = fields["audio"].flatMap(address) ?? ""
        item.video = fields["yt:videoid"] ?? ""
        item.transcript = (fields["timed"] ?? fields["words"]).flatMap(address) ?? ""
        item.title = Self.line(fields["title"] ?? "")
        item.published = ["pubdate", "published", "dc:date", "issued", "updated"].lazy.compactMap { self.fields[$0].flatMap(Self.date) }.first
        item.author = Self.author(fields["dc:creator"] ?? fields["author"] ?? fields["itunes:author"] ?? "")
        item.seconds = Self.seconds(fields["itunes:duration"] ?? "")
        let base = URL(string: item.link) ?? source
        let long = FeedText.markdown(fields["content:encoded"] ?? fields["content"] ?? "", base: base, room: &room)
        let short = FeedText.markdown(fields["description"] ?? fields["summary"] ?? fields["media:description"] ?? fields["itunes:summary"] ?? "", base: base, room: &room)
        item.text = long.count >= short.count ? long : short
        // A feed does not say whether it holds the whole article.
        let isCut = item.text.suffix(80).contains(/(?:\[?(?:…|\.\.\.|&#8230;)\]?|(?i:read more|continue reading)\W*|阅读全文\W*|阅读更多\W*)(?:\]\(<[^>]*>\))?$/)
        // Addresses of pictures are long and say nothing.
        func size(_ text: String) -> Int { text.replacing(/!\[[^\[\]\n]{0,2000}\]\(<[^<>\n]{0,2000}>\)/, with: "").count }
        item.isWhole = item.isEpisode || item.link.isEmpty || !isCut && (size(long) >= 800 || size(short) >= 2000)
        guard !item.title.isEmpty || !item.text.isEmpty, !(item.link + item.key + item.audio + item.title).isEmpty else { return }
        if item.title.isEmpty { item.title = String(LocalLibrary.excerpt(item.text).prefix(60)) }
        // Videos without a name are private, deleted or not out yet.
        if !item.video.isEmpty, ["", "[Private video]", "[Deleted video]"].contains(item.title) { return }
        if item.title.isEmpty { item.title = "未命名" }
        items.append(item)
    }

    private func address(_ text: String) -> String? {
        URL(string: text, relativeTo: source)?.absoluteURL.absoluteString.split(separator: "#", maxSplits: 1).first.map(String.init)
            .flatMap {
                places -= $0.utf8.count
                // Some lead through a counting site and are long. They stand once and not in every link.
                return ArticleBlock.webAddress($0) == nil || $0.utf8.count > 4 * FeedSource.longest || places < 0 ? nil : $0
            }
    }

    private static func line(_ text: String) -> String {
        FeedText.entities(text.short(4000).replacing(/<[^<>]*>/, with: "")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Atom writes a name among other marks, and RSS an address with the name in brackets.
    static func author(_ text: String) -> String {
        // A list may have a hundred thousand items without one.
        guard !text.isEmpty else { return "" }
        // Without patterns, because a field may be megabytes long and made to keep them busy.
        let text = text.short(4000)
        if let start = text.range(of: "<name>")?.upperBound, let end = text.range(of: "</name>", range: start..<text.endIndex)?.lowerBound {
            return ArticleFacts.name(line(String(text[start..<end]))) ?? ""
        }
        if let at = text.firstIndex(of: "@"), let start = text[at...].firstIndex(of: "("), let end = text[start...].lastIndex(of: ")") {
            return ArticleFacts.name(line(String(text[text.index(after: start)..<end]))) ?? ""
        }
        return ArticleFacts.name(line(String(text))) ?? ""
    }

    static func seconds(_ text: String) -> Int {
        let parts = text.split(separator: ":").map { Int($0.prefix { $0 != "." }) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { return 0 }
        return min(parts.reduce(0) { ($0 &* 60) &+ min($1!, 1_000_000) }, 1_000_000)
    }

    static func date(_ text: String) -> Date? {
        for formatter in formatters { if let date = formatter.date(from: text) { return date } }
        return nil
    }

    /// Made once, because that takes far longer than reading a date. Nothing changes them afterwards, so all threads may read with them.
    private nonisolated(unsafe) static let formatters = ["EEE, d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm:ss Z",
                                                        "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX", "yyyy-MM-dd HH:mm:ss Z",
                                                        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // For the few that name no zone.
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        return formatter
    }
}
