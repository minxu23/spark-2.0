import Foundation
import Observation
import SparkCore

extension Connection {
    public func refreshCatalogFeeds() async {
        guard isLocal, !ended, session?.local === self else { return }
        await session?.subscriptions?.count()
    }

    /// Local UI metadata only. No subscription identifiers are added to service messages.
    public func catalogFeedID(for item: ShelfItem) -> UUID? {
        guard isLocal, !ended, session?.local === self, !item.key.isAway else { return nil }
        return session?.subscriptions?.catalogID(item.id)
    }
}

/// The subscriptions of this phone. It asks the sources itself, so no computer and no service is needed.
/// Every feed has a file of its own, written once its new articles are in the library.
@MainActor @Observable public final class Subscriptions {
    public struct Answer: Sendable {
        public let data: Data
        /// Where it lay in the end.
        public let address: URL
        /// The address to ask from now on. A detour that the server calls a passing one does not count.
        public let lasting: URL

        public init(_ data: Data, _ address: URL, lasting: URL? = nil) { (self.data, self.address, self.lasting) = (data, address, lasting ?? address) }
    }

    public typealias Load = @Sendable (URLRequest) async throws -> Answer

    public nonisolated static let network: Load = FeedSource.network

    public struct Progress: Sendable, Equatable {
        public let done, total: Int
    }

    /// What was found at an address, before the person adds it.
    public struct Offer: Sendable {
        public let title, kind: String
        public let recent: [String]
        let address: String
        let found: FeedSource.Found
    }

    public struct Listing: Sendable {
        /// Not yet on this phone.
        public let count: Int
        public let known, left: Int
        let feeds: [FeedSource.Listed]
    }

