import Foundation
import Observation
import SparkCore

/// A large batch that a Team or Cloud service does. It takes one YouTube video per request, so what was
/// handed over is written down here video by video. Articles and sound alone cannot be given to it.
public struct ServiceOutbox: Codable, Sendable, Equatable {
    /// The account, the library and the service itself. Nothing is ever sent to another one.
    public struct Owner: Codable, Sendable, Equatable {
        public let account, place: String
        public init(account: String, place: String) { (self.account, self.place) = (account, place) }
    }

    /// What the person was shown before confirming.
    public struct Terms: Codable, Sendable, Equatable {
        public let paid: Bool
        /// The model the person chose and pays for. Nil where the service uses its own.
        public let model: String?
        /// False where members choose their own model and none is chosen: only the transcript would be made.
        public let summarizes: Bool
        public init(paid: Bool, model: String?, summarizes: Bool = true) { (self.paid, self.model, self.summarizes) = (paid, model, summarizes) }
        public init?(_ offer: WritingClient.EpisodeOffer, ownModels: Bool) {
            guard offer.isAcceptable else { return nil }
            self.init(paid: offer.paidModel, model: offer.ownModel, summarizes: offer.paidModel || !ownModels)
        }
    }

    public enum State: String, Codable, Sendable {
        case queued
        /// Sent and not answered. It may be stored, so only this very request is repeated.
        case asked
        case sent, held, failed
    }

    public struct Item: Codable, Sendable, Equatable, Identifiable {
        /// The name of the request. The service starts one request once.
        public let id: String
        public let video, title: String
        public let action: BatchTask.Action
        public let owner: Owner
        public var terms: Terms?
        public var state: State
        public var task: String?
        public var note: String?
    }

    public private(set) var items = [Item]()
    public private(set) var seen = [String: Terms]()

    public init() {}

    static func key(_ owner: Owner) -> String { owner.account + "\n" + owner.place }

    public func items(of owner: Owner) -> [Item] { items.filter { $0.owner == owner } }

    public func due(_ owner: Owner) -> [Item] { items(of: owner).filter { $0.state == .queued || $0.state == .asked } }

    public mutating func see(_ terms: Terms, of owner: Owner) { seen[Self.key(owner)] = terms }

    public func terms(of owner: Owner) -> Terms? { seen[Self.key(owner)] }

    /// Returns how many were added. One that is already waiting or handed over is not asked for twice.
    @discardableResult
    public mutating func add(_ chosen: [BatchTask.Item], _ action: BatchTask.Action, to owner: Owner, agreed terms: Terms?) -> Int {
        // One that was only to be collected, and has not left yet, can still be asked to be summed up.
        var known = Set(items(of: owner).filter { $0.state != .failed && !(action == .process && $0.action == .collect && $0.state == .queued) }.map(\.video))
        var added = 0
        for one in chosen {
            guard let video = one.video, known.insert(video).inserted else { continue }
            items.removeAll { $0.owner == owner && $0.video == video }
            items.append(Item(id: "phone-" + UUID().uuidString.lowercased(), video: video, title: one.title, action: action,
                              owner: owner, terms: terms, state: .queued))
            added += 1
        }
        // The service keeps the tasks themselves. Only the newest receipts stay here.
        var spare = items.filter { $0.state == .sent }.count - 1000
        if spare > 0 { items.removeAll { guard $0.state == .sent, spare > 0 else { return false }; spare -= 1; return true } }
        return added
    }

    public mutating func update(_ id: String, _ change: (inout Item) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }) { change(&items[index]) }
    }

    /// Before sending: one agreed to on other terms, or on none, waits for the person.
    public mutating func hold(_ owner: Owner, unless current: Terms) {
        for index in items.indices where items[index].owner == owner && items[index].state == .queued && items[index].terms != current {
            items[index].state = .held
            items[index].note = items[index].terms == nil ? "排队时还没看到处理条件，请确认一次。" : "处理条件变了，请重新确认。"
        }
    }

    /// Only those that are known not to be stored are held, so they keep their names.
    public mutating func confirm(_ owner: Owner, agreed terms: Terms) {
        for index in items.indices where items[index].owner == owner && items[index].state == .held && (terms.summarizes || items[index].action == .collect) {
            (items[index].terms, items[index].state, items[index].note) = (terms, .queued, nil)
        }
    }

    public mutating func remove(item id: String) { items.removeAll { $0.id == id } }

    public mutating func remove(_ owner: Owner, _ states: Set<State>) {
        items.removeAll { $0.owner == owner && states.contains($0.state) }
    }
}

extension MobileSession {
    public func runServiceBatches() async {
        if let connection { await serviceBatches.run(connection) }
    }
}

/// Keeps the queue on this device and hands it over while that service is connected.
@MainActor @Observable
public final class ServiceBatches {
    public private(set) var outbox = ServiceOutbox()
    /// Why nothing more was handed over in the last round.
    public private(set) var problem: String?
    public private(set) var isSending = false

    @ObservationIgnored private let file: URL?
    /// An unreadable file is left as it is.
    @ObservationIgnored private var isReadable = true

    public init(folder: URL?) {
        file = folder?.appending(path: "service-batches.json")
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        do { outbox = try JSONDecoder().decode(ServiceOutbox.self, from: Data(contentsOf: file)) }
        catch { (isReadable, problem) = (false, "读不出之前排队的批量任务，文件原样保留。") }
    }

