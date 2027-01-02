import CryptoKit
import Foundation
import Observation
import SparkCore

/// Brings the library of the person's own Mac to this phone or tablet, over a cable or the local network.
///
/// First comes what the Mac has, then `MacUpload` sends what was done here.
/// The articles have the names that a cable gave them, so whoever was filled by cable goes on without a second copy.
@MainActor @Observable public final class MacSync {
    /// What this device and the Mac had in common about one article.
    struct Pair: Codable, Sendable, Equatable {
        /// The token of the text that was taken over. Empty when it is not known.
        var text: String
        /// The revision of the article here at that moment. Zero when it was changed here before.
        var rev: Int
        var state = ""
        var base: MacShare.State?
        /// The marks here, by the keys of the Mac. One that is no longer there was taken away here.
        var marks = [String: UUID]()
        /// Some marks found no place in the text that lies here.
        var misses: Bool?
        /// Files that stayed on the Mac.
        var left: [MacShare.Article.Left]?
        /// Both sides changed the text. That of this device stays.
        var isHeld: Bool?
        /// It went into the trash because the Mac deleted it.
        var isBuried: Bool?
        /// It was thrown away here, and the Mac knows.
        var isTrashed: Bool?
        /// Shared title/body and file digests. With an empty token and a held
        /// revision, only a comparison against the Mac, never an upload base.
        var content: String?
        /// A request that may have arrived without an answer, by the digest of what it says.
        var request: Request?
        var readingRequest: Request?
        /// What the Mac could not take, by the digest of what was tried.
        var refused: String?
        var missed: [String]?
        /// Marks, tags and thoughts that were not found here when both sides met. Whether a person took them away is not known, so they stay on the Mac.
        var absent: [String]?
    }

    struct Request: Codable, Sendable, Equatable {
        let id, digest: String
    }

    struct Contents: Codable {
        var version = 1
        var library = "", name = ""
        /// Set once everything of a list was taken over.
        var stamp: String?
        var last: Date?
        var takesLarge = false
        /// Whether the last sync went over the cable.
        var byCable: Bool?
        /// The address for other networks that this Mac gave, and whether the last sync went there.
        var far: String?
        var byFar: Bool?
        /// The person lets articles come that way without Wi-Fi too.
        var farMobile: Bool?
        var pairs = [String: Pair]()
        /// New articles that the Mac does not take, with their revision then.
        var refused: [String: Int]?
        /// Copies of episodes that the Mac had already: whose marks are still to go there, and under which name.
        var handing: [String: String]?
        /// Those that stay beside the article of the Mac, with the revision that was compared.
        var merged: [String: Int]?
        /// Requests for articles that the Mac does not have yet.
        var requests: [String: Request]?
        /// Nothing of this library was here when both sides met, so all of it came from the Mac by itself and no cable brought any.
        /// An article without a pair then lost it to a sudden end. What it lacks was never taken away here.
        var beganEmpty: Bool?
        /// The person wants the subscriptions of both sides alike.
        var syncsFeeds: Bool?
        /// The subscriptions here that both sides had, with every address that either knew them by.
        var feeds: [String: Set<String>]?
        /// Those that the person left here since, by the same addresses.
        var feedsLeft: [Set<String>]?
        /// What both sides last said about skipping short videos.
        var shorts: [String: Bool]?
    }

    /// What the page says about the subscriptions.
    public struct FeedState: Sendable, Equatable {
        public var isOn = false
        /// On both sides.
        public var shared = 0
        /// Whose address is a key, on the Mac and here. They stay where they are.
        public var secretThere = 0, secretHere = 0
        /// Which only the Mac can read.
        public var unreadable = 0
        public var problem: String?
    }

    public struct Kept: Identifiable, Sendable, Equatable {
        public let id, title: String
        /// The names of files that stayed on the Mac. Empty for an article that was changed on both sides.
        public let files: [String]
    }

