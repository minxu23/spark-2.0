import Foundation
import Observation
import SparkCore

/// 「值得关注」 of this phone: new material for a name the person follows, by the same rules as on the Mac (`Noteworthy`).
/// It calls no model and no network. It looks when 「今天」 is refreshed, because a phone runs nothing while it is closed.
@MainActor @Observable public final class PhoneWatch {
    public struct Row: Identifiable, Sendable, Equatable {
        public let item: Noteworthy.Item
        public let title: String
        public var id: String { item.id }
    }

    /// What came long after it was made, as with the first sync from a Mac, is no news.
    nonisolated static let fresh: TimeInterval = 7 * 86_400

    private let library: LocalLibrary
    private let file: URL
    private let directory: MaterialDirectory
    private var state = Noteworthy()
    private var titles = [String: String]()
    private var running: Task<Void, Never>?
    public private(set) var problem: String?

    /// Every window shows the same one.
    private static let open = NSMapTable<NSURL, PhoneWatch>.strongToWeakObjects()
    public static func of(_ library: LocalLibrary) -> PhoneWatch {
        let key = library.root as NSURL
        if let watch = open.object(forKey: key) { return watch }
        let watch = PhoneWatch(library)
        open.setObject(watch, forKey: key)
        return watch
    }

    init(_ library: LocalLibrary) {
        self.library = library
        file = library.root.appending(path: "Brain/Noteworthy.json")
        directory = MaterialDirectory(library.root.appending(path: "Brain/Materials.sqlite3"))
    }

    public func rows(_ names: Set<String>, at now: Date = .now) -> [Row] {
        state.due(at: now, follows: names).compactMap { item in titles[item.material].map { Row(item: item, title: $0) } }
    }

    public func finish(_ row: Row) { state.finish(row.id); save() }
    public func postpone(_ row: Row, until date: Date) { state.postpone(row.id, until: date); save() }

    /// `names` are followed now.
    public func check(_ names: Set<String>, at now: Date = .now) async {
        let before = running
        let task = Task {
            await before?.value
            await look(names, now)
        }
        running = task
        await task.value
    }

    private struct Found: Sendable {
        let state: Noteworthy, titles: [String: String]
    }

    private func look(_ names: Set<String>, _ now: Date) async {
        guard let entries = try? await library.watched() else { return }
        let file = file, directory = directory
        let work = Task.detached(priority: .utility) { () throws -> (Noteworthy?, [MaterialChange], MaterialCursor, [String: Noteworthy.Candidate]) in
            // Kept in a file, so that the place in the changes and what was found always belong together.
            let stored: Noteworthy?
            do { stored = try JSONDecoder().decode(Noteworthy.self, from: Data(contentsOf: file)) } catch CocoaError.fileReadNoSuchFile { stored = nil }
            // Written by another version. What was pointed out before is not worth an error that stays.
            catch is DecodingError { stored = nil }
            let known = try directory.entries()
            var texts = [String: (revision: String, text: String)]()
            func read(_ one: Watched) throws -> (revision: String, text: String)? {
                if let text = texts[one.text.id] { return text }
                guard let text = try one.text.parts()?.text, !text.isEmpty else { return nil }
                let result = (ResearchArchive.fingerprint("text", [text]), text)
                texts[one.text.id] = result
                return result
            }
            var all = [MaterialDirectory.Entry](), byID = [String: Watched]()
            for one in entries {
                let stamp = ResearchArchive.fingerprint("1", [String(one.text.rev), one.text.title, one.text.category])
                byID[one.text.id] = one
                if let entry = known[one.text.id], entry.stamp == stamp { all.append(entry); continue }
                guard let revision = try read(one)?.revision else { continue }
                // Only the newest texts are looked at again below.
                if one.created < now.addingTimeInterval(-PhoneWatch.fresh) { texts[one.text.id] = nil }
                all.append(.init(.init(id: one.text.id, local: one.text.id, title: one.text.title, kind: one.text.category, materialClass: nil, paths: [],
                                       permission: .cloudModel, health: .normal, revision: revision), stamp: stamp))
            }
            try directory.update(all, at: now)
            var changes = [MaterialChange](), place = stored?.cursor, next: MaterialCursor
            repeat {
                let page = try directory.changes(after: place)
                changes += page.changes
                (next, place) = (page.next, page.hasMore ? page.next : nil)
            } while place != nil
            var found = [String: Noteworthy.Candidate]()
            for id in Set(changes.filter { $0.kind == .added }.map(\.material)) {
                guard let one = byID[id], let (revision, text) = try read(one) else { continue }
                let isNew = one.created >= now.addingTimeInterval(-PhoneWatch.fresh)
                let topics: Set<String> = isNew ? names.filter { one.text.title.localizedCaseInsensitiveContains($0) || text.localizedCaseInsensitiveContains($0) } : []
                found[id] = .init(id: id, local: id, title: one.text.title, revision: revision, origin: one.text.link.map(LinkText.identity), topics: topics)
            }
            return (stored, changes, next, found)
        }
        do {
            let (stored, changes, next, found) = try await work.value
            // What the person decided while this ran was saved at once, so it is in `state` already.
            if state == Noteworthy(), let stored { state = stored }
            titles = Dictionary(entries.map { ($0.text.id, $0.text.title) }, uniquingKeysWith: { one, _ in one })
            problem = nil
            guard next != state.cursor else { return }
            state.take(changes) { found[$0] }
            state.cursor = next
            save()
        } catch { problem = "新资料没有核对完，稍后会再试。" }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(state).write(to: file, options: LocalLibrary.options)
            problem = nil
        } catch { problem = "关注记录没有保存，请检查存储空间。" }
    }
}

struct Watched: Sendable {
    let text: LibraryText
    let created: Date
}

extension LocalLibrary {
    /// The person's own articles that research may use, without those that are still to be read or came with somebody's permission.
    func watched() throws -> [Watched] {
        let texts = try studyTexts()
        return texts.compactMap { text in
            entries[text.id].map { Watched(text: text, created: Date(timeIntervalSince1970: Double(min($0.created, $0.updated)))) }
        }
    }
}
