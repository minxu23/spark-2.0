import Foundation
import SparkCore

/// The lists of this phone while a service is connected. An article of the service is read, marked and kept there, and only shown here.
extension Connection {
    func welcome(_ new: Guests) {
        dismiss()
        guests = new
        Task { await refreshGuests() }
    }

    /// The connection ended. Whatever came from it leaves the screen at once.
    func dismiss() {
        guard let old = guests else { return }
        guests = nil
        old.stop()
        for list in allLists { list.removeAway() }
        picks?.removeAll { $0.item.away != nil }
        opened.removeAll { $0.key.isAway || $0.device != nil }
        if resumed?.item.away != nil { resumed = nil }
        begun.removeAll { $0.item.away != nil }
        passed = passed.filter { !$0.isAway }
        // Its sources have names too.
        let hadFacets = facets.value != nil || facets.loading
        facets.clear()
        Task {
            if hadFacets { await facets.load() }
            await refreshLists()
        }
    }

    /// One article is not there any more.
    func withdraw(_ key: ShelfItem.Key) {
        for list in allLists { list.remove(key) }
        picks?.removeAll { $0.item.key == key }
        opened.removeAll { $0.key == key }
        if resumed?.item.key == key { resumed = nil }
        begun.removeAll { $0.item.key == key }
    }

    /// Asks the service again for its list.
    public func refreshGuests(always: Bool = true, anew: Bool = false) async {
        guard let service = guests?.service else { return }
        if service.unconfirmed { await service.session?.recheck() }
        guard let guests, !guests.service.unconfirmed else { return }
        async let list: Void = guests.refresh(always: always, anew: anew)
        async let reading: Void = service.hasRecent ? service.reading.load() : ()
        _ = await (list, reading)
        await refreshResumed()
    }

    /// The lists that this service stands in.
    public var joint: Connection? {
        guard !isLocal, let local = session?.local, local.guests?.service === self else { return nil }
        return local
    }

    /// Moves on with every choice on either side.
    public var stamp: Int { store.stamp &+ (guests?.service.store.stamp ?? 0) }

    /// The one that keeps this article. Nil when that was the service and it is gone.
    public func host(_ key: ShelfItem.Key) -> Connection? { key.isAway ? guests?.service : self }

    /// Every name of the article, this one first.
    func names(_ key: ShelfItem.Key) -> [ShelfItem.Key] { [key] + (guests?.others(key) ?? []) }

    /// What this phone knows about an article under each of its names.
    func records(_ key: ShelfItem.Key) -> [ReadingRecord] { names(key).compactMap { host($0)?.store.record($0.there) } }

    /// Articles about the same thing as this page. Empty where nobody can say.
    public func related(to page: ReaderPage) async -> [Kin] {
        guard let host = page.connection, !host.ended else { return [] }
        if host.isLocal {
            guard let library = host.session?.library, let found = try? await library.openings(besides: page.item.id) else { return [] }
            let near = await Task.detached { Related.find(found.focus, found.others.map(LocalLibrary.opening)) }.value
            return near.compactMap { one in
                found.others.first { $0.id == one.id }.map {
                    Kin(item: ShelfItem(kind: .doc, id: $0.id, title: $0.title, rev: $0.rev, updated: $0.published ?? $0.updated, category: $0.category, source: $0.source), words: one.words)
                }
            }
        }
        guard host.info.library?.related == true, let found = try? await host.client.related(kind: page.item.kind, id: page.item.id), !host.ended else { return [] }
        let lists = host.joint
        var seen = Set((lists?.guests?.others(page.item.key.away) ?? []) + [page.item.key, page.item.key.away])
        return Array(found.compactMap { one -> Kin? in
            let reasons = one.words.filter(Related.useful)
            guard !reasons.isEmpty else { return nil }
            guard let lists, let guests = lists.guests else { return Kin(item: one.item, words: reasons) }
            // As the lists of this phone have it. What they don't show stays away here too.
            let key = one.item.key.away
            if let own = guests.others(key).first(where: { !$0.isAway }), !guests.isGone {
                return Kin(item: ShelfItem(kind: own.kind, id: own.id, title: one.item.title, rev: 0, updated: one.item.updated, category: one.item.category, source: one.item.source), words: reasons)
            }
            return guests.row(key).map { Kin(item: $0, words: reasons) }
        }.filter { seen.insert($0.item.key).inserted }.prefix(Related.most))
    }

