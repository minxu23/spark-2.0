import Foundation
import Observation
import SparkCore

/// What the connected service adds to the lists of this phone.
///
/// Only the lists are joined. What lies here is the list of the service, in memory, and it goes with the connection.
/// An article that both have stands there once. The rules are in `docs/产品规格/手机版新界面.md`.
@MainActor @Observable public final class Guests {
    /// What the service has of an article that is on this phone. The latest comes first.
    struct Twin: Sendable {
        let rows: [ShelfItem]
        /// Those with another text. All stay, and the person can choose.
        let differing: [ShelfItem]
        /// One of the person's own that was changed after the one of this phone.
        let later: ShelfItem?
    }

    /// An article that is not on this phone, and the same one of other people.
    struct Alone: Sendable {
        let row: ShelfItem
        var others = [ShelfItem]()
    }

    /// Which articles are the same.
    struct Meld: Sendable {
        let id = UUID()
        /// By the names of this phone.
        let twins: [String: Twin]
        /// By `ShelfItem.Key.name`.
        let guests: [String: Alone]
        /// Every name that belongs to an article, for each of them.
        let groups: [ShelfItem.Key: [ShelfItem.Key]]

        private init(_ twins: [String: Twin], _ guests: [String: Alone], _ groups: [ShelfItem.Key: [ShelfItem.Key]]) { (self.twins, self.guests, self.groups) = (twins, guests, groups) }

        init(twins: [String: Twin] = [:], guests: [String: Alone] = [:]) {
            (self.twins, self.guests) = (twins, guests)
            let all = twins.map { id, twin in [ShelfItem.Key(kind: .doc, id: id)] + twin.rows.map(\.key) } + guests.values.map { [$0.row.key] + $0.others.map(\.key) }
            groups = all.reduce(into: [:]) { result, group in if group.count > 1 { for key in group { result[key] = group } } }
        }

        func without(_ key: ShelfItem.Key) -> Meld {
            func rest(_ rows: [ShelfItem]) -> [ShelfItem] { rows.filter { $0.key != key } }
            // Only what belongs to it is touched, as many may go one after another.
            var (twins, guests, groups) = (twins, guests, groups)
            let names = groups[key] ?? [key], left = names.filter { $0 != key }
            for name in names { groups[name] = left.count > 1 && name != key ? left : nil }
            if let id = names.first(where: { !$0.isAway })?.id, let twin = twins[id] {
                let rows = rest(twin.rows)
                twins[id] = rows.isEmpty ? nil : Twin(rows: rows, differing: rest(twin.differing), later: twin.later?.key == key ? nil : twin.later)
            }
            for name in names {
                guard let one = guests.removeValue(forKey: name.name) else { continue }
                let rows = rest([one.row] + one.others)
                if let first = rows.first { guests[first.key.name] = Alone(row: first, others: Array(rows.dropFirst())) }
                break
            }
            return Meld(twins, guests, groups)
        }
    }

    /// What the person did on this phone with an article of the service. It stands before what the service says.
    struct Choice: Sendable {
        let read, starred, later: Bool?
        let state: LocalLibrary.State
    }

    /// What the lists of the library need, unchanged while they are read elsewhere.
    struct Snapshot: Sendable {
        let meld: Meld
        /// By `ShelfItem.Key.name`.
        let choices: [String: Choice]
        /// Their texts can be read now.
        let isReachable: Bool
        let now: Int
    }

    public let service: Connection
    private weak var local: Connection?
    private let library: LocalLibrary

    public private(set) var loading = false
    /// When the whole list came last.
    public private(set) var last: Date?
    public private(set) var problem: String?
    private(set) var meld = Meld()
    /// When this phone was here before. Nil the first time, and where the service does not say it.
    public private(set) var since: Int?
    /// How many of the person's own articles the service has, and how many of them came or changed since then.
    public private(set) var tally: (all: Int, new: Int) = (0, 0)
    /// Everything the person may read there, by its name in the lists of this phone.
    @ObservationIgnored private var rows = [ShelfItem.Key: ShelfItem]() { didSet { generation += 1 } }
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private(set) var isGone = false
    /// What went away while the list was being read.
    @ObservationIgnored private var withdrawn = [ShelfItem.Key: Int]()
    @ObservationIgnored private var withdrawals = 0

