import Foundation

extension LibraryJobs {
    /// What a check newly found goes to the shelf at once, as on the phone. Nothing is downloaded and nothing is sent
    /// to a model: a video or an episode is kept with its link. What waited before the check stays in 「待选」,
    /// and so do older items. The first check of a source brings its newest ones only.
    func shelve(_ feed: Subscription, entries: [FeedParser.Entry], rows: [FeedResult], previous: [FeedResult],
                library: LocalLibrary, index: inout EpisodeIndex,
                authorized: @escaping @MainActor @Sendable () -> Bool) async -> (rows: [FeedResult], stored: Int) {
        // With nothing of a source saved yet, every item counts as 「older」 for want of a date to measure from.
        // Then what was not seen before is new all the same.
        let nothingSaved = !rows.contains { $0.status != .pending }
            && !SubscriptionHistory(feed, library: library).records.values.contains { $0.ok }
        let now = Date()
        // A source may lengthen its list. What is older than the newest seen before did not just arrive.
        let newestSeen = previous.compactMap { FeedParser.Entry.day($0.published) }.max()
        func isRecent(_ row: FeedResult) -> Bool {
            guard let newestSeen else { return true }
            return FeedParser.Entry.day(row.published).map { $0 >= newestSeen } ?? false
        }
        let open = rows.filter { row in
            let isOpen = row.status == .pending && row.error == nil && row.ignored != true && row.awaitingTranscription != true
            // A text without a date that was not there at the last check is new too.
            let undated = !feed.isYouTube && !previous.isEmpty && row.uncertain == true
                && FeedParser.Entry.day(row.published) == nil
            let fresh = row.waiting || (isOpen && (undated || (nothingSaved && row.uncertain != true && row.extra != true && isRecent(row))))
            // What the automatic subtitles will fetch stays for them. A link would keep them from it for good.
            // One that the list alone names has no date to go by, so a link would keep it from the subtitles too.
            let awaitsSubtitles = row.extra == true && feed.automatic && feed.captionsSince != nil
            return fresh && !awaitsSubtitles && !feed.eligible(row, now: now)
        }
        // What was on the shelf once does not come back by itself, also when it was moved to the trash and the
        // source left it out for a while.
        var shelved = shelvedIDs(feed)
        var remembered = Set(shelved)
        func remember(_ list: [FeedResult]) {
            for row in list where row.status != .pending && remembered.insert(row.id).inserted { shelved.append(row.id) }
        }
        remember(previous)
        remember(rows)
        let new = Set(open.map(\.id)).subtracting(previous.map(\.id)).subtracting(remembered)
        defer { if !shelved.isEmpty { keepShelvedIDs(shelved, of: feed) } }
        guard !new.isEmpty, authorized() else { return (rows, 0) }
        // Without a saved item or a date to measure from, a check brings the newest ones only.
        let capped = previous.isEmpty || nothingSaved || open.contains { new.contains($0.id) && $0.uncertain == true }
        var rows = rows, stored = 0
        func failed(_ title: String, _ error: any Error) {
            log.insert(feed.title + " · " + title + " · 没有收进书架，留在待选：" + error.localizedDescription, at: 0)
        }
        guard feed.isYouTube else {
            var batch = informationBatch(entries, feed: feed, library: library, index: index)
            let keys = Set(rows.filter { new.contains($0.id) }.compactMap(\.subscriptionKey))
            var seen = Set<String>()
            batch = batch.filter { seen.insert($0.identity).inserted && keys.contains($0.identityHash(feed)) }
            if capped { batch = Array(FeedParser.Entry.newestFirst(batch).prefix(FeedBoundary.limit)) }
            guard !batch.isEmpty else { return (rows, 0) }
            // Counted as they are written, so that a save that fails halfway still shows what it wrote.
            var written = Set<String>()
            func take(_ saved: [FeedResult]) {
                for item in saved {
                    written.insert(item.id)
                    guard let i = rows.firstIndex(where: { $0.subscriptionKey == item.subscriptionKey }) else { continue }
                    rows[i] = item
                    remember([item])
                }
            }
            do {
                let saved = try LocalTasks.storeResults(feed, library: library, entries: batch, index: index, considering: entries,
                    linkOnly: feed.kind == "播客", checkAuthorization: {
                        guard authorized() else { throw CancellationError() }
                        try Task.checkCancellation()
                    }, checkpoint: { saved in take(saved) })
                take(saved)
            } catch { if !(error is CancellationError) { failed("新内容", error) } }
            return (rows, written.count)
        }
        var chosen = rows.indices.filter { i in
            new.contains(rows[i].id) && !(feed.kind == "播客" && feed.skipShorts == true && rows[i].short == true)
        }
        if capped { chosen = Array(chosen.prefix(FeedBoundary.limit)) }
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
                remember([rows[i]])
                stored += 1
            } catch {
                if error is CancellationError { break }
                failed(rows[i].title, error)
            }
        }
        return (rows, stored)
    }
}
