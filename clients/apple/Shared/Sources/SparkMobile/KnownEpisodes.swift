import Foundation

extension LocalLibrary {
    func owned(_ ids: [String], by sources: Set<UUID>) throws -> Set<String> {
        try load()
        return Set(ids.filter { id in
            guard let row = entries[id], !row.archived, row.origin == nil, row.singleEpisode != true else { return false }
            guard let source = row.feed else { return false }
            return sources.contains(source)
        })
    }

    /// The feed preview and the actual write must agree, even if another show
    /// reuses a CDN URL or names an episode on somebody else's site.
    struct EpisodeMatch {
        let item: FeedItem
        let id: String
        let feed: UUID
        let title: String
        let published: Int?
        let own: Bool
        let others: Set<UUID>
        let singleLink: String?
        let podcast: Bool

        init(_ item: FeedItem, feed: Feed, own: Bool, others: Set<UUID>) {
            self.item = item
            self.feed = feed.id
            self.own = own
            self.others = others
            id = "feed-" + FeedItem.stamp(feed.id.uuidString + "\n" + item.stamp)
            title = item.title.short(300)
            published = item.published.map { Int($0.timeIntervalSince1970) }
            podcast = feed.kind == "播客"
            singleLink = podcast && !item.link.isEmpty ? LinkText.identity(item.link) : nil
        }

        func matches(_ entry: Entry) -> Bool {
            guard entry.origin == nil, !entry.archived else { return false }
            if entry.id == id { return true }
            if podcast {
                if entry.singleEpisode == true, let singleLink,
                   let link = entry.link, LinkText.identity(link) == singleLink { return true }
                if !item.video.isEmpty, entry.video == item.video, entry.category == "播客" { return true }
            }
            let other = entry.feed.map(others.contains) ?? false
            let sameAudio = !item.audio.isEmpty && entry.audio == item.audio
            if sameAudio, entry.title == title { return true }
            if own, entry.isGuest == true, entry.feed != feed, other || entry.title != title { return false }
            return sameAudio && !other || item.hasOwnLink && !item.link.isEmpty && entry.link == item.link
                || item.isEpisode && published != nil && entry.feed == feed && entry.published == published && entry.title == title
        }
    }

    /// Index the local metadata once per refresh, not once per result. Work on
    /// the library actor so the index does not escape into a different session.
    func knownEpisodes(_ items: [FeedItem], for feed: Feed, at address: String, others: Set<UUID>) throws -> Set<String> {
        try load()
        var links = [String: [String]](), audio = [String: [String]](), dates = [Int: [String]]()
        var videos = Set<String>(), singles = Set<String>()
        for entry in entries.values where entry.origin == nil && !entry.archived {
            if feed.kind == "播客", let video = entry.video, entry.category == "播客" { videos.insert(video) }
            if let link = entry.link {
                links[link, default: []].append(entry.id)
                if entry.singleEpisode == true { singles.insert(LinkText.identity(link)) }
            }
            if let url = entry.audio { audio[url, default: []].append(entry.id) }
            if entry.feed == feed.id, let date = entry.published { dates[date, default: []].append(entry.id) }
        }
        var seen = Set<String>()
        for item in items {
            try Task.checkCancellation()
            let own = FeedSource.isSite(of: feed.address, item.link) || FeedSource.isSite(of: address, item.link)
            let match = EpisodeMatch(item, feed: feed, own: own, others: others)
            func contains(_ ids: [String]?) -> Bool {
                ids?.contains { entries[$0].map(match.matches) == true } == true
            }
            if entries[match.id].map(match.matches) == true || (!item.video.isEmpty && videos.contains(item.video))
                || match.singleLink.map(singles.contains) == true
                || (item.hasOwnLink && contains(links[item.link]))
                || contains(audio[item.audio]) || match.published.map({ contains(dates[$0]) }) == true {
                seen.insert(item.stamp)
            }
        }
        return seen
    }
}