    /// The article of this phone that a row stands for. Nil when only the service has it.
    public func localID(of item: ShelfItem) -> String? { names(item.key).first { !$0.isAway }?.id }

    // MARK: Choices

    static func bare(_ key: ShelfItem.Key) -> ShelfItem { ShelfItem(kind: key.kind, id: key.id, title: "", rev: 0, updated: 0) }

    func joined(_ item: ShelfItem) -> ShelfItem {
        guard guests != nil else { return item }
        var item = item.away == nil ? listed(item) : item
        let all = names(item.key).compactMap { key in host(key)?.alone(Self.bare(key)) }
        (item.read, item.starred, item.later) = (all.contains { $0.read == true }, all.contains { $0.starred == true }, all.contains { $0.later == true })
        return item
    }

    func setJoined(_ flag: ReadingFlag, _ on: Bool, of item: ShelfItem) {
        // What was chosen on the other side would still show otherwise.
        for key in names(item.key).dropFirst() {
            guard let host = host(key) else { continue }
            let now = host.alone(Self.bare(key)), isOn = switch flag { case .read: now.read; case .starred: now.starred; case .later: now.later }
            if isOn ?? false != on { host.setAlone(flag, on, of: Self.bare(key)) }
        }
        host(item.key)?.setAlone(flag, on, of: item.there)
    }

    /// The open article as the lists show it.
    func shown(_ item: ShelfItem) -> ShelfItem {
        guard let joint else { return merged(item) }
        var row = listed(item)
        row.away = .own
        return joint.joined(row).there
    }

    // MARK: Several texts of one article

    public struct Version: Sendable, Equatable, Identifiable {
        public let title: String
        public let key: ShelfItem.Key
        public var id: ShelfItem.Key { key }
    }

    /// All texts, when this phone and the service have different ones.
    public func versions(of key: ShelfItem.Key) -> [Version] {
        guard let guests else { return [] }
        let id = names(key).first { !$0.isAway }?.id, twin = id.flatMap { guests.meld.twins[$0] }
        var there = [ShelfItem]()
        if let twin {
            guard !twin.differing.isEmpty else { return [] }
            // Whoever reads another one of the service still sees where it lies.
            there = twin.differing + twin.rows.filter { row in row.key == key && !twin.differing.contains { $0.key == key } }
        } else {
            // Several people may share one text, and it is enough to name it once.
            for row in names(key).compactMap(guests.row) where !there.contains(where: { $0.title == row.title && Guests.agree($0.summary ?? "", row.summary ?? "") }) { there.append(row) }
            guard there.count > 1 else { return [] }
        }
        var used = [String: Int](), all = twin == nil ? [] : [Version(title: "手机上的版本", key: .init(kind: .doc, id: id!))]
        for row in there {
            let title = row.away == .shared ? "别人分享的版本" : "\(guests.name) 上的版本"
            used[title, default: 0] += 1
            all.append(Version(title: used[title] == 1 ? title : "\(title) \(used[title]!)", key: row.key))
        }
        return all
    }

    /// The person opened it on the service. Their own articles come to this phone when it keeps both sides alike.
    func wasOpened(_ key: ShelfItem.Key) {
        guard let row = guests?.row(key.away), row.away == .own, row.kind == .doc, localID(of: row) == nil else { return }
        session?.librarySync?.want(row.there)
    }

    /// The name of an open article in the lists of this phone, also when the page belongs to the service.
    public func name(of page: ReaderPage) -> ShelfItem.Key { isLocal && !page.isLocal ? page.item.key.away : page.item.key }

    /// How many places of the article the person marked, on either side.
    public func marks(of item: ShelfItem) -> Int { names(item.key).map { host($0)?.store.record($0.there).highlights.count ?? 0 }.max() ?? 0 }

    // MARK: Without a network

