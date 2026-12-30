import Foundation
import enum SparkMobile.PrivateAddress

/// A feed whose address is itself the key, such as the member feed of a podcast.
/// The key stays in the subscription. Notes get exported, shared and sent to models, so it never goes there.
extension Subscription {
    var isPrivate: Bool { privateFeed ?? Self.looksPrivate(url) }

    static func looksPrivate(_ url: URL) -> Bool { PrivateAddress.looks(url) }

    /// The parts of the address that nobody else may see. `sure` ones are taken out of any text, the others,
    /// which may be ordinary words, only make a link private.
    private var secrets: (sure: [String], likely: [String]) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return ([], []) }
        func mixed(_ text: String) -> Bool { text.count >= 6 && text.contains(where: \.isNumber) && text.contains(where: \.isLetter) }
        let path = PrivateAddress.path(parts)
        var sure = (parts.queryItems ?? []).filter { PrivateAddress.names($0) || ($0.value ?? "").count >= 16 || mixed($0.value ?? "") }.compactMap(\.value)
        sure += path.filter { PrivateAddress.isLong($0) || UUID(uuidString: $0) != nil }
        var likely = path.filter { mixed($0) && !$0.contains("-") }
        for (word, next) in zip(path, path.dropFirst()) where word.lowercased() == "private" { likely.append(next) }
        if sure.isEmpty, likely.isEmpty {
            // A person said that it is private, so some part has to be the key.
            likely = path.filter { $0.count >= 6 && !["podcast", "podcasts", "member", "members", "subscriber", "episodes"].contains($0.lowercased()) }
        }
        return (sure.filter { $0.count >= 6 }, likely.filter { $0.count >= 4 })
    }

    /// The entry as a note may hold it. Only for a private feed.
    func withoutKeys(_ entry: FeedParser.Entry) -> FeedParser.Entry {
        guard isPrivate else { return entry }
        let secrets = secrets
        /// Show notes are HTML, so a link in them may be escaped.
        func holds(_ link: String) -> Bool {
            let plain = DataCleanup.Escapes.entities(link), forms = [link, plain, plain.removingPercentEncoding ?? plain]
            return forms.contains { form in (secrets.sure + secrets.likely).contains { form.contains($0) } }
                || URLComponents(string: plain)?.queryItems?.contains(where: PrivateAddress.names) == true
        }
        var result = entry
        if holds(entry.link) || entry.link == entry.enclosure {
            result.link = ""
        }
        // Show notes repeat the personal links of the member as well.
        result.body = entry.body.replacing(/https?:\/\/[^\s<>"')）\]]+/) { match in
            let link = String(match.0)
            return holds(link) ? "［私人链接］" : link
        }
        for secret in secrets.sure {
            result.title = result.title.replacing(secret, with: "…")
            result.body = result.body.replacing(secret, with: "…")
        }
        result.enclosure = ""
        return result
    }

    /// The other places that audio may come from, which a person entered with commas between them.
    var mediaHosts: [String] { (mediaHost ?? "").lowercased().split(separator: ",").map(String.init) }

    /// Where the audio of this feed may come from.
    func allowsMedia(_ url: URL) -> Bool {
        guard LocalTasks.valid(url), let host = url.host?.lowercased() else { return false }
        return host == self.url.host?.lowercased() && url.port == self.url.port || mediaHosts.contains(host) && (url.port == nil || url.port == 443)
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
                    throw LibraryWriter.Failure("音频放在 \(moved.url.host ?? "其他网站")，请在这个订阅的菜单里把它加到音频托管域名。")
                }
                place = moved.url
            }
        }
        throw LibraryWriter.Failure("音频地址跳转次数太多。")
    }
}
