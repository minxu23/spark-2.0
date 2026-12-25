import Foundation
import Observation
import SparkCore

/// What can be done with the rows of a list, one or many at a time.
extension Connection {
    /// Whether the person may put this one into the trash.
    public func canArchive(_ item: ShelfItem) -> Bool {
        switch item.away {
        case nil: canWrite && item.kind == .doc && item.owner == info.member
        // The one of this phone goes too.
        case .version: canWrite
        case .own, .report: guests?.service.canArchive(item.there) == true
        case .shared: false
        }
    }

    /// Moves several articles into the trash and then reads the lists once. Returns what stayed and why.
    public func archive(_ items: [ShelfItem]) async -> String? {
        var left = 0, row = 0, reason: String?
        for item in items {
            // After three in a row the service is hardly there, and every other one would wait for it as long.
            guard !ended, row < 3 else { left += 1; continue }
            if let problem = await moveAll(item) { (left, row, reason) = (left + 1, row + 1, reason ?? problem) } else { row = 0 }
        }
        await refreshLists()
        guard left > 0 else { return nil }
        let why = reason ?? "连接已经断开。"
        return items.count == 1 ? why : "有 \(left) 篇没有移动。" + why
    }

    /// The article of this phone, and the one of the service where the row shows that.
    private func moveAll(_ item: ShelfItem) async -> String? {
        if item.away == nil { return await move(true, id: item.id, rev: listed(item).rev) }
        let id = localID(of: item)
        if let id {
            // It may have been changed since the row was drawn.
            guard let rev = try? await session?.library?.entry(id)?.rev else { return "本机资料库暂时读不出来。解锁后再试。" }
            if let problem = await move(true, id: id, rev: rev) { return problem }
        }
        guard let service = guests?.service, service.canArchive(item.there) else { return id == nil ? "连接已经断开。" : nil }
        return await service.move(true, id: item.id, rev: service.listed(item.there).rev)
    }

    /// What went into the trash, on this phone and on the service.
    public struct Discarded: Sendable, Equatable {
        let here, there: [String]
        public let count: Int
    }

    /// To be asked before they go, because afterwards nobody knows which belong together.
    public func discarding(_ items: [ShelfItem]) -> Discarded {
        Discarded(here: items.compactMap { $0.away == nil ? $0.id : localID(of: $0) }, there: items.compactMap { $0.away == nil ? nil : $0.id }, count: items.count)
    }

    /// Takes them out of the trash again. Returns what went wrong.
    public func putBack(_ items: Discarded) async -> String? {
        var problem: String?
        func back(_ ids: [String], _ host: Connection?) async {
            for id in ids {
                guard let host, !host.ended else { problem = problem ?? "连接已经断开。"; return }
                do {
                    let content = try await host.client.content(id)
                    // One that did not go has nothing to come back from.
                    if content.archived, let failure = await host.move(false, id: id, rev: content.rev) { problem = problem ?? failure }
                } catch { problem = problem ?? MobileSession.message(error) }
            }
        }
        await back(items.here, self)
        await back(items.there, guests?.service)
        await refreshLists()
        if !items.there.isEmpty { await refreshGuests() }
        return problem
    }

    /// Whether it left the lists of this phone.
    public func isGone(_ item: ShelfItem) -> Bool { item.away == nil ? !knows(item.key) : guests?.row(item.key) == nil }

    public enum Shared: Sendable, Equatable {
        case page(URL)
        case text(String)
        case problem(String)
    }

    /// What another app gets. The page of the article where there is one, as in Spark 1.0. Without one only the person's own text goes out.
    public func share(_ item: ShelfItem) async -> Shared {
        if item.away != nil { return await guests?.service.share(item.there) ?? .problem("连接已经断开。") }
        if let url = item.link.flatMap(ArticleBlock.webAddress) { return .page(url) }
        do {
            let document = try await client.reader(kind: item.kind, id: item.id)
            if let url = ReaderPage.original(of: document) { return .page(url) }
            // The words of a publisher are not the person's own either.
            guard isLocal, try await session?.library?.isPublished(item.id) == false else { return .problem("这篇没有原网页，不能分享。") }
            let text = document.body.trimmingCharacters(in: .whitespacesAndNewlines)
            return .text(document.title + "\n\n" + (text.count > 20_000 ? text.prefix(20_000) + "…" : text))
        } catch {
            await session?.check(error, from: self)
            return .problem(MobileSession.message(error))
        }
    }

