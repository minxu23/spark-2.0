import Foundation

extension LibraryJobs {
    /// What a check newly found goes to the shelf at once, as on the phone. Nothing is downloaded and nothing is sent
    /// to a model: a video or an episode is kept with its link. What waited before the check stays in 「待选」,
    /// and so do older items. The first check of a source brings its newest ones only.
    func shelve(_ feed: Subscription, entries: [FeedParser.Entry], rows: [FeedResult], previous: [FeedResult],
                library: LocalLibrary, index: inout EpisodeIndex,
                authorized: @escaping @MainActor @Sendable () -> Bool) async -> (rows: [FeedResult], stored: Int) {
        let new = rows.pendingIDs.subtracting(previous.map(\.id))
        guard !new.isEmpty, authorized() else { return (rows, 0) }
        var rows = rows, stored = 0
        func failed(_ title: String, _ error: any Error) {
            log.insert(feed.title + " · " + title + " · 没有收进书架，留在待选：" + error.localizedDescription, at: 0)
        }
        guard feed.isYouTube else {
            var batch = informationBatch(entries, feed: feed, library: library, index: index)
            let keys = Set(rows.filter { new.contains($0.id) }.compactMap(\.subscriptionKey))
            var seen = Set<String>()
            batch = batch.filter { seen.insert($0.identity).inserted && keys.contains($0.identityHash(feed)) }
            if previous.isEmpty { batch = Array(FeedParser.Entry.newestFirst(batch).prefix(FeedBoundary.limit)) }
            guard !batch.isEmpty else { return (rows, 0) }
            func take(_ saved: [FeedResult]) {
                for item in saved {
                    guard let i = rows.firstIndex(where: { $0.subscriptionKey == item.subscriptionKey }) else { continue }
                    rows[i] = item
                }
            }
            do {
                let saved = try LocalTasks.storeResults(feed, library: library, entries: batch, index: index, considering: entries,
                    linkOnly: feed.kind == "播客", checkAuthorization: {
                        guard authorized() else { throw CancellationError() }
                        try Task.checkCancellation()
                    }, checkpoint: { saved in take(saved) })
                take(saved)
                stored = saved.count
            } catch { if !(error is CancellationError) { failed("新内容", error) } }
            return (rows, stored)
        }
        var chosen = rows.indices.filter { i in
            new.contains(rows[i].id) && !(feed.kind == "播客" && feed.skipShorts == true && rows[i].short == true)
        }
        if previous.isEmpty { chosen = Array(chosen.prefix(FeedBoundary.limit)) }
        var reserved = Set<String>()
        for i in chosen {
            guard authorized(), !Task.isCancelled else { break }
            guard let video = rows[i].video, let url = rows[i].url else { continue }
            let entry = FeedParser.Entry(link: url.absoluteString, key: "yt:video:" + video)
            if let path = index.videos[video] ?? index.savedPath(entry, feed: feed, library: library) {
                rows[i].status = .known
                rows[i].path = path
                continue
            }
            let placement = feed.archivePlacement(library, title: rows[i].title, published: rows[i].published,
                                                  identity: "yt:video:" + video, reserving: reserved)
            rows[i].path = placement.path
            if placement.existing {
                rows[i].status = .known
                continue
            }
            reserved.insert(placement.path)
            do {
                _ = try await EpisodeWriter.save(rows[i], feed: feed, library: library, mode: .link, checkPodcastWrite: {
                    guard authorized() else { throw CancellationError() }
                })
                rows[i].status = .link
                if let saved = try? LibraryWriter.latest(library.location, path: rows[i].path) {
                    rows[i].episodeSparkID = MarkdownIdentity(saved).id
                }
                index.videos[video] = rows[i].path
                stored += 1
            } catch {
                if error is CancellationError { break }
                failed(rows[i].title, error)
            }
        }
        return (rows, stored)
    }
}