    /// Short, as it stands beside other words.
    public var name: String { service.service == .cloud ? "Cloud" : "Team" }

    /// Seconds that a list counts as new.
    private static let fresh = 60.0
    /// A list that never ends must not go on for ever.
    private static let pages = 200
    /// More than anybody has. The memory of the phone must not be filled.
    private static let most = 20_000
    /// Pages of a search.
    private static let searched = 5
    /// The end of the year 9999.
    private static let lastMoment = 253_402_300_799
    /// From this length on a beginning may have been shortened.
    private nonisolated static let cut = 158

    init(_ service: Connection, local: Connection, library: LocalLibrary) { (self.service, self.local, self.library) = (service, local, library) }

    /// Nothing of the service stays, also not what is still on its way.
    func stop() {
        isGone = true
        reading?.cancel()
        (rows, meld, loading, since, tally) = ([:], Meld(), false, nil, (0, 0))
    }

    /// Reads the whole list again, unless that was done a moment ago. With `anew` one that is on its way is not enough.
    func refresh(always: Bool = true, anew: Bool = false) async {
        if anew, let reading { await reading.value }
        guard !isGone, always || problem != nil || last.map({ Date().timeIntervalSince($0) > Self.fresh }) ?? true else { return }
        if let reading { return await reading.value }
        let task = Task {
            await load()
            reading = nil
        }
        reading = task
        await task.value
    }

    private func load() async {
        loading = true
        // A search that began before may still bring them.
        let earlier = withdrawals, before = Set(rows.keys)
        var isWhole = false
        let asked = Date()
        var found = [ShelfItem.Key: ShelfItem](), cursors = Set<String>(), after = ""
        func read() async throws -> String? {
            let page = try await service.client.shelf(after: after)
            guard !isGone else { throw CancellationError() }
            service.remember(page.items, asked: asked)
            for item in page.items.compactMap(shown) where withdrawn[item.key, default: 0] <= earlier { found[item.key] = item }
            return page.next
        }
        if service.info.library?.visits == true, service.canWrite, let known = try? await service.writer.visit(), !isGone { since = known }
        do {
            for page in 1...Self.pages {
                let next = try await read()
                if page == 1, next != nil {
                    // The newest are there at once. What is missing now is only known when all have come.
                    rows.merge(found) { $1 }
                    await local?.refreshLists()
                    guard !isGone else { return }
                }
                isWhole = next == nil
                guard let next, found.count < Self.most, cursors.insert(next).inserted else { break }
                after = next
            }
            if !cursors.isEmpty {
                // What changed meanwhile went to the front, past the place that was being read.
                after = ""
                _ = try await read()
            }
            rows = found.filter { withdrawn[$0.key, default: 0] <= earlier }
            withdrawn = withdrawn.filter { $0.value > earlier }
            await join()
            guard !isGone else { return }
            // What is not listed any more was taken back or trashed. It leaves the searches and the open pages too.
            if isWhole { for key in before.subtracting(rows.keys) { withdraw(key) } }
            (loading, problem, last) = (false, nil, Date())
            // 「今天」 tells how many episodes are being worked on.
            if service.hasTasks { Task { await service.tasks.load() } }
            await local?.refreshLists()
        } catch {
            guard !isGone else { return }
            loading = false
            guard !(error is CancellationError) else { return }
            problem = MobileSession.message(error)
            await service.session?.check(error, from: service)
        }
    }

    /// The row as the lists of this phone show it. Nil for a name that they cannot use.
    private func shown(_ item: ShelfItem) -> ShelfItem? {
        guard !item.id.isEmpty, !item.id.contains(where: \.isWhitespace) else { return nil }
        var item = item
        // Nothing real is that late, and the days of the lists cannot be counted with it.
        item.updated = min(max(0, item.updated), Self.lastMoment)
        item.away = item.owner != service.info.member ? .shared : item.category == "报告" ? .report : .own
        return item
    }