    /// Away from the screen, because years of notes take a while.
    private nonisolated static func look(for words: SearchWords, in records: [ShelfItem.Key: ReadingRecord]) async -> [ShelfItem.Key: ShelfHit] {
        var hits = [ShelfItem.Key: ShelfHit]()
        for (key, record) in records {
            guard !Task.isCancelled else { break }
            let state = record.state
            if let hit = state.written(words, in: key.id) ?? state.quote(words, in: key.id) { hits[key] = hit }
        }
        return hits
    }

    /// The articles whose notes on this phone hold the words, and where.
    func notes(with words: SearchWords) async -> (hits: [ShelfItem.Key: ShelfHit], items: [ShelfItem], left: Int)? {
        guard !words.text.isEmpty else { return nil }
        var items = [ShelfItem](), hits = await Self.look(for: words, in: store.all.filter { $0.value.hasNotes || !$0.value.tags.isEmpty })
        // One that no list has shown yet is read once, those that were read last first.
        let all = hits.keys.sorted { (store.record($0).moved ?? .distantPast, $0.name) > (store.record($1).moved ?? .distantPast, $1.name) }
        var asked = 0, left = 0
        for key in all {
            guard !Task.isCancelled, !ended else { return nil }
            if !knows(key) { asked += 1 }
            if asked > 20, !knows(key) { left += 1 } else if let item = await item(key) { items.append(item) } else { hits[key] = nil }
        }
        return (hits, items.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }, left)
    }
}

extension ReadingRecord {
    var state: LocalLibrary.State {
        .init(read: read?.value == true, starred: starred?.value == true, later: later?.value == true,
              marks: highlights.map { .init(id: $0.id, quote: $0.quote ?? "", note: $0.note) }, reflection: reflection, opened: [stayed, moved].compactMap { $0 }.max(),
              accounts: Set(highlights.compactMap(\.origin) + [reflectionOrigin].compactMap { $0 } + (tagged?.sources ?? [:]).values), tags: tags)
    }
}

/// Sources that a list shows as one row each, as the groups of Spark 1.0. The person chooses them on this phone.
@MainActor @Observable public final class FoldedSources {
    public private(set) var names = Set<String>()
    @ObservationIgnored private let file: URL?
    /// False while a locked phone keeps the file closed, so that it is never written over.
    @ObservationIgnored private var isLoaded = false

    init(folder: URL?, name: String) {
        file = folder?.appending(path: "Folded").appending(path: name)
        load()
    }

    func load() {
        guard !isLoaded, let file else { return }
        do {
            let data = try Data(contentsOf: file)
            names = (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
        } catch CocoaError.fileReadNoSuchFile {} catch { return }
        isLoaded = true
    }

    /// The names of a service that was given up.
    static func erase(in folder: URL?, except identity: ReadingStore.Identity? = nil) {
        guard let folder = folder?.appending(path: "Folded") else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name != identity?.file {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// Only the first row of every folded source, which stands for all of them.
    public func fold(_ items: [ShelfItem]) -> [ShelfItem] {
        var seen = Set<String>()
        return items.filter { item in !holds(item) || seen.insert(item.source ?? "").inserted }
    }

    public func holds(_ item: ShelfItem) -> Bool { item.source.map(names.contains) == true }

    public func set(_ name: String, _ on: Bool) {
        load()
        guard !name.isEmpty, isLoaded || file == nil else { return }
        if on { names.insert(name) } else { names.remove(name) }
        guard let file, let data = try? JSONEncoder().encode(names) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Only how a list looks, so its loss costs nothing.
        try? data.write(to: file, options: LocalLibrary.options)
    }
}
