import Foundation
import Observation
import SparkCore

/// Changes to one of the person's own articles that the service does not have yet.
public struct Draft: Codable, Sendable, Equatable, Identifiable {
    struct Text: Codable, Sendable, Equatable {
        var title, body: String

        var digest: String { SparkTransport.fingerprint(Data((title + "\u{0}" + body).utf8)) }
    }

    struct Attempt: Codable, Sendable, Equatable {
        let request: String
        let base: Int
        let text: Text
    }

    public let id: String
    /// The revision that was changed.
    var base: Int
    var text: Text
    /// Sent without an answer.
    var sent: Attempt?
    var updated: Date
    /// A report may hold words of others, so it is never copied, and its draft stays closed while the report is.
    var isReport: Bool?
    /// The digest of the text that was changed. After a restore of the service another text may have the same revision.
    var origin: String?
    /// The article that a copy without an answer may have become.
    var copy: Copy?

    struct Copy: Codable, Sendable, Equatable {
        let id: String
        let text: String
    }

    public var title: String { text.title }
}

/// Unsaved changes in one protected file for each article. Only the person's own material comes here.
@MainActor @Observable public final class DraftStore {
    private struct Contents: Codable {
        var version = 1
        let identity: ReadingStore.Identity
        let draft: Draft
        /// The service itself, because the names are only what it says about itself. Nil in the files of earlier versions.
        var place: String?
    }

    public private(set) var drafts = [Draft]()
    public private(set) var problem: String?
    @ObservationIgnored let identity: ReadingStore.Identity
    @ObservationIgnored private let folder: URL?

    @ObservationIgnored private let place: String
    @ObservationIgnored private let isKnown: Bool

    init(folder: URL?, identity: ReadingStore.Identity, place: String = "", isKnown: Bool = true) {
        (self.folder, self.identity, self.place, self.isKnown) = (folder?.appending(path: "Drafts"), identity, place, isKnown)
        load()
    }

    /// Those that are only in memory, because the phone was locked or full.
    @ObservationIgnored private var unwritten = Set<String>()

    /// Where each draft was found. The first pairing names its files another way than later starts do.
    @ObservationIgnored private var found = [String: Set<URL>]()

    private func removeFiles(_ id: String, except kept: URL? = nil) {
        for file in found.removeValue(forKey: id) ?? [] where file.lastPathComponent != kept?.lastPathComponent { try? FileManager.default.removeItem(at: file) }
    }

    /// Also tries again what could not be read or written while the phone was locked or full.
    public func load() {
        for draft in drafts where unwritten.contains(draft.id) { write(draft) }
        let read = Self.files(in: folder).compactMap { file -> Draft? in
            guard let contents = Self.contents(of: file), contents.identity == identity, contents.place.map({ $0 == place }) ?? isKnown else { return nil }
            found[contents.draft.id, default: []].insert(file)
            return contents.draft
        }
        var known = Set(drafts.map(\.id))
        let all = (drafts + read.sorted { $0.updated > $1.updated }.filter { known.insert($0.id).inserted }).sorted { $0.updated > $1.updated }
        if all != drafts { drafts = all }
    }

    func draft(_ id: String) -> Draft? { drafts.first { $0.id == id } }

    /// False when it is only in memory.
    @discardableResult func keep(_ draft: Draft) -> Bool {
        drafts.removeAll { $0.id == draft.id }
        drafts.insert(draft, at: 0)
        return write(draft)
    }

    @discardableResult private func write(_ draft: Draft) -> Bool {
        guard let folder else { return true }
        unwritten.insert(draft.id)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var options: Data.WritingOptions = .atomic
            #if os(iOS)
            options.insert(.completeFileProtection)
            #endif
            let file = folder.appending(path: name(draft.id))
            try JSONEncoder().encode(Contents(identity: identity, draft: draft, place: place)).write(to: file, options: options)
            removeFiles(draft.id, except: file)
            unwritten.remove(draft.id)
            if unwritten.isEmpty { problem = nil }
            return true
        } catch {
            problem = "修改没有存进这台设备。请检查剩余空间，先不要关闭 Spark。"
            return false
        }
    }

    public func remove(_ id: String) {
        drafts.removeAll { $0.id == id }
        unwritten.remove(id)
        if unwritten.isEmpty { problem = nil }
        removeFiles(id)
        if let folder { try? FileManager.default.removeItem(at: folder.appending(path: name(id))) }
    }

    /// The access was taken away, and with it the article.
    func erase() { drafts.map(\.id).forEach(remove) }

    static func count(in folder: URL?) -> Int { files(in: folder?.appending(path: "Drafts")).count }

    static func erase(in folder: URL?, except current: ReadingStore.Identity? = nil) {
        for file in files(in: folder?.appending(path: "Drafts")) {
            // One that cannot be read may belong to the current person, whose phone is locked.
            if let current { guard let contents = contents(of: file), contents.identity != current else { continue } }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func name(_ id: String) -> String {
        SparkTransport.fingerprint(Data(([identity.service, identity.workspace, identity.member, id] + (isKnown ? [] : [place])).joined(separator: "\n").utf8)) + ".json"
    }

    private static func files(in folder: URL?) -> [URL] {
        folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
    }

    private static func contents(of file: URL) -> Contents? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) }.flatMap { $0.version == 1 ? $0 : nil }
    }
}