    /// Finds out again which articles are the same, after one came, went or changed.
    func join() async {
        let now = generation
        guard let new = try? await library.meld(Array(rows.values), service.session?.librarySync?.links() ?? [:], member: service.info.member) else { return }
        guard !isGone, now == generation else { return }
        meld = new
        let since = since
        guard let count = try? await library.cloudTally(new, since: since), !isGone, meld.id == new.id else { return }
        tally = count
    }

    func row(_ key: ShelfItem.Key) -> ShelfItem? { rows[key] }

    /// The other names of the same article.
    func others(_ key: ShelfItem.Key) -> [ShelfItem.Key] { (meld.groups[key] ?? []).filter { $0 != key } }

    /// One that another device handed over may be missing on the list.
    func learn(_ item: ShelfItem) async {
        guard !isGone, let item = shown(item), rows[item.key] == nil else { return }
        rows[item.key] = item
        await local?.refreshLists()
    }

    private func withdraw(_ key: ShelfItem.Key) {
        local?.withdraw(key)
        guard let page = service.pages[key.there] else { return }
        guard page.isOpen else { return page.hide() }
        // Whoever reads it now gets the answer of the service. Without one it may not stay, as nobody would ask again.
        Task {
            await page.open()
            if page.problem != nil { page.hide() }
        }
    }

    /// The service does not let the person read it any more.
    func forget(_ key: ShelfItem.Key) {
        let away = key.away
        withdrawals += 1
        withdrawn[away] = withdrawals
        // Also when the list lost it before, as a search may still show it.
        local?.withdraw(away)
        guard rows.removeValue(forKey: away) != nil else { return }
        // Until the lists are read again.
        meld = meld.without(away)
        // It left the screen already. When many go, the lists are not read again for each.
        guard settling == nil else { return }
        settling = Task {
            try? await Task.sleep(for: .milliseconds(200))
            settling = nil
            await local?.refreshLists()
        }
    }

    /// They came out of the trash. A list that is being read may lack them.
    func welcomeBack(_ ids: [String]) { for id in ids { withdrawn[ShelfItem.Key(kind: .doc, id: id, isAway: true)] = nil } }

    /// The names of what the service finds in its texts, and whether there is more.
    func search(_ query: String) async throws -> (names: Set<String>, isCut: Bool) {
        let asked = Date()
        var items = [ShelfItem](), after: String? = ""
        for _ in 0..<Self.searched {
            guard let place = after else { break }
            let page = try await service.client.shelf(query: query, after: place)
            guard !isGone else { throw CancellationError() }
            items += page.items
            after = page.next == place ? nil : page.next
        }
        service.remember(items, asked: asked)
        let found = items.compactMap(shown).filter { withdrawn[$0.key] == nil }, new = found.filter { rows[$0.key] == nil }
        if !new.isEmpty {
            for item in new { rows[item.key] = item }
            await join()
        }
        return (Set(found.map(\.key.name)), after != nil)
    }

    var snapshot: Snapshot {
        let choices = service.store.all.reduce(into: [String: Choice]()) { result, item in
            let record = item.value
            result[item.key.away.name] = Choice(read: record.read?.value, starred: record.starred?.value, later: record.later?.value, state: record.state)
        }
        return Snapshot(meld: meld, choices: choices, isReachable: problem == nil && last != nil && !service.unconfirmed && service.session?.isOffline != true, now: Int(Date().timeIntervalSince1970))
    }

    /// Whether two beginnings may be of the same text. This phone and the service shorten them in their own ways.
    nonisolated static func agree(_ one: String, _ other: String) -> Bool {
        let all = [one, other].map { (whole: $0, bare: $0.replacing(/原网页：\S*|[\s…]+/, with: "")) }.sorted { $0.bare.count < $1.bare.count }, short = all[0], long = all[1]
        // A short text that merely begins alike is another one, such as the teaser of an article.
        return short.bare == long.bare || (short.whole.hasSuffix("…") || short.whole.count >= cut) && !short.bare.isEmpty && long.bare.hasPrefix(short.bare)
    }
}