    public private(set) var isPaired: Bool
    /// The name of the Mac.
    public private(set) var name = ""
    public private(set) var last: Date?
    public private(set) var isWorking = false
    public private(set) var progress: (done: Int, all: Int)?
    /// The Mac reads its library for the first time and has not answered yet.
    public private(set) var isWaiting = false
    public private(set) var problem: String?
    /// The Mac did not answer. That is common, because it sleeps or is somewhere else.
    public private(set) var isAway = false
    /// The last sync went over the cable.
    public private(set) var lastByCable = false
    /// The last sync came from another network.
    public private(set) var lastByFar = false
    /// The Mac allows this device to reach it from another network.
    public private(set) var hasFar = false
    /// The Mac is reached from another network, without Wi-Fi here. Only batches go then.
    public private(set) var isLimited = false
    /// Articles and pictures may be many, so without Wi-Fi the person is asked first.
    public private(set) var farMobile = false
    @ObservationIgnored private(set) var isByFar = false
    /// Wi-Fi that is not the hotspot of a phone. It only matters for a Mac in another network.
    @ObservationIgnored public var isOnWiFi = false {
        didSet {
            if oldValue, !isOnWiFi, isByFar, !farMobile { round?.cancel() }
            if !oldValue, isOnWiFi, isLimited { Task { await run() } }
        }
    }
    /// The Mac answers over the cable in this round.
    @ObservationIgnored private var isByCable = false
    /// After a cable failed in the middle of a round, the next one goes over the network.
    @ObservationIgnored private var avoidsCable = false
    /// Changed on both sides.
    public private(set) var held = [Kept]()
    /// With files that are too large for this device.
    public private(set) var left = [Kept]()
    /// With something from here that the Mac could not take.
    public internal(set) var unsent = [Kept]()
    /// So much was thrown away here that the person is asked on the Mac first.
    public internal(set) var isAsked = false

    public internal(set) var feedState = FeedState()

    /// The large batches that the Mac does for this device, and what stands in the way when none can go.
    public internal(set) var batches = MacBatches()
    @ObservationIgnored var isBatchListLoaded = false

    @ObservationIgnored let library: LocalLibrary
    @ObservationIgnored let device: any DeviceStore
    @ObservationIgnored let send: SparkTransport.Send
    @ObservationIgnored let cable: CableLink?
    /// The cable went away in the middle of a round.
    @ObservationIgnored private var isCut = false
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored weak var session: MobileSession?
    @ObservationIgnored var contents = Contents()
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var client: MacClient?
    @ObservationIgnored private var round: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?

    init(library: LocalLibrary, device: any DeviceStore, cable: CableLink? = nil, send: @escaping SparkTransport.Send, pause: @escaping @Sendable (Duration) async throws -> Void) {
        (self.library, self.device, self.cable, self.send, self.pause) = (library, device, cable, send, pause)
        isPaired = !device.isEmpty
        load()
        loadBatches()
    }

    var folder: URL { library.root.appending(path: "Mac") }
    private var file: URL { folder.appending(path: "pairs.json") }
    private var arriving: URL { folder.appending(path: "Incoming") }

    /// An iPad and a Duo have room for files that a phone leaves on the Mac.
    public var takesLarge: Bool {
        get { contents.takesLarge }
        set {
            guard load(), newValue != contents.takesLarge else { return }
            // The list is gone through again, for the files that were left out.
            (contents.takesLarge, contents.stamp) = (newValue, nil)
            try? save()
        }
    }

    private var limit: Int64 { contents.takesLarge ? MacShare.largestThere : MacShare.largest }

    /// Never writes over a file that it could not read, such as on a locked phone.
    @discardableResult func load() -> Bool {
        guard !isLoaded else { return true }
        do {
            let read = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
            guard read.version == 1 else { return false }
            contents = read
        } catch CocoaError.fileReadNoSuchFile {} catch is DecodingError {
            // Nothing in it is the person's own. Everything is compared again by what lies here.
            contents = Contents()
        } catch { return false }
        if contents.syncsFeeds == true, UserDefaults.standard.bool(forKey: feedRevocationKey) {
            forgetFeeds()
            do { try save(); UserDefaults.standard.removeObject(forKey: feedRevocationKey) }
            catch { feedState.problem = "订阅同步保持关闭，解锁设备后重试保存。" }
        }
        isLoaded = true
        (name, last, lastByCable) = (contents.name, contents.last, contents.byCable == true)
        (lastByFar, hasFar, farMobile) = (contents.byFar == true, far != nil, contents.farMobile == true)
        (feedState.isOn, feedState.shared) = (contents.syncsFeeds == true, contents.feeds?.count ?? 0)
        return true
    }

