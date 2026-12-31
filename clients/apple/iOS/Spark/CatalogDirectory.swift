import SparkCore
import SparkMobile
import SwiftUI

struct CatalogGroup: Identifiable {
    let source: CatalogSource
    let items: [ShelfItem]
    var supplemental: [ShelfItem] = []
    var overviewKeys = Set<ShelfItem.Key>()
    var singles = Set<ShelfItem.Key>()
    var playlist = Set<ShelfItem.Key>()
    func selected(_ scope: CatalogScope) -> [ShelfItem] {
        guard scope.byEpisode else { return items }
        let accepted = scope == .playlist ? playlist : singles
        return items.filter { accepted.contains($0.key) }
    }
    var all: [ShelfItem] { items + supplemental }
    var id: CatalogSource { source }
}

struct CatalogFeedMetadata {
    private let feeds: [String: Feed]
    private let byID: [UUID: Feed]

    init(feeds: [Feed], kind: CatalogKind) {
        // Ambiguous legacy display names cannot tell us which feed the person follows.
        let matching = feeds.filter { $0.kind == kind.rawValue }
        self.byID = Dictionary(matching.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.feeds = Dictionary(grouping: matching, by: { Self.key($0.title) })
            .compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    func feed(_ source: CatalogSource) -> Feed? {
        if let id = source.feedID { return byID[id] }
        return feeds[Self.key(source.name)]
    }
    func group(_ source: CatalogSource) -> String? { feed(source)?.group }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}

struct CatalogSnapshot {
    let groups: [CatalogGroup]

    /// Keep the order and roles assigned by Gathering. An edition may have multiple
    /// source spellings, and one service source may contain several editions.
    @MainActor init(_ gatherings: [Gathering], kind: MediaIndex.Kind, connection: Connection) {
        var order = [CatalogSource]()
        var rows = [CatalogSource: [ShelfItem]]()
        var extras = [CatalogSource: [ShelfItem]]()
        var overviews = [CatalogSource: Set<ShelfItem.Key>]()
        var singles = [CatalogSource: Set<ShelfItem.Key>]()
        var playlists = [CatalogSource: Set<ShelfItem.Key>]()
        var seen = Set<ShelfItem.Key>()
        for gathering in gatherings {
            let named = MediaIndex.Source(name: gathering.name, kind: kind)
            let feedIDs: Set<UUID> = kind == .meeting ? [] : Set(gathering.all.compactMap { connection.catalogFeedID(for: $0.item) })
            let start = String(gathering.introduction.start.prefix(4))
            func append(_ talk: Talk, supplemental: Bool) {
                let item = talk.item
                guard seen.insert(item.key).inserted,
                      !item.key.isAway || !connection.isGone(item) else { return }
                // A local gathering may be the result of an explicit merge. The
                // old folder name must not split it back into several events.
                let useName = connection.isLocal && !gathering.name.isEmpty
                let key = useName ? named : MediaIndex.Source(item, kind: kind)
                let year: String
                if kind != .meeting || !key.year.isEmpty { year = key.year }
                else if start.count == 4, Int(start) != nil { year = start }
                else if useName {
                    let folder = MediaIndex.Source(item, kind: kind)
                    year = folder.series == named.series ? folder.year : ""
                } else { year = "" }
                let feedID = kind == .meeting ? nil : (connection.catalogFeedID(for: item) ?? (feedIDs.count == 1 ? feedIDs.first : nil))
                let source = CatalogSource(kind: kind == .meeting ? .meeting : .podcast, name: key.series, year: year, feedID: feedID)
                if rows[source] == nil { order.append(source); rows[source] = [] }
                if talk.singleEpisode { singles[source, default: []].insert(item.key) }
                if talk.singlePlaylist { playlists[source, default: []].insert(item.key) }
                if talk.role == .overview { overviews[source, default: []].insert(item.key) }
                if supplemental { extras[source, default: []].append(item) }
                else { rows[source, default: []].append(item) }
            }
            for talk in gathering.talks { append(talk, supplemental: false) }
            for talk in gathering.shorts { append(talk, supplemental: false) }
            if let overview = gathering.overview { append(overview, supplemental: true) }
            for talk in gathering.roundups { append(talk, supplemental: true) }
            for talk in gathering.pages { append(talk, supplemental: true) }
        }
        groups = order.map { CatalogGroup(source: $0, items: rows[$0] ?? [], supplemental: extras[$0] ?? [], overviewKeys: overviews[$0] ?? [],
                                          singles: singles[$0] ?? [], playlist: playlists[$0] ?? []) }
    }

    init(groups: [CatalogGroup]) { self.groups = groups }

    /// Intersect the search list with the directory by article identity, never by
    /// presentation title. The result uses the same units as the visible list.
    @MainActor func documents(_ list: ShelfList, connection: Connection, options: CatalogState.Options,
                              kind: CatalogKind) -> CatalogSnapshot {
        let keys = Set(list.items.filter { item in
            !connection.isHidden(item, on: list.base.list) && !connection.isHidden(item, on: list.filter.list)
                && options.includes(connection.merged(item), in: kind.rawValue)
        }.map(\.key))
        return CatalogSnapshot(groups: groups.compactMap { group in
            let rows = group.items.filter { keys.contains($0.key) }
            return rows.isEmpty ? nil : CatalogGroup(source: group.source, items: rows,
                                                     singles: group.singles, playlist: group.playlist)
        })
    }

    @MainActor func filtered(_ options: CatalogState.Options, metadata: CatalogFeedMetadata,
                             pins: Set<CatalogSource>, kind: CatalogKind, ignoringTopic: Bool = false) -> [CatalogGroup] {
        let query = options.groups ? options.query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let candidates = options.scope.byEpisode ? groups.compactMap { group -> CatalogGroup? in
            let selected = group.selected(options.scope)
            return selected.isEmpty ? nil : CatalogGroup(source: group.source, items: selected,
                                                           singles: group.singles, playlist: group.playlist)
        } : groups
        let matching = candidates.filter { group in
            let source = group.source
            guard ignoringTopic || options.topic == nil || options.topic == metadata.group(source) else { return false }
            if kind == .meeting, let year = options.year, source.year != String(year) { return false }
            switch options.scope {
            case .all, .singles, .playlist: break
            case .subscribed: if metadata.feed(source) == nil { return false }
            case .unsubscribed: if metadata.feed(source) != nil { return false }
            case .pinned: if !pins.contains(source) { return false }
            }
            return query.isEmpty || source.title.localizedStandardContains(query)
                || (metadata.group(source)?.localizedStandardContains(query) ?? false)
                || (kind != .information && group.all.contains { $0.title.localizedStandardContains(query) })
        }
        // Stable directory order within each section comes from ShelfList (latest first).
        return matching.filter { pins.contains($0.source) } + matching.filter { !pins.contains($0.source) }
    }
}

/// Local libraries have role, introduction and merge data absent from a flat service page.
@MainActor @Observable final class CatalogLocalIndex {
    private(set) var groups: [Gathering]?
    private(set) var loading = false
    private(set) var problem: String?
    private var generation = 0
    private var service: Connection.ID?

    func clear() {
        generation += 1
        groups = nil
        loading = false
        problem = nil
    }

    func load(_ kind: MediaIndex.Kind, connection: Connection) async {
        generation += 1
        let request = generation
        let guest = connection.guests?.service.id
        loading = true
        problem = nil
        defer { if request == generation { loading = false } }
        do {
            let next = try await connection.gathered(kind.rawValue)
            guard request == generation, guest == connection.guests?.service.id, !Task.isCancelled else { return }
            service = guest
            groups = next ?? []
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            groups = nil
            problem = catalogProblem(error)
        }
    }

    func current(_ connection: Connection) -> [Gathering]? {
        service == connection.guests?.service.id ? groups : nil
    }
}

@MainActor struct CatalogDirectory {
    let connection: Connection
    let kind: CatalogKind
    let local: CatalogLocalIndex

    private var media: MediaIndex.Kind? { MediaIndex.Kind(rawValue: kind.rawValue) }
    private var list: ShelfList? {
        if let media { return connection.isLocal ? nil : connection.mediaList(media) }
        return connection.search(ShelfFilter(category: kind.rawValue), on: "catalog.information.directory")
    }

    var loading: Bool { list?.loading ?? local.loading }
    var loaded: Bool { list?.loaded ?? (local.current(connection) != nil) }
    var hasMore: Bool { list?.hasMore ?? false }
    var problem: String? { if let list { list.problem } else { local.problem } }

    var snapshot: CatalogSnapshot {
        if let media {
            let groups = connection.isLocal ? local.current(connection) : list?.media?.groups
            return CatalogSnapshot(groups ?? [], kind: media, connection: connection)
        }
        let items = list?.items.filter { $0.category == kind.rawValue } ?? []
        var order = [CatalogSource]()
        var rows = [CatalogSource: [ShelfItem]]()
        for item in items {
            let name = item.source?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let source = CatalogSource(kind: kind, name: name.isEmpty ? "未标注来源" : name, year: "",
                                       feedID: connection.catalogFeedID(for: item))
            if rows[source] == nil { order.append(source) }
            rows[source, default: []].append(item)
        }
        return CatalogSnapshot(groups: order.map { CatalogGroup(source: $0, items: rows[$0] ?? []) })
    }

    struct Revision: Equatable {
        let service: Connection.ID?
        let revision: Int
        let last: Date?
        let stamp: Int
    }

    var revision: Revision {
        Revision(service: connection.guests?.service.id, revision: connection.revision,
                 last: connection.guests?.last, stamp: connection.isLocal && media != nil ? connection.stamp : 0)
    }

    func load(refresh: Bool = false) async {
        if refresh, connection.isLocal { await connection.refreshGuests() }
        if connection.isLocal && kind != .meeting { await connection.refreshCatalogFeeds() }
        guard !Task.isCancelled else { return }
        if let media {
            if connection.isLocal { await local.load(media, connection: connection) }
            else { await connection.mediaList(media).loadMedia(refresh: refresh) }
        } else if let list {
            // A separate registered list receives removals, guest invalidation and
            // account teardown, even when the directory is behind a detail page.
            if refresh || !list.loaded || list.problem != nil { await list.reload(query: "") }
            await finishPages()
        }
    }

    func finishPages() async {
        guard media == nil, let list else { return }
        // Limit automatic paging per pass. A subsequent page can still be requested by hand.
        for _ in 0..<200 {
            guard !Task.isCancelled, list.hasMore, !list.loading, list.problem == nil else { return }
            await list.loadMore()
        }
    }
}
