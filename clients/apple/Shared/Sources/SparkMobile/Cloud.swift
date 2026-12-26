import Foundation
import SparkCore

/// A meeting, a programme or one article on the page 「云端」. A service brings dozens of talks at once, and they stand there as one row.
public struct CloudBatch: Sendable, Identifiable, Equatable {
    /// How the page can be narrowed.
    public enum Sort: Sendable, CaseIterable { case meeting, show, article }

    public let sort: Sort
    /// Of the meeting or the programme. Empty for a single article.
    public let name: String
    /// The newest first.
    public let items: [ShelfItem]
    /// How many of them are talks or episodes, and no summary or other page about the meeting or the programme.
    public let issues: Int
    /// The first tracks of a meeting, or the title of the newest episode or talk.
    public let about: String
    /// Whether it came or changed since the last visit.
    public let isNew: Bool
    /// When the service changed one of them last.
    public let updated: Int

    public var id: String { (isNew ? "new " : "") + (isSingle ? items[0].key.name : "\(sort) " + name) }
    public var isSingle: Bool { name.isEmpty }
}

/// Everything of the person on the service, in rows.
public struct CloudShelf: Sendable, Equatable {
    /// The latest first. Those since the last visit, and the rest.
    public let new, earlier: [CloudBatch]

    public func rows(_ sort: CloudBatch.Sort?) -> (new: [CloudBatch], earlier: [CloudBatch]) {
        guard let sort else { return (new, earlier) }
        return (new.filter { $0.sort == sort }, earlier.filter { $0.sort == sort })
    }

    /// How many articles there are, of those that are new where any is.
    public func count(_ sort: CloudBatch.Sort?) -> Int {
        (new.isEmpty ? earlier : new).reduce(0) { $0 + (sort == nil || $1.sort == sort ? $1.issues : 0) }
    }

    struct Piece: Sendable {
        let item: ShelfItem
        let updated: Int
        let isNew: Bool
        var track: String?
        var isAbout = false
    }

    init(_ pieces: [Piece]) {
        struct Group: Hashable { let sort: CloudBatch.Sort, name: String, isNew: Bool }
        var order = [Group](), groups = [Group: [Piece]](), singles = [CloudBatch]()
        for piece in pieces.sorted(by: { ($0.updated, $1.item.id) > ($1.updated, $0.item.id) }) {
            let sort: CloudBatch.Sort = switch piece.item.category { case "会议": .meeting; case "播客": .show; default: .article }
            let name = sort == .article ? "" : piece.item.source ?? ""
            guard !name.isEmpty else {
                singles.append(CloudBatch(sort: sort, name: "", items: [piece.item], issues: 1, about: "", isNew: piece.isNew, updated: piece.updated))
                continue
            }
            let group = Group(sort: sort, name: name, isNew: piece.isNew)
            if groups[group] == nil { order.append(group) }
            groups[group, default: []].append(piece)
        }
        let batches = order.map { group -> CloudBatch in
            let all = groups[group]!
            var seen = Set<String>()
            let tracks = all.compactMap(\.track).filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(3)
            let issues = all.filter { !$0.isAbout }
            return CloudBatch(sort: group.sort, name: group.name, items: all.map(\.item), issues: issues.count,
                              about: tracks.isEmpty ? issues.first?.item.title ?? "" : tracks.joined(separator: "、"),
                              isNew: group.isNew, updated: all[0].updated)
        }
        let all = (batches + singles).sorted { ($0.updated, $1.id) > ($1.updated, $0.id) }
        (new, earlier) = (all.filter(\.isNew), all.filter { !$0.isNew })
    }
}

extension LocalLibrary.Joined {
    /// The row that the person's own article has on the service, by its name in these lists. Reports stay on the service, so they are none of these.
    func own(_ name: String) -> ShelfItem? {
        if let guest = meld.guests[name] { return ([guest.row] + guest.others).first { $0.away == .own } }
        return meld.twins[name]?.rows.first { $0.away == .own }
    }
}

extension LocalLibrary {
    /// Whether the service has something that this phone did not bring there itself.
    private func isNew(_ name: String, _ row: ShelfItem, since: Int?) -> Bool {
        guard let since, row.updated > since else { return false }
        return entries[name].map { $0.origin != nil } ?? true
    }

    func cloudTally(_ meld: Guests.Meld, since: Int?) throws -> (all: Int, new: Int) {
        try load()
        let lists = joined?.meld.id == meld.id ? joined! : Joined(entries, meld)
        joined = lists
        return lists.present(by: .newest).reduce(into: (0, 0)) { result, entry in
            guard let row = lists.own(entry.id) else { return }
            result.0 += 1
            if isNew(entry.id, row, since: since) { result.1 += 1 }
        }
    }

    func cloud(_ own: [String: State], _ there: Guests.Snapshot, since: Int?) throws -> CloudShelf {
        try load()
        let (lists, states) = lists(own, there)
        return CloudShelf(lists.present(by: .newest).compactMap { entry in
            guard let row = lists.own(entry.id), let item = item(entry, lists, states) else { return nil }
            return .init(item: item, updated: row.updated, isNew: isNew(entry.id, row, since: since), track: entry.track, isAbout: isAbout(entry, away: lists.isAway(entry.id)))
        })
    }
}

extension Connection {
    /// The number of the button 「云端」 on the shelf. Nil without a service, which has no such button.
    public var cloudWords: String? {
        guard isLocal, let guests else { return nil }
        // Until the list has come nobody knows it.
        guard guests.last != nil || guests.tally.all > 0 else { return "" }
        func words(_ number: Int) -> String { number.formatted(.number.locale(Locale(identifier: "zh-Hans"))) }
        return guests.tally.new > 0 ? words(guests.tally.new) + " 篇新" : words(guests.tally.all) + " 篇"
    }

    /// What the page 「云端」 shows. Nil without a service.
    public func cloud() async throws -> CloudShelf? {
        guard isLocal, let library = session?.library, let guests else { return nil }
        let shelf = try await library.cloud(store.states, guests.snapshot, since: guests.since)
        // Nothing of a service comes back after its end.
        return guests === self.guests ? shelf : nil
    }
}
