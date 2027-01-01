import Foundation
import Observation
import SparkCore

/// A list the service sends page by page, newest first.
@MainActor @Observable public final class ShelfList {
    public let onlyToday: Bool
    /// What this list always keeps to, such as one category.
    public let base: ShelfFilter
    public private(set) var filter: ShelfFilter
    public private(set) var items = [ShelfItem]()
    public private(set) var media: (groups: [Gathering], recent: [MediaIndex.Entry], generation: Int)?
    public private(set) var loading = false
    /// The first page has arrived, so an empty list means that there is nothing.
    public private(set) var loaded = false
    public private(set) var problem: String?
    /// Transient search errors keep the current selection. Revocation does not.
    public private(set) var accessLost = false
    /// The words of the list on screen, which may lag behind the search field.
    public private(set) var query = ""
    /// How the list on screen is sorted. The library of this phone can do that, a service cannot.
    public private(set) var order = ShelfOrder.newest
    /// Where the words of the search stand, by article.
    public private(set) var hits = [ShelfItem.Key: ShelfHit]()
    /// The search found more than it shows.
    public private(set) var isCut = false
    /// Articles of a service whose notes on this phone hold the words. The service does not search these.
    public private(set) var noted = [ShelfItem]()
    /// The answer of the service is there, but the notes of this phone are still being gone through.
    public private(set) var searching = false
    /// So many more have the words in their notes, but nobody asked the service for them.
    public private(set) var unlisted = 0
    /// The days and months that the person closed.
    public var closed = Set<String>()
    public var hasMore: Bool { next != nil }

    @ObservationIgnored weak var connection: Connection?
    /// What was asked for last, which is on its way until the list on screen has it.
    @ObservationIgnored public private(set) var wanted = (query: "", order: ShelfOrder.newest)
    private var next: String?
    private var cursors = Set<String>()
    private var round = 0
    private var loadingMore = false
    private let mediaKind: MediaIndex.Kind?
    private var referenceClient: ReadingClient?

    /// An ephemeral picker. Never join a service snapshot or forward even a
    /// partial query to a paired service, including on retries and later pages.
    public static func articleReferences(in connection: Connection) -> ShelfList? {
        guard connection.isLocal, let library = connection.session?.library, !connection.ended else { return nil }
        let list = ShelfList(onlyToday: false)
        list.connection = connection
        let send = library.send { [weak connection] in connection?.store.states ?? [:] }
        list.referenceClient = ReadingClient(route: LocalLibrary.route, token: "local", isLibrary: true, send: send)
        return list
    }
    private var mediaGeneration = 0
    @ObservationIgnored private var removedWhileLoading = Set<ShelfItem.Key>()
    /// The midnight before the list was read.
    private var day = 0

    init(onlyToday: Bool, base: ShelfFilter = ShelfFilter(), mediaKind: MediaIndex.Kind? = nil) {
        self.onlyToday = onlyToday
        self.base = base
        self.mediaKind = mediaKind
        filter = base
    }

    /// Local midnight, as the service only knows moments.
    static func midnight(_ now: Date = Date(), calendar: Calendar = .current) -> Int {
        Int(calendar.startOfDay(for: now).timeIntervalSince1970)
    }

    /// Reads the first page. The current list stays until the new one arrives.
    public func reload(query: String? = nil, order: ShelfOrder? = nil, now: Date = Date()) async {
        if mediaKind != nil { return await loadMedia(refresh: true) }
        round += 1
        wanted = (query ?? wanted.query, connection?.isLocal == true && !onlyToday ? order ?? wanted.order : .newest)
        await load(query: wanted.query, order: wanted.order, after: "", day: Self.midnight(now), round: round)
    }

    /// Rows of the earlier choice leave at once, so they never stand under the new one.
    public func choose(_ filter: ShelfFilter) async {
        guard mediaKind == nil, filter != self.filter else { return }
        self.filter = filter
        (items, noted, next, loaded) = ([], [], nil, false)
        await reload()
    }

