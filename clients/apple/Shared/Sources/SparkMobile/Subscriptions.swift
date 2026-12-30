import Foundation
import Observation
import SparkCore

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
    public private(set) var tallies = [String: LocalLibrary.Tally]()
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

    /// The most articles that a new subscription brings at once.
    public nonisolated static let firstLimit = 20
    /// The most articles that one source brings at a time.
    nonisolated static let most = 20
    nonisolated static let hour = 3600.0

    init(library: LocalLibrary, load: @escaping Load) {
        (self.library, source, folder) = (library, FeedSource(load: load), library.root.appending(path: "Feeds"))
        isAutomatic = !FileManager.default.fileExists(atPath: library.root.appending(path: "Feeds/manual").path)
    }

    public var failed: [Feed] { feeds.filter { $0.failure != nil } }
    public var lastChecked: Date? { feeds.compactMap(\.checked).max() }
    public var groups: [String] { Set(feeds.map(\.group)).filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    public func tally(_ feed: Feed) -> LocalLibrary.Tally? { tallies[feed.title] }
    public var unread: Int { unread(in: feeds) }
    /// Two of the same name share their articles, which count once.
    public func unread(in feeds: [Feed]) -> Int { Set(feeds.map(\.title)).reduce(0) { $0 + (tallies[$1]?.unread ?? 0) } }

    /// Counts the articles again. The last numbers stay while the phone is locked.
    public func count() async {
        guard let local = session?.local, let new = try? await library.tallies(local.store.states, there: local.guests?.snapshot), new != tallies else { return }
        tallies = new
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
    @discardableResult public func add(_ offer: Offer, title: String, kind: String, group: String, start: Int) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var feed = Feed(title: title.isEmpty ? offer.title : String(title.prefix(200)), kind: Feed.kinds.contains(kind) ? kind : offer.kind,
                        group: group.trimmingCharacters(in: .whitespacesAndNewlines), address: offer.address, feed: offer.found.lasting.absoluteString, start: start)
        // It has just been asked, so opening Spark must not ask it again while its articles are written.
        feed.attempted = .now
        guard open(), !feeds.contains(where: { Self.isSame($0, feed.address) || Self.isSame($0, feed.feed!) }), save(feed) else { return false }
        let new = await take(offer.found, for: feed.id)
        result = Self.summary(new: new.count, left: 0, failed: [], of: 1)
        await finish()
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
        let old = feed.title, title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { feed.title = String(title.prefix(200)) }
        if Feed.kinds.contains(kind) { feed.kind = kind }
        (feed.group, feed.skipsShorts) = (group.trimmingCharacters(in: .whitespacesAndNewlines), skipsShorts)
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
        feed.skipsShorts = new.skipsShorts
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

    // MARK: Checking

    /// Asks the sources that were not asked for an hour, when the person wants that.
    public func checkIfDue(now: Date = .now) async {
        // Read in any case, because 「今天」 tells when they were checked. A round that is going on asks them, or was stopped on purpose.
        guard open(), isAutomatic, round == nil else { return }
        let due = feeds.filter { feed in feed.attempted.map { abs(now.timeIntervalSince($0)) >= Self.hour } ?? true }.map(\.id)
        if !due.isEmpty { await check(Set(due)) }
    }

    /// Asks these sources, or all of them. A second wish for all of them waits for the first.
    public func check(_ ids: Set<UUID>? = nil) async {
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

    private func run(_ ids: Set<UUID>?) async {
        defer { (round, progress) = (nil, nil) }
        guard open() else { return }
        problem = nil
        let asked = feeds.filter { ids?.contains($0.id) ?? true }, source = source
        guard !asked.isEmpty else { return }
        progress = Progress(done: 0, total: asked.count)
        var new = 0, left = 0, done = 0, failed = [String](), isOffline = false
        // One that Spark does not survive must not end it again at every start, so the attempt is kept before it is made.
        var before = [UUID: Date?]()
        await withTaskGroup(of: (UUID, Result<FeedSource.Found, any Error>).self) { group in
            var rest = asked.makeIterator()
            func next() -> Feed? { isOffline || Task.isCancelled ? nil : rest.next() }
            func ask(_ feed: Feed) {
                group.addTask {
                    do { return (feed.id, .success(try await source.read(feed))) } catch { return (feed.id, .failure(error)) }
                }
            }
            for _ in 0..<6 {
                guard let feed = next() else { break }
                keepAttempt(feed.id, &before)
                ask(feed)
            }
            while let (id, answer) = await group.next() {
                switch answer {
                case .success(let found):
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
                if let feed = next() {
                    keepAttempt(feed.id, &before)
                    ask(feed)
                }
            }
        }
        result = (Task.isCancelled ? "已停止。" : isOffline ? "没有网络，连上后再检查。" : "")
            + ((isOffline || Task.isCancelled) && new == 0 ? "" : (asked.count == 1 && feeds.count > 1 ? "「\(asked[0].title)」" : "") + Self.summary(new: new, left: left, failed: failed, of: asked.count))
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
        guard var feed = feeds.first(where: { $0.id == id }) else { return (0, 0) }
        let isFirst = feed.checked == nil, old = Set(feed.seen)
        var marks = [String](), known = Set<String>(), new = [(item: FeedItem, stamps: [String])]()
        // A list without dates may reach further back than the feed did. What stands below something known is old.
        let edge = isFirst || !found.isNewestFirst ? nil : stamps.firstIndex { !old.isDisjoint(with: $0) }
        for (place, item) in items.enumerated() where old.isDisjoint(with: stamps[place]) && known.isDisjoint(with: stamps[place]) {
            known.formUnion(stamps[place])
            // A source that changes its marks or shows more of its past brings nothing new. A day is left for time zones.
            let isOld = !isFirst && item.published.map { published in feed.since.map { published < $0.addingTimeInterval(-86_400) } ?? false } ?? false
            if isOld || edge.map({ place > $0 }) == true || feed.skipsShorts && item.isShort { marks += stamps[place] } else { new.append((item, stamps[place])) }
        }
        // Items without a date stand where the source put them.
        if new.allSatisfy({ $0.item.published != nil }) { new.sort { $0.item.published! > $1.item.published! } }
        let wanted = Array(new.prefix(isFirst ? feed.start : Self.most)), rest = new.dropFirst(wanted.count)
        var count = 0
        // Without a date and without anything known beside it, nobody can tell whether an episode is new enough to pay for.
        let isAnchored = stamps.contains { !old.isDisjoint(with: $0) }
        for (place, (item, own)) in wanted.enumerated() {
            // Left meanwhile.
            guard feeds.contains(where: { $0.id == id }) else { return (count, 0) }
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
        feed = feeds.first(where: { $0.id == id }) ?? now
        if isFirst {
            marks += rest.flatMap(\.stamps)
            // A date that is still to come must not make everything before it old.
            feed.since = (wanted.compactMap(\.item.published).min() ?? items.compactMap(\.published).max()).map { min($0, .now) }
        }
        feed.latest = (items.compactMap(\.published).filter { $0 <= .now } + [feed.latest].compactMap { $0 }).max()
        // What the source still shows, and as much again of what it showed before.
        let shown = Set(stamps.joined()), all = marks + feed.seen
        feed.seen = all.filter(shown.contains) + all.filter { !shown.contains($0) }.prefix(400)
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