extension ShelfItem {
    /// As the service itself names it.
    public var there: ShelfItem {
        var item = self
        item.away = nil
        return item
    }
}

extension LocalLibrary {
    /// The articles of this phone together with those that only a service has.
    final class Joined {
        let meld: Guests.Meld
        /// The rows of the service that a list shows instead of one of this phone, by the name in `all`.
        let rows: [String: ShelfItem]
        private let all: [String: Entry]
        /// From a name on the service to the one in `all`.
        let names: [String: String]
        /// Articles that others shared, also when this phone has its own copy.
        let shared: Set<String>
        private var ordered = [ShelfOrder: [Entry]]()
        /// The meetings that are shown under another name, and the second copies of their talks, which no list shows.
        private var merged = [String: String](), hidden = Set<String>()

        init(_ entries: [String: Entry], _ meld: Guests.Meld) {
            self.meld = meld
            var rows = meld.guests.mapValues(\.row), all = entries.filter { !$0.value.archived }, names = [String: String](), shared = Set<String>()
            for (id, twin) in meld.twins where all[id] != nil {
                for row in twin.rows { names[row.key.name] = id }
                if twin.rows.contains(where: { $0.away == .shared }) { shared.insert(id) }
                if all[id]?.role == nil, let role = twin.rows.lazy.compactMap(Gatherings.written).first { all[id]!.role = role.rawValue }
                // Older downloads may predate shelf durations. Use only the matching job
                // while connected, without changing the saved article or its revision.
                if all[id]?.origin == LibrarySync.episodes, (all[id]?.seconds ?? 0) <= 0,
                   let job = twin.rows.first(where: { $0.kind == .job && LibrarySync.name(ofEpisode: $0.id) == id }),
                   let seconds = job.seconds, seconds > 0 {
                    all[id]?.seconds = seconds
                }
                guard var later = twin.later else { continue }
                later.away = .version
                rows[id] = later
                (all[id]!.title, all[id]!.updated) = (later.title, later.updated)
            }
            for (name, one) in meld.guests {
                let row = one.row
                all[name] = Entry(id: name, title: row.title, rev: row.rev, created: row.updated, updated: row.updated, category: row.category ?? "", source: row.source ?? "",
                                  summary: row.summary ?? "", link: row.link, published: row.published, author: row.author, seconds: row.seconds)
                (all[name]!.track, all[name]!.number) = (row.track.flatMap { $0.isEmpty ? nil : $0 }, row.number)
                all[name]!.role = Gatherings.written(row)?.rawValue
                for each in [row] + one.others { names[each.key.name] = name }
                if ([row] + one.others).contains(where: { $0.away == .shared }) { shared.insert(name) }
            }
            (self.rows, self.all, self.names, self.shared) = (rows, all, names, shared)
        }

        subscript(_ name: String) -> Entry? { all[name].map(shown) }

        private func shown(_ entry: Entry) -> Entry {
            guard entry.category == "会议", let name = merged[entry.source] else { return entry }
            var entry = entry
            entry.source = name
            return entry
        }

        /// Whether it is somebody else's, and the person has none of it.
        func isOfOthers(_ name: String) -> Bool { meld.guests[name]?.row.away == .shared }

        /// Whether the text lies only on the service.
        func isAway(_ name: String) -> Bool { meld.guests[name] != nil }

        func present(by order: ShelfOrder) -> [Entry] {
            // The unread ones are told apart later, because what was read changes far more often than the articles.
            let order = order == .unread ? .newest : order
            let known = ordered[order] ?? sorted(by: order)
            return merged.isEmpty ? known : known.filter { !hidden.contains($0.id) }.map(shown)
        }

        private func sorted(by order: ShelfOrder) -> [Entry] {
            let sorted = all.values.map { (rank: Rank($0, by: order), entry: $0) }.sorted { $0.rank.goesBefore($1.rank, by: order) }.map(\.entry)
            ordered[order] = sorted
            return sorted
        }