    /// Begin with the normal first service page. Only a visible, local catalog
    /// needs a complete month index. Keep searches and reference pickers scoped.
    public var canIndexLocally: Bool {
        connection?.isLocal == true && connection?.session?.library != nil &&
            referenceClient == nil && !onlyToday && mediaKind == nil && query.isEmpty
    }

    public func indexCatalog() async {
        guard canIndexLocally, loaded, hasMore, !loading, problem == nil,
              wanted.query.isEmpty, let connection, !connection.ended else { return }
        await replaceCatalog(connection, order: order, round: round)
    }

    private func replaceCatalog(_ connection: Connection, order: ShelfOrder, round ticket: Int) async {
        guard let library = connection.session?.library else { return }
        let guests = connection.guests, asked = Date()
        loading = true
        removedWhileLoading.removeAll()
        defer { if ticket == round { loading = false } }
        do {
            var all = try await library.timelineRows(filter, order: order, states: connection.store.states,
                                                     there: guests?.snapshot, hideOverviews: self === connection.shelf)
            try Task.checkCancellation()
            guard ticket == round, !connection.ended, connection.guests === guests else { return }
            all.removeAll { removedWhileLoading.contains($0.key) || !connection.stays($0) }
            connection.remember(all, asked: asked)
            items = all
            next = nil
            cursors.removeAll()
            problem = nil
        } catch {
            guard ticket == round, !connection.ended, !Task.isCancelled else { return }
            problem = MobileSession.message(error)
        }
    }

    public func loadMore() async {
        // The row that asks for more does so once, so it waits for a reload that is going on.
        guard !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        while !Task.isCancelled, let connection, !connection.ended {
            if loading { try? await Task.sleep(for: .milliseconds(50)); continue }
            guard let next else { return }
            let mine = round
            await load(query: query, order: order, after: next, day: day, round: mine)
            // A reload in between threw this page away.
            if mine == round { return }
        }
    }

    public func isYesterday(_ now: Date = Date()) -> Bool {
        onlyToday && loaded && day != Self.midnight(now)
    }

    /// The rows of yesterday must not stand under the title of today.
    public func refreshAfterMidnight(now: Date = Date()) async {
        guard isYesterday(now) else { return }
        await reload(now: now)
    }

    func remove(_ key: ShelfItem.Key) {
        if loading || searching { removedWhileLoading.insert(key) }
        let count = items.count
        items.removeAll { $0.key == key }
        if items.count != count { regroupMedia() }
        hits[key] = nil
        noted.removeAll { $0.key == key }
    }

    /// Nothing of a service may stay on the screen when its connection ended.
    func removeAway() {
        // Its name may be known there only.
        if filter.source != base.source { filter = base }
        guard wanted.query.isEmpty else {
            // Also a row of this phone may show words from a note that belongs to the account there.
            round += 1
            (items, noted, hits, next, loaded, loading, searching) = ([], [], [:], nil, false, false, false)
            Task { await reload() }
            return
        }
        let count = items.count
        items.removeAll { $0.away != nil }
        if items.count != count { regroupMedia() }
        hits = hits.filter { !$0.key.isAway }
    }

    private func regroupMedia() {
        guard let mediaKind else { return }
        let groups = MediaIndex.remoteGroups(items, kind: mediaKind)
        mediaGeneration &+= 1
        media = (groups, MediaIndex.recent(groups, kind: mediaKind), mediaGeneration)
    }

    func clearMedia() {
        round += 1
        (items, media, loaded, loading, problem) = ([], nil, false, false, nil)
        removedWhileLoading.removeAll()
    }

