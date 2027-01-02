import Foundation
import SparkCore

/// The subscriptions of this device and of the person's own Mac, kept alike when the person wants that.
///
/// Nothing is ever taken for left because it is missing. Either side says by name what a person left, so a new and empty phone,
/// a list that was lost and one that cannot be read all take nothing away from the other side.
extension MacSync {
    /// With the switch off, both sides keep what they have. When it goes on again, the lists are joined anew.
    public func setSyncsFeeds(_ on: Bool) {
        guard !on || isPaired, load(), on != (contents.syncsFeeds == true) else { return }
        // A pending revocation must win over a stale pairs file after a locked-device write fails.
        if !on { UserDefaults.standard.set(true, forKey: feedRevocationKey) }
        forgetFeeds()
        contents.syncsFeeds = on ? true : nil
        do {
            try save()
            UserDefaults.standard.removeObject(forKey: feedRevocationKey)
            feedState = FeedState(isOn: on)
        } catch {
            forgetFeeds()
            feedState.problem = on ? "未能保存设置，订阅同步未开启。" : "已停止订阅同步。请解锁设备并检查剩余空间，以保存关闭设置。"
            return
        }
        if on { Task { [weak self] in
            guard let self, self.contents.syncsFeeds == true else { return }
            await self.run()
        } }
    }

    var feedRevocationKey: String {
        "spark.revoked.feedSync." + SparkTransport.fingerprint(Data(contents.library.utf8))
    }

    func forgetFeeds() {
        (contents.syncsFeeds, contents.feeds, contents.feedsLeft, contents.shorts) = (nil, nil, nil, nil)
        feedState = FeedState()
    }

    /// The person left it here.
    func left(_ feed: Feed) {
        guard load(), contents.syncsFeeds == true, let agreed = contents.feeds?.removeValue(forKey: feed.id.uuidString), !agreed.isEmpty, !Self.isSecret(feed) else { return }
        contents.feedsLeft = (contents.feedsLeft ?? []) + [agreed]
        feedState.shared = agreedCount
        do { try save() } catch { feedState.problem = "退订没有存下，Mac 上可能还在。请检查剩余空间。" }
    }

    /// One that the Mac did not take is kept without an address. It is neither offered again nor left because of what a person once left there.
    func isShared(_ feed: UUID) -> Bool { contents.syncsFeeds == true && contents.feeds?[feed.uuidString]?.isEmpty == false }
    private var agreedCount: Int { contents.feeds?.count { !$0.value.isEmpty } ?? 0 }

    private static func keys(_ feed: Feed) -> Set<String> {
        Set([feed.address, feed.feed].compactMap { $0 }.filter { !PrivateAddress.looks($0) }.map(FeedKey.of))
    }
    private static func isSecret(_ feed: Feed) -> Bool { [feed.address, feed.feed].compactMap { $0 }.contains(where: PrivateAddress.looks) }

    /// Its addresses here and those that the Mac knew it by.
    private func known(_ feed: Feed) -> Set<String> { Self.keys(feed).union(contents.feeds?[feed.id.uuidString] ?? []) }

