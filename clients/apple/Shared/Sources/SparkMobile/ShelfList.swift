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
    public var hasMore: Bool { next != nil }

    @ObservationIgnored weak var connection: Connection?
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

    /// Reads the first page. The current list stays until the new one arrives.
    public func reload(query: String? = nil, now: Date = Date()) async {
        round += 1
        let wanted = query ?? self.query
        await load(query: wanted, after: "", start: onlyToday ? Self.midnight(now) : 0, round: round)
    }

    /// Rows of the earlier choice leave at once, so they never stand under the new one.
    public func choose(_ filter: ShelfFilter) async {
        guard filter != self.filter else { return }
        self.filter = filter
        (items, next, loaded) = ([], nil, false)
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
            await load(query: query, after: next, start: start, round: mine)
            // A reload in between threw this page away.
            if mine == round { return }
        }
    }

    public func isYesterday(_ now: Date = Date()) -> Bool {
        onlyToday && loaded && start != Self.midnight(now)
    }

    /// Yesterday's list must not stay under the title of today.
    public func refreshAfterMidnight(now: Date = Date()) async {
        guard isYesterday(now) else { return }
        await reload(now: now)
    }

    func remove(_ key: ShelfItem.Key) {
        items.removeAll { $0.key == key }
    }

    private func load(query: String, after: String, start: Int, round: Int) async {
        guard let connection, !connection.ended else { return }
        let asked = Date()
        loading = true
        problem = nil
        do {
            let page = try await connection.client.shelf(query: query, today: start, after: after, filter: filter)
            var rows = page.items, following = page.next
            // Something arrived in the library of this phone while the person was further down. The place must not be lost.
            let shown = after.isEmpty && connection.isLocal && loaded && query == self.query && start == self.start ? items.count : 0
            while rows.count < shown, let next = following, round == self.round {
                let more = try await connection.client.shelf(query: query, today: start, after: next, filter: filter)
                rows += more.items
                following = more.next == next ? nil : more.next
            }
            guard round == self.round else { return }
            guard !connection.ended else { return loading = false }
            if after.isEmpty {
                items = []
                cursors = []
                self.query = query
                self.start = start
            }
            connection.remember(rows, asked: asked)
            var known = Set(items.map(\.key))
            items += rows.filter { known.insert($0.key).inserted }
            // A repeated cursor would go round for ever.
            next = following.flatMap { cursors.insert($0).inserted ? $0 : nil }
            loaded = true
            loading = false
        } catch {
            guard round == self.round else { return }
            loading = false
            guard !(error is CancellationError), !Task.isCancelled else { return }
            if (error as? ReadingProblem)?.hidesContent == true { (items, next, loaded) = ([], nil, false) }
            problem = MobileSession.message(error)
            await connection.session?.check(error, from: connection)
        }
    }
}