    /// Publish one complete directory per refresh, even when an intermediate page adds no rows.
    public func loadMedia(refresh: Bool = false) async {
        guard mediaKind != nil, let connection, !connection.ended, !Task.isCancelled,
              refresh || !loaded || problem != nil else { return }
        round += 1
        let mine = round, asked = Date()
        loading = true
        problem = nil
        removedWhileLoading.removeAll()
        defer {
            if mine == round {
                loading = false
                removedWhileLoading.removeAll()
            }
        }

        var seen = Set<ShelfItem.Key>()
        var cursors: Set<String> = [""]
        var rows = [ShelfItem]()
        var after = ""
        do {
            while true {
                let page = try await connection.client.shelf(after: after, filter: base)
                guard mine == round, !connection.ended else { return }
                try Task.checkCancellation()
                rows += page.items.filter { seen.insert($0.key).inserted }
                guard rows.count <= 20_000 else { throw ReadingProblem.unreadable }
                guard let next = page.next, !next.isEmpty else { break }
                // Use the same limits as Guests, and never publish a partial directory.
                guard cursors.count < 200, rows.count < 20_000,
                      cursors.insert(next).inserted else { throw ReadingProblem.unreadable }
                after = next
            }
            rows.removeAll { removedWhileLoading.contains($0.key) || !connection.stays($0) }
            connection.remember(rows, asked: asked)
            items = rows
            loaded = true
            regroupMedia()
        } catch {
            guard mine == round, !connection.ended else { return }
            if let reading = error as? ReadingProblem, reading.hidesContent || reading.endsSession {
                let expired = items.map(\.key)
                clearMedia()
                for key in expired { connection.forget(key) }
            } else if error is CancellationError || Task.isCancelled { return }
            problem = MobileSession.message(error)
            await connection.session?.check(error, from: connection)
        }
    }

    /// Whether the list is the answer to this search, and no other one is on its way.
    public func answers(_ query: String) -> Bool { loaded && problem == nil && self.query == query && wanted.query == query }

    /// Nothing holds the words that stand in the search field.
    var foundNothing: Bool { loaded && !query.isEmpty && query == wanted.query && items.isEmpty && noted.isEmpty }

    @ObservationIgnored private var again: Task<Void, Never>?

    /// Looks again for words that stood nowhere, because what has just come may hold them. Many articles that come together count once.
    func lookAgain() {
        guard again == nil, !wanted.query.isEmpty else { return }
        again = Task { [weak self] in
            // Also until a search ends that began before the article came.
            repeat { try? await Task.sleep(for: .seconds(1)) } while self?.connection?.ended == false && (self?.loading == true || self?.searching == true)
            self?.again = nil
            if self?.foundNothing == true, self?.connection?.ended == false { await self?.reload() }
        }
    }

    /// Whether the rows stand under their days, as opposed to names and results of a search.
    public var hasDays: Bool { order != .name && query.isEmpty }

    /// The moment that decides the place of a row.
    public func moment(of item: ShelfItem) -> Int { order == .published ? item.published ?? item.updated : item.updated }

    /// Only the main All tab. Global search, category directories, and the
    /// source reader must keep their own complete copy of the results.
    private func visibleRows(_ rows: [ShelfItem], in connection: Connection) async -> [ShelfItem] {
        guard self === connection.shelf else { return rows }
        if connection.isLocal, let library = connection.session?.library {
            return await library.excludingMediaOverviews(rows)
        }
        return rows.filter { !Gatherings.remoteSummary($0) }
    }

    public func visibleOffline(_ entries: [OfflineShelf.Entry]) -> [OfflineShelf.Entry] {
        guard self === connection?.shelf else { return entries }
        return entries.filter { $0.mediaOverview != true }
    }

