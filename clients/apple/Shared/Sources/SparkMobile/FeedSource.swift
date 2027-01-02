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
    /// As older builds wrote it: true was chosen by a person, false said nothing.
    var skipsShorts = false
    var choseShorts: Bool?
    /// What a person said about short videos. Nil until then.
    var saidShorts: Bool? { choseShorts ?? (skipsShorts ? true : nil) }
    /// Programmes leave short videos out unless a person said otherwise.
    public var leavesShorts: Bool { saidShorts ?? (kind == "播客") }
    mutating func say(shorts: Bool) { (choseShorts, skipsShorts) = (shorts, shorts) }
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
    var isManual: Bool?
    /// What the Mac said last. A choice made here stays until the Mac's changes.
    var macManual: Bool?
    var waiting: [FeedItem]?
    /// When the rest of a long playlist was read. What turns up there after the first time is new.
    var wholeAt: Date?
    public var paused: Bool { isPaused == true }
    /// Asked only when the person asks this one source, neither on opening nor with the others.
    public var manual: Bool { isManual == true }

    init(id: UUID = UUID(), title: String, kind: String, group: String = "", address: String, feed: String? = nil, start: Int, added: Date = .now) {
        (self.id, self.title, self.kind, self.group, self.address, self.feed, self.start, self.added) = (id, title, kind, group, address, feed, start, added)
    }
}

/// A playlist read to its end, page after page, for the Mac, which sends the requests itself.
public enum YouTubeList {
    public struct Video: Sendable, Equatable {
        public let id, title: String
        public init(id: String, title: String) { (self.id, self.title) = (id, title) }
    }