    func feeds(_ client: MacClient) async throws {
        guard maySyncFeeds(with: client), let own = session?.subscriptions, own.open() else { return }
        func ask(_ change: MacShare.FeedChange) async throws -> MacShare.Feeds {
            guard maySyncFeeds(with: client) else { throw CancellationError() }
            let result: MacShare.Feeds = try await client.call(MacShare.Operation.feeds.rawValue, Self.payload(change))
            guard maySyncFeeds(with: client) else { throw CancellationError() }
            return result
        }
        do {
            var answer = try await ask(.init())
            guard contents.syncsFeeds == true else { return }
            // Compared once, because this goes on every minute and there may be hundreds.
            let there = Set(answer.feeds.flatMap(\.addresses).map(FeedKey.of))
            func isThere(_ keys: Set<String>) -> Bool { !keys.isDisjoint(with: there) }

            // What a person left on the Mac or on another device.
            let gone = Set(answer.gone.map(FeedKey.of))
            for feed in own.feeds where isShared(feed.id) && !Self.isSecret(feed) {
                let keys = known(feed)
                guard !isThere(keys), !gone.isDisjoint(with: keys) else { continue }
                own.remove(feed.id, tells: false)
                if !own.feeds.contains(where: { $0.id == feed.id }) { contents.feeds?[feed.id.uuidString] = nil }
            }

            // What a person did here. One whose feed is still to be found waits, because the Mac may have it under that address.
            let left = contents.feedsLeft ?? []
            let here = own.feeds.reduce(into: Set<String>()) { $0.formUnion(known($1)) }
            let remove = left.filter { keys in
                isThere(keys) && here.isDisjoint(with: keys) && !keys.contains { PrivateAddress.looks("https://" + $0) }
            }
            // One that is not updated here must not start to bring articles by way of the Mac.
            let new = own.feeds.filter { feed in
                !feed.paused && contents.feeds?[feed.id.uuidString] == nil && (feed.feed != nil || feed.failure != nil) && !Self.isSecret(feed) && !isThere(known(feed))
            }
            let offered = Set(new.map(\.id))
            // What a person said about short videos goes both ways, and what the kind does by itself goes nowhere.
            // Where both said it before they ever agreed, the choice to skip counts.
            let said = answer.feeds.reduce(into: [String: Bool]()) { found, row in
                if let shorts = row.shorts { for address in row.addresses { found[FeedKey.of(address)] = shorts } }
            }
            let choices = own.feeds.filter { feed in
                let agreed = contents.shorts?[feed.id.uuidString]
                guard isShared(feed.id), !Self.isSecret(feed), isThere(known(feed)), let mine = feed.saidShorts, mine != agreed else { return false }
                return agreed != nil || mine || known(feed).allSatisfy { said[$0] == nil }
            }
            if !remove.isEmpty || !new.isEmpty || !choices.isEmpty {
                answer = try await ask(.init(add: new.map { feed in
                    .init(addresses: [feed.feed, feed.address].compactMap { $0 }, title: feed.title, kind: feed.kind, group: feed.group, skipsShorts: feed.leavesShorts, shortsChosen: feed.saidShorts != nil)
                }, remove: remove.map { $0.sorted() }, shorts: choices.isEmpty ? nil : choices.map { .init(addresses: known($0).sorted(), skips: $0.leavesShorts) }))
                // Turned off meanwhile.
                guard contents.syncsFeeds == true else { return }
                // The Mac may keep one to itself or not take it. It is not offered again and again.
                let taken = Set(answer.feeds.flatMap(\.addresses).map(FeedKey.of))
                for feed in new where known(feed).isDisjoint(with: taken) && own.feeds.contains(where: { $0.id == feed.id }) {
                    contents.feeds = (contents.feeds ?? [:]).merging([feed.id.uuidString: []]) { $1 }
                }
                for feed in new where !known(feed).isDisjoint(with: taken) { agree(feed, []) }
            }
            // What was left while the Mac answered waits for the next round.
            contents.feedsLeft = Array((contents.feedsLeft ?? []).dropFirst(left.count))

            var isNew = false, places = [String: Feed](), followed = Set<UUID>(), chosen = Set<UUID>()
            for feed in own.feeds { for key in known(feed) where places[key] == nil { places[key] = feed } }
            for row in answer.feeds where !row.addresses.contains(where: PrivateAddress.looks) {
                let keys = Set(row.addresses.map(FeedKey.of))
                if let feed = keys.lazy.compactMap({ places[$0] }).first {
                    // Two rows of the Mac may be one source here. Only the first is followed, or they would take turns.
                    if row.manual != nil, followed.insert(feed.id).inserted {
                        own.follow(feed.id, macManual: row.manual, offered: offered.contains(feed.id))
                    }
                    // Changed on the Mac, or by this device through the request just made.
                    if chosen.insert(feed.id).inserted {
                        // An older Mac does not say what was chosen. Where it turns away from a skip that both had, that counts.
                        let turned = row.shortsChosen == nil && !row.skipsShorts && contents.shorts?[feed.id.uuidString] == true
                        if let shorts = row.shorts ?? (turned ? false : nil) {
                            if shorts != contents.shorts?[feed.id.uuidString] { own.follow(feed.id, skipsShorts: shorts) }
                            contents.shorts = (contents.shorts ?? [:]).merging([feed.id.uuidString: shorts]) { $1 }
                        }
                    }
                    agree(feed, keys)
                } else if contents.feedsLeft?.contains(where: { !$0.isDisjoint(with: keys) }) != true, let feed = own.bring(row) {
                    agree(feed, keys)
                    for key in keys { places[key] = feed }
                    isNew = true
                }
            }
            // From this first look on, whatever is newer comes in.
            if isNew { Task { await own.checkIfDue() } }
            let ids = Set(own.feeds.map(\.id.uuidString))
            contents.feeds = (contents.feeds ?? [:]).filter { ids.contains($0.key) }
            feedState = FeedState(isOn: true, shared: agreedCount, secretThere: answer.secret, secretHere: own.feeds.count { Self.isSecret($0) && !isShared($0.id) }, unreadable: answer.unreadable)
            try save()
        } catch ReadingProblem.refused(404, _) {
            feedState.problem = "Mac 上的 Spark 还不会同步订阅，请先更新它。"
        } catch let ReadingProblem.refused(503, reason) {
            // While the Mac collects, its list stays as it is. The next round asks again.
            feedState.problem = reason == "busy" ? "Mac 正在收录或整理，结束后会接着同步订阅。" : "Mac 上的订阅现在读不出来，两边都没有动。"
        }
    }

