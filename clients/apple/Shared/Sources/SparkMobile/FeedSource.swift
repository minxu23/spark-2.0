import Foundation
import SparkCore

/// A subscription of this phone.
public struct Feed: Codable, Sendable, Identifiable, Equatable {
    public static let kinds = ["信息", "播客", "会议"]

    public let id: UUID
    public var title: String
    /// One of `kinds`. Its articles come to that part of the shelf.
    public var kind: String
    /// A name that the person chose, to find it among many.
    public var group = ""
    public var skipsShorts = false
    /// As it was entered: the page of a channel, or the feed itself.
    public let address: String
    /// Where the feed lies, once that is known.
    var feed: String?
    let added: Date
    /// How many of the articles that are already there come in the first time.
    var start: Int
    public internal(set) var checked: Date?
    var attempted: Date?
    public internal(set) var failure: String?
    /// When something new came last.
    public internal(set) var arrived: Date?
    /// Articles that are older came before the subscription.
    var since: Date?
    /// The date of the newest one that was seen.
    var latest: Date?
    /// The marks of what was taken or left out.
    var seen = [String]()
    /// Local preferences and the review queue are never part of a shared subscription.
    var isPaused: Bool?
    var waiting: [FeedItem]?
    public var paused: Bool { isPaused == true }

    init(id: UUID = UUID(), title: String, kind: String, group: String = "", address: String, feed: String? = nil, start: Int, added: Date = .now) {
        (self.id, self.title, self.kind, self.group, self.address, self.feed, self.start, self.added) = (id, title, kind, group, address, feed, start, added)
    }
}

/// Finds and reads feeds on the network.
struct FeedSource: Sendable {
    typealias Load = Subscriptions.Load

    struct Failure: LocalizedError, Equatable {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }
    struct Refused: Error, Equatable { let status: Int }

    struct Found: Sendable, Equatable {
        var title: String
        /// Where to ask the next time.
        var lasting: URL
        /// Where it was read this time.
        var address: URL?
        var items: [FeedItem]
        /// The videos of a channel, without dates, and reaching further back than its feed.
        var isNewestFirst = false
        var kind: String { items.contains(where: \.isEpisode) ? "播客" : "信息" }
    }

    static let limit = 8_000_000
    /// No address needs more. A long one repeated in thousands of links would fill the memory.
    static let longest = 2000
    let load: Load

    // MARK: Network

