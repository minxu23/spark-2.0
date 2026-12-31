import Foundation
import Observation
import SparkCore

/// The person's own articles that were opened here, kept for a time without a network. Off until the person asks for it.
/// What others share never comes here, and everything leaves with the access.
@MainActor @Observable public final class OfflineShelf {
    public struct Entry: Codable, Sendable, Equatable {
        public let kind: ResourceKind
        public let id, title: String
        /// When the service last confirmed this text.
        public let saved: Date
        let bytes, rev: Int
        /// Older caches have no category. Never suppress an unknown article by title alone.
        var mediaOverview: Bool?

        public var key: ShelfItem.Key { .init(kind: kind, id: id) }
    }

    /// What a start without a network needs to know.
    struct Start: Sendable {
        let service: ServiceMode
        let info: Capabilities
        let expires: Int
    }

    private struct Index: Codable {
        var version = 1
        let identity: ReadingStore.Identity
        var service: ServiceMode
        var info: Capabilities
        var expires: Int
        /// The digest of the credential, so that only the device that wrote this opens it.
        var device: String
        /// The service itself. The names above are only what it says about itself. Nil in the files of earlier versions.
        var place: String?
        var entries = [Entry]()
    }

    static let limits = (count: 200, bytes: 60 * 1024 * 1024)

    public private(set) var entries = [Entry]()
    public private(set) var isOn = false
    public private(set) var problem: String?
    public var bytes: Int { entries.reduce(0) { $0 + $1.bytes } }

    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private var index: Index

    init(folder: URL?, identity: ReadingStore.Identity, service: ServiceMode, info: Capabilities, expires: Int, token: String, place: String = "", isKnown: Bool = true) {
        self.folder = folder?.appending(path: "Offline").appending(path: identity.file.replacingOccurrences(of: ".json", with: ""))
        index = Index(identity: identity, service: service, info: info, expires: expires, device: Self.digest(token), place: place)
        if let old = self.folder.flatMap(Self.index(in:)), old.identity == identity, old.place.map({ $0 == place }) ?? isKnown {
            (index.entries, entries, isOn) = (old.entries, old.entries, true)
            saveIndex()
        }
    }

    public var isPossible: Bool { folder != nil }

    public func turn(_ on: Bool) {
        guard let folder, on != isOn else { return }
        guard on else { return erase() }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues(), place = folder
            values.isExcludedFromBackup = true
            try place.setResourceValues(values)
            isOn = true
            saveIndex()
        } catch { problem = "这台设备存不下离线资料，请检查剩余空间。" }
    }

    /// Checked again here, because a mistake would leave another person's text on this phone.
    func keep(_ document: ReaderDocument, item: ShelfItem? = nil) {
        // The finished text of a task stays on the service.
        guard isOn, document.kind == .doc, let folder, OfflineCachePolicy.permitsPersistentCache(owner: document.owner, member: index.identity.member, role: index.info.parsedRole ?? .guest),
              let data = try? JSONEncoder().encode(document), data.count <= Self.limits.bytes / 4 else { return }
        let key = ShelfItem.Key(kind: document.kind, id: document.id)
        // Written before the index names it. The folder is not made anew, because it may have been erased on purpose.
        guard write(data, to: folder.appending(path: Self.name(key))) else { return }
        let previous = index.entries.first { $0.key == key }
        let overview = if let item, item.key == key, item.category != nil {
            Optional(Gatherings.remoteSummary(item))
        } else {
            previous?.title == document.title ? previous?.mediaOverview : nil
        }
        index.entries.removeAll { $0.key == key }
        index.entries.insert(Entry(kind: key.kind, id: key.id, title: document.title, saved: Date(),
                                   bytes: data.count, rev: document.rev, mediaOverview: overview), at: 0)
        var size = 0
        let kept = index.entries.enumerated().filter { number, entry in
            size += entry.bytes
            return number < Self.limits.count && size <= Self.limits.bytes
        }.map(\.element)
        for entry in index.entries where !kept.contains(entry) { try? FileManager.default.removeItem(at: folder.appending(path: Self.name(entry.key))) }
        index.entries = kept
        saveIndex()
    }

    func document(_ key: ShelfItem.Key) -> (document: ReaderDocument, saved: Date)? {
        guard isOn, let folder, let entry = entries.first(where: { $0.key == key }), let data = try? Data(contentsOf: folder.appending(path: Self.name(key))),
              let document = try? JSONDecoder().decode(ReaderDocument.self, from: data), document.id == key.id, document.kind == key.kind else { return nil }
        return (document, entry.saved)
    }

    func remove(_ key: ShelfItem.Key) {
        guard let folder, entries.contains(where: { $0.key == key }) else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: Self.name(key)))
        index.entries.removeAll { $0.key == key }
        saveIndex()
    }

    public func erase() {
        guard let folder else { return }
        do {
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
            (index.entries, entries, isOn, problem) = ([], [], false, nil)
        } catch { problem = "离线资料没有删掉，请重试。" }
    }

    /// The service confirmed this device again.
    func confirm(expires: Int) {
        index.expires = expires
        if isOn { saveIndex() }
    }

    private func saveIndex() {
        entries = index.entries
        guard let folder, let data = try? JSONEncoder().encode(index) else { return }
        if write(data, to: folder.appending(path: "index.json")) { problem = nil }
    }

    private func write(_ data: Data, to file: URL) -> Bool {
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        do { try data.write(to: file, options: options) } catch {
            problem = "有些文章没有存成离线资料，请检查剩余空间。"
            return false
        }
        return true
    }

    // MARK: Without a connection

    /// The space that this very device read last. Nil once its thirty days are over.
    static func start(in folder: URL?, token: String, now: Date = Date()) -> Start? {
        folders(in: folder).lazy.compactMap(index(in:)).first { $0.device == digest(token) && Double($0.expires) > now.timeIntervalSince1970 }
            .map { Start(service: $0.service, info: $0.info, expires: $0.expires) }
    }

    static func erase(in folder: URL?, except current: ReadingStore.Identity? = nil) {
        for place in folders(in: folder) where current == nil || place.lastPathComponent + ".json" != current?.file { try? FileManager.default.removeItem(at: place) }
    }

    private static func folders(in folder: URL?) -> [URL] {
        folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0.appending(path: "Offline"), includingPropertiesForKeys: nil) } ?? []
    }

    private static func index(in folder: URL) -> Index? {
        (try? Data(contentsOf: folder.appending(path: "index.json"))).flatMap { try? JSONDecoder().decode(Index.self, from: $0) }.flatMap { $0.version == 1 ? $0 : nil }
    }

    private static func name(_ key: ShelfItem.Key) -> String { digest(key.name) + ".json" }
    private static func digest(_ text: String) -> String { SparkTransport.fingerprint(Data(text.utf8)) }
}