    /// What the service lets this phone keep for a time, until its list has come.
    public var savedOfGuests: [OfflineShelf.Entry] {
        guard let guests, guests.last == nil, guests.problem != nil || guests.service.unconfirmed || session?.isOffline == true else { return [] }
        let synced = Set((session?.librarySync?.links() ?? [:]).values.map(\.remote))
        return guests.service.offline.entries.filter { !synced.contains($0.id) && guests.row($0.key.away) == nil }
    }

    // MARK: 「今天」

    func refreshJoinedToday() async {
        async let list: Void = today.reload()
        async let facets: Void = self.facets.load()
        _ = await (list, facets)
        await refreshResumed()
        await pick()
    }

    /// Nothing of a service comes back after its end, nor what it took back meanwhile.
    func stays(_ item: ShelfItem) -> Bool { item.away == nil || guests?.row(item.key) != nil }

    /// An article as the lists show it now. Nothing of a service comes back after its end.
    private func rows(_ keys: [ShelfItem.Key]) async -> [ShelfItem.Key: ShelfItem] {
        guard let library = session?.library, !keys.isEmpty else { return [:] }
        let found = (try? await library.listed(keys, store.states, guests?.snapshot)) ?? [:]
        know(Array(found.values))
        return found.filter { stays($0.value) }
    }

    /// How much of the article was read where it was left last. Nil when nobody knows.
    public func progress(of item: ShelfItem) -> Double? {
        names(item.key).compactMap { key in host(key)?.store.record(key.there) }.filter { $0.moved != nil }.max { $0.moved! < $1.moved! }?.part
    }

    func refreshJoinedResumed() async {
        func left(_ store: ReadingStore) -> [(key: ShelfItem.Key, moved: Date)] {
            store.all.compactMap { key, record in
                guard let moved = record.moved, record.read?.value != true, let section = record.section, record.places[section.rawValue]?.paragraph ?? 0 > 0 else { return nil }
                return (key, moved)
            }
        }
        var all = left(store)
        if let service = guests?.service {
            all += left(service.store).map { ($0.key.away, $0.moved) }
            if let other = service.stoppedElsewhere, let kind = ResourceKind(rawValue: other.target.kind), let id = other.target.id {
                all.append((.init(kind: kind, id: id, isAway: true), Date(timeIntervalSince1970: Double(other.confirmedAt))))
            }
        }
        // One that is gone or was read elsewhere gives way to the next.
        let latest = all.sorted { $0.moved > $1.moved }.prefix(20), found = await rows(latest.map(\.key))
        var three = [Resumed](), seen = Set<ShelfItem.Key>()
        for one in latest where three.count < 3 {
            guard let item = found[one.key], merged(item).read != true, !names(item.key).contains(where: seen.contains) else { continue }
            seen.formUnion(names(item.key))
            three.append(Resumed(item: item, moved: one.moved))
        }
        if begun != three { begun = three }
        if resumed != three.first { resumed = three.first }
        // It does not stand among the recommended ones as well, and those that were read give way to others.
        if picks != nil { await pick() }
    }

    /// Joins what was opened here with what was opened on the service, also from other devices.
    func loadJoinedOpened() async {
        let service = guests?.service
        await service?.loadOpened()
        var all = store.all.compactMap { key, record in record.moved.map { Opened(key: key, title: "", at: $0, device: nil) } }
        if let service, service === guests?.service { all += service.opened.map { Opened(key: $0.key.away, title: $0.title, at: $0.at, device: $0.device) } }
        all.sort { ($0.at, $0.key.name) > ($1.at, $1.key.name) }
        let found = await rows(all.prefix(200).map(\.key))
        var seen = Set<ShelfItem.Key>()
        opened = all.compactMap { one in
            guard let item = found[one.key], seen.insert(item.key).inserted else { return nil }
            return Opened(key: item.key, title: item.title, at: one.at, device: one.device, item: item)
        }
    }

