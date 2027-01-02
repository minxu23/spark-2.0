import Foundation
import SparkCore

/// Fetching and summarising a large batch is not done on a phone or tablet: it is handed to the person's Mac, Team or Cloud.
/// Reading a list is not a batch. Up to the limit the device does the work itself.
public enum BatchLimit {
    public enum Device: Sendable { case phone, pad }

    /// A Duo counts as a phone.
    public static func own(_ device: Device) -> Int { device == .pad ? 30 : 10 }
    public static func isLarge(_ count: Int, on device: Device) -> Bool { count > own(device) }
}

/// What a device asks of the Mac that does a batch for it.
public enum BatchTask {
    /// So many go into one request. A longer selection becomes several requests.
    public static let most = 500

    public enum Action: String, Codable, Sendable {
        /// Fetch the pages, and the words of videos, and keep them.
        case collect
        /// The same, and write the summaries.
        case process
    }

    /// Where the texts go. Shown before a batch is handed over, and it has to be the same when the batch is done.
    public struct Conditions: Codable, Sendable, Equatable {
        /// The library of the Mac that answered.
        public var library: String
        /// Names of the models, as "provider · model". Empty when the Mac has none, and then nothing can be summarised.
        public var episodeModel, articleModel: String
        public init(library: String, episodeModel: String, articleModel: String) {
            (self.library, self.episodeModel, self.articleModel) = (library, episodeModel, articleModel)
        }
        public var canSummarize: Bool { !episodeModel.isEmpty && !articleModel.isEmpty }
    }

    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id, link, title, kind, source: String
        public var published: Int?
        public var video: String?
        /// For an episode that is sound only: a mark of its file and the list it stands in. Its page may be that of the whole show.
        /// The address of the file does not travel. It may carry a key, and the Mac reads the list itself.
        public var audio, feed: String?
        public init(link: String, title: String, kind: String, source: String, published: Int? = nil, video: String? = nil, audio: String? = nil, feed: String? = nil) {
            (id, self.link, self.title, self.kind, self.source) = (Self.id(link: link, video: video, audio: audio), link, title, kind, source)
            (self.published, self.video, self.audio, self.feed) = (published, video, audio, feed)
        }
        public static func id(link: String, video: String?, audio: String? = nil) -> String {
            video.map { "v:" + $0 } ?? String(SparkTransport.fingerprint(Data((audio ?? link).utf8)).prefix(32))
        }
        public static func mark(ofSound address: String) -> String { SparkTransport.fingerprint(Data(address.utf8)) }

        /// Only an address of the web, and none that is a key.
        public var isValid: Bool {
            guard [link, feed].compactMap({ $0 }).allSatisfy(Self.isOpenAddress), (audio == nil) == (feed == nil),
                  audio.map({ $0.wholeMatch(of: /[0-9a-f]{64}/) != nil }) ?? true,
                  ["播客", "信息", "会议", "剪藏", "论文"].contains(kind) else { return false }
            return video.map { $0.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil } ?? true
        }

        private static func isOpenAddress(_ address: String) -> Bool {
            guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return false }
            return !PrivateAddress.looks(address)
        }
    }

    public struct Submit: Codable, Sendable, Equatable {
        /// Made once when the person confirms. The Mac carries out the same request only once.
        public var request: String
        public var action: Action
        /// What the person saw. With another library or another model nothing is done.
        public var conditions: Conditions
        public var items: [Item]
        public init(request: String, action: Action, conditions: Conditions, items: [Item]) {
            (self.request, self.action, self.conditions, self.items) = (request, action, conditions, items)
        }
        public var isValid: Bool {
            UUID(uuidString: request) != nil && !items.isEmpty && items.count <= BatchTask.most && items.allSatisfy(\.isValid)
                && Set(items.map(\.id)).count == items.count && (action == .collect || conditions.canSummarize)
        }
    }

    public struct Ask: Codable, Sendable {
        public var requests: [String]
        public init(requests: [String]) { self.requests = requests }
    }

    public struct Progress: Codable, Sendable, Equatable {
        public var request: String
        public var waiting, done, failed: Int
        /// The first thing that stands in the way, in words for the person.
        public var note: String?
        /// The model is no longer the one that was confirmed, so the rest waits for a new confirmation on the device.
        public var isHeld: Bool
        public init(request: String, waiting: Int, done: Int, failed: Int, note: String? = nil, isHeld: Bool = false) {
            (self.request, self.waiting, self.done, self.failed, self.note, self.isHeld) = (request, waiting, done, failed, note, isHeld)
        }
        public var isOver: Bool { waiting == 0 && !isHeld }
    }

    public struct Status: Codable, Sendable {
        public var tasks: [Progress]
        public init(tasks: [Progress]) { self.tasks = tasks }
    }
}