    /// Someone may leave it while the Mac answers.
    private func agree(_ feed: Feed, _ keys: Set<String>) {
        guard let now = session?.subscriptions?.feeds.first(where: { $0.id == feed.id }) else {
            contents.feedsLeft = (contents.feedsLeft ?? []) + [Self.keys(feed).union(keys)]
            return
        }
        contents.feeds = (contents.feeds ?? [:]).merging([now.id.uuidString: known(now).union(keys)]) { $1 }
    }

    // MARK: Articles that both sides collected

    /// The same article came from a subscription here before the Mac handed it over. The one that nobody worked on goes into the trash,
    /// and that it was read, and how far, goes on with the other.
    func replace(with new: MacShare.Article) async throws {
        // Changing nothing succeeds only when the notes can be read. Without them everything would look untouched.
        guard let store = session?.local?.store, store.change(.init(kind: .doc, id: new.id), tells: false, { _ in }),
              let old = try await library.twin(of: new), !Self.isTouched(old, store.states[old.id]),
              // Work that the person waits for, or words that were heard here.
              old.hasWords != true, session?.episodes?.job(old.id)?.isOpen != true else { return }
        let was = store.record(.init(kind: .doc, id: old.id))
        try await library.setArchived(old.id, true)
        if was.read != nil || was.moved != nil || was.stayed != nil {
            store.change(.init(kind: .doc, id: new.id), tells: false) {
                ($0.read, $0.moved, $0.stayed) = (was.read, was.moved, was.stayed)
                ($0.section, $0.places, $0.part) = (was.section, was.places, was.part)
            }
        }
    }
}

extension Subscriptions {
    /// Whether leaving it here leaves it on the Mac as well.
    public func isShared(_ id: UUID) -> Bool { session?.mac?.isShared(id) == true }
}

/// What two addresses of the same source have in common, however they were written. Only for comparing.
/// `FeedKey.kt` makes the same of them.
public enum FeedKey {
    public static func of(_ address: String) -> String {
        guard let parts = URLComponents(string: address), var host = parts.host?.lowercased() else { return address }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = parts.percentEncodedPath.split(separator: "/").map(String.init)
        if ["youtube.com", "m.youtube.com"].contains(host) {
            func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
            if let list = value("playlist_id") ?? value("list") { return "youtube:" + list }
            if let channel = value("channel_id") ?? (path.count >= 2 && path[0] == "channel" ? path[1] : nil) { return "youtube:" + channel }
            host = "youtube.com"
        }
        let port = parts.port.map { [80, 443].contains($0) ? "" : ":\($0)" } ?? ""
        return host + port + path.map { "/" + $0 }.joined() + (parts.percentEncodedQuery.map { $0.isEmpty ? "" : "?" + $0 } ?? "")
    }
}