    /// Chooses three to begin with. With `others` the present ones go back to the rest, still unread.
    public func pick(others: Bool = false) async {
        guard let library = session?.library else { return }
        // One that stands under 「继续阅读」 by now is not recommended as well.
        let taken = Set(([resumed].compactMap { $0 } + begun).map(\.item.key))
        let now = picks ?? [], kept = now.filter { !taken.contains($0.item.key) }, open = kept.filter { merged($0.item).read != true }
        if others { passed.formUnion(now.map(\.item.key)) } else if kept.count == 3, !open.isEmpty { return await renewPicks() }
        func choose() async -> [Pick] { (try? await library.picks(store.states, without: passed.union(taken), guests?.snapshot)) ?? [] }
        var new = await choose()
        // With so few articles there may be room for one that came since.
        if !others, !open.isEmpty { new = Array((open + new.filter { one in !open.contains { $0.item.key == one.item.key } }).prefix(3)) }
        // After the last ones it begins anew.
        if others, new.count < 3, !passed.isEmpty {
            passed = []
            if new.isEmpty { new = await choose() }
        }
        // Others were asked for meanwhile, or one of these went to the trash.
        guard others || (picks ?? []) == now else { return }
        know(new.map(\.item))
        picks = new.filter { stays($0.item) }
    }

    /// The articles of the choice may have other words by now. One that is gone leaves it, and the others stay where they are.
    func renewPicks() async {
        guard isLocal, let now = picks, !now.isEmpty else { return }
        let found = await rows(now.map(\.item.key))
        var seen = Set<ShelfItem.Key>()
        let new = now.compactMap { pick -> Pick? in
            guard let item = found[pick.item.key], seen.insert(item.key).inserted else { return nil }
            return Pick(item: item, reason: pick.reason)
        }
        if picks == now, new != now { picks = new }
    }

    // MARK: Sources that stand as one row

    /// The names of what only the service has must not stay on this phone, so those lie with its other things.
    public var foldedNames: Set<String> { folded.names.union(guests?.service.folded.names ?? []) }

    /// Everything that decides which rows stand as one.
    public var folding: Folding { Folding(names: foldedNames, rules: isLocal ? folded.rules : []) }

    /// The rule that puts this one into a group. A rule goes before the name of the source.
    public func foldRule(of item: ShelfItem) -> FoldRule? { isLocal ? folded.rule(of: item) : nil }

    public func isFolded(_ item: ShelfItem) -> Bool { foldRule(of: item) != nil || item.source.map(foldedNames.contains) == true }

    /// The group that the row stands for. Nil for one that stands alone.
    public func foldGroup(of item: ShelfItem) -> String? { foldGroup(foldedNames)(item) }

    private func foldGroup(_ names: Set<String>) -> (ShelfItem) -> String? {
        { [self] item in foldRule(of: item).map { Folding.name(of: $0) } ?? item.source.flatMap { names.contains($0) ? $0 : nil } }
    }

    /// How much every group of a rule holds, for its row.
    public func countFolded() async {
        guard isLocal, let library = session?.library, let new = try? await library.tallies(folded.rules, store.states, there: guests?.snapshot), new != folded.tallies else { return }
        folded.tallies = new
    }

    /// Only the first row of every folded source, which stands for all of them.
    public func fold(_ items: [ShelfItem]) -> [ShelfItem] {
        let names = foldedNames
        return names.isEmpty && (!isLocal || folded.rules.isEmpty) ? items : Self.fold(items, by: foldGroup(names))
    }

    nonisolated static func fold(_ items: [ShelfItem], _ names: Set<String>) -> [ShelfItem] {
        fold(items) { $0.source.flatMap { names.contains($0) ? $0 : nil } }
    }

    nonisolated static func fold(_ items: [ShelfItem], by group: (ShelfItem) -> String?) -> [ShelfItem] {
        var seen = Set<String>()
        return items.filter { group($0).map { seen.insert($0).inserted } ?? true }
    }

    public func setFolded(_ source: String, _ on: Bool) async {
        let guests = guests
        guard on else {
            folded.set(source, false)
            guests?.service.folded.set(source, false)
            return
        }
        let isHere = (try? await session?.library?.tallies([:])[source]) != nil
        // The connection may have ended meanwhile, and its name must not come here.
        guard isHere || guests == nil || guests === self.guests else { return }
        if isHere || guests == nil { folded.set(source, true) } else { guests?.service.folded.set(source, true) }
    }
}