/// The batches that a device has confirmed and not yet seen finished. Kept on the device until the other side has them.
public struct BatchOutbox: Codable, Sendable, Equatable {
    /// Team and Cloud come with the second part. The field is here so that what is kept now stays readable then.
    public enum Destination: String, Codable, Sendable { case mac, team, cloud }

    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public enum State: String, Codable, Sendable {
            /// Not there yet: it goes by itself when the other side is reached.
            case queued
            /// The other side has it.
            case sent
            /// Something is not what the person saw. It goes only after a new confirmation.
            case held
            case done
        }
        public var submit: BatchTask.Submit
        public var destination: Destination
        /// The pairing that was shown when the person confirmed: the certificate and the library.
        public var peer: String
        public var state: State
        public var note: String?
        public var done, failed: Int
        public var created: Date
        public var id: String { submit.request }
    }

    public var entries = [Entry]()
    public init() {}

    public mutating func add(_ submit: BatchTask.Submit, to destination: Destination, peer: String, at date: Date) {
        guard !entries.contains(where: { $0.id == submit.request }) else { return }
        entries.append(.init(submit: submit, destination: destination, peer: peer, state: .queued, done: 0, failed: 0, created: date))
        // Finished ones are only shown for a while.
        while entries.count > 50, let old = entries.firstIndex(where: { $0.state == .done }) { entries.remove(at: old) }
    }

    /// What may go now. A batch for another Mac or library, or for a model that is no longer there, is held instead.
    public mutating func due(destination: Destination, peer: String, conditions: BatchTask.Conditions) -> [BatchTask.Submit] {
        var due = [BatchTask.Submit]()
        for index in entries.indices where entries[index].destination == destination && entries[index].state == .queued {
            if entries[index].peer != peer {
                hold(index, "配对的电脑或资料库换了，请核对后重新交。")
            } else if entries[index].submit.conditions != conditions {
                hold(index, "处理用的模型或资料库变了，请核对后重新交。")
            } else {
                due.append(entries[index].submit)
            }
        }
        return due
    }

    private mutating func hold(_ index: Int, _ note: String) { (entries[index].state, entries[index].note) = (.held, note) }

    public mutating func sent(_ request: String) { change(request) { ($0.state, $0.note) = (.sent, nil) } }
    public mutating func refused(_ request: String, _ note: String) { change(request) { ($0.state, $0.note) = (.held, note) } }

    /// Those that the other side is asked about.
    public func open(destination: Destination, peer: String) -> [String] {
        entries.filter { $0.destination == destination && $0.peer == peer && $0.state == .sent }.map(\.id)
    }

    /// `asked` are the ones the other side was asked about. One that it no longer knows is held, and does not seem to go on for ever.
    public mutating func take(_ progress: [BatchTask.Progress], asked: [String] = []) {
        for id in asked where !progress.contains(where: { $0.request == id }) {
            refused(id, "Mac 上没有这批任务的记录，请核对后重新交。")
        }
        for one in progress {
            change(one.request) {
                ($0.done, $0.failed, $0.note) = (one.done, one.failed, one.note)
                $0.state = one.isHeld ? .held : one.isOver ? .done : .sent
            }
        }
    }

    /// The person saw where it goes and which model does it, and agreed again.
    public mutating func confirm(_ request: String, peer: String, conditions: BatchTask.Conditions, as newRequest: String) {
        change(request) {
            $0.submit.conditions = conditions
            // The other side already has the old one, and refuses the same number with other content.
            $0.submit.request = newRequest
            ($0.peer, $0.state, $0.note) = (peer, .queued, nil)
        }
    }

    public mutating func remove(_ request: String) { entries.removeAll { $0.id == request } }

    private mutating func change(_ request: String, _ change: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == request }) else { return }
        change(&entries[index])
    }
}