        /// Shows the meetings of `merged` as one, and each of its talks once. Nothing of the library changes. A copy that
        /// has marks or notes of its own stays in the lists, so that they can be found; what was read, starred or put
        /// off on a hidden copy counts for the one that is shown.
        func merge(_ merged: [String: String], _ states: inout [String: State]) {
            (self.merged, hidden) = (merged, [])
            guard !merged.isEmpty else { return }
            let names = Set(merged.values)
            let talks = all.values.filter { $0.category == "会议" && (merged[$0.source] != nil || names.contains($0.source)) }
            for copies in Dictionary(grouping: talks, by: { (merged[$0.source] ?? $0.source) + "\n" + Gatherings.said($0.title).title }).values {
                // A title that one of the two has twice over is two talks.
                guard Set(copies.map(\.source)).count > 1 else { continue }
                func notes(_ entry: Entry) -> Int { states[entry.id]?.notes ?? 0 }
                let ordered = copies.sorted { (-notes($0), merged[$0.source] == nil ? 0 : 1, $0.id) < (-notes($1), merged[$1.source] == nil ? 0 : 1, $1.id) }
                let kept = ordered[0].id
                for copy in ordered.dropFirst() {
                    guard let other = states[copy.id] else { if notes(copy) == 0 { hidden.insert(copy.id) }; continue }
                    var state = states[kept] ?? State()
                    (state.read, state.starred, state.later) = (state.read || other.read, state.starred || other.starred, state.later || other.later)
                    state.opened = [state.opened, other.opened].compactMap { $0 }.max()
                    state.tags += other.tags.filter { !state.tags.contains($0) }
                    states[kept] = state
                    if other.notes == 0 { hidden.insert(copy.id) }
                }
            }
        }

        /// What was read, marked or noted on either side counts for both.
        func states(_ own: [String: State], _ choices: [String: Guests.Choice]) -> [String: State] {
            var both = own
            func add(_ row: ShelfItem, to name: String) {
                let choice = choices[row.key.name], old = both[name] ?? State()
                var new = choice?.state ?? State()
                (new.read, new.starred, new.later) = (old.read || choice?.read ?? row.read ?? false, old.starred || choice?.starred ?? row.starred ?? false,
                                                      old.later || choice?.later ?? row.later ?? false)
                // The marks that both have are the same ones.
                let marks = new.marks.filter { mark in !old.marks.contains { $0.id == mark.id || !$0.quote.isEmpty && $0.quote == mark.quote && $0.note == mark.note } }
                let listed = max(0, (row.notes ?? 0) - new.notes)
                new.more = max(old.more, max(0, listed - old.marks.count))
                new.marks = old.marks + marks
                if new.reflection.isEmpty || old.reflection == new.reflection { new.reflection = old.reflection } else if !old.reflection.isEmpty { new.reflection = old.reflection + "\n" + new.reflection }
                new.opened = [old.opened, new.opened].compactMap { $0 }.max()
                new.accounts.formUnion(old.accounts)
                new.tags = old.tags + new.tags.filter { !old.tags.contains($0) }
                both[name] = new
            }
            for (id, twin) in meld.twins { for row in twin.rows { add(row, to: id) } }
            for (name, one) in meld.guests { for row in [one.row] + one.others { add(row, to: name) } }
            return both
        }

        func row(_ entry: Entry, _ state: State?) -> [String: Any] {
            var row = LocalLibrary.row(entry, state, as: rows[entry.id])
            // The row of a service names the meeting as the service knows it.
            if row["category"] as? String == "会议", let source = row["source"] as? String, let name = merged[source] { row["source"] = name }
            return row
        }
    }

    /// Without any service.
    var alone: Joined {
        if let own { return own }
        let new = Joined(entries, Guests.Meld())
        own = new
        return new
    }

    func lists(_ own: [String: State], _ there: Guests.Snapshot?) -> (Joined, [String: State]) {
        let lists: Joined
        var states = own
        if let there {
            lists = joined?.meld.id == there.meld.id ? joined! : Joined(entries, there.meld)
            joined = lists
            states = lists.states(own, there.choices)
        } else {
            lists = alone
        }
        lists.merge(Introductions.read(root).merged, &states)
        return (lists, states)
    }