    public private(set) var feeds = [Feed]()
    /// Set while the sources are asked.
    public private(set) var progress: Progress?
    /// What the last round brought.
    public private(set) var result: String? {
        didSet { if let result, result != oldValue { try? Data(result.utf8).write(to: folder.appending(path: "result"), options: LocalLibrary.options) } }
    }
    public private(set) var problem: String?
    public private(set) var damaged = 0
    /// How many articles there are of every source, by its name.
    private var counts = LocalLibrary.SourceCounts()
    public var tallies: [String: LocalLibrary.Tally] { counts.byName }
    fileprivate func catalogID(_ article: String) -> UUID? { counts.articleFeeds[article] }
    /// Whether opening Spark asks the sources when an hour has passed.
    public var isAutomatic: Bool {
        didSet {
            let mark = folder.appending(path: "manual")
            if isAutomatic { try? FileManager.default.removeItem(at: mark) } else {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: mark.path, contents: nil)
            }
        }
    }

    @ObservationIgnored weak var session: MobileSession?
    @ObservationIgnored private let library: LocalLibrary
    @ObservationIgnored private let source: FeedSource
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var round: Task<Void, Never>?
    /// Whether the round that is going on asks every source.
    @ObservationIgnored private var asksAll = false
    /// Off in Spark: what a subscription brings goes to the shelf at once.
    var reviewPodcasts: Bool
    private var collectingCandidates = false

    /// The most articles that a new subscription brings at once.
    public nonisolated static let firstLimit = 20
    /// The most articles that one source brings at a time.
    nonisolated static let most = 20
    nonisolated static let hour = 3600.0

    init(library: LocalLibrary, load: @escaping Load, reviewPodcasts: Bool = false) {
        self.reviewPodcasts = reviewPodcasts
        (self.library, source, folder) = (library, FeedSource(load: load), library.root.appending(path: "Feeds"))
        isAutomatic = !FileManager.default.fileExists(atPath: library.root.appending(path: "Feeds/manual").path)
    }

    public var failed: [Feed] { feeds.filter { $0.failure != nil } }
    public var lastChecked: Date? { feeds.compactMap(\.checked).max() }
    public var groups: [String] { Set(feeds.map(\.group)).filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    public func tally(_ feed: Feed) -> LocalLibrary.Tally? { counts.byFeed[feed.id] }
    public var unread: Int { unread(in: feeds) }
    public func unread(in feeds: [Feed]) -> Int { Set(feeds.map(\.id)).reduce(0) { $0 + (counts.byFeed[$1]?.unread ?? 0) } }

    /// Counts the articles again. The last numbers stay while the phone is locked.
    public func count() async {
        guard let local = session?.local,
              let new = try? await library.sourceCounts(local.store.states, there: local.guests?.snapshot),
              !Task.isCancelled, local === session?.local, !local.ended, new != counts else { return }
        counts = new
    }

    /// The unread articles of these sources, for writing summaries of them.
    public func unread(of sources: [String]) async -> [String] {
        guard let store = session?.local?.store else { return [] }
        return (try? await library.unread(of: Set(sources), store.states)) ?? []
    }

    public enum Order: String, CaseIterable, Sendable { case newest, name, unread }

    /// Those of the same rank go by their names.
    public func sorted(_ feeds: [Feed], by order: Order) -> [Feed] {
        func rank(_ feed: Feed) -> Int {
            switch order {
            case .newest: tally(feed)?.latest ?? 0
            case .unread: tally(feed)?.unread ?? 0
            case .name: 0
            }
        }
        return feeds.map { (rank($0), $0) }.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : Self.goesBefore($0.1, $1.1) }.map(\.1)
    }

    // MARK: Files

    private func file(_ id: UUID) -> URL { folder.appending(path: id.uuidString + ".json") }

    /// False while the phone is locked. Nothing is changed then, so no subscription can be taken for missing.
    @discardableResult public func open() -> Bool {
        guard !loaded else { return true }
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) } catch CocoaError.fileReadNoSuchFile {
            loaded = true
            return true
        } catch {
            problem = "订阅暂时读不出来，内容仍在这台设备上。解锁后再试。"
            return false
        }
        var found = [Feed](), broken = 0
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file) else {
                problem = "订阅暂时读不出来，内容仍在这台设备上。解锁后再试。"
                return false
            }
            if let feed = try? JSONDecoder().decode(Feed.self, from: data), file.lastPathComponent == feed.id.uuidString + ".json" { found.append(feed) } else { broken += 1 }
        }
        (feeds, damaged, loaded, problem) = (found.sorted(by: Self.goesBefore), broken, true, nil)
        if result == nil { result = try? String(contentsOf: folder.appending(path: "result"), encoding: .utf8) }
        return true
    }

    private static func goesBefore(_ first: Feed, _ second: Feed) -> Bool {
        let order = first.title.localizedStandardCompare(second.title)
        return order == .orderedSame ? first.id.uuidString < second.id.uuidString : order == .orderedAscending
    }

    @discardableResult func save(_ feed: Feed) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(feed).write(to: file(feed.id), options: LocalLibrary.options)
        } catch {
            problem = "订阅没有存下，请检查剩余空间。"
            return false
        }
        if let index = feeds.firstIndex(where: { $0.id == feed.id }) { feeds[index] = feed } else { feeds.append(feed) }
        feeds.sort(by: Self.goesBefore)
        return true
    }

    // MARK: Adding and changing

    /// Asks the address what it offers. Nothing is kept yet.
    public func look(_ text: String) async throws -> Offer {
        guard open() else { throw FeedSource.Failure(problem ?? "") }
        guard let url = FeedSource.address(text) else { throw FeedSource.Failure("请输入一个完整的网址。") }
        do {
            let found = try await source.find(url)
            let title = found.title.isEmpty ? url.host() ?? "" : found.title
            if let known = feeds.first(where: { Self.isSame($0, url.absoluteString) || Self.isSame($0, found.lasting.absoluteString) || Self.isSame($0, found.address?.absoluteString ?? "") }) {
                throw FeedSource.Failure("已经订阅了「\(known.title)」。")
            }
            return Offer(title: String(title.prefix(200)), kind: found.kind, recent: found.items.prefix(5).map(\.title), address: url.absoluteString, found: found)
        } catch { throw FeedSource.Failure(Self.message(error)) }
    }

    private static func isSame(_ feed: Feed, _ address: String) -> Bool { feed.address == address || feed.feed == address }

    /// Subscribes to what was found and takes the latest articles.
    @discardableResult public func add(_ offer: Offer, title: String, kind: String, group: String, start: Int, updates: Bool = true) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var feed = Feed(title: title.isEmpty ? offer.title : String(title.prefix(200)), kind: Feed.kinds.contains(kind) ? kind : offer.kind,
                        group: group.trimmingCharacters(in: .whitespacesAndNewlines), address: offer.address, feed: offer.found.lasting.absoluteString, start: start)
        // It has just been asked, so opening Spark must not ask it again while its articles are written.
        feed.attempted = .now
        guard open(), !feeds.contains(where: { Self.isSame($0, feed.address) || Self.isSame($0, feed.feed!) }), save(feed) else { return false }
        let new = await take(offer.found, for: feed.id)
        // Only after the first look, which a paused source does not get.
        if !updates { setPaused(feed.id, true) }
        let staged = pending([feed.id]).count
        result = !updates ? "已添加「\(feed.title)」，不自动更新。" : staged > 0 ? "新增 \(staged) 期待选。" : Self.summary(new: new.count, left: 0, failed: [], of: 1)
        if new.count > 0 { await finish() }
        return true
    }

    /// Reads a list from another app or from Spark 1.0. Nothing is kept yet. Nil when the file holds no such list.
    public func listing(_ data: Data) -> Listing? {
        guard open(), let list = FeedSource.list(data) else { return nil }
        let new = list.feeds.filter { row in !feeds.contains { Self.isSame($0, row.address) } }
        return Listing(count: new.count, known: list.feeds.count - new.count, left: list.left, feeds: new)
    }

    /// Subscribes to a whole list. The sources are asked afterwards, some at a time.
    public func add(_ listing: Listing, start: Int) {
        guard open() else { return }
        for row in listing.feeds where !feeds.contains(where: { Self.isSame($0, row.address) }) {
            guard save(Feed(title: String(row.title.prefix(200)), kind: row.kind, group: row.group, address: row.address, start: start)) else { return }
        }
        Task { await check(Set(feeds.filter { $0.checked == nil }.map(\.id))) }
    }

    public func change(_ id: UUID, title: String, kind: String, group: String, skipsShorts: Bool) async {
        guard var feed = feeds.first(where: { $0.id == id }) else { return }
        guard feed.kind == kind || feed.waiting?.isEmpty != false else {
            problem = "这个来源还有待选节目，请先处理后再更改类别。"
            return
        }
        // Said only when the switch was moved. Saving a name must not turn what the kind does into a choice.
        if skipsShorts != feed.leavesShorts { feed.say(shorts: skipsShorts) }
        let old = feed.title, title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { feed.title = String(title.prefix(200)) }
        if Feed.kinds.contains(kind) { feed.kind = kind }
        feed.group = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard save(feed), feed.title != old else { return }
        do { try await library.rename(feed: id, to: feed.title) } catch { problem = MobileSession.message(error) }
        if let folded = session?.local?.folded, folded.names.contains(old) {
            folded.set(feed.title, true)
            if !feeds.contains(where: { $0.title == old }) { folded.set(old, false) }
        }
        await session?.local?.refreshLists()
    }

    /// Takes over a subscription of the person's own Mac. What its source shows already is old, because the Mac hands its own articles over.
    func bring(_ new: MacShare.Feed) -> Feed? {
        guard let address = new.addresses.first.flatMap(FeedSource.address) else { return nil }
        let title = new.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var feed = Feed(title: String((title.isEmpty ? address.host() ?? "" : title).prefix(200)), kind: Feed.kinds.contains(new.kind) ? new.kind : "信息",
                        group: new.group.trimmingCharacters(in: .whitespacesAndNewlines), address: address.absoluteString, start: 0)
        if let shorts = new.shorts { feed.say(shorts: shorts) }
        (feed.isManual, feed.macManual) = (new.manual == true ? true : nil, new.manual)
        return save(feed) ? feed : nil
    }

    /// The articles stay in the library. `tells` is false for what the Mac said itself.
    public func remove(_ id: UUID, tells: Bool = true) {
        let feed = feeds.first { $0.id == id }
        do { try FileManager.default.removeItem(at: file(id)) } catch CocoaError.fileNoSuchFile {} catch {
            problem = "没有退订成功，请再试一次。"
            return
        }
        feeds.removeAll { $0.id == id }
        if tells, let feed { session?.mac?.left(feed) }
        if let episodes = session?.episodes { Task { await episodes.dropAutomatic(of: id) } }
    }

    public func forgetProblem() { problem = nil }

    public struct Candidate: Identifiable, Sendable, Equatable {
        public let id: String
        public let feed: UUID
        public let source, title, summary, kind: String
        let item: FeedItem
        fileprivate let address: String

        fileprivate init(_ episode: FeedItem, _ owner: Feed) {
            feed = owner.id
            address = owner.address
            item = episode
            id = owner.id.uuidString + "/" + episode.stamp
            kind = owner.kind
            source = owner.title
            title = episode.title
            summary = String(episode.text.prefix(240))
        }
    }

    /// A title is only a lookup hint for legacy rows with no feed ID.
    public func isDistinct(_ feed: Feed) -> Bool {
        let matches = feeds.filter { $0.title.compare(feed.title, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }
        return matches.count == 1 && matches.first?.id == feed.id && matches.first?.address == feed.address
    }

    /// Check actual local ownership before displaying rows or sending selected IDs for processing.
    public func owned(_ ids: [String], by sources: Set<UUID>) async throws -> Set<String> {
        let before = feeds.filter { sources.contains($0.id) }
        guard before.count == sources.count else { return [] }
        let valid = try await library.owned(ids, by: sources)
        guard feeds.filter({ sources.contains($0.id) }) == before else { return [] }
        return valid
    }

    public func setPaused(_ id: UUID, _ value: Bool) {
        guard var feed = feeds.first(where: { $0.id == id }), value != feed.paused else { return }
        feed.isPaused = value ? true : nil
        save(feed)
    }

    public func setManual(_ id: UUID, _ value: Bool) {
        guard var feed = feeds.first(where: { $0.id == id }), value != feed.manual else { return }
        feed.isManual = value ? true : nil
        save(feed)
    }

    /// What the Mac says about checking this one. With `offered` this device has just given it to the Mac, whose first word is not a choice.
    func follow(_ id: UUID, skipsShorts: Bool) {
        guard var feed = feeds.first(where: { $0.id == id }), feed.saidShorts != skipsShorts else { return }
        feed.say(shorts: skipsShorts)
        save(feed)
    }

    func follow(_ id: UUID, macManual: Bool?, offered: Bool = false) {
        guard let macManual, var feed = feeds.first(where: { $0.id == id }), feed.macManual != macManual else { return }
        // Nor does its first word, when that is 「on its own」, undo 「by hand」 chosen here.
        if !offered && (macManual || feed.macManual != nil) { feed.isManual = macManual ? true : nil }
        feed.macManual = macManual
        save(feed)
    }

    public func pending(_ ids: Set<UUID>? = nil) -> [Candidate] {
        feeds.filter { ids?.contains($0.id) ?? true }.flatMap { feed in
            (feed.waiting ?? []).filter { !(feed.leavesShorts && $0.isShort) }.map { Candidate($0, feed) }
        }
    }

    /// Resolve each displayed candidate against the same source immediately before writing.
    /// Selecting an episode never requests a transcript or starts a paid model.
    public func collect(_ selected: [Candidate]) async -> Int {
        guard !collectingCandidates, round == nil, !selected.isEmpty else { return 0 }
        collectingCandidates = true
        defer { collectingCandidates = false }
        problem = nil
        var count = 0
        var handled = Set<String>()
        for pick in selected where handled.insert(pick.id).inserted {
            guard !Task.isCancelled else { break }
            guard let owner = feeds.first(where: { $0.id == pick.feed }), owner.kind == pick.kind,
                  Candidate(pick.item, owner) == pick, owner.waiting?.contains(pick.item) == true else {
                problem = "待选内容或订阅已变化，请重新核对。"
                continue
            }
            do {
                let direct = [owner.address, owner.feed ?? ""].contains { FeedSource.isSite(of: $0, pick.item.link) }
                let receipt = try await library.acceptCandidate(pick.item, of: owner, isOwn: direct,
                                                                others: Set(feeds.map(\.id)).subtracting([owner.id]))
                if receipt.created { count += 1 }
                guard var live = feeds.first(where: { $0.id == pick.feed && $0.address == pick.address }) else { continue }
                live.waiting?.removeAll { $0 == pick.item }
                if receipt.created { live.arrived = .now }
                if !save(live) { break }
            } catch {
                problem = MobileSession.message(error)
                break
            }
        }
        if count > 0 {
            await session?.local?.refreshLists()
            await self.count()
        }
        return count
    }

    /// The subscription that an offer became.
    public func feed(of offer: Offer) -> Feed? { feeds.first { Self.isSame($0, offer.address) } }

    // MARK: Everything that a source has

    /// One entry of the whole list of a source, also from before the subscription.
    public struct Entry: Identifiable, Sendable, Equatable {
        public let id, title: String
        public let published: Date?
        /// It is in the library of this phone.
        public internal(set) var isCollected: Bool
        let item: FeedItem
    }

    public struct Catalogue: Sendable, Equatable {
        public let feed: UUID
        public internal(set) var entries: [Entry]
        /// Only the latest could be read.
        public let isPartial: Bool

        public mutating func markCollected(_ ids: Set<Entry.ID>) {
            for place in entries.indices where ids.contains(entries[place].id) { entries[place].isCollected = true }
        }
    }

    /// Lists all that a source has. Nothing is stored.
    public func catalogue(of id: UUID) async throws -> Catalogue {
        guard open(), let feed = feeds.first(where: { $0.id == id }) else { throw FeedSource.Failure(problem ?? "这个订阅已取消。") }
        do {
            let whole = try await source.everything(feed)
            let known = try await library.knownEpisodes(whole.items, for: feed, at: feed.feed ?? feed.address,
                                                        others: Set(feeds.map(\.id)).subtracting([id]))
            var seen = Set<String>()
            let entries = whole.items.compactMap { item in
                seen.insert(item.stamp).inserted
                    ? Entry(id: item.stamp, title: item.title, published: item.published, isCollected: known.contains(item.stamp), item: item) : nil
            }
            return Catalogue(feed: id, entries: entries, isPartial: whole.isPartial)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw FeedSource.Failure(Self.message(error))
        }
    }

    public struct Collected: Sendable, Equatable {
        /// The articles of the chosen entries, also of those that were there before.
        public internal(set) var articles = [String]()
        public internal(set) var created = 0
        /// Could not be stored, such as one that lies in the trash.
        public internal(set) var left = 0
        public internal(set) var taken = Set<String>()
    }

    /// Puts chosen entries on the shelf under the day they appeared, so old ones do not pass for news.
    /// It never asks a model; that is a wish of its own.
    public func collect(_ entries: [Entry], of id: UUID) async -> Collected {
        var result = Collected()
        guard !collectingCandidates, !entries.isEmpty else { return result }
        collectingCandidates = true
        defer { collectingCandidates = false }
        problem = nil
        let now = Date.now
        for (place, entry) in entries.enumerated() {
            guard !Task.isCancelled, let owner = feeds.first(where: { $0.id == id }) else { break }
            let item = entry.item
            let isOwn = [owner.address, owner.feed ?? ""].contains { FeedSource.isSite(of: $0, item.link) }
            // Without a date they stand before the last week, in the order of the list.
            let at = min(item.published ?? now.addingTimeInterval(Double(-8 * 86_400 - place)), now)
            do {
                let receipt = try await library.acceptCandidate(item, of: owner, isOwn: isOwn,
                                                                others: Set(feeds.map(\.id)).subtracting([id]), at: at)
                result.articles.append(receipt.id)
                result.taken.insert(entry.id)
                if receipt.created { result.created += 1 }
            } catch LocalLibrary.Problem.missing {
                result.left += 1
            } catch {
                problem = MobileSession.message(error)
                break
            }
        }
        // The next check need not look at them again.
        if var now = feeds.first(where: { $0.id == id }) {
            let marks = entries.filter { result.taken.contains($0.id) }.flatMap(\.item.stamps).filter { !now.seen.contains($0) }
            if !marks.isEmpty {
                now.seen = marks + now.seen
                save(now)
            }
        }
        if result.created > 0 {
            await finish()
            await count()
        }
        return result
    }

    /// Reads the pages of collected articles whose feed gave only the beginning, so that they can be processed.
    public func readPages(of ids: [String]) async {
        await session?.local?.clipper?.readFirst(ids)
    }

    // MARK: Checking

    /// Asks the sources that were not asked for an hour, when the person wants that.
    public func checkIfDue(now: Date = .now) async {
        // Read in any case, because 「今天」 tells when they were checked. A round that is going on asks them, or was stopped on purpose.
        guard open(), round == nil, !collectingCandidates else { return }
        let due = !isAutomatic ? [] : feeds.filter { !$0.manual }.filter { feed in feed.attempted.map { abs(now.timeIntervalSince($0)) >= Self.hour } ?? true }.map(\.id)
        // A round without sources only puts away what an older version left waiting.
        if !due.isEmpty || hasBacklog { await check(Set(due)) }
    }

    /// Asks these sources, or all of them. A second wish for all of them waits for the first.
    public func check(_ ids: Set<UUID>? = nil) async {
        guard !collectingCandidates else { return }
        while let going = round {
            let isEnough = ids == nil && asksAll
            await going.value
            if isEnough { return }
        }
        asksAll = ids == nil
        let new = Task { await run(ids) }
        round = new
        await new.value
    }

    public func stop() { round?.cancel() }

    /// Waits for a round that is going on.
    func settled() async { await round?.value }

    private var hasBacklog: Bool { !reviewPodcasts && feeds.contains { $0.waiting?.isEmpty == false } }

    /// Older versions kept new items back until the person chose them. They go to the shelf, also those of paused sources.
    /// Nobody asked for a transcript or a summary of them, so none is made. What cannot be stored goes on waiting.
    private func shelveBacklog() async -> Int {
        guard hasBacklog else { return 0 }
        var count = 0
        for id in feeds.map(\.id) {
            guard let feed = feeds.first(where: { $0.id == id }), let waiting = feed.waiting, !waiting.isEmpty else { continue }
            var done = [FeedItem](), stored = 0
            for (place, item) in waiting.enumerated() {
                // Left meanwhile.
                guard !Task.isCancelled, feeds.contains(where: { $0.id == id }) else { break }
                let at = Date.now.addingTimeInterval(Double(-place))
                let isOwn = [feed.feed ?? "", feed.address].contains { FeedSource.isSite(of: $0, item.link) }
                do {
                    if try await library.take(item, of: feed, at: min(item.published ?? at, at), isOwn: isOwn, others: Set(feeds.map(\.id)).subtracting([id])) != nil { stored += 1 }
                    done.append(item)
                } catch {
                    problem = MobileSession.message(error)
                    break
                }
            }
            count += stored
            guard !done.isEmpty, var now = feeds.first(where: { $0.id == id }) else { continue }
            if now.title != feed.title { try? await library.rename(feed: id, to: now.title) }
            now = feeds.first { $0.id == id } ?? now
            let rest = (now.waiting ?? []).filter { !done.contains($0) }
            now.waiting = rest.isEmpty ? nil : rest
            if stored > 0 { now.arrived = .now }
            guard feeds.contains(where: { $0.id == id }), save(now), problem == nil else { break }
        }
        return count
    }

    private func run(_ ids: Set<UUID>?) async {
        defer { (round, progress) = (nil, nil) }
        guard open() else { return }
        problem = nil
        let shelved = await shelveBacklog()
        let asked = feeds.filter { !$0.paused && (ids?.contains($0.id) ?? true) && (!$0.manual || ids?.count == 1) }, source = source
        guard !asked.isEmpty, !Task.isCancelled else {
            if shelved > 0 {
                result = Self.summary(new: shelved, left: 0, failed: [], of: 1)
                await finish()
            }
            return
        }
        progress = Progress(done: 0, total: asked.count)
        let prior = pending(ids).count
        var new = shelved, left = 0, done = 0, failed = [String](), isOffline = false
        // One that Spark does not survive must not end it again at every start, so the attempt is kept before it is made.
        var before = [UUID: Date?]()
        await withTaskGroup(of: (UUID, Result<FeedSource.Found, any Error>).self) { group in
            // YouTube is asked one at a time, every other source beside it.
            var rest = asked, running = 0, tube: UUID?
            func isTube(_ feed: Feed) -> Bool { [feed.address, feed.feed ?? ""].contains { $0.contains("youtube.") || $0.contains("youtu.be") } }
            @MainActor func next() -> Feed? {
                while !isOffline && !Task.isCancelled, let place = rest.firstIndex(where: { tube == nil || !isTube($0) }) {
                    let next = rest.remove(at: place)
                    if let live = feeds.first(where: { $0.id == next.id && !$0.paused }) { return live }
                }
                return nil
            }
            @MainActor func ask(_ feed: Feed) {
                running += 1
                if isTube(feed) { tube = feed.id }
                group.addTask {
                    do { return (feed.id, .success(try await source.read(feed))) } catch { return (feed.id, .failure(error)) }
                }
            }
            @MainActor func fill() {
                while running < 6, let feed = next() {
                    keepAttempt(feed.id, &before)
                    ask(feed)
                }
            }
            fill()
            while let (id, answer) = await group.next() {
                switch answer {
                case .success(let found):
                    guard !Task.isCancelled, let live = feeds.first(where: { $0.id == id }), !live.paused,
                          asked.contains(where: { $0.id == id && $0.kind == live.kind && $0.address == live.address }) else { break }
                    let taken = await take(found, for: id)
                    new += taken.count
                    left += taken.left
                case .failure(let error):
                    if Self.isOffline(error) || Task.isCancelled {
                        // Nobody was asked, so the hour does not begin.
                        if let old = before[id], var feed = feeds.first(where: { $0.id == id }) {
                            feed.attempted = old
                            save(feed)
                        }
                    }
                    if Self.isOffline(error) { isOffline = true } else if !Task.isCancelled, var feed = feeds.first(where: { $0.id == id }) {
                        (feed.failure, feed.attempted) = (Self.message(error), .now)
                        save(feed)
                        failed.append(feed.title)
                    }
                }
                done += 1
                progress = Progress(done: done, total: asked.count)
                running -= 1
                if tube == id { tube = nil }
                fill()
            }
        }
        result = (Task.isCancelled ? "已停止。" : isOffline ? "没有网络，连上后再检查。" : "")
            + ((isOffline || Task.isCancelled) && new == 0 ? "" : (asked.count == 1 && feeds.count > 1 ? "「\(asked[0].title)」" : "") + Self.summary(new: new, left: left, failed: failed, of: asked.count))
        let added = pending(ids).count - prior
        if added > 0 { result = "新增 \(added) 期待选。" + (new == 0 && failed.isEmpty ? "" : result ?? "") }
        if new > 0 { await finish() }
    }

    private func keepAttempt(_ id: UUID, _ before: inout [UUID: Date?]) {
        guard var feed = feeds.first(where: { $0.id == id }) else { return }
        before[id] = feed.attempted
        feed.attempted = .now
        save(feed)
    }

    /// Puts what is new into the library and then remembers it. If the app ends in between, the library knows the articles by their names.
    private func take(_ found: FeedSource.Found, for id: UUID) async -> (count: Int, left: Int) {
        // Away from the screen, because a source may have many thousands of items.
        let items = found.items, stamps = await Task.detached { items.map(\.stamps) }.value
        guard !Task.isCancelled, var feed = feeds.first(where: { $0.id == id && !$0.paused }) else { return (0, 0) }
        let review = reviewPodcasts
        let isFirst = feed.checked == nil, old = Set(feed.seen + (feed.waiting ?? []).flatMap(\.stamps))
        var marks = [String](), known = Set<String>(), new = [(item: FeedItem, stamps: [String])]()
        // A list without dates may reach further back than the feed did. What stands below something known is old.
        let edge = isFirst || !found.isNewestFirst ? nil : stamps.firstIndex { !old.isDisjoint(with: $0) }
        for (place, item) in items.enumerated() where old.isDisjoint(with: stamps[place]) && known.isDisjoint(with: stamps[place]) {
            known.formUnion(stamps[place])
            // A source that changes its marks or shows more of its past brings nothing new. A day is left for time zones.
            let isOld = !isFirst && item.published.map { published in feed.since.map { published < $0.addingTimeInterval(-86_400) } ?? false } ?? false
            if isOld || edge.map({ place > $0 }) == true || feed.leavesShorts && item.isShort { marks += stamps[place] } else { new.append((item, stamps[place])) }
        }
        // The rest of a long playlist: old when first seen, new when it turns up later.
        for item in found.more where old.isDisjoint(with: item.stamps) && known.isDisjoint(with: item.stamps) {
            known.formUnion(item.stamps)
            if isFirst || feed.wholeAt == nil || feed.leavesShorts && item.isShort { marks += item.stamps } else { new.append((item, item.stamps)) }
        }
        // Items without a date stand where the source put them.
        if new.allSatisfy({ $0.item.published != nil }) { new.sort { $0.item.published! > $1.item.published! } }
        if review {
            let existing: Set<String>
            do {
                existing = try await library.knownEpisodes((feed.waiting ?? []) + new.map(\.item), for: feed,
                    at: found.lasting.absoluteString, others: Set(feeds.map(\.id)).subtracting([feed.id]))
            }
            catch is CancellationError { return (0, 0) }
            catch { problem = MobileSession.message(error); return (0, 0) }
            guard !Task.isCancelled, let fresh = feeds.first(where: { $0.id == id }),
                  !fresh.paused, fresh.kind == feed.kind, fresh.address == feed.address else { return (0, 0) }
            feed = fresh
            feed.waiting = (feed.waiting ?? []).filter { !existing.contains($0.stamp) }
            new.removeAll { candidate in
                if existing.contains(candidate.item.stamp) { marks += candidate.stamps; return true }
                return false
            }
        }
        let limit = isFirst ? feed.start : Self.most
        let wanted = Array(new.prefix(limit)), rest = new.dropFirst(wanted.count)
        var count = 0
        // Without a date and without anything known beside it, nobody can tell whether an episode is new enough to pay for.
        let isAnchored = stamps.contains { !old.isDisjoint(with: $0) }
        for (place, (item, own)) in wanted.enumerated() {
            if review {
                if feed.waiting == nil { feed.waiting = [] }
                feed.waiting?.append(item)
                marks += own
                continue
            }
            // Left meanwhile.
            guard !Task.isCancelled, feeds.contains(where: { $0.id == id && !$0.paused && $0.kind == feed.kind }) else { return (count, 0) }
            do {
                // What was there before the subscription is not new today.
                let at = Date.now.addingTimeInterval(Double(-place))
                let isOwn = [found.lasting.absoluteString, feed.address].contains { FeedSource.isSite(of: $0, item.link) }
                if let new = try await library.take(item, of: feed, at: isFirst ? min(item.published ?? at, at) : at, isOwn: isOwn, others: Set(feeds.map(\.id)).subtracting([id])) {
                    count += 1
                    // What comes with a new subscription is old, and a whole list of them would cost a lot.
                    if !isFirst, item.isEpisode, item.published.map({ $0 > feed.latest ?? .distantPast }) ?? isAnchored { session?.episodes?.arrived(new, title: item.title) }
                }
            } catch {
                problem = MobileSession.message(error)
                return (count, 0)
            }
            marks += own
        }
        // It may have been changed or removed while the library was written.
        guard let now = feeds.first(where: { $0.id == id }) else { return (count, 0) }
        if now.title != feed.title { try? await library.rename(feed: id, to: now.title) }
        let pending = feed.waiting
        feed = feeds.first(where: { $0.id == id }) ?? now
        if review {
            // Do not mark overflow as seen. The next refresh can offer it after the list shrinks.
            guard let pending, pending.count <= 200,
                  let data = try? JSONEncoder().encode(pending), data.count <= 4 * 1024 * 1024 else {
                problem = "「\(feed.title)」的待选内容太多，请先处理已有节目，再刷新。"
                return (0, 0)
            }
            feed.waiting = pending
        }
        if isFirst {
            marks += rest.flatMap(\.stamps)
            // A date that is still to come must not make everything before it old.
            feed.since = (wanted.compactMap(\.item.published).min() ?? items.compactMap(\.published).max()).map { min($0, .now) }
        }
        feed.latest = (items.compactMap(\.published).filter { $0 <= .now } + [feed.latest].compactMap { $0 }).max()
        // What the source still shows, and as much again of what it showed before.
        let shown = Set(stamps.joined()).union(found.more.flatMap(\.stamps)), all = marks + feed.seen
        // A playlist may not be read to its end every time, and still holds its older videos, so their marks stay.
        feed.seen = feed.wholeAt != nil || found.isAll || !found.more.isEmpty ? Array(all.prefix(3 * FeedSource.mostListed))
            : all.filter(shown.contains) + all.filter { !shown.contains($0) }.prefix(400)
        // What was left for the next check is found only by reading the whole list again.
        if found.isAll, isFirst || feed.wholeAt == nil || rest.isEmpty { feed.wholeAt = .now }
        (feed.checked, feed.attempted, feed.failure, feed.feed) = (.now, .now, nil, found.lasting.absoluteString)
        if count > 0 { feed.arrived = .now }
        save(feed)
        return (count, isFirst ? 0 : rest.count)
    }

    private func finish() async {
        await session?.local?.refreshLists()
        if let clipper = session?.local?.clipper { Task { await clipper.run() } }
        session?.episodes?.resume()
    }

    // MARK: Words

    nonisolated static func isOffline(_ error: any Error) -> Bool {
        [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains((error as? URLError)?.code)
    }

    static func summary(new: Int, left: Int, failed: [String], of total: Int) -> String {
        var parts = [new > 0 ? "收到\(new)篇新内容" : failed.count == total ? "" : "没有新内容"]
        if left > 0 { parts.append("还有\(left)篇，再检查一次接着收") }
        if !failed.isEmpty { parts.append("\(failed.count)个来源没有打开：" + failed.prefix(3).joined(separator: "、") + (failed.count > 3 ? "等" : "")) }
        return parts.filter { !$0.isEmpty }.joined(separator: "；") + "。"
    }

    static func message(_ error: any Error) -> String {
        switch error {
        case let failure as FeedSource.Failure: failure.errorDescription ?? ""
        case let refused as FeedSource.Refused:
            switch refused.status {
            case 404, 410: "地址已经失效（\(refused.status)）。"
            case 401, 403, 429: "网站拒绝了读取（\(refused.status)），过一会儿再试。"
            default: "网站没有正常回应（\(refused.status)）。"
            }
        case let error as URLError where isOffline(error): "没有网络，连上后再试。"
        case let error as URLError where error.code == .dataLengthExceedsMaximum: "内容太大，没有读取。"
        case let error as URLError where error.code == .timedOut: "网站没有及时回应。"
        default: "来源没有打开，请检查网络和地址。"
        }
    }
}