    public struct Unsaved: Error {}

    private func change(_ body: (inout ServiceOutbox) -> Void) throws {
        var next = outbox
        body(&next)
        if let file {
            guard isReadable else { throw Unsaved() }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
        }
        outbox = next
    }

    public static func owner(of connection: Connection) -> ServiceOutbox.Owner {
        .init(account: connection.identity.file, place: connection.route.place)
    }

    /// What would happen, or what was last seen to happen while the service cannot be reached.
    public func conditions(_ connection: Connection, video: String) async -> (terms: ServiceOutbox.Terms?, remaining: Int?, isCurrent: Bool, problem: String?) {
        let owner = Self.owner(of: connection)
        do {
            let offer = try await connection.offer(video, allowAudio: false)
            guard let terms = ServiceOutbox.Terms(offer, ownModels: connection.info.articleEdition == true) else { return (nil, nil, true, "这台服务的处理条件，手机上不能确认。") }
            try? change { $0.see(terms, of: owner) }
            return (terms, offer.remaining, true, nil)
        } catch {
            await connection.session?.check(error, from: connection)
            return (outbox.terms(of: owner), nil, false, nil)
        }
    }

    public func add(_ items: [BatchTask.Item], _ action: BatchTask.Action, over connection: Connection, agreed: ServiceOutbox.Terms?) throws -> Int {
        var added = 0
        try change { added = $0.add(items, action, to: Self.owner(of: connection), agreed: agreed) }
        return added
    }

    public func confirm(_ connection: Connection, agreed: ServiceOutbox.Terms) throws {
        try change { $0.confirm(Self.owner(of: connection), agreed: agreed) }
    }

    public func remove(_ connection: Connection, _ states: Set<ServiceOutbox.State>) throws {
        // A round under way goes on from what it wrote, so nothing is taken from under it.
        guard !isSending else { return }
        try change { $0.remove(Self.owner(of: connection), states) }
    }

    /// One alone, such as one that the service keeps refusing.
    public func remove(item id: String) throws {
        guard !isSending else { return }
        try change { $0.remove(item: id) }
    }

    public func run(_ connection: Connection) async {
        let owner = Self.owner(of: connection)
        guard !isSending, connection.canSubmitEpisodes, let first = outbox.due(owner).first else { return }
        isSending = true
        defer { isSending = false }
        problem = nil
        // Asked again every round, so that a changed model is never paid for unseen.
        let now = await conditions(connection, video: first.video)
        guard now.isCurrent, let current = now.terms else { problem = now.problem; return }
        do {
            // One pass over each item. Those added while a round is under way are taken along.
            var tried = Set<String>(), broken = 0
            while true {
                try change { $0.hold(owner, unless: current) }
                // Those that were refused last time go after the others.
                let due = outbox.due(owner).filter { !tried.contains($0.id) }
                guard let item = due.first(where: { $0.note == nil }) ?? due.first, !connection.ended else { return }
                tried.insert(item.id)
                let isFirst = item.state == .queued
                // Written down first. If the app ends now, the next round repeats this very request.
                try change { $0.update(item.id) { $0.state = .asked } }
                do {
                    let task = try await connection.writer.submit(request: item.id, video: item.video, allowAudio: false,
                                                                  model: item.action == .process ? item.terms?.model : nil)
                    broken = 0
                    try change { $0.update(item.id) { ($0.state, $0.task, $0.note) = (.sent, task, nil) } }
                } catch let error as Unsaved {
                    throw error
                } catch {
                    var stops = try note(error, about: item, isFirst: isFirst)
                    // Several broken answers in a row are the service, not the videos.
                    if case .refused(let status, _) = error as? ReadingProblem, status >= 500 {
                        broken += 1
                        stops = stops || broken >= 3
                    }
                    await connection.session?.check(error, from: connection)
                    if stops { return }
                }
            }
        } catch {
            problem = "没有存下排队的任务，请检查储存空间。"
        }
    }

    /// Returns whether the round ends here.
    private func note(_ error: Error, about item: ServiceOutbox.Item, isFirst: Bool) throws -> Bool {
        guard Inbox.wasNotStored(error, first: isFirst) else {
            // A definite answer about this request: it stays, under the same name, and the others go on.
            if case .refused(let status, _) = error as? ReadingProblem, [400, 500, 502].contains(status) {
                try change { $0.update(item.id) { $0.note = "服务返回错误（\(status)），可能已经收下。下次再核对。" } }
                return false
            }
            problem = "没有收到答复，可能已经提交。下次用同一个请求核对，不会重复。"
            return true
        }
        let refusal = Inbox.refusal(error)
        switch error as? ReadingProblem {
        case .refused(409, "terms_changed"), .refused(409, "episode_terms_changed"):
            try change { $0.update(item.id) { ($0.state, $0.note) = (.held, refusal) } }
        // Refusals that are about this one video. Those about the account or the service end the round.
        case .refused(let status, _) where ![403, 404, 413, 429, 503].contains(status):
            try change { $0.update(item.id) { ($0.state, $0.note) = (.failed, refusal) } }
            return false
        default:
            // Out of reach, out of quota or switched off: the rest waits for another round.
            try change { $0.update(item.id) { $0.state = .queued } }
        }
        problem = refusal
        return true
    }
}
