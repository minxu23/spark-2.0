import Foundation

/// What is handed to a Mac for what a device shows. The Mac fetches it itself, so only addresses and names go.
extension Subscriptions.Entry {
    func batchItem(of feed: Feed) -> BatchTask.Item {
        let sound = item.video.isEmpty && !item.audio.isEmpty
        let list = feed.feed ?? feed.address
        // Many shows give no page of the episode, or one that cannot go. The list stands for it then.
        let link = !sound || !item.link.isEmpty && !PrivateAddress.looks(item.link) ? item.link : list
        return .init(link: item.video.isEmpty ? link : "https://www.youtube.com/watch?v=" + item.video, title: String(title.prefix(300)), kind: feed.kind,
                     source: feed.title, published: published.map { Int($0.timeIntervalSince1970) }, video: item.video.isEmpty ? nil : item.video,
                     audio: sound ? BatchTask.Item.mark(ofSound: item.audio) : nil, feed: sound ? list : nil)
    }
}

extension Subscriptions {
    /// Those that can be handed over, and how many cannot, because their address is none or is a key.
    public func batchItems(_ entries: [Entry], of id: UUID) -> (items: [BatchTask.Item], unable: Int) {
        guard let feed = feeds.first(where: { $0.id == id }) else { return ([], entries.count) }
        let items = entries.map { $0.batchItem(of: feed) }.filter(\.isValid)
        return (items, entries.count - items.count)
    }
}

extension Subscriptions {
    /// The same for the ones that still wait in a list of an older version.
    public func batchItems(_ candidates: [Candidate]) -> (items: [BatchTask.Item], unable: Int) {
        let items = candidates.compactMap { candidate in
            feeds.first { $0.id == candidate.feed }.map {
                Entry(id: candidate.item.stamp, title: candidate.title, published: candidate.item.published, isCollected: false, item: candidate.item).batchItem(of: $0)
            }
        }.filter(\.isValid)
        return (items, candidates.count - items.count)
    }
}

extension MobileSession {
    /// The same for articles of the library of this device.
    public func batchItems(of ids: [String]) async -> (items: [BatchTask.Item], unable: Int) {
        var items = [BatchTask.Item]()
        for id in ids {
            guard let library, let entry = try? await library.entry(id), !entry.archived else { continue }
            let video = entry.video ?? entry.link.flatMap(InboxItem.video)
            let feed = subscriptions?.feeds.first { $0.id == entry.feed }
            let sound = video == nil && entry.audio != nil && feed != nil
            let list = feed.flatMap { $0.feed ?? $0.address }
            let page = entry.link ?? ""
            let link = sound && (page.isEmpty || PrivateAddress.looks(page)) ? list ?? "" : page
            let item = BatchTask.Item(link: video.map { "https://www.youtube.com/watch?v=" + $0 } ?? link, title: entry.title,
                                      kind: ["播客", "信息", "会议", "剪藏", "论文"].contains(entry.category) ? entry.category : "剪藏",
                                      source: entry.source, published: entry.published, video: video,
                                      audio: sound ? entry.audio.map(BatchTask.Item.mark(ofSound:)) : nil, feed: sound ? list : nil)
            if item.isValid { items.append(item) }
        }
        return (items, ids.count - items.count)
    }
}