    /// The rows of these articles as the lists show them, whichever of their names is asked for. One that is gone is left out.
    func listed(_ keys: [ShelfItem.Key], _ own: [String: State], _ there: Guests.Snapshot?) throws -> [ShelfItem.Key: ShelfItem] {
        try load()
        let (lists, states) = lists(own, there)
        return keys.reduce(into: [:]) { result, key in
            guard let entry = (key.isAway ? lists.names[key.name] : key.id).flatMap({ lists[$0] }) else { return }
            result[key] = item(entry, lists, states)
        }
    }

    func item(_ entry: Entry, _ lists: Joined, _ states: [String: State]) -> ShelfItem? {
        (try? JSONSerialization.data(withJSONObject: lists.row(entry, states[entry.id]))).flatMap { try? JSONDecoder().decode(ShelfItem.self, from: $0) }
    }

    /// What 「推荐」 chooses.
    func picks(_ own: [String: State], without: Set<ShelfItem.Key>, _ there: Guests.Snapshot?) throws -> [Pick] {
        try load()
        let (lists, states) = lists(own, there), all = lists.present(by: .newest).filter { !["报告", "简报"].contains($0.category) }
        let chosen = Picks(all.map { entry in
            let row = lists.rows[entry.id], key = row?.key ?? ShelfItem.Key(kind: .doc, id: entry.id)
            // Without the service nobody could open it.
            let isReady = (row == nil ? entry.page == nil : there?.isReachable == true) && entry.category != "随手记" && !without.contains(key)
            return Picks.Article(id: entry.id, category: entry.category, source: entry.source, updated: entry.updated, isReady: isReady, state: states[entry.id] ?? State(),
                                 isGift: row?.away == .shared && there.map { $0.now - entry.updated < 7 * 86_400 } == true)
        }).choose()
        return chosen.compactMap { id, reason in lists[id].flatMap { item($0, lists, states) }.map { Pick(item: $0, reason: reason) } }
    }

    /// The same page, and for an episode also the same title, because a show may have one page for all of them.
    private func address(_ link: String?, _ category: String?, _ title: String) -> String? {
        // What the person or a model wrote only mentions pages.
        guard let link, !link.isEmpty, !["随手记", "报告", "简报"].contains(category) else { return nil }
        let identity = identities[link] ?? LinkText.identity(link)
        identities[link] = identity
        // Asked of the bare address, as many feeds add marks of advertising or a place to the one of their site.
        let isSite = URLComponents(string: identity).map {
            $0.host != nil && ["", "/"].contains($0.percentEncodedPath) && ($0.percentEncodedQuery ?? "").isEmpty && ($0.percentEncodedFragment ?? "").isEmpty
        } == true
        // Some feeds name only their site, whatever the article.
        return !identity.hasPrefix("video:") && (["播客", "会议"].contains(category) || isSite) ? (isSite && identity.last == "/" ? String(identity.dropLast()) : identity) + "\n" + title : identity
    }

    /// Two places of one page may hold two articles, such as the parts of a weekly.
    private static func areParts(_ one: (link: String?, title: String), _ other: (link: String?, title: String)) -> Bool {
        func place(_ link: String?) -> String? { link.flatMap { $0.split(separator: "#", maxSplits: 1).dropFirst().first.map(String.init) } }
        guard one.title != other.title, let first = place(one.link), let second = place(other.link) else { return false }
        return first != second
    }