    /// Follows one request, and remembers how far its way was meant to last.
    final class Redirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let excluded: String?
        init(excluding article: URL? = nil) {
            excluded = article.map { LinkText.identity($0.absoluteString) }
            super.init()
        }
        private let lock = NSLock()
        private var isPassing = false
        private var last: URL?
        var lasting: URL? { lock.withLock { last } }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            var request = request
            request.url = request.url.flatMap(FeedSource.encrypted)
            if let excluded, let target = request.url, LinkText.identity(target.absoluteString) == excluded {
                completionHandler(nil)
                return
            }
            lock.withLock {
                if ![301, 308].contains(response.statusCode) { isPassing = true }
                if !isPassing, let url = request.url { last = url }
            }
            // Another server does not learn where a picture was seen.
            if request.url?.host() != task.originalRequest?.url?.host() { request.setValue(nil, forHTTPHeaderField: "Referer") }
            completionHandler(request.url == nil ? nil : request)
        }
    }

    /// Without cookies, saved passwords and a cache.
    private static func session(_ longest: Double) -> URLSession {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.urlCache = nil
        settings.timeoutIntervalForRequest = 20
        settings.timeoutIntervalForResource = longest
        return URLSession(configuration: settings)
    }
    private static let short = session(50), long = session(900)

    static let network: Load = { try await ask($0, limit: limit, in: short) }
    /// For the PDF of a paper, which may take minutes in a weak network.
    static let large: Load = { try await ask($0, limit: Paper.maxBytes, in: long) }

    private static func ask(_ request: URLRequest, limit: Int, in session: URLSession) async throws -> Subscriptions.Answer {
        // Also for the addresses that a feed names inside.
        var request = request
        guard let address = request.url.flatMap(encrypted) else { throw URLError(.badURL) }
        request.url = address
        let way = Redirects(excluding: request.mainDocumentURL)
        request.mainDocumentURL = nil
        let (bytes, response) = try await session.bytes(for: request, delegate: way)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        // Asked for the beginning, some servers send all of it.
        let part = request.value(forHTTPHeaderField: "Range") == Paper.beginning ? 1024 : nil
        guard http.statusCode == 200 || part != nil && http.statusCode == 206 else { throw Refused(status: http.statusCode) }
        // Counted while it comes, because a packed answer can be a thousand times as large as it seems.
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
            if data.count == part { break }
        }
        return .init(data, http.url ?? address, lasting: way.lasting ?? address)
    }

    /// Spark says that it looks for nothing but the paired computer in the network at home.
    private static func isPrivate(_ host: String) -> Bool {
        let host = host.hasSuffix(".") ? String(host.dropLast()) : host
        // Every way to write an address of version 4, such as 2130706433 and 0x7f.1.
        var number = in_addr()
        if inet_aton(host, &number) != 0 {
            let value = UInt32(bigEndian: number.s_addr), first = value >> 24, second = value >> 16 & 255
            return [0, 10, 127].contains(first) || first >= 224 || first == 169 && second == 254 || first == 192 && second == 168
                || first == 172 && (16...31).contains(second) || first == 100 && (64...127).contains(second)
        }
        // Names without a dot are known at home only.
        return !host.contains(".") || host.contains(":") || [".local", ".localhost", ".internal", ".home.arpa", ".lan"].contains(where: host.hasSuffix)
    }

    /// Nearly every address that is named without encryption also has it.
    static func encrypted(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true), ["http", "https", "feed"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host?.lowercased(), !host.isEmpty, !isPrivate(host), parts.user == nil, parts.password == nil else { return nil }
        if parts.scheme?.lowercased() != "https" { parts.scheme = "https" }
        if parts.port == 80 { parts.port = nil }
        return parts.url
    }

    /// What the person typed or pasted, also without its beginning.
    static func address(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), let result = encrypted(url), result.host?.contains(".") == true else { return nil }
        return result
    }

    private func get(_ url: URL) async throws -> Subscriptions.Answer {
        guard let url = Self.encrypted(url) else { throw Failure("地址不对。") }
        var request = URLRequest(url: url)
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        return try await load(request)
    }

    // MARK: Finding

    /// Reads a feed from its own address or from a page that names it.
    func find(_ url: URL, skipsShorts: Bool = false) async throws -> Found {
        if let found = try await known(url, skipsShorts: skipsShorts) { return found }
        let answer = try await get(url)
        if let read = FeedReader.read(answer.data, from: answer.address) {
            return Found(title: read.title.isEmpty ? url.host() ?? "" : read.title, lasting: answer.lasting, address: answer.address, items: read.items)
        }
        guard let next = Self.named(in: String(decoding: answer.data, as: UTF8.self), of: answer.address) else {
            throw Failure("这个网页没有提供订阅地址。可以换成它的 RSS 或 Atom 地址再试。")
        }
        let feed = try await get(next)
        guard let read = FeedReader.read(feed.data, from: feed.address) else { throw Failure("这个网页给出的订阅地址读不出来。") }
        return Found(title: read.title.isEmpty ? url.host() ?? "" : read.title, lasting: feed.lasting, address: feed.address, items: read.items)
    }

    /// Reads a subscription again.
    func read(_ feed: Feed) async throws -> Found {
        guard let url = URL(string: feed.feed ?? feed.address) else { throw Failure("地址不对。") }
        do { return try await find(url, skipsShorts: feed.skipsShorts) } catch where Self.isGone(error) && feed.feed != nil && feed.feed != feed.address {
            // The place that was found once is no longer right. What the person entered may lead to the new one.
            guard let first = URL(string: feed.address) else { throw error }
            do { return try await find(first, skipsShorts: feed.skipsShorts) } catch let second {
                // Without a network nobody knows whether the source is gone.
                throw second is CancellationError || (second as? URLError)?.code == .cancelled || Subscriptions.isOffline(second) ? second : error
            }
        }
    }

    private static func isGone(_ error: any Error) -> Bool {
        switch error {
        case let refused as Refused: (400..<500).contains(refused.status) && refused.status != 429
        case let error as URLError: [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot].contains(error.code)
        default: error is Failure
        }
    }

    /// Hosts where every author has a part of the path.
    private static let shared: Set<String> = ["medium.com", "github.com", "gitlab.com", "reddit.com", "youtube.com", "sites.google.com", "zhihu.com", "weibo.com", "bsky.app", "x.com", "twitter.com"]

    /// Whether a page lies on the site of this feed, or on a part of it. False where nobody can tell.
    static func isSite(of feed: String, _ page: String) -> Bool {
        guard let feed = URL(string: feed), let page = URL(string: page), let site = feed.host()?.lowercased(), let host = page.host()?.lowercased() else { return false }
        func plain(_ name: String) -> String { name.hasPrefix("www.") ? String(name.dropFirst(4)) : name }
        func author(_ url: URL) -> Substring? { url.path().split(separator: "/").first { $0.hasPrefix("@") } }
        let whole = plain(site), place = plain(host)
        guard !shared.contains(whole), author(feed) == nil || author(feed) == author(page) else { return false }
        // feeds.example.com speaks for example.com, but perhaps not for everything below it.
        let short = ["feeds.", "feed.", "rss."].first { whole.hasPrefix($0) }.map { String(whole.dropFirst($0.count)) }
        return place == whole || place == short || short == nil && place.hasSuffix("." + whole)
    }

    /// Places that do not name their feeds on the page. Nil for all others.
    private func known(_ url: URL, skipsShorts: Bool) async throws -> Found? {
        let host = url.host()?.lowercased() ?? "", parts = url.path().split(separator: "/").map(String.init)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if host == "podcasts.apple.com" {
            guard let id = parts.last?.firstMatch(of: /^id([0-9]+)$/)?.1 else { throw Failure("请使用这个播客的节目页地址。") }
            let answer = try await get(URL(string: "https://itunes.apple.com/lookup?entity=podcast&id=\(id)")!)
            let results = (try? ForeignJSON.object(answer.data) as? [String: Any])?["results"] as? [[String: Any]]
            guard let feed = (results?.first?["feedUrl"] as? String).flatMap(URL.init) else { throw Failure("Apple 播客没有给出这个节目的订阅地址。") }
            return try await find(feed)
        }
        if host.hasSuffix(".substack.com"), parts == ["podcast"] || parts == ["archive"] { return try await find(URL(string: "https://\(host)/feed")!) }
        guard ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host) else { return nil }
        if parts == ["feeds", "videos.xml"] {
            // Everything that a channel shows is also a list of its own, and so are its longer videos. The list does not tell which are short.
            let list = query.first { $0.name == "playlist_id" }?.value ?? query.first { $0.name == "channel_id" }?.value.map { (skipsShorts ? "UULF" : "UU") + $0.dropFirst(2) }
            do {
                let answer = try await get(url)
                guard let read = FeedReader.read(answer.data, from: url) else { throw Failure("YouTube 没有给出这个频道的内容。") }
                return Found(title: read.title, lasting: url, items: read.items)
            } catch let refused as Refused where (refused.status == 404 || refused.status >= 500) && list != nil {
                // Some lists have no feed, as Spark 1.0 found out, and at times YouTube answers for none of them.
                let found = try await playlist(list!)
                return Found(title: found.title, lasting: url, items: found.items, isNewestFirst: list!.hasPrefix("UU"))
            }
        }
        if let list = query.first(where: { $0.name == "list" })?.value, list.wholeMatch(of: /[A-Za-z0-9_-]{5,120}/) != nil {
            return try await known(URL(string: "https://www.youtube.com/feeds/videos.xml?playlist_id=\(list)")!, skipsShorts: skipsShorts)
        }
        var channel = parts.count >= 2 && parts[0] == "channel" ? parts[1] : ""
        if channel.isEmpty, let name = parts.first, name.hasPrefix("@") || ["c", "user"].contains(name) {
            let answer = try await ask("navigation/resolve_url", ["url": "https://www.youtube.com/" + (name.hasPrefix("@") ? name : parts.prefix(2).joined(separator: "/"))])
            channel = ((answer["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String ?? ""
        }
        guard channel.wholeMatch(of: /UC[\w-]{22}/) != nil else { throw Failure("没有认出这个频道，请使用频道页或播放列表的地址。") }
        return try await known(URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channel)")!, skipsShorts: skipsShorts)
    }

    /// The feed that a page names in its head. A feed of the articles goes before one of the comments.
    static func named(in page: String, of address: URL) -> URL? {
        var found = [(title: String, url: URL)]()
        for link in page.prefix(1_000_000).matches(of: /(?i)<link\s([^<>]*)>/) {
            let more = String(link.1)
            guard FeedText.attribute("rel", more)?.lowercased().split(separator: " ").contains("alternate") == true,
                  ["application/rss+xml", "application/atom+xml"].contains(FeedText.attribute("type", more)?.lowercased() ?? ""),
                  let url = FeedText.attribute("href", more).flatMap({ URL(string: $0, relativeTo: address)?.absoluteURL }) else { continue }
            found.append((FeedText.attribute("title", more) ?? "", url))
        }
        return (found.first { !$0.title.localizedCaseInsensitiveContains("comment") && !$0.title.contains("评论") && !$0.url.path().contains("/comments/") } ?? found.first)?.url
    }

    // MARK: YouTube without a feed

    private func ask(_ operation: String, _ body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/\(operation)?prettyPrint=false")!), body = body
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        body["context"] = ["client": ["clientName": "WEB", "clientVersion": "2.20260101.00.00", "hl": "en"]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        guard let value = try ForeignJSON.object(try await load(request).data) as? [String: Any] else { throw Failure("YouTube 没有回应。") }
        return value
    }

    private func playlist(_ id: String) async throws -> (title: String, items: [FeedItem]) {
        var items = [FeedItem]()
        func walk(_ value: Any) {
            if let row = value as? [String: Any] {
                guard let video = row["lockupViewModel"] as? [String: Any], video["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO",
                      let id = video["contentId"] as? String else { return row.values.forEach(walk) }
                let words = ((video["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any])?["title"] as? [String: Any]
                let title = words?["content"] as? String ?? ""
                guard !["", "[Private video]", "[Deleted video]"].contains(title), !items.contains(where: { $0.video == id }) else { return }
                items.append(FeedItem(title: title, link: "https://www.youtube.com/watch?v=\(id)", video: id))
            } else { (value as? [Any])?.forEach(walk) }
        }
        let answer = try await ask("browse", ["browseId": "VL" + id])
        walk(answer)
        guard !items.isEmpty else { throw Failure("这个播放列表打不开，或者是空的。") }
        let name = ((answer["metadata"] as? [String: Any])?["playlistMetadataRenderer"] as? [String: Any])?["title"] as? String ?? "", uploads = "Uploads from "
        // Only the names that were given when the subscription was added count, and that list has a name of its own.
        return (name.hasPrefix(uploads) ? String(name.dropFirst(uploads.count)) : name, Array(items.prefix(15)))
    }

    // MARK: Lists from elsewhere

    struct Listed: Equatable {
        var title, address, kind, group: String
    }

    /// The subscriptions in an OPML file or in a list of Spark 1.0, and how many of them have no feed. Nil for any other file.
    static func list(_ data: Data) -> (feeds: [Listed], left: Int)? {
        guard data.count <= limit else { return nil }
        var rows = [Listed](), left = 0
        if let value = try? ForeignJSON.object(data) {
            guard let list = value as? [[String: Any]] ?? (value as? [String: Any])?["subscriptions"] as? [[String: Any]] else { return nil }
            for row in list {
                let kind = row["kind"] as? String ?? ""
                guard let address = (row["url"] as? String).flatMap(Self.address), !["article", "file"].contains(row["source_type"] as? String ?? "") else { left += 1; continue }
                rows.append(.init(title: row["name"] as? String ?? address.host() ?? "", address: address.absoluteString,
                                  kind: kind == "track" ? "信息" : kind == "conference" ? "会议" : "播客", group: row["category"] as? String ?? ""))
            }
        } else {
            guard data.range(of: Data("<!ENTITY".utf8)) == nil else { return nil }
            let outline = Outline(), parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = outline
            guard parser.parse(), outline.isOutline else { return nil }
            (rows, left) = (outline.rows, outline.left)
        }
        var addresses = Set<String>()
        return (rows.filter { addresses.insert($0.address).inserted }, left)
    }

    private final class Outline: NSObject, XMLParserDelegate {
        var isOutline = false, rows = [Listed](), left = 0
        private var groups = [String]()

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if element.lowercased() == "opml" { isOutline = true }
            guard element.lowercased() == "outline" else { return }
            let title = attributes["title"] ?? attributes["text"] ?? ""
            let feed = attributes.first { $0.key.lowercased() == "xmlurl" }?.value
            if let feed {
                if let address = FeedSource.address(feed) {
                    let isShow = address.host()?.hasSuffix("youtube.com") == true
                    rows.append(.init(title: title.isEmpty ? address.host() ?? "" : title, address: address.absoluteString, kind: isShow ? "播客" : "信息",
                                      group: groups.last { !$0.isEmpty } ?? ""))
                } else { left += 1 }
            }
            groups.append(feed == nil ? title : "")
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element.lowercased() == "outline" { _ = groups.popLast() }
        }
    }
}
