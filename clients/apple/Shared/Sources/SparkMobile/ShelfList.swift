import Foundation
import Observation
import SparkCore

/// A list the service sends page by page, newest first.
@MainActor @Observable public final class ShelfList {
    public let onlyToday: Bool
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
    private var start = 0

    init(onlyToday: Bool) { self.onlyToday = onlyToday }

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

    public func loadMore() async {
        guard !loading, let next else { return }
        await load(query: query, after: next, start: start, round: round)
    }

    /// Yesterday's list must not stay under the title of today.
    public func refreshAfterMidnight(now: Date = Date()) async {
        guard onlyToday, loaded, start != Self.midnight(now) else { return }
        await reload(now: now)
    }

    func remove(_ key: ShelfItem.Key) {
        items.removeAll { $0.key == key }
    }

    private func load(query: String, after: String, start: Int, round: Int) async {
        guard let connection, !connection.ended else { return }
        loading = true
        problem = nil
        do {
            let page = try await connection.client.shelf(query: query, today: start, after: after)
            guard round == self.round, !connection.ended else { return }
            if after.isEmpty {
                items = []
                cursors = []
                self.query = query
                self.start = start
            }
            var known = Set(items.map(\.key))
            items += page.items.filter { known.insert($0.key).inserted }
            // A repeated cursor would go round for ever.
            next = page.next.flatMap { cursors.insert($0).inserted ? $0 : nil }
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
