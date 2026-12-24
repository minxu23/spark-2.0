import Foundation
import Observation
import SparkCore

/// What can be done with the rows of a list, one or many at a time.
extension Connection {
    /// Whether the person may put this one into the trash.
    public func canArchive(_ item: ShelfItem) -> Bool { canWrite && item.kind == .doc && item.owner == info.member }

    /// Moves several articles into the trash and then reads the lists once. Returns what stayed and why.
    public func archive(_ items: [ShelfItem]) async -> String? {
        var left = 0, row = 0, reason: String?
        for item in items {
            // After three in a row the service is hardly there, and every other one would wait for it as long.
            guard !ended, row < 3 else { left += 1; continue }
            // It may have been changed since the row was drawn.
            if let problem = await move(true, id: item.id, rev: listed(item).rev) { (left, row, reason) = (left + 1, row + 1, reason ?? problem) } else { row = 0 }
        }
        await refreshLists()
        guard let reason else { return nil }
        return items.count == 1 ? reason : "有 \(left) 篇没有移动。" + reason
    }

    public enum Shared: Sendable, Equatable {
        case page(URL)
        case text(String)
        case problem(String)
    }

    /// What another app gets. The page of the article where there is one, as in Spark 1.0. Without one only the person's own text goes out.
    public func share(_ item: ShelfItem) async -> Shared {
        if let url = item.link.flatMap(ArticleBlock.webAddress) { return .page(url) }
        do {
            let document = try await client.reader(kind: item.kind, id: item.id)
            if let url = ReaderPage.original(of: document) { return .page(url) }
            guard isLocal else { return .problem("这篇没有原网页，不能分享。") }
            let text = document.body.trimmingCharacters(in: .whitespacesAndNewlines)
            return .text(document.title + "\n\n" + (text.count > 20_000 ? text.prefix(20_000) + "…" : text))
        } catch {
            await session?.check(error, from: self)
            return .problem(MobileSession.message(error))
        }
    }

    /// The articles whose notes on this phone hold the words, and where.
    func notes(with words: SearchWords) async -> (hits: [ShelfItem.Key: ShelfHit], items: [ShelfItem])? {
        guard !words.text.isEmpty else { return nil }
        var hits = [ShelfItem.Key: ShelfHit](), items = [ShelfItem]()
        for (key, record) in store.all where record.hasNotes {
            let state = record.state
            if let hit = state.hit(words, in: key.id) ?? state.quote(words, in: key.id) { hits[key] = hit }
        }
        // One that no list has shown yet is read once.
        for key in hits.keys.sorted(by: { $0.name < $1.name }).prefix(20) {
            guard !Task.isCancelled, !ended else { return nil }
            if let item = await item(key) { items.append(item) } else { hits[key] = nil }
        }
        return (hits, items.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) })
    }
}

extension ReadingRecord {
    var state: LocalLibrary.State {
        .init(read: read?.value == true, starred: starred?.value == true, later: later?.value == true,
              marks: highlights.map { .init(id: $0.id, quote: $0.quote ?? "", note: $0.note) }, reflection: reflection)
    }
}

/// Sources that a list shows as one row each, as the groups of Spark 1.0. The person chooses them on this phone.
@MainActor @Observable public final class FoldedSources {
    public private(set) var names: Set<String>
    @ObservationIgnored private let file: URL?

    init(folder: URL?, name: String) {
        file = folder?.appending(path: "Folded").appending(path: name)
        names = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
    }

    /// The names of a service that was given up.
    static func erase(in folder: URL?) {
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: "Folded"))
    }

    public func set(_ name: String, _ on: Bool) {
        guard !name.isEmpty else { return }
        if on { names.insert(name) } else { names.remove(name) }
        guard let file, let data = try? JSONEncoder().encode(names) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Only how a list looks, so its loss costs nothing.
        try? data.write(to: file, options: LocalLibrary.options)
    }
}

/// One line of a list: an article, or all articles of a folded source.
public enum ShelfRow: Identifiable {
    case item(ShelfItem)
    case source(String, latest: ShelfItem)

    public var id: String {
        switch self {
        case .item(let item): item.key.name
        case .source(let name, _): "source " + name
        }
    }

    /// A folded source stands where its newest article would stand.
    public static func of(_ items: [ShelfItem], folded: Set<String>) -> [ShelfRow] {
        var seen = Set<String>()
        return items.compactMap { item in
            guard let source = item.source, folded.contains(source) else { return .item(item) }
            return seen.insert(source).inserted ? .source(source, latest: item) : nil
        }
    }
}
