import Foundation

/// A feed whose address is itself the key, such as the member feed of a podcast.
/// The key stays in the subscription. Notes get exported, shared and sent to models, so it never goes there.
extension Subscription {
    var isPrivate: Bool { privateFeed ?? Self.looksPrivate(url) }

    static func looksPrivate(_ url: URL) -> Bool {
        guard !YouTubeGate.handles(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.queryItems?.contains(where: names) == true || pathParts(parts).contains { $0.lowercased() == "private" || isLong($0) }
    }

    /// The parts of the address that nobody else may see.
    private var secrets: [String] {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [] }
        let values = (parts.queryItems ?? []).filter { Self.names($0) || ($0.value ?? "").count >= 16 }.compactMap(\.value)
        let path = Self.pathParts(parts).filter { Self.isLong($0) || UUID(uuidString: $0) != nil }
        return (values + path).filter { $0.count >= 6 }
    }

    private static func names(_ item: URLQueryItem) -> Bool {
        ["token", "auth", "authkey", "auth_key", "key", "apikey", "api_key", "access_token", "accesstoken", "sig", "signature", "secret",
         "pass", "password", "pwd", "user_token", "feed_token", "hash"].contains(item.name.lowercased()) && !(item.value ?? "").isEmpty
    }

    private static func pathParts(_ parts: URLComponents) -> [String] {
        parts.path.split(separator: "/").map { ["rss", "xml", "atom"].contains(($0 as NSString).pathExtension.lowercased()) ? ($0 as NSString).deletingPathExtension : String($0) }
    }

    /// A long run of letters and digits. Titles in an address have hyphens, public hosts use shorter names or a UUID.
    private static func isLong(_ part: String) -> Bool {
        part.count >= 32 && UUID(uuidString: part) == nil && part.contains(where: \.isNumber) && part.contains(where: \.isLetter)
            && part.count(where: { $0 == "-" }) <= part.count / 16
    }

    /// The entry as a note may hold it. Only for a private feed.
    func withoutKeys(_ entry: FeedParser.Entry) -> FeedParser.Entry {
        guard isPrivate else { return entry }
        let secrets = secrets
        func holds(_ text: String) -> Bool { secrets.contains { text.contains($0) || text.removingPercentEncoding?.contains($0) == true } }
        var result = entry
        if holds(entry.link) || URLComponents(string: entry.link)?.queryItems?.contains(where: Self.names) == true || entry.link == entry.enclosure {
            result.link = ""
        }
        // Show notes repeat the personal links of the member as well.
        result.body = entry.body.replacing(/https?:\/\/[^\s<>"')）\]]+/) { match in
            let link = String(match.0)
            return holds(link) || URLComponents(string: link)?.queryItems?.contains(where: Self.names) == true ? "［私人链接］" : link
        }
        for secret in secrets {
            result.title = result.title.replacing(secret, with: "…")
            result.body = result.body.replacing(secret, with: "…")
        }
        result.enclosure = ""
        return result
    }

    /// Where the audio of this feed may come from.
    func allowsMedia(_ url: URL) -> Bool {
        guard LocalTasks.valid(url), let host = url.host?.lowercased() else { return false }
        return host == self.url.host?.lowercased() && url.port == self.url.port || host == mediaHost && (url.port == nil || url.port == 443)
    }
}

/// The server sent the download elsewhere. Only the caller knows whether that place is allowed.
struct MediaMoved: LocalizedError {
    let url: URL
    var errorDescription: String? { "附件类型、大小或下载地址不符合要求。" }
}

extension LocalTasks {
    /// Follows a few steps, and only to the places the person allowed for this feed.
    static func media(_ url: URL, feed: Subscription, limit: Int,
                      fetch: @Sendable (URL, String, Int) async throws -> OfflineCapture.Asset) async throws -> OfflineCapture.Asset {
        var place = url
        for _ in 0..<4 {
            do { return try await fetch(place, "audio/", limit) } catch let moved as MediaMoved {
                guard feed.allowsMedia(moved.url) else {
                    // Without the rest of the address, which may hold a key.
                    throw LibraryWriter.Failure("音频放在 \(moved.url.host ?? "其他网站")，请在这个订阅的菜单里把它设为音频托管域名。")
                }
                place = moved.url
            }
        }
        throw LibraryWriter.Failure("音频地址跳转次数太多。")
    }
}