    /// When an article went to the trash. Its entry was written then, and hardly ever since.
    private func buried(_ id: String) -> Int {
        let path = folder(id).appending(path: "entry.json").path
        return ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970) } ?? 0
    }

    /// Whether the service has other words since the article went to the trash here.
    private func hasChanged(_ row: ShelfItem, since link: LibrarySync.Link?, _ id: String) -> Bool {
        guard let link else { return row.updated > buried(id) }
        // An older service does not say which revision brought the text. Only its time tells then.
        return row.rev > link.rev && (row.title != entries[id]?.title || row.textRev.map { $0 > link.rev } ?? (row.updated > buried(id)))
    }

    /// Which rows of the service are articles that this phone has too. `links` are those that were synced.
    func meld(_ rows: [ShelfItem], _ links: [String: LibrarySync.Link], member: String) throws -> Guests.Meld {
        try load()
        var places = [String: [String]](), trash = [String: [String]]()
        for entry in entries.values {
            guard let address = address(entry.link, entry.category, entry.title) else { continue }
            // An episode that was downloaded and thrown away here is still there.
            if entry.archived, entry.origin == LibrarySync.episodes { continue }
            if entry.archived { trash[address, default: []].append(entry.id) } else { places[address, default: []].append(entry.id) }
        }
        let known = Dictionary(links.map { ($0.value.remote, $0.key) }) { first, _ in first }
        let addresses = rows.reduce(into: [ShelfItem.Key: String]()) { $0[$1.key] = address($1.link, $1.category, $1.title) }
        // An address that several articles have says nothing about any of them.
        var counts = [String: Int]()
        func owned(_ row: ShelfItem, _ address: String) -> String { (row.owner ?? "") + "\n" + address }
        for row in rows { if let address = addresses[row.key] { counts[owned(row, address), default: 0] += 1 } }

        var twins = [String: [ShelfItem]](), guests = [String: Guests.Alone](), leading = [String: String]()
        func isMine(_ row: ShelfItem) -> Bool { row.owner == member }
        for row in rows.sorted(by: { isMine($0) != isMine($1) ? isMine($0) : ($0.updated, $1.id) > ($1.updated, $0.id) }) {
            var id: String?
            if row.kind == .doc {
                // Another account of this person may have brought it there.
                id = isMine(row) ? known[row.id] ?? (entries[row.id] == nil ? nil : row.id) : entries[row.id]?.archived == false ? row.id : nil
            } else if case let entry? = entries[LibrarySync.name(ofEpisode: row.id)], entry.origin == LibrarySync.episodes, !entry.archived {
                // This phone took it from there. Not every episode has an address that would tell.
                id = LibrarySync.name(ofEpisode: row.id)
            }
            if let id {
                if let entry = entries[id], !entry.archived { twins[id, default: []].append(row) }
                // The person took it away here. It comes back when it changes there, and sharing it does not count as that.
                else if hasChanged(row, since: links[id], id) { guests[row.key.name] = .init(row: row) }
                continue
            }
            let address = addresses[row.key].flatMap { counts[owned(row, $0)] == 1 ? $0 : nil }
            func isPart(_ entry: Entry) -> Bool { Self.areParts((row.link, row.title), (entry.link, entry.title)) }
            if let address, let same = places[address] {
                if same.count == 1, !isPart(entries[same[0]]!) { twins[same[0], default: []].append(row); continue }
            } else if let address, let gone = trash[address]?.filter({ !isPart(entries[$0]!) }), isMine(row), row.updated <= gone.map(buried).max() ?? 0 { continue }
            if let address, let name = leading[address], case let first = guests[name]!.row, !Self.areParts((row.link, row.title), (first.link, first.title)) { guests[name]!.others.append(row); continue }
            guests[row.key.name] = .init(row: row)
            if let address { leading[address] = row.key.name }
        }
        return Guests.Meld(twins: twins.reduce(into: [:]) { result, item in
            let entry = entries[item.key]!, latest = item.value.sorted { ($0.updated, $1.id) > ($1.updated, $0.id) }
            let link = links[item.key].flatMap { link in latest.contains { $0.id == link.remote } ? link : nil }
            let differing = latest.filter { row in
                let isSame = row.title == entry.title && Guests.agree(row.summary ?? "", entry.summary)
                guard let link, row.id == link.remote, isMine(row) else { return !isSame }
                // An older service does not say which revision brought the text.
                return !link.settles && (entry.rev > link.own || row.rev > link.rev && (row.title != entry.title || row.textRev.map { $0 > link.rev } ?? !isSame))
            }
            // What somebody else shares never takes the place of the person's own.
            result[item.key] = Guests.Twin(rows: latest, differing: differing, later: differing.first { isMine($0) && $0.updated > entry.updated })
        }, guests: guests)
    }
}