    func save() throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(contents).write(to: file, options: LocalLibrary.options)
        } catch { throw LocalLibrary.Problem.disk }
    }

    // MARK: From another network

    var far: URL? { FarAddress.url(contents.far) }

    public func setFarMobile(_ on: Bool) {
        guard load(), on != farMobile else { return }
        (contents.farMobile, farMobile) = (on, on)
        try? save()
        if !on, isByFar, !isOnWiFi { round?.cancel() }
        if on, isLimited { Task { await run() } }
    }

    /// It belongs to one pairing, and goes with it.
    private func keepFar(_ text: String?) {
        let new = FarAddress.url(text)
        hasFar = new != nil
        if !hasFar { (isLimited, isByFar) = (false, false) }
        guard new?.absoluteString != contents.far else { return }
        contents.far = new?.absoluteString
        try? save()
    }

    // MARK: Pairing

    /// The Mac allowed this device. One Mac at a time.
    func adopt(_ new: SavedDevice) -> Bool {
        // Even before the first inventory, approval belongs only to the existing pairing.
        guard load() else { return false }
        if contents.syncsFeeds == true { setSyncsFeeds(false) }
        // Re-read neither the old device nor its grant after a failed revoke.
        if UserDefaults.standard.bool(forKey: feedRevocationKey) {
            do { try save() } catch { return false }
            UserDefaults.standard.removeObject(forKey: feedRevocationKey)
        }
        if let old = device.load(), old.token != new.token {
            let client = MacClient(route: old.route, token: old.token, far: far, send: send)
            Task { try? await client.leave() }
        }
        guard device.save(new) else { return false }
        keepFar(nil)
        round?.cancel()
        (client, isPaired, problem, isAway) = (nil, true, nil, false)
        return true
    }

    /// The articles stay. False when the Mac did not hear of it.
    @discardableResult public func disconnect() async -> Bool {
        let old = client ?? device.load().map { MacClient(route: $0.route, token: $0.token, far: far, send: send) }
        following?.cancel()
        following = nil
        round?.cancel()
        // The Mac may be there by the cable only, so the link stays until it was told.
        await old?.take(cable: cable?.address)
        forget(nil)
        defer { if !isPaired { cable?.stop() } }
        guard let old else { return true }
        do { try await old.leave() } catch let problem as ReadingProblem where problem.endsSession {} catch { return false }
        return true
    }

    private func forget(_ message: String?) {
        if load(), contents.syncsFeeds == true { setSyncsFeeds(false) }
        device.clear()
        if load() { keepFar(nil) }
        (client, isPaired, problem, isAway) = (nil, false, message, false)
    }

    func maySyncFeeds(with peer: MacClient) -> Bool {
        isPaired && client === peer && !Task.isCancelled && contents.syncsFeeds == true
    }

    // MARK: When

    /// While the app is open, the Mac is asked again every minute. That is one short question as long as nothing changed.
    public func resume() {
        guard isPaired else { return }
        listenForCable()
        guard following == nil else { return }
        following = Task { [weak self] in
            while !Task.isCancelled {
                // A port that did not open is tried again.
                if self?.isPaired == true { self?.listenForCable() }
                await self?.run()
                guard let pause = self?.pause, (try? await pause(.seconds(60))) != nil else { return }
            }
        }
    }

    /// Before the app sleeps. What is on its way goes on from there the next time.
    public func rest() {
        following?.cancel()
        following = nil
        round?.cancel()
        cable?.stop()
    }

    private func listenForCable() {
        cable?.start { [weak self] in Task { @MainActor in await self?.cableArrived() } }
    }

    private func cableArrived() async {
        guard following != nil else { return }
        await run()
        // What was going on when the Mac dialed in did not know of the cable yet.
        if !isByCable, following != nil { await run() }
    }

    public func run() async {
        isCut = false
        await once()
        guard isCut else { return }
        (isCut, avoidsCable) = (false, true)
        await once()
        avoidsCable = false
    }

    private func once() async {
        while let round {
            await round.value
            // One that was cut short when the app was left does not count.
            guard round.isCancelled else { return }
            await Task.yield()
        }
        guard isPaired else { return }
        let task = Task { await self.work() }
        round = task
        isWorking = true
        await task.value
        (round, isWorking, progress, isWaiting) = (nil, false, nil, false)
    }

    private func work() async {
        guard load() else { return }
        if client == nil {
            // A locked phone does not show it.
            guard let saved = device.load() else { return }
            client = MacClient(route: saved.route, token: saved.token, far: far, send: send)
        }
        guard let client else { return }
        await client.take(cable: avoidsCable ? nil : cable?.address)
        isByCable = false
        do {
            let status = try await client.status()
            isByCable = await client.isByCable
            guard status.state == .allowed else { throw ReadingProblem.refused(status: 403, reason: "access_denied") }
            guard client === self.client, !Task.isCancelled else { return }
            keepFar(status.far)
            await client.take(far: far)
            isByFar = await client.isByFar
            isLimited = isByFar && !isOnWiFi && !farMobile
            (isAway, problem) = (false, nil)
            defer { try? save() }
            if !isLimited {
                try await take(client)
                try await supersede()
                try await feeds(client)
                try await studies(client)
            }
            try await handOver(client)
        } catch is CancellationError {
        } catch let failure as ReadingProblem {
            guard client === self.client else { return }
            switch failure {
            case .expired:
                cable?.stop()
                forget("这台设备和 Mac 已经超过30天没有联系。请重新扫码配对，已经同步的资料都还在。")
            case _ where failure.endsSession:
                cable?.stop()
                forget("Mac 上已经移除了这台设备。需要同步时请重新扫码，已经同步的资料都还在。")
            // A cable that was pulled is no reason to say that the Mac is away. The network is tried at once.
            case .unreachable, .lost:
                if isByCable { (isByCable, isCut) = (false, true) } else { (isAway, isLimited) = (true, false) }
            case .certificate: problem = "连到的电脑不是配对时的那一台，没有同步。"
            case .refused(507, _): problem = "Mac 的磁盘空间不够，这次没有同步完。"
            case .refused(503, _): problem = "Mac 上的资料库现在打不开。请在 Mac 上打开 Spark 看一下。"
            default: problem = "Mac 的答复无法读取，请把两边的 Spark 都更新后再试。"
            }
        } catch { if !Task.isCancelled { problem = MobileSession.message(error) } }
    }

    // MARK: One round

    private func list(_ client: MacClient) async throws -> MacShare.Library {
        while true {
            do { return try await client.call(MacShare.Operation.library.rawValue, ["since": contents.stamp ?? "", "large": contents.takesLarge]) } catch ReadingProblem.refused(503, "preparing") {
                isWaiting = true
                try await pause(.seconds(3))
            }
        }
    }

    private func take(_ client: MacClient) async throws {
        let list = try await list(client)
        isWaiting = false
        try await merge(list, client)
        // What was sent comes back in the form of the Mac, which is then the same on both sides.
        if try await upload(client, supportsReading: list.supportsReading == true) {
            contents.stamp = nil
            try await merge(self.list(client), client)
        }
        (contents.last, last) = (Date(), Date())
        (contents.byCable, lastByCable) = (isByCable, isByCable)
        (contents.byFar, lastByFar) = (isByFar, isByFar)
        await tell()
        try? FileManager.default.removeItem(at: arriving)
    }

    private func merge(_ list: MacShare.Library, _ client: MacClient) async throws {
        if let dropped = list.dropped { RemovedPictures.keepMac(dropped, in: library.root) }
        if list.library != contents.library {
            let beganEmpty = try await !library.all().contains { $0.origin == PhoneCopy.origin }
            // Said yes to for another library, whose subscriptions would now be mixed with these.
            if !contents.library.isEmpty, contents.syncsFeeds == true {
                forgetFeeds()
                feedState.problem = "Mac 换了资料库，订阅同步已经关掉。需要时再打开。"
            }
            // The same articles have the same names there, and are compared by what they are.
            (contents.library, contents.pairs, contents.stamp) = (list.library, [:], nil)
            (contents.refused, contents.requests) = (nil, nil)
            (contents.handing, contents.merged) = (nil, nil)
            contents.beganEmpty = beganEmpty
            // Known before the first article arrives.
            try save()
        }
        (contents.name, name) = (list.name, list.name)
        if let items = list.items {
            let isWhole = try await take(items, gone: list.gone ?? [], client)
            // What failed is looked at again the next time.
            contents.stamp = isWhole ? list.stamp : nil
        }
    }

    /// False when something is still missing.
    private func take(_ items: [MacShare.Row], gone: [String], _ client: MacClient) async throws -> Bool {
        var isWhole = true, saved = Date(), changed = false, failed = 0
        func keep(_ always: Bool = false) throws {
            guard always || saved.timeIntervalSinceNow < -5 else { return }
            try save()
            saved = Date()
        }
        for id in gone { if try await bury(id) { changed = true } }

        // First what costs nothing, so that the number of the others is known.
        var wanted = [(row: MacShare.Row, revision: Int?)]()
        for (index, row) in items.enumerated() {
            guard LocalLibrary.isName(row.id) else { isWhole = false; failed += 1; continue }
            if index % 50 == 0 { try Task.checkCancellation(); await Task.yield() }
            // Keep the revision inspected here across the queue and the network wait.
            let entry = try await library.entry(row.id)
            if try await needs(row, entry: entry) { wanted.append((row, entry?.rev)) }
        }
        if !wanted.isEmpty { progress = (0, wanted.count) }
        for (index, pending) in wanted.enumerated() {
            do { if try await fetch(pending.row, over: pending.revision, client) { changed = true } else { isWhole = false } } catch ReadingProblem.refused(404, _) {
                // Changed or deleted on the Mac in the meantime.
                isWhole = false
            } catch let problem as ReadingProblem where Self.isOfOne(problem) {
                // One article that cannot be handed out must not keep the others away.
                (isWhole, failed) = (false, failed + 1)
            }
            progress = (index + 1, wanted.count)
            try keep()
            if (index + 1) % 100 == 0 { await session?.local?.refreshLists() }
        }
        try keep(true)

        let known = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let states = items.filter { row in contents.pairs[row.id].map { $0.state != row.state && $0.isBuried != true } == true }.map(\.id)
        for start in stride(from: 0, to: states.count, by: MacShare.batch) {
            let ids = Array(states[start..<min(start + MacShare.batch, states.count)])
            let answer: MacShare.States = try await client.call(MacShare.Operation.states.rawValue, ["ids": ids])
            for id in ids {
                guard let one = answer.items[id], let row = known[id] else { isWhole = false; continue }
                if try await apply(one, to: row) { changed = true }
            }
            session?.local?.store.flush()
            try keep()
        }
        if changed { await session?.local?.refreshLists() }
        if failed > 0 { problem = "有\(failed)篇没能同步过来，其他的都已完成。之后会自动再试。" }
        return isWhole
    }

    /// Whether the trouble lies in one article and not in the Mac, the network or the pairing.
    private static func isOfOne(_ problem: ReadingProblem) -> Bool {
        switch problem {
        case .unreadable, .refused(500, _): true
        default: false
        }
    }

    // MARK: Texts

    /// Whether the article has to be asked for. What can be settled without the Mac is settled here.
    private func needs(_ row: MacShare.Row, entry: LocalLibrary.Entry?) async throws -> Bool {
        guard let entry else {
            // Deleted here for good, or written by a newer Spark.
            if try await library.deleted(row.id) != nil { return false }
            return try await !library.isBroken(row.id)
        }
        guard entry.origin == PhoneCopy.origin else { return false }
        var pair = contents.pairs[row.id]
        if !entry.archived, pair?.isBuried == true {
            // Both sides brought it back, so there is nothing to send anew.
            pair?.isBuried = nil
            contents.pairs[row.id] = pair
        }
        if entry.archived {
            // Only what this went through itself comes back by itself.
            guard pair?.isBuried == true else { return false }
            try await library.setArchived(row.id, false)
            pair?.isBuried = nil
            // Archiving does not revise text. A concurrent rewrite must not become our baseline.
            contents.pairs[row.id] = pair
        }
        if let pair {
            let isUntouched = entry.rev == pair.rev
            if pair.text == row.text { return isUntouched && contents.takesLarge && pair.left?.contains { $0.size <= limit } == true }
            if !isUntouched {
                // The article may be the Mac's text already: Spark ended after writing it and before noting that.
                if let known = row.known, known.isCurrent, let own = try await digests(row.id), own == (known.content, known.files) {
                    // The digest omits the summary. Fetch metadata before accepting the new token.
                    return true
                } else {
                    contents.pairs[row.id]?.isHeld = true
                }
            }
            return isUntouched
        }
        guard let known = row.known else {
            // Never written again since it came. Whether it is the same is only seen with the article itself.
            return true
        }
        guard let own = try await digests(row.id) else { return false }
        // Even a current small delivery may belong to another device.
        // Matching body and files cannot attest to this phone's summary.
        if own == (known.content, known.files) { return true }
        // Never borrow the Mac's current token as an upload base. With no
        // token, a comparison digest also prevents MacUpload treating this
        // as a new article. A historical digest is not a current comparison.
        let beginning = row.state.isEmpty || contents.beganEmpty == true ? MacShare.State() : nil
        contents.pairs[row.id] = Pair(text: "", rev: 0, base: beginning, isHeld: true,
                                      content: known.isCurrent ? known.content + known.files : nil)
        return false
    }

    private func digests(_ id: String) async throws -> (content: String, files: String)? {
        do { return try await library.digests(id) } catch LocalLibrary.Problem.missing { return nil }
    }

    /// False when the article here changed meanwhile.
    private func fetch(_ row: MacShare.Row, over revision: Int?, _ client: MacClient) async throws -> Bool {
        let new: MacShare.Article = try await client.call(MacShare.Operation.article.rawValue, ["id": row.id, "large": contents.takesLarge])
        // The names become names of files here.
        guard new.id == row.id, Set(new.files.map(\.name)).count == new.files.count,
              new.files.allSatisfy({ $0.digest.wholeMatch(of: /[0-9a-f]{64}/) != nil && (1...Int(MacShare.largestThere)).contains($0.size) }) else { throw ReadingProblem.unreadable }
        let entry = try await library.entry(row.id), known = new.known
        guard entry?.rev == revision, entry?.archived != true else { return false }
        var pair = contents.pairs[row.id] ?? Pair(text: "", rev: 0)
        let isNew = contents.pairs[row.id] == nil
        if isNew, contents.beganEmpty == true || (row.known?.isCurrent == true && row.state.isEmpty) { pair.base = MacShare.State() }
        pair.left = new.left.isEmpty ? nil : new.left
        if let entry, let own = try await digests(row.id) {
            if own == (known.content, known.files) {
                if isNew || (entry.rev == pair.rev && pair.isHeld != true) || row.known?.isCurrent == true {
                    guard new.text == row.text, try await library.receiveSummary(new, over: entry) else { return false }
                }
                (pair.text, pair.rev, pair.isHeld) = (new.text, isNew || entry.rev == pair.rev || row.known?.isCurrent == true ? entry.rev : 0, nil)
                pair.content = own.content + own.files
                contents.pairs[row.id] = pair
                return true
            }
            // A historical delivery may belong to another device. It cannot
            // authorize replacing a phone revision, even if its digest matched.
            if isNew, entry.rev > 1 || row.known?.isCurrent == true {
                (pair.text, pair.rev, pair.isHeld) = ("", 0, true)
                pair.content = known.content + known.files
                contents.pairs[row.id] = pair
                return true
            }
        }
        // A matching snapshot in needs() must not authorize a later change over a local edit.
        if let entry, !isNew, entry.rev != pair.rev { return false }
        let here = Set((entry?.files ?? []).map(\.digest))
        var arrived = [String: URL]()
        for file in new.files where !here.contains(file.digest) && arrived[file.digest] == nil { arrived[file.digest] = try await download(file, of: row.id, client) }
        try Task.checkCancellation()
        guard let rev = try await library.receive(new, files: arrived, over: entry?.rev) else { return false }
        (pair.text, pair.rev, pair.isHeld) = (new.text, rev, nil)
        pair.content = known.content + known.files
        if entry == nil { pair.base = MacShare.State() }
        // The words of a mark may stand in this text.
        if pair.misses == true { (pair.state, pair.misses) = ("?", nil) }
        contents.pairs[row.id] = pair
        if entry == nil, contents.syncsFeeds == true { try await replace(with: new) }
        return true
    }

    /// Goes on where an earlier attempt stopped.
    private func download(_ file: MacShare.Article.File, of id: String, _ client: MacClient) async throws -> URL {
        let place = arriving.appending(path: file.digest), manager = FileManager.default
        do {
            try manager.createDirectory(at: arriving, withIntermediateDirectories: true)
            if !manager.fileExists(atPath: place.path) { try Data().write(to: place, options: LocalLibrary.options) }
        } catch { throw LocalLibrary.Problem.disk }
        for attempt in 0..<2 {
            guard let handle = try? FileHandle(forUpdating: place) else { throw LocalLibrary.Problem.disk }
            defer { try? handle.close() }
            var size = Int((try? handle.seekToEnd()) ?? 0)
            while size < file.size {
                let part = try await client.data(MacShare.Operation.file.rawValue, ["id": id, "digest": file.digest, "offset": size])
                guard !part.isEmpty, part.count <= file.size - size else { throw ReadingProblem.unreadable }
                do { try handle.write(contentsOf: part) } catch { throw LocalLibrary.Problem.disk }
                size += part.count
            }
            try? handle.synchronize()
            if size == file.size, await Self.digest(of: place) == file.digest { return place }
            // What lay there before may have been something else. Only one more attempt, from the beginning.
            do { try handle.truncate(atOffset: 0) } catch { throw LocalLibrary.Problem.disk }
            if attempt == 1 { break }
        }
        throw ReadingProblem.unreadable
    }

    private nonisolated static func digest(of file: URL) async -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while let part = try? handle.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Deleted on the Mac. It lies in the trash here with its notes, unless its text was changed here.
    private func bury(_ id: String) async throws -> Bool {
        guard let pair = contents.pairs[id], pair.isBuried != true,
              try await library.archivePairedArticle(id, revision: pair.rev) else { return false }
        contents.pairs[id]?.isBuried = true
        contents.pairs[id]?.isHeld = nil
        return true
    }

    // MARK: Marks, notes and choices

    /// Takes over what changed on the Mac since the last time. What was changed or taken away here stays so.
    private func apply(_ one: MacShare.States.One, to row: MacShare.Row) async throws -> Bool {
        guard var pair = contents.pairs[row.id], let store = session?.local?.store, let entry = try await library.entry(row.id) else { return false }
        let state = one.state, key = ShelfItem.Key(kind: .doc, id: row.id)
        // Nil when nobody knows what this article had when it came. Then nothing is taken away.
        var base = pair.base
        if base == nil, let first = state.first {
            var brought = MacShare.State()
            brought.marks = first.marks.map { key, note in .init(key: key, quote: "", nth: 0, count: 0, note: note) }
            (brought.tags, brought.reflection, brought.starred, brought.later) = (first.tags, first.reflection, first.starred, first.later)
            base = brought
        }
        var places = [String: Highlight]()
        let unplaced = state.marks.filter { pair.marks[$0.key] == nil }
        if !unplaced.isEmpty {
            let body: String
            do { body = try await library.text(entry) } catch LocalLibrary.Problem.missing { return false }
            places = await Self.places(unplaced, in: body, title: entry.title)
        }
        let old = base ?? MacShare.State(), before = Dictionary(old.marks.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var linked = pair.marks, misses = false, absent = pair.absent ?? []
        let isKept = store.change(key, tells: false) { record in
            if pair.text == row.text, pair.rev == entry.rev, pair.isHeld != true,
               let reading = state.reading, reading.isValid {
                if record.personalReading == reading {
                    record.pendingReading = nil
                } else if record.pendingReading == true, let local = record.personalReading {
                    // Pull precedes upload. Preserve the offline move even with a slow phone clock.
                    if local.updated <= reading.updated {
                        record.personalReading = .init(fraction: local.fraction, updated: reading.updated + 1)
                    }
                } else if reading.updated > (record.readingForMac?.updated ?? 0) {
                    record.personalReading = reading
                    record.part = reading.fraction
                    record.moved = Date(timeIntervalSince1970: Double(reading.updated) / 1000)
                    record.section = nil
                    record.places[ReadingSection.body.rawValue] = nil
                }
            }
            var used = Set(linked.values)
            for mark in state.marks {
                if let id = linked[mark.key] {
                    guard let index = record.highlights.firstIndex(where: { $0.id == id }) else { continue }
                    Self.note(&record.highlights[index], mark.note, before[mark.key]?.note ?? "")
                    continue
                }
                // The cable brought it, or the person marked the same words here.
                // A changed occurrence count cannot establish a local deletion.
                guard let place = places[mark.key] else {
                    misses = true
                    continue
                }
                let same = record.highlights.firstIndex { have in
                    guard !used.contains(have.id), have.quote == mark.quote else { return false }
                    return (place.paragraph, place.leaf, place.start) == (have.paragraph, have.leaf, have.start)
                }
                if let same {
                    linked[mark.key] = record.highlights[same].id
                    used.insert(record.highlights[same].id)
                    Self.note(&record.highlights[same], mark.note, before[mark.key]?.note ?? "")
                } else if pair.base == nil, before[mark.key] != nil {
                    // Only the initial cable snapshot implies prior delivery.
                    // An unmatched mark in a saved remote state still needs a retry.
                    // It was here once, so it was taken away here.
                    linked[mark.key] = UUID()
                    absent.append(mark.key)
                } else {
                    linked[mark.key] = place.id
                    used.insert(place.id)
                    record.highlights.append(place)
                }
            }
            let now = Set(state.marks.map(\.key))
            for (key, id) in linked where !now.contains(key) {
                if let index = record.highlights.firstIndex(where: { $0.id == id }), record.highlights[index].note == before[key]?.note ?? "" { record.highlights.remove(at: index) }
                linked[key] = nil
            }
            if pair.base == nil {
                absent += state.tags.filter { old.tags.contains($0) && !record.tags.contains($0) }.map { "tag:" + $0 }
                if record.reflection.isEmpty, !state.reflection.isEmpty, state.reflection == old.reflection { absent.append("reflection") }
            }
            let tags = ArticleTags.joined(record.tags, state.tags, base: Set(old.tags))
            if Set(tags) != Set(record.tags) { record.setTags(tags) }
            record.reflection = Self.words(record.reflection, state.reflection, old.reflection)
            if state.starred != old.starred || base == nil && state.starred { record.starred = state.starred ? LocalFlag(value: true, was: false) : nil }
            if state.later != old.later || base == nil && state.later { record.later = state.later ? LocalFlag(value: true, was: false) : nil }
        }
        // The phone may have been locked meanwhile.
        guard isKept else { throw LocalLibrary.Problem.closed }
        var kept = state
        if kept.reading?.isValid != true { kept.reading = nil }
        kept.first = nil
        (pair.state, pair.base, pair.marks, pair.misses) = (one.token, kept, linked, misses ? true : nil)
        pair.absent = absent.isEmpty ? nil : absent
        contents.pairs[row.id] = pair
        return true
    }

    private nonisolated static func places(_ marks: [MacShare.State.Mark], in body: String, title: String) async -> [String: Highlight] {
        let text = MarkedText(body, title: title), now = Date()
        return marks.reduce(into: [:]) { $0[$1.key] = text.highlight($1, at: now) }
    }

    private static func note(_ mark: inout Highlight, _ note: String, _ base: String) {
        let new = words(mark.note, note, base)
        guard new != mark.note else { return }
        (mark.note, mark.updated) = (new, Date())
    }

    /// Where both wrote, both are kept.
    static func words(_ mine: String, _ theirs: String, _ base: String) -> String {
        if mine == theirs || theirs == base || mine.contains(theirs) && !theirs.isEmpty { return mine }
        if mine == base || theirs.contains(mine) { return theirs }
        return theirs.isEmpty ? mine : theirs + "\n\n" + mine
    }

    /// What the person may want to know of, by title.
    private func tell() async {
        var both = [Kept](), large = [Kept]()
        for (id, pair) in contents.pairs where pair.isHeld == true || pair.left != nil {
            guard let entry = try? await library.entry(id), !entry.archived else { continue }
            if pair.isHeld == true { both.append(.init(id: id, title: entry.title, files: [])) }
            if let files = pair.left { large.append(.init(id: id, title: entry.title, files: files.map(\.name))) }
        }
        (held, left) = (both.sorted { $0.title < $1.title }, large.sorted { $0.title < $1.title })
    }
}

extension LocalLibrary {
    // A phone edit cannot interleave between the revision check and archiving.
    func archivePairedArticle(_ id: String, revision: Int) throws -> Bool {
        guard let item = try entry(id), item.origin == PhoneCopy.origin,
              !item.archived, item.rev == revision else { return false }
        try setArchived(id, true)
        return true
    }
}
