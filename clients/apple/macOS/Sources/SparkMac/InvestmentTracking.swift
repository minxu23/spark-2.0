import Foundation
import SparkCore

/// The items one subscription lists after a successful check.
struct InvestmentFeed: Sendable {
    struct Item: Sendable {
        /// The same link or video from two subscriptions has the same key.
        let key: String
        let title: String
        let url: String
        let published: String
        /// Kept in the starting point of a track, where the full key isn't needed.
        var digest: String { String(InvestmentText.digest(key).prefix(16)) }
    }

    let source: String
    let items: [Item]

    init(source: String, items: [Item]) {
        self.source = source
        self.items = items
    }

    init(_ feed: Subscription, _ rows: [FeedResult]) {
        source = feed.id.uuidString
        // Entries from before the subscription began are not news, whenever they turn up.
        items = rows.filter { $0.older != true }.map { row in
            let url = row.url?.absoluteString ?? row.link ?? ""
            return Item(key: row.video.map { "yt:" + $0 } ?? EpisodeIndex.address(url) ?? row.id,
                        title: row.title, url: url, published: row.published)
        }
    }
}

extension InvestmentFiles {
    /// Lists new items of tracked subscriptions in the projects that follow them. Runs after every check, also in the
    /// background, and writes nothing when no project follows a subscription.
    func track(_ feeds: [InvestmentFeed], at now: Int) throws {
        let feeds = Dictionary(feeds.map { ($0.source, $0) }, uniquingKeysWith: { $1 })
        func followed(_ project: InvestmentProject) -> [InvestmentTrack] {
            project.info.archived ? [] : project.tracks.values.filter { $0.enabled && feeds[$0.source] != nil }.sorted { $0.source < $1.source }
        }
        var problem: Error?
        for folder in try list().folders where !followed(folder.project).isEmpty {
            // One project that can't be written must not keep the news from the others.
            do {
                _ = try change(folder.id, at: now) { project, _ in
                    var items: [InvestmentCommit.Item] = []
                    var seq = project.seq
                    var listed = Set(project.updates.keys)
                    // An item another tracked source already had is not news.
                    let known = Set(project.tracks.values.filter(\.enabled).flatMap { $0.known ?? [] })
                    for var track in followed(project) {
                        guard let feed = feeds[track.source] else { continue }
                        guard track.known != nil else {
                            // The first check only sets the starting point.
                            track.known = feed.items.map(\.digest)
                            items.append(.init(track: track))
                            continue
                        }
                        for item in feed.items.reversed() where !known.contains(item.digest) && listed.insert(item.key).inserted {
                            seq += 1
                            items.append(.init(update: .init(
                                item: item.key, source: track.source, title: item.title, url: item.url, published: item.published,
                                found: now, seq: seq, state: track.matches(item.title) ? "match" : "other")))
                        }
                    }
                    return .init(items: items)
                }
            } catch { problem = problem ?? error }
        }
        if let problem { throw problem }
    }
}

extension LibraryJobs {
    /// Subscriptions whose last check succeeded.
    var checkedFeeds: [InvestmentFeed] {
        subscriptions.filter { $0.failed != true && $0.lastChecked != nil }.map { InvestmentFeed($0, results[$0.id] ?? []) }
    }
}

/// How a tracked source is doing. Silence means no news only when the checks work.
struct InvestmentTracking: Identifiable {
    let track: InvestmentTrack
    let name: String
    let checked: Int
    let interval: Int
    /// Empty when nothing is missing.
    let gap: String
    /// The person may change the keywords. The lead can only stop someone else's source.
    let mine: Bool
    var id: String { track.source }

    var gapText: String {
        switch gap {
        case "": ""
        case "overdue": "超过两个周期没有成功检查"
        case "removed": "来源已取消订阅"
        case "invalid_feed": "来源格式无法读取"
        default: "最近一次检查失败"
        }
    }
}

extension InvestmentStore {
    func tracking(_ entry: Entry) -> [InvestmentTracking] {
        let feeds = entry.remote == nil ? subscriptions()?.subscriptions ?? [] : []
        return entry.project.tracks.values.filter(\.enabled).map { track in
            if entry.remote != nil {
                return InvestmentTracking(track: track, name: track.name, checked: track.checked ?? 0, interval: track.interval ?? 0,
                                          gap: track.gap ?? "", mine: track.member == entry.me)
            }
            let feed = feeds.first { $0.id.uuidString == track.source }
            let checked = feed?.lastChecked.map { Int($0.timeIntervalSince1970) } ?? 0
            let interval = feed?.minutes ?? 0
            let overdue = interval > 0 && Self.now > max(checked, track.since) + 2 * 60 * interval
            return InvestmentTracking(track: track, name: feed?.title ?? track.name, checked: checked, interval: interval,
                                      gap: feed == nil ? "removed" : feed?.failed == true ? "check_failed" : overdue ? "overdue" : "", mine: true)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// Private subscriptions of this person that the project doesn't follow yet.
    func sources(for entry: Entry) async throws -> [(id: String, name: String)] {
        let followed = Set(entry.project.tracks.values.filter(\.enabled).map(\.source))
        guard let remote = entry.remote else {
            return (subscriptions()?.subscriptions ?? []).map { ($0.id.uuidString, $0.title) }.filter { !followed.contains($0.0) }
        }
        let inbox: RemoteSubscription = try await remote.link.api.call("subscription_inbox")
        return inbox.sources.filter { $0.isFormal && !followed.contains($0.id) }.map { ($0.id, $0.name) }
    }

    func track(_ id: String, source: String, name: String, keywords: [String], enabled: Bool) async throws {
        guard let entry = entry(id) else { return }
        if entry.remote != nil { return try await trackRemotely(id, source: source, keywords: keywords, enabled: enabled) }
        let feed = subscriptions()?.checkedFeeds.first { $0.source == source }
        try await change(id) { project, now, _ in
            guard !project.info.archived else { throw InvestmentProblem(409, "archived") }
            let old = project.tracks[source].flatMap { $0.enabled ? $0 : nil }
            // What the source lists today is the starting point and doesn't count as news.
            let track = InvestmentTrack(source: source, name: name, keywords: keywords, since: old?.since ?? now, enabled: enabled,
                                        known: old == nil ? feed?.items.map(\.digest) : old?.known)
            return .init(items: [.init(track: track)])
        }
    }
}
