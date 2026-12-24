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
    public private(set) var loading = false
    /// The first page has arrived, so an empty list means that there is nothing.
    public private(set) var loaded = false
    public private(set) var problem: String?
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
    private var start = 0

    init(onlyToday: Bool, base: ShelfFilter = ShelfFilter()) {
        self.onlyToday = onlyToday
        self.base = base
        filter = base
    }

    /// Local midnight, as the service only knows moments.
    static func midnight(_ now: Date = Date(), calendar: Calendar = .current) -> Int {
        Int(calendar.startOfDay(for: now).timeIntervalSince1970)
    }

    /// 「今天」 shows a week, day by day, as in Spark 1.0.
    static func week(_ now: Date = Date(), calendar: Calendar = .current) -> Int {
        midnight(calendar.date(byAdding: .day, value: -6, to: now) ?? now, calendar: calendar)
    }

    /// Reads the first page. The current list stays until the new one arrives.
    public func reload(query: String? = nil, order: ShelfOrder? = nil, now: Date = Date()) async {
        round += 1
        wanted = (query ?? wanted.query, connection?.isLocal == true && !onlyToday ? order ?? wanted.order : .newest)
        await load(query: wanted.query, order: wanted.order, after: "", start: onlyToday ? Self.week(now) : 0, round: round)
    }

    /// Rows of the earlier choice leave at once, so they never stand under the new one.
    public func choose(_ filter: ShelfFilter) async {
        guard filter != self.filter else { return }
        self.filter = filter
        (items, noted, next, loaded) = ([], [], nil, false)
        await reload()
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
            await load(query: query, order: order, after: next, start: start, round: mine)
            // A reload in between threw this page away.
            if mine == round { return }
        }
    }

    public func isYesterday(_ now: Date = Date()) -> Bool {
        onlyToday && loaded && start != Self.week(now)
    }

    /// Yesterday's list must not stay under the title of today.
    public func refreshAfterMidnight(now: Date = Date()) async {
        guard isYesterday(now) else { return }
        await reload(now: now)
    }

    func remove(_ key: ShelfItem.Key) {
        items.removeAll { $0.key == key }
        noted.removeAll { $0.key == key }
    }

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

    private func load(query: String, order: ShelfOrder, after: String, start: Int, round: Int) async {
        guard let connection, !connection.ended else { return }
        let asked = Date()
        loading = true
        problem = nil
        if after.isEmpty { searching = false }
        do {
            let page = try await connection.client.shelf(query: query, today: start, after: after, filter: filter, order: order)
            var rows = page.items, following = page.next
            // Something arrived in the library of this phone while the person was further down. The place must not be lost.
            let shown = after.isEmpty && connection.isLocal && loaded && query == self.query && start == self.start && order == self.order ? items.count : 0
            while rows.count < shown, let next = following, round == self.round {
                let more = try await connection.client.shelf(query: query, today: start, after: next, filter: filter, order: order)
                rows += more.items
                following = more.next == next ? nil : more.next
            }
            guard round == self.round else { return }
            guard !connection.ended else { return loading = false }
            // Whoever asked for it does not want it any more.
            if after.isEmpty { try Task.checkCancellation() }
            if after.isEmpty {
                items = []
                cursors = []
                (self.query, self.order, self.start) = (query, order, start)
                hits = Dictionary((page.hits ?? []).map { (.init(kind: .doc, id: $0.id), $0) }) { $1 }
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
            // The notes of this phone are asked only about everything, because nobody knows whether an unknown article fits a filter.
            guard after.isEmpty, !connection.isLocal, filter == ShelfFilter(), !query.isEmpty else { return }
            searching = true
            let own = await connection.notes(with: SearchWords(query))
            guard round == self.round else { return }
            searching = false
            guard let own else { return }
            (hits, noted, unlisted) = (own.hits, own.items, own.left)
        } catch {
            guard round == self.round else { return }
            loading = false
            guard !(error is CancellationError), !Task.isCancelled else {
                // Otherwise the next refresh would bring back words that nobody sees any more.
                wanted = (self.query, self.order)
                return
            }
            if (error as? ReadingProblem)?.hidesContent == true { (items, noted, next, loaded) = ([], [], nil, false) }
            problem = MobileSession.message(error)
            await connection.session?.check(error, from: connection)
        }
    }
}