    private func load(query: String, order: ShelfOrder, after: String, day: Int, round: Int) async {
        guard let connection, !connection.ended else { return }
        if after.isEmpty, canIndexLocally, query.isEmpty, loaded, items.count > 100, self.order == order {
            return await replaceCatalog(connection, order: order, round: round)
        }
        let asked = Date(), guests = referenceClient == nil ? connection.guests : nil
        let client = referenceClient ?? connection.client
        loading = true
        problem = nil
        accessLost = false
        if after.isEmpty {
            searching = false
            removedWhileLoading.removeAll()
        }
        do {
            let page = try await client.shelf(query: query, after: after, filter: filter, order: order)
            var rows = await visibleRows(page.items, in: connection)
            var following = page.next
            var visited = Set([after])
            // Something arrived in the library of this phone while the person was further down. The place must not be lost.
            let shown = after.isEmpty && connection.isLocal && loaded && query == self.query && order == self.order ? items.count : 0
            // A whole page may be overviews. Advance to real material without
            // fetching the whole remote library or looping on a repeated cursor.
            while rows.count < shown || (self === connection.shelf && rows.isEmpty && visited.count <= 8) {
                guard let cursor = following, !cursor.isEmpty, round == self.round,
                      !connection.ended, !Task.isCancelled else { break }
                guard visited.insert(cursor).inserted else { following = nil; break }
                let more = try await client.shelf(query: query, after: cursor, filter: filter, order: order)
                rows += await visibleRows(more.items, in: connection)
                following = more.next
            }
            guard round == self.round else { return }
            guard !connection.ended else { return loading = false }
            // The service may have gone since. Nothing of it may come back.
            rows.removeAll { removedWhileLoading.contains($0.key) || !connection.stays($0) }
            // Whoever asked for it does not want it any more.
            if after.isEmpty { try Task.checkCancellation() }
            if after.isEmpty {
                items = []
                cursors = []
                (self.query, self.order, self.day) = (query, order, day)
                hits = places(page, isWhole: connection.guests === guests)
                (noted, unlisted) = ([], 0)
                isCut = page.isCut == true
            }
            connection.remember(rows, asked: asked)
            var known = Set(items.map(\.key))
            items += rows.filter { known.insert($0.key).inserted }
            // A repeated cursor would go round for ever.
            next = following.flatMap { cursors.insert($0).inserted ? $0 : nil }
            loaded = true
            loading = false
            if after.isEmpty, !query.isEmpty, let guests, connection.guests === guests { return await searchThere(query, order, guests, connection, round) }
            // The notes of this phone are asked only about everything, because nobody knows whether an unknown article fits a filter.
            guard after.isEmpty, !connection.isLocal, filter == ShelfFilter(), !query.isEmpty else { return }
            searching = true
            let own = await connection.notes(with: SearchWords(query))
            guard round == self.round else { return }
            searching = false
            guard let own else { return }
            hits = own.hits
            noted = own.items.filter { !removedWhileLoading.contains($0.key) && (self !== connection.shelf || !Gatherings.remoteSummary($0)) }
            unlisted = own.left
        } catch {
            guard round == self.round else { return }
            loading = false
            guard !(error is CancellationError), !Task.isCancelled else {
                // Otherwise the next refresh would bring back words that nobody sees any more.
                wanted = (self.query, self.order)
                return
            }
            if let reason = error as? ReadingProblem, reason.hidesContent || reason.endsSession {
                accessLost = true
                (items, noted, hits, next, loaded, searching) = ([], [], [:], nil, false, false)
            }
            problem = MobileSession.message(error)
            await connection.session?.check(error, from: connection)
        }
    }

    private func places(_ page: ShelfPage, isWhole: Bool) -> [ShelfItem.Key: ShelfHit] {
        Dictionary((page.hits ?? []).map { (ShelfItem.Key(listed: $0.id), $0) }.filter { isWhole || !$0.0.isAway }) { $1 }
    }

    /// The words may stand in texts that only the service has. What this phone found is on the screen meanwhile.
    private func searchThere(_ query: String, _ order: ShelfOrder, _ guests: Guests, _ connection: Connection, _ round: Int) async {
        searching = true
        defer { if round == self.round { searching = false } }
        do {
            let found = try await guests.search(query)
            guard round == self.round, connection.guests === guests, !found.names.isEmpty else { return }
            let page = try await connection.client.shelf(query: query, filter: filter, order: order, also: found.names)
            guard round == self.round, connection.guests === guests else { return }
            let rows = await visibleRows(page.items, in: connection)
            guard round == self.round, !connection.ended, connection.guests === guests else { return }
            var seen = Set<ShelfItem.Key>()
            items = rows.filter { !removedWhileLoading.contains($0.key) && connection.stays($0) && seen.insert($0.key).inserted }
            connection.know(items)
            (hits, isCut) = (places(page, isWhole: true), page.isCut == true || found.isCut)
        } catch {
            guard round == self.round, connection.guests === guests, !(error is CancellationError), !Task.isCancelled else { return }
            problem = "没有搜索 \(guests.name) 上的正文。" + MobileSession.message(error)
            await guests.service.session?.check(error, from: guests.service)
        }
    }
}
