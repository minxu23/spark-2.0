import Foundation
import SparkMobile

/// The subscriptions of the shared library, for a phone or tablet of the same person that keeps its own alike.
/// The list of Spark 1.0 is a file of its own and is neither read nor written here.
@MainActor struct PersonalFeeds {
    enum Problem: Error { case busy, unreadable }

    let location: LibraryLocation
    let defaults: UserDefaults
    private var key: String { "spark2.subscriptions." + LibraryWriter.hash(location.storageID) }

    /// The windows that show this library, and the tasks that run in them.
    private var open: [LibraryJobs] { ServiceExit.jobs.allObjects.filter { $0.service.location == location } }

    /// A list that is there and cannot be read is not an empty one.
    private func rows() throws -> [Subscription] {
        guard let kept = defaults.object(forKey: key) else { return [] }
        guard let data = kept as? Data, let rows = try? JSONDecoder().decode([Subscription].self, from: data) else { throw Problem.unreadable }
        return rows
    }

    func answer(_ change: MacShare.FeedChange) throws -> MacShare.Feeds {
        let old = try rows()
        var rows = old
        for keys in change.remove.map({ Set($0.map(FeedKey.of)) }) { rows.removeAll { Self.isShared($0) && !keys.isDisjoint(with: $0.keys) } }
        var known = change.add.isEmpty ? [] : rows.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        for new in change.add {
            let keys = new.addresses.map(FeedKey.of)
            guard let feed = Self.feed(new), known.isDisjoint(with: keys) else { continue }
            known.formUnion(keys)
            rows.append(feed)
        }
        // After the additions: a choice may be about one that came just now.
        for choice in change.shorts ?? [] {
            let keys = Set(choice.addresses.map(FeedKey.of))
            for index in rows.indices where Self.isShared(rows[index]) && !keys.isDisjoint(with: rows[index].keys) {
                rows[index].skipShorts = choice.skips
            }
        }
        if rows != old {
            // A running task compares its plan with the list.
            guard open.allSatisfy(\.canEditSources) else { throw Problem.busy }
            defaults.set(try JSONEncoder().encode(rows), forKey: key)
            Subscription.remember(from: old, to: rows, in: defaults, key)
            for jobs in open { _ = jobs.scheduledFeeds() }
        }
        return .init(feeds: rows.filter(Self.isShared).map {
            .init(addresses: $0.addresses, title: $0.title, kind: $0.kind, group: $0.legacyGroup ?? "", skipsShorts: $0.leavesShorts, shortsChosen: $0.skipShorts != nil,
                  manual: $0.kind == "信息" ? !$0.automatic : nil)
        }, gone: defaults.stringArray(forKey: key + Subscription.left) ?? [], secret: rows.count(where: \.isSecret),
                     unreadable: rows.count(where: { !$0.isSecret && !Self.isShared($0) }))
    }

    /// A phone reads feeds, and no page that only names its articles. An address that is a key stays on this Mac.
    private static func isShared(_ feed: Subscription) -> Bool {
        !feed.isSecret && ["rss", "atom", "youtube", "substack"].contains(feed.format ?? "rss") && !SourceReach.isUnreadable(feed.url)
    }

    /// Checked by hand until the person chooses otherwise, because the phone collects its articles already.
    private static func feed(_ new: MacShare.Feed) -> Subscription? {
        let urls = new.addresses.compactMap { URL(string: $0) }, title = new.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = urls.first, urls.count == new.addresses.count, urls.allSatisfy({ LocalTasks.valid($0) && !Subscription.looksPrivate($0) }), !SourceReach.isUnreadable(url),
              ["信息", "播客", "会议"].contains(new.kind) else { return nil }
        let group = SubscriptionDesk.normalizedGroup(new.group)
        return Subscription(title: String((title.isEmpty ? url.host ?? "" : title).prefix(200)), kind: new.kind, url: url,
                            format: ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(url.host?.lowercased()) ? "youtube" : "rss",
                            legacyGroup: group.isEmpty ? nil : group, skipShorts: new.shorts)
    }
}

extension Subscription {
    /// Beside the list: the addresses of what a person left.
    static let left = ".left"

    /// One that the person no longer wants treated as private is still a key when its address looks like one, and leaves this Mac for no phone.
    fileprivate var isSecret: Bool { isPrivate || Self.looksPrivate(url) }

    /// The feed itself comes first where the page of a source is what was entered.
    fileprivate var addresses: [String] {
        var urls = [url]
        if format == "substack" { urls.insert(url.deletingLastPathComponent().appendingPathComponent("feed"), at: 0) }
        if format == "youtube", let feed = try? FeedSource.youtubeFeed(url) { urls.append(feed) }
        urls += (priorURLs ?? []).filter { !Self.looksPrivate($0) }
        return urls.map(\.absoluteString)
    }
    fileprivate var keys: Set<String> { Set(addresses.map(FeedKey.of)) }

    /// Notes what a person left, so that a phone can tell it from a list that was lost. What came back is no longer left.
    /// An address that is a key is never written there.
    static func remember(from old: [Subscription], to new: [Subscription], in defaults: UserDefaults, _ key: String) {
        let ids = Set(new.map(\.id)), before = Set(old.map(\.id))
        let gone = old.filter { !ids.contains($0.id) && !$0.isSecret }, back = new.filter { !before.contains($0.id) }.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        guard !gone.isEmpty || !back.isEmpty else { return }
        var left = (defaults.stringArray(forKey: key + Self.left) ?? []).filter { !back.contains(FeedKey.of($0)) }
        for address in gone.flatMap(\.addresses) where !left.contains(address) { left.append(address) }
        defaults.set(Array(left.suffix(2000)), forKey: key + Self.left)
    }
}