    /// `isCut`: the rest could not be read, or there is more than Spark lists.
    public static func videos(of list: String, load: @escaping @Sendable (URLRequest) async throws -> Data) async throws -> (videos: [Video], isCut: Bool) {
        let source = FeedSource(load: { request in Subscriptions.Answer(try await load(request), request.url!) })
        let listed = try await source.playlist(list, whole: true)
        return (listed.items.map { Video(id: $0.video, title: $0.title) }, listed.isCut)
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
        /// What a playlist holds beyond its feed, which names no more than fifteen videos. These have no dates.
        var more = [FeedItem]()
        /// The whole playlist is here, in `items` and `more` together.
        var isAll = false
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
    func find(_ url: URL, skipsShorts: Bool = false, whole: Bool = true) async throws -> Found {
        if let found = try await known(url, skipsShorts: skipsShorts, whole: whole) { return found }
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

    /// Reads a subscription again. The rest of a long playlist costs many requests, so it is asked for once a day.
    func read(_ feed: Feed, whole: Bool? = nil) async throws -> Found {
        let whole = whole ?? (feed.wholeAt.map { abs($0.timeIntervalSinceNow) >= 86_400 } ?? true)
        guard let url = URL(string: feed.feed ?? feed.address) else { throw Failure("地址不对。") }
        do { return try await find(url, skipsShorts: feed.leavesShorts, whole: whole) } catch where Self.isGone(error) && feed.feed != nil && feed.feed != feed.address {
            // The place that was found once is no longer right. What the person entered may lead to the new one.
            guard let first = URL(string: feed.address) else { throw error }
            do { return try await find(first, skipsShorts: feed.leavesShorts, whole: whole) } catch let second {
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
    private func known(_ url: URL, skipsShorts: Bool, whole: Bool) async throws -> Found? {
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
                var found = Found(title: read.title, lasting: url, items: read.items)
                // A playlist may grow at its end, which its feed never shows. The uploads of a channel come newest first.
                // A short feed is no sign of a short list, because it leaves out what is private or gone.
                if whole, let list, !list.hasPrefix("UU") {
                    let named = Set(read.items.map(\.video))
                    do {
                        let all = try await playlist(list, whole: true)
                        found.more = all.items.filter { !named.contains($0.video) }
                        found.isAll = !all.stalled
                    }
                    // The feed alone still counts. The next check asks for the rest again.
                    catch is CancellationError { throw CancellationError() }
                    catch {}
                }
                return found
            } catch let refused as Refused where (refused.status == 404 || refused.status >= 500) && list != nil {
                // Some lists have no feed, as Spark 1.0 found out, and at times YouTube answers for none of them.
                let found = try await playlist(list!)
                return Found(title: found.title, lasting: url, items: found.items, isNewestFirst: list!.hasPrefix("UU"))
            }
        }
        if let list = query.first(where: { $0.name == "list" })?.value, list.wholeMatch(of: /[A-Za-z0-9_-]{5,120}/) != nil {
            return try await known(URL(string: "https://www.youtube.com/feeds/videos.xml?playlist_id=\(list)")!, skipsShorts: skipsShorts, whole: whole)
        }
        var channel = parts.count >= 2 && parts[0] == "channel" ? parts[1] : ""
        if channel.isEmpty, let name = parts.first, name.hasPrefix("@") || ["c", "user"].contains(name) {
            let answer = try await ask("navigation/resolve_url", ["url": "https://www.youtube.com/" + (name.hasPrefix("@") ? name : parts.prefix(2).joined(separator: "/"))])
            channel = ((answer["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String ?? ""
        }
        guard channel.wholeMatch(of: /UC[\w-]{22}/) != nil else { throw Failure("没有认出这个频道，请使用频道页或播放列表的地址。") }
        return try await known(URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channel)")!, skipsShorts: skipsShorts, whole: whole)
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

    /// A playlist as its page shows it: the beginning, or the whole of it, page after page.
    fileprivate func playlist(_ id: String, whole: Bool = false) async throws -> (title: String, items: [FeedItem], stalled: Bool, isCut: Bool) {
        var items = [FeedItem](), videos = Set<String>(), rows = 0, next: String?, name = ""
        func add(_ id: String, _ title: String) {
            rows += 1
            guard !["", "[Private video]", "[Deleted video]"].contains(title), videos.insert(id).inserted else { return }
            items.append(FeedItem(title: title, link: "https://www.youtube.com/watch?v=\(id)", video: id))
        }
        func token(_ value: Any) -> String? {
            if let row = value as? [String: Any] {
                if let token = (row["continuationCommand"] as? [String: Any])?["token"] as? String { return token }
                return row.values.lazy.compactMap { token($0) }.first
            }
            return (value as? [Any])?.lazy.compactMap { token($0) }.first
        }
        func isVideo(_ value: Any) -> Bool {
            guard let row = value as? [String: Any] else { return false }
            return row["lockupViewModel"] != nil || row["playlistVideoRenderer"] != nil
        }
        func walk(_ value: Any) {
            if let row = value as? [String: Any] {
                if let video = row["lockupViewModel"] as? [String: Any], video["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO",
                          let id = video["contentId"] as? String {
                    let words = ((video["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any])?["title"] as? [String: Any]
                    add(id, words?["content"] as? String ?? "")
                } else if let video = row["playlistVideoRenderer"] as? [String: Any], let id = video["videoId"] as? String {
                    let words = video["title"] as? [String: Any]
                    add(id, (words?["runs"] as? [[String: Any]])?.first?["text"] as? String ?? words?["simpleText"] as? String ?? "")
                } else {
                    row.values.forEach(walk)
                }
            } else if let rows = value as? [Any] {
                // The next page stands beside the videos. The page as a whole has a continuation of its own.
                if rows.contains(where: isVideo) {
                    for case let row as [String: Any] in rows {
                        if let more = row["continuationItemRenderer"] ?? row["continuationItemViewModel"] { next = token(more) }
                    }
                }
                rows.forEach(walk)
            }
        }
        // A later page without a single row of a video means that the list broke off.
        var body: [String: Any] = ["browseId": "VL" + id], pages = 0, stalled = false
        repeat {
            try Task.checkCancellation()
            let answer: [String: Any], known = items.count, before = rows
            do { answer = try await ask("browse", body) }
            // What the earlier pages named still counts.
            catch let error as URLError where pages > 0 && error.code != .cancelled {
                stalled = true
                break
            }
            if pages == 0 {
                name = ((answer["metadata"] as? [String: Any])?["playlistMetadataRenderer"] as? [String: Any])?["title"] as? String ?? ""
            }
            next = nil
            walk(answer)
            pages += 1
            stalled = pages > 1 && rows == before
            guard whole, let more = next, items.count > known, items.count < Self.mostListed else { break }
            body = ["continuation": more]
        } while pages < Self.mostPages
        guard !items.isEmpty else { throw Failure("这个播放列表打不开，或者是空的。") }
        let uploads = "Uploads from "
        // Only the names that were given when the subscription was added count, and that list has a name of its own.
        let isCut = stalled || whole && (next != nil || items.count > Self.mostListed)
        return (name.hasPrefix(uploads) ? String(name.dropFirst(uploads.count)) : name, Array(items.prefix(whole ? Self.mostListed : Self.feedHolds)), stalled, isCut)
    }

    // MARK: Everything that a source has

    /// How many videos a feed of YouTube names.
    static let feedHolds = 15
    static let mostListed = 2000, mostPages = 25

    struct Whole: Sendable {
        var items: [FeedItem]
        /// The rest of a playlist could not be read, so only what its feed names is here.
        var isPartial = false
    }

    /// All that can be listed of a subscription, also what is older than it.
    func everything(_ feed: Feed) async throws -> Whole {
        guard let url = URL(string: feed.feed ?? feed.address) else { throw Failure("地址不对。") }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let isVideos = url.host()?.lowercased().hasSuffix("youtube.com") == true && url.path() == "/feeds/videos.xml"
        let list = !isVideos ? nil : query.first { $0.name == "playlist_id" }?.value
            ?? query.first { $0.name == "channel_id" }?.value.map { (feed.leavesShorts ? "UULF" : "UU") + $0.dropFirst(2) }
        guard let list else { return Whole(items: try await read(feed, whole: false).items) }
        // The feed tells the dates and the words of the latest ones, the page of the list names all.
        var named = [FeedItem]()
        do { named = try await read(feed, whole: false).items.filter { !(feed.leavesShorts && $0.isShort) } }
        catch is CancellationError { throw CancellationError() }
        catch {}
        do {
            let listed = try await playlist(list, whole: true), all = listed.items
            let dated = Dictionary(named.map { ($0.video, $0) }, uniquingKeysWith: { first, _ in first })
            let there = Set(all.map(\.video))
            return Whole(items: named.filter { !there.contains($0.video) } + all.map { dated[$0.video] ?? $0 }, isPartial: listed.isCut)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard !named.isEmpty else { throw error }
            return Whole(items: named, isPartial: true)
        }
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
