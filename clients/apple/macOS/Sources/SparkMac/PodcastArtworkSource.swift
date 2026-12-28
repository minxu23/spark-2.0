import Foundation

/// Only known public subscriptions or an explicit Apple Podcasts show ID
/// may trigger a lookup. Never send episode titles, notes or a feed URL to search.
struct PodcastArtworkSource: Equatable, Sendable {
    let name: String
    let feed: URL?
    let appleID: String?
    let author: String
    var cacheKey: String {
        LibraryWriter.hash([name, feed?.absoluteString ?? "", appleID ?? "", author].joined(separator: "\n"))
    }

    static func match(name: String, episodes: [Article], subscriptions: [Subscription]) -> Self? {
        let canonical = key(name)
        guard !canonical.isEmpty, name.count <= 130, !name.contains("/"), !name.contains("@") else { return nil }
        let candidates = subscriptions.filter {
            $0.archiveCategory == "播客" &&
            [$0.title, $0.archiveName ?? "", $0.legacyFolder?.components(separatedBy: "/").last ?? ""]
                .contains { key($0) == canonical }
        }
        guard candidates.count <= 1, candidates.first?.isPrivate != true else { return nil }
        let source = candidates.first
        let id = source.flatMap { showID($0.url) } ?? episodes.lazy.compactMap { $0.meta.episodeURL.flatMap(showID) }.first
        guard id != nil || source != nil else { return nil }
        var rss: URL?
        if let source {
            guard MissingPicture.allowed(source.url.absoluteString) != nil, !Subscription.looksPrivate(source.url) else { return nil }
            if !source.isYouTube, showID(source.url) == nil { rss = source.url }
        }
        let author = episodes.lazy.map(\.meta.author).first { !$0.isEmpty } ?? ""
        return Self(name: name, feed: rss, appleID: id, author: author)
    }

    private static func key(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func showID(_ url: URL) -> String? {
        guard url.scheme == "https", url.host == "podcasts.apple.com",
              let part = url.lastPathComponent.wholeMatch(of: /id([0-9]{1,18})/) else { return nil }
        return String(part.1)
    }

    func lookupURL(country: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "itunes.apple.com"
        parts.path = appleID == nil ? "/search" : "/lookup"
        var items = [URLQueryItem(name: "country", value: country), URLQueryItem(name: "entity", value: "podcast")]
        if let appleID { items.append(.init(name: "id", value: appleID)) }
        else {
            items.append(.init(name: "term", value: name))
            items.append(.init(name: "media", value: "podcast"))
            items.append(.init(name: "limit", value: "12"))
        }
        parts.queryItems = items
        return parts.url
    }

    /// Resolve the publisher feed instead of displaying or storing Apple promotional artwork.
    func publisherFeed(_ bytes: Data) -> URL? {
        struct Show: Decodable {
            let collectionId: Int?
            let collectionName, artistName, feedUrl: String?
        }
        struct Response: Decodable { let results: [Show] }
        guard let results = try? JSONDecoder().decode(Response.self, from: bytes).results else { return nil }
        let candidates = results.filter { show in
            if let appleID { return show.collectionId.map(String.init) == appleID }
            guard Self.key(show.collectionName ?? "") == Self.key(name) else { return false }
            return author.isEmpty || Self.key(show.artistName ?? "") == Self.key(author)
        }
        guard candidates.count == 1, let address = candidates.first?.feedUrl,
              let url = MissingPicture.allowed(address), !Subscription.looksPrivate(url) else { return nil }
        return url
    }

    func resolve(load: MissingPicture.Load = MissingPicture.load) async -> UInt32? {
        func sample(_ source: URL) async -> UInt32? {
            guard !Task.isCancelled, let url = MissingPicture.allowed(source.absoluteString),
                  let bytes = try? await load(url) else { return nil }
            let parser = FeedParser()
            guard (try? parser.parse(bytes)) != nil, let image = parser.showArtwork,
                  let address = URL(string: image, relativeTo: url)?.absoluteString,
                  let cover = MissingPicture.allowed(address), !Task.isCancelled,
                  let data = try? await load(cover), !Task.isCancelled else { return nil }
            return PodcastCoverColor.sample(data)
        }
        if let feed, let color = await sample(feed) { return color }
        let region = Locale.current.region?.identifier ?? "US"
        for country in orderedUnique([region, "US"]) {
            guard !Task.isCancelled, let url = lookupURL(country: country) else { return nil }
            do {
                try await PodcastDirectoryPacer.shared.wait()
                let response = try await load(url)
                if let resolved = publisherFeed(response) {
                    guard resolved != feed else { return nil }
                    return await sample(resolved)
                }
            } catch { return nil }
        }
        return nil
    }
}

private actor PodcastDirectoryPacer {
    static let shared = PodcastDirectoryPacer()
    private var next = ContinuousClock.now

    func wait() async throws {
        while next > .now { try await Task.sleep(until: next, clock: .continuous) }
        try Task.checkCancellation()
        next = .now + .milliseconds(3200)
    }
}
