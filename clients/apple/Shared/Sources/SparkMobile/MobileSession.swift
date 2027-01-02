import Foundation
import Observation
import SparkCore

/// One authorized service. Everything read through it lives here and disappears with it.
@MainActor @Observable public final class Connection: Identifiable {
    public nonisolated let id = SessionGeneration()
    public let client: ReadingClient
    public let info: Capabilities
    public let service: ServiceMode
    public let route: ServiceRoute
    public let expires: Int
    public let today: ShelfList
    public let shelf: ShelfList
    public let facets: Remote<ShelfFacets>
    /// Counts from local midnight, so ask again after `today` moved on.
    public let brief: Remote<DailyBrief>
    public let reading: Remote<[ContinuityActivity]>
    public let sessions: Remote<[ContinuityActivity]>
    public let reports: ShelfList
    public let tasks: Remote<[TaskItem]>
    /// What this phone keeps for itself: places, highlights, notes and choices.
    public let store: ReadingStore
    /// The article read last on this phone, when no other device read later.
    public internal(set) var resumed: Resumed?
    /// The articles left in the middle, the one read last first, three at most. Only for the lists of this phone.
    public internal(set) var begun = [Resumed]()
    /// What was opened last, on any device.
    public internal(set) var opened = [Opened]()
    public let openings: Remote<[ContinuityActivity]>
    /// What only this phone has on a list.
    public private(set) var local = [ShelfFilter.Collected: [ShelfItem]]()
    /// Counts what came or changed. For a page that reads more than the rows of a list.
    public private(set) var revision = 0
    /// Changes of the person's own articles that are not saved yet.
    public let drafts: DraftStore
    /// The person's own articles in the trash, without their texts.
    public let trash: Remote<[DocumentContent]>
    /// The person's own articles for a time without a network.
    public let offline: OfflineShelf
    /// Opened without a network. The service has yet to confirm that this device may still read.
    public internal(set) var unconfirmed = false
    /// Brings the reading state of this phone and of the service together.
    public let sync: ReadingSync
    /// Only the library of this phone reads web pages by itself.
    public let clipper: Clipper?
    public let folded: FoldedSources
    let identity: ReadingStore.Identity
    let writer: WritingClient
    let token: String
    // A page is made while a screen draws itself, which must not count as a change.
    @ObservationIgnored var pages = [ShelfItem.Key: ReaderPage]()
    @ObservationIgnored private var known = [ShelfItem.Key: ShelfItem]()
    @ObservationIgnored private var lists = [ShelfFilter: ShelfList]()
    @ObservationIgnored private var mediaLists = [MediaIndex.Kind: ShelfList]()
    @ObservationIgnored private var searches = [Search: ShelfList]()
    private struct Search: Hashable { let filter: ShelfFilter, place: String }
    /// What a connected service adds to the lists of this phone.
    public internal(set) var guests: Guests?
    /// Three articles to begin with. They stay until the person wants others, so nothing moves while they are read.
    public internal(set) var picks: [Pick]?
    /// Those that were shown and passed over.
    @ObservationIgnored var passed = Set<ShelfItem.Key>()
    @ObservationIgnored private var reviews = [String: Remote<ReviewSession>]()
    var ended = false
    /// Open editors, which write down the last second of typing before this connection ends.
    @ObservationIgnored let editors = NSHashTable<DocumentEditor>.weakObjects()
    func keepEdits() { for editor in editors.allObjects { editor.keep() } }
    @ObservationIgnored weak var session: MobileSession?

    public struct Resumed: Sendable, Equatable {
        public let item: ShelfItem
        public let moved: Date
    }

    public struct Opened: Sendable, Equatable {
        public let key: ShelfItem.Key
        public let title: String
        public let at: Date
        /// Nil for this phone, and for a device without a name.
        public let device: String?
        /// The row, where the library of this phone made the list.
        public var item: ShelfItem?
    }

    /// Whether this phone was connected with this service before, as opposed to one that was paired just now.
    let isKnown: Bool

    init(client: ReadingClient, token: String, info: Capabilities, service: ServiceMode, expires: Int, notes: URL? = nil, isKnown: Bool = false,
         earlier: ReadingStore? = nil, clipper: Clipper? = nil, send: @escaping SparkTransport.Send = SparkTransport.send) {
        let identity = ReadingStore.Identity(service: clipper == nil ? service.rawValue : "local", workspace: info.workspace, member: info.member)
        (self.identity, self.clipper, self.isKnown) = (identity, clipper, isKnown)
        // The same person who paired again goes on with what may not have reached the file yet.
        store = earlier.flatMap { $0.identity == identity ? $0 : nil } ?? ReadingStore(folder: notes, identity: identity)
        if clipper == nil { store.meet(client.route.place, isKnown: isKnown) }
        drafts = DraftStore(folder: notes, identity: identity, place: client.route.place, isKnown: isKnown || clipper != nil)
        offline = OfflineShelf(folder: notes, identity: identity, service: service, info: info, expires: expires, token: token, place: client.route.place, isKnown: isKnown)
        folded = FoldedSources(folder: notes, name: identity.file)
        writer = WritingClient(route: client.route, token: token, send: send)
        sync = ReadingSync(store: store)
        self.client = client
        self.token = token
        self.info = info
        self.service = service
        self.expires = expires
        route = client.route
        today = ShelfList(onlyToday: true)
        shelf = ShelfList(onlyToday: false)
        reports = ShelfList(onlyToday: false, base: ShelfFilter(category: "报告"))
        facets = Remote { try await $0.facets() }
        brief = Remote { try await $0.brief(today: ShelfList.midnight()) }
        reading = Remote { try await $0.recent(.reading, limit: 20) }
        trash = Remote { [member = info.member] in try await $0.archived(by: member) }
        openings = Remote { try await $0.recent(.reading, limit: 100) }
        sessions = Remote { try await $0.recent(.review, limit: 200) }
        tasks = Remote { try await $0.tasks() }
        today.connection = self
        shelf.connection = self
        reports.connection = self
        facets.connection = self
        brief.connection = self
        reading.connection = self
        openings.connection = self
        trash.connection = self
        sessions.connection = self
        tasks.connection = self
        sync.connection = self
    }

    public var hasFilters: Bool { info.library?.filters == true }
    public var hasLists: Bool { hasFilters && info.library?.lists == true }
    public var hasBrief: Bool { info.library?.brief == true }
    public var hasRecent: Bool { info.continuity?.supportsRecent == true }
    public var hasReviews: Bool { hasRecent && info.continuity?.supportsReview == true }
    public var canWrite: Bool { !ended && info.isActive && [.owner, .member].contains(info.parsedRole) }
    public var canSubmitEpisodes: Bool { canWrite && info.episode && info.taskExecution == true }
    public var hasTasks: Bool { info.taskExecution == true && info.parsedRole != .guest }

    /// All lists that stand on a screen now or did before.
    var allLists: [ShelfList] { [today, shelf, reports] + lists.values + searches.values + mediaLists.values }

    /// What is found within a part of the shelf. The list itself stays as it is, and so does the search of another place.
    public func search(_ filter: ShelfFilter, on place: String) -> ShelfList {
        let search = Search(filter: filter, place: place)
        if let list = searches[search] { return list }
        let list = ShelfList(onlyToday: false, base: filter)
        list.connection = self
        searches[search] = list
        return list
    }

    /// The list of one place on the shelf. It keeps its search and its position while this connection lasts.
    public func list(_ base: ShelfFilter) -> ShelfList {
        if base == ShelfFilter() { return shelf }
        if let list = lists[base] { return list }
        let list = ShelfList(onlyToday: false, base: base)
        list.connection = self
        lists[base] = list
        return list
    }

    /// The service directory has its own cursor and stays independent of article search and filters.
    public func mediaList(_ kind: MediaIndex.Kind) -> ShelfList {
        if let list = mediaLists[kind] { return list }
        let list = ShelfList(onlyToday: false, base: ShelfFilter(category: kind.rawValue), mediaKind: kind)
        list.connection = self
        mediaLists[kind] = list
        return list
    }

    public func review(_ id: String) -> Remote<ReviewSession> {
        if let review = reviews[id] { return review }
        let review = Remote { try await $0.review(id) }
        review.connection = self
        reviews[id] = review
        return review
    }

    /// A list asked for after a choice was taken over knows it, or knows of a later one.
    /// So that a tap opens them, also when no list has come that far.
    func know(_ items: [ShelfItem]) { for item in items where item.away == nil { known[item.key] = item } }

    func remember(_ items: [ShelfItem], asked: Date) {
        // What lies away is known to its service, and leaves with it.
        for item in items where item.away == nil {
            known[item.key] = item
            func isOld(_ flag: LocalFlag?, _ service: Bool?) -> Bool { flag?.agreed.map { $0 < asked } == true && service != nil && service != flag?.value }
            let record = store.record(item.key)
            guard isOld(record.read, item.read) || isOld(record.starred, item.starred) || isOld(record.later, item.later) else { continue }
            store.change(item.key, tells: false) {
                if isOld($0.read, item.read) { $0.read = nil }
                if isOld($0.starred, item.starred) { $0.starred = nil }
                if isOld($0.later, item.later) { $0.later = nil }
            }
        }
    }

    /// Opens something that is named by another answer and may not be on any list.
    public func page(kind: ResourceKind, id: String, title: String, updated: Int) -> ReaderPage {
        let key = ShelfItem.Key(kind: kind, id: id)
        return page(known[key] ?? ShelfItem(kind: kind, id: id, title: title, rev: 0, updated: updated))
    }

    /// Reads today's page again: the brief, where reading stopped, and the list.
    public func refreshToday() async {
        if unconfirmed { await session?.recheck() }
        guard !ended else { return }
        if isLocal { return await refreshJoinedToday() }
        async let list: Void = today.reload()
        async let brief: Void = hasBrief ? self.brief.load() : ()
        async let reading: Void = hasRecent ? self.reading.load() : ()
        async let facets: Void = hasFilters ? self.facets.load() : ()
        _ = await (list, brief, reading, facets)
        if let value = self.brief.value, let asked = self.brief.asked { remember(value.items, asked: asked) }
        await refreshResumed()
    }

    /// Texts that this person may no longer read leave the phone as soon as the service can be asked. Changed ones are read again.
    func checkOffline() async {
        let kept = offline.entries
        guard !ended, !kept.isEmpty else { return }
        let now: [String: Int]
        do { now = try await client.versions(kept.map(\.id)) } catch { await session?.check(error, from: self); return }
        guard !ended else { return }
        for entry in kept where now[entry.id] == nil { offline.remove(entry.key) }
        for entry in kept.filter({ now[$0.id] != nil && now[$0.id] != $0.rev }).prefix(20) {
            guard let new = try? await client.reader(kind: .doc, id: entry.id), !ended else { return }
            // It may quote others since.
            switch await isReport(entry.id) {
            case _ where ended: return
            case true?: offline.remove(entry.key)
            case false?: offline.keep(new)
            // The service did not say. The copy that was allowed before stays as it is, and is asked about again.
            case nil: continue
            }
        }
    }

    /// Nil when the service did not say.
    private func isReport(_ id: String) async -> Bool? {
        guard info.reports?.isSupported == true else { return false }
        do { _ = try await client.report(id) } catch ReadingProblem.refused(404, _) { return false } catch { return nil }
        return true
    }

    /// Whether this phone itself caused what the service lists.
    private func isOwn(_ activity: ContinuityActivity) -> Bool {
        guard let kind = ResourceKind(rawValue: activity.target.kind), let id = activity.target.id else { return false }
        let record = store.record(.init(kind: kind, id: id))
        return record.own == activity.stateVersion && (activity.sourceRev == nil || activity.sourceRev == record.ownRev)
    }

    /// Where another device stopped last.
    public var stoppedElsewhere: ContinuityActivity? { reading.value?.first { !isOwn($0) } }

    /// Looks for the article that was left unfinished on this phone.
    public func refreshResumed() async {
        if isLocal { return await refreshJoinedResumed() }
        let other = Double(stoppedElsewhere?.confirmedAt ?? 0)
        let left = store.all.compactMap { key, record -> (key: ShelfItem.Key, moved: Date)? in
            guard let moved = record.moved, moved.timeIntervalSince1970 > other, record.read?.value != true,
                  let section = record.section, record.places[section.rawValue]?.paragraph ?? 0 > 0 else { return nil }
            return (key, moved)
        }
        // One that is gone or was read elsewhere gives way to the next.
        for (key, moved) in left.sorted(by: { $0.moved > $1.moved }).prefix(5) {
            guard let item = await item(key), item.read != true else { continue }
            guard !ended else { break }
            return resumed = Resumed(item: item, moved: moved)
        }
        resumed = nil
    }

    /// Joins what other devices opened with what only this phone knows.
    public func loadOpened() async {
        if isLocal { return await loadJoinedOpened() }
        if hasRecent { await openings.load() }
        var all = [ShelfItem.Key: Opened]()
        for activity in openings.value ?? [] {
            guard let kind = ResourceKind(rawValue: activity.target.kind), let id = activity.target.id else { continue }
            let device = isOwn(activity) ? nil : activity.deviceLabel.flatMap { $0.isEmpty ? nil : $0 }
            all[.init(kind: kind, id: id)] = Opened(key: .init(kind: kind, id: id), title: known[.init(kind: kind, id: id)]?.title ?? activity.title,
                                                    at: Date(timeIntervalSince1970: Double(activity.confirmedAt)), device: device)
        }
        let own = store.all.compactMap { key, record in record.moved.map { (key: key, moved: $0) } }.sorted { $0.moved > $1.moved }.prefix(50)
        // Only a service with the list can name these at once. Each of the others is read once.
        var asked = 0
        for (key, moved) in own where all[key].map({ $0.at < moved }) ?? true {
            guard !ended, !Task.isCancelled else { return }
            if known[key] == nil, all[key] == nil {
                guard asked < 10 else { continue }
                asked += 1
            }
            guard let title = known[key]?.title ?? all[key]?.title else {
                if let item = await item(key) { all[key] = Opened(key: key, title: item.title, at: moved, device: nil) }
                continue
            }
            all[key] = Opened(key: key, title: title, at: moved, device: nil)
        }
        guard !ended, !Task.isCancelled else { return }
        opened = all.values.sorted { ($0.at, $0.key.name) > ($1.at, $1.key.name) }
    }

    /// The service names an item only on its lists, so one that no list showed is read once.
    func item(_ key: ShelfItem.Key) async -> ShelfItem? {
        if let item = known[key] { return item }
        let document: ReaderDocument
        do {
            document = try await client.reader(kind: key.kind, id: key.id)
        } catch {
            // An article in the trash of this phone comes back with its notes.
            if !ended, !isLocal, (error as? ReadingProblem)?.hidesContent == true {
                store.dropQuotes(key)
                offline.remove(key)
            }
            return nil
        }
        guard !ended else { return nil }
        let item = ShelfItem(kind: key.kind, id: key.id, title: document.title, rev: document.rev, updated: document.updated,
                             owner: document.owner, shared: document.shared)
        known[key] = item
        return item
    }

    /// The text is newer than the list. Whatever is done with the article next names this revision.
    func learned(_ key: ShelfItem.Key, title: String, rev: Int, updated: Int) {
        guard var item = known[key], rev >= item.rev else { return }
        (item.title, item.rev, item.updated) = (title, rev, updated)
        known[key] = item
    }

    /// The person saved this article here, which made it private.
    func rename(_ key: ShelfItem.Key, _ title: String, _ rev: Int) {
        guard var item = known[key] else { return }
        // The next document or list refresh supplies the stored timestamp.
        (item.title, item.rev, item.shared) = (title, rev, false)
        known[key] = item
    }

    /// What was read before, read again after an article came or went.
    func refreshLists() async {
        await guests?.join()
        revision += 1
        // The results of a search do not change under the person, and a round over many articles would search again for each.
        // One that found nothing looks again, because what has just come may be what was looked for.
        for list in allLists { list.lookAgain() }
        for list in allLists where list.loaded && list.wanted.query.isEmpty { await list.reload() }
        if facets.value != nil { await facets.load() }
        if brief.value != nil { await brief.load() }
        // What came may fill a choice that had too few.
        if picks != nil { await pick() }
        folded.load()
        if isLocal { await session?.subscriptions?.count() }
    }

    func knows(_ key: ShelfItem.Key) -> Bool { known[key] != nil }

    /// The item as the service listed it last.
    func listed(_ item: ShelfItem) -> ShelfItem { known[item.key] ?? item }

    /// An item as this phone shows it: the choices made here stand before those of the service.
    /// In the lists of this phone those of both sides count.
    public func merged(_ item: ShelfItem) -> ShelfItem { guests == nil && item.away == nil ? alone(item) : joined(item) }

    /// The same without the other side.
    func alone(_ item: ShelfItem) -> ShelfItem {
        var item = listed(item)
        let record = store.record(item.key)
        guard isLocal || record.read != nil || record.starred != nil || record.later != nil else { return item }
        // The library itself got these from the record, so a missing one means no and not that somebody else knows.
        func chosen(_ flag: LocalFlag?, _ service: Bool?) -> Bool? { flag?.value ?? (isLocal ? false : service) }
        (item.read, item.starred, item.later) = (chosen(record.read, item.read), chosen(record.starred, item.starred), chosen(record.later, item.later))
        return item
    }

    public func set(_ flag: ReadingFlag, _ on: Bool, of item: ShelfItem) {
        guard !ended else { return }
        if let joint {
            var row = item
            row.away = .own
            joint.setJoined(flag, on, of: row)
        } else if guests != nil || item.away != nil { setJoined(flag, on, of: item) } else { setAlone(flag, on, of: item) }
    }

    func setAlone(_ flag: ReadingFlag, _ on: Bool, of item: ShelfItem) {
        guard !ended else { return }
        // The rows of this phone also count what was chosen on the service, which its own record must not take for granted.
        store.set(flag, on, of: isLocal ? Self.bare(item.key) : listed(item))
    }

    public func set(_ flag: ReadingFlag, _ on: Bool, of items: [ShelfItem]) {
        func all() { sync.gather { for item in items { set(flag, on, of: item) } } }
        if let guests { guests.service.sync.gather(all) } else { all() }
    }

    /// Whether this phone took an item off a list that the service still shows it on.
    public func isHidden(_ item: ShelfItem, on list: ShelfFilter.Collected) -> Bool {
        let record = store.record(item.key)
        return switch list {
        case .starred: record.starred?.value == false
        case .later: record.later?.value == false
        case .unread: record.read?.value == true
        case .all, .notes, .recent, .shared, .cloud: false
        }
    }

    private func keys(on list: ShelfFilter.Collected) -> [ShelfItem.Key] {
        // The library reads the choices itself, so its own lists have them.
        guard !isLocal else { return [] }
        return store.all.filter {
            switch list {
            case .starred: $0.value.starred?.value == true
            case .later: $0.value.later?.value == true
            case .notes: hasLists && sync.isOn ? $0.value.hasOwnNotes : $0.value.hasNotes
            case .all, .unread, .recent, .shared, .cloud: false
            }
        }.keys.sorted { $0.name < $1.name }
    }

    /// The number of the service with what this phone added and took away.
    public func count(_ list: ShelfFilter.Collected, service: Int) -> Int {
        guard !isLocal else { return service }
        // Another device may have made the same choice since, and the service counts it already.
        func listed(_ key: ShelfItem.Key) -> Bool? {
            switch list {
            case .starred: known[key]?.starred
            case .later: known[key]?.later
            case .notes: known[key]?.notes.map { $0 > 0 }
            case .all, .unread, .recent, .shared, .cloud: nil
            }
        }
        // What the service took over before it counted is in its number.
        func isCounted(_ key: ShelfItem.Key) -> Bool {
            let record = store.record(key), flag = list == .starred ? record.starred : list == .later ? record.later : nil
            guard let agreed = flag?.agreed, let asked = facets.asked else { return false }
            return agreed < asked
        }
        let added = keys(on: list).filter { listed($0) != true && !isCounted($0) }.count
        let removed = store.all.filter {
            !isCounted($0.key) && (list == .starred ? $0.value.starred?.value == false : list == .later && $0.value.later?.value == false) && listed($0.key) != false
        }.count
        return max(0, min(max(0, service), 10_000_000) + added - removed)
    }

    /// Looks up what is on a list only on this phone, the latest first.
    public func loadLocal(_ list: ShelfFilter.Collected) async {
        guard !isLocal else { return await self.list(ShelfFilter(list: list)).reload() }
        var items = [ShelfItem]()
        for key in keys(on: list).prefix(200) {
            guard !Task.isCancelled, !ended else { return }
            if let item = await item(key) { items.append(item) }
        }
        guard !Task.isCancelled, !ended else { return }
        local[list] = items.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }
    }

    /// The notes of this phone as Markdown. Words of other people were never kept, so they are not in it.
    public func exportNotes() async -> String {
        var parts = [String]()
        for key in store.all.filter({ $0.value.hasNotes }).keys.sorted(by: { $0.name < $1.name }) {
            // Asked first, because words of an article that was withdrawn leave with it.
            let title = await item(key)?.title
            let record = store.record(key)
            parts.append("# " + (title ?? "未能读取标题的资料（\(key.id)）"))
            if !record.reflection.isEmpty { parts.append(record.reflection) }
            for highlight in record.highlights {
                if let quote = highlight.quote { parts.append("> " + quote.replacing("\n", with: "\n> ")) }
                if !highlight.note.isEmpty { parts.append(highlight.note) }
            }
        }
        return parts.isEmpty ? "" : parts.joined(separator: "\n\n") + "\n"
    }

    /// Research that the service does by itself. Not with one's own Mac, which has research of its own.
    public var cloudResearch: (any CloudResearchService)? {
        !isLocal && !ended && [.team, .cloud].contains(service) ? PairedResearch(reader: client, writer: writer) : nil
    }

    public func offer(_ video: String, allowAudio: Bool) async throws -> WritingClient.EpisodeOffer {
        try await writer.offer(video: video, allowAudio: allowAudio)
    }

    /// What the service allows for a task right now.
    public func actions(on task: TaskItem) -> [WritingClient.TaskAction] {
        guard canWrite, let actions = task.execution?.actions else { return [] }
        return WritingClient.TaskAction.allCases.filter { actions.contains($0.rawValue) || $0 == .retry && task.canSummarize == true }
    }

    /// The person's own model right now, which a retry would use and which its provider charges for.
    public func ownModel() async throws -> String? { try await client.capabilities().episodeTerms?.ownModel }

    /// Returns what went wrong. The list is read again either way, because it knows what really happened.
    public func act(_ action: WritingClient.TaskAction, on task: TaskItem, model: String? = nil) async -> String? {
        var problem: String?
        do {
            try await writer.act(action, on: task.id, model: model)
        } catch {
            problem = switch error as? ReadingProblem {
            case .lost: "没有收到答复。请看列表里的最新状态，再决定要不要重试。"
            case .refused(409, "terms_changed"): "你选的模型刚刚变了，请重新确认。"
            case .refused(409, _): "任务的状态刚刚变了，请看最新状态。"
            case .refused(429, _): "今天的提交次数已用完。"
            case .refused(503, _): "服务没有开启节目处理。"
            case .refused(403, _): "当前身份不能操作这个任务。"
            default: MobileSession.message(error)
            }
            await session?.check(error, from: self)
        }
        await tasks.load()
        // The service accepts this for a task that has ended, and then changes nothing.
        if problem == nil, action == .cancel, let state = tasks.value?.first(where: { $0.id == task.id })?.state, ["done", "failed"].contains(state) {
            return "任务刚刚已经结束，没有取消。"
        }
        return problem
    }

    /// The reading page of one item, with the place kept while this connection lasts.
    public func page(_ item: ShelfItem) -> ReaderPage {
        if item.away != nil, let guests { return guests.service.page(item.there) }
        if let page = pages[item.key] { return page }
        let page = ReaderPage(item: item, connection: self)
        pages[item.key] = page
        return page
    }

    /// The page of an item that a list showed or that is already open.
    public func page(_ key: ShelfItem.Key) -> ReaderPage? {
        if key.isAway { return guests.flatMap { all in all.service.pages[key.there] ?? all.row(key).map { all.service.page($0.there) } ?? all.service.page(key.there) } }
        if let page = pages[key] { return page }
        let briefed = (brief.value?.items ?? []) + [brief.value?.edition].compactMap { $0 }
        if let item = known[key] ?? briefed.first(where: { $0.key == key }) { return page(item) }
        if let entry = offline.entries.first(where: { $0.key == key }) { return page(kind: key.kind, id: key.id, title: entry.title, updated: Int(entry.saved.timeIntervalSince1970)) }
        if let entry = opened.first(where: { $0.key == key }) { return page(kind: key.kind, id: key.id, title: entry.title, updated: Int(entry.at.timeIntervalSince1970)) }
        return reading.value?.first { $0.target == .resource(kind: key.kind, id: key.id) }.map {
            page(kind: key.kind, id: key.id, title: $0.title, updated: $0.confirmedAt)
        }
    }

    /// An item that was removed or is no longer shared leaves the lists too.
    func forget(_ key: ShelfItem.Key) {
        if key.isAway { return withdraw(key) }
        known[key] = nil
        for list in allLists { list.remove(key) }
        picks?.removeAll { $0.item.key == key }
        // The lists of this phone show it too.
        joint?.guests?.forget(key)
        brief.change {
            DailyBrief(today: $0.today, total: $0.total, unread: $0.unread, items: $0.items.filter { $0.key != key },
                       edition: $0.edition?.key == key ? nil : $0.edition)
        }
        reading.change { $0.filter { $0.target != .resource(kind: key.kind, id: key.id) } }
        opened.removeAll { $0.key == key }
        if resumed?.item.key == key { resumed = nil }
        begun.removeAll { $0.item.key == key }
        local = local.mapValues { $0.filter { $0.key != key } }
    }

    /// Words of the person's own material stay when only the thirty days are over.
    func clear(keepsQuotes: Bool = false) {
        sync.stop()
        hidePages()
        (known, lists, searches, reviews, local, resumed, opened) = ([:], [:], [:], [:], [:], nil, [])
        begun = []
        if !keepsQuotes { store.dropQuotes(); drafts.erase(); offline.erase() }
        store.flush()
    }

    /// A page may still be on the screen, or one of its pictures or its notes. Nothing of it may stay readable.
    func hidePages() {
        for list in mediaLists.values { list.clearMedia() }
        mediaLists.removeAll()
        for page in pages.values { page.hide() }
        pages = [:]
        // What the projects of this service said goes too. Those of the phone are no part of it.
        if !isLocal { session?.studies.dropService() }
    }

    public func expiresSoon(at now: Date = Date()) -> Bool {
        Double(expires) - now.timeIntervalSince1970 < 7 * 86_400
    }
}

public extension ShelfItem {
    /// An article and an episode may carry the same id.
    struct Key: Hashable, Sendable {
        public let kind: ResourceKind
        public let id: String
        /// It names what the connected service has, in the lists of this phone.
        public let isAway: Bool

        public init(kind: ResourceKind, id: String, isAway: Bool = false) { (self.kind, self.id, self.isAway) = (kind, id, isAway) }
    }

    var key: Key { Key(kind: kind, id: id, isAway: away != nil) }
}

@MainActor @Observable public final class MobileSession {
    public enum Pairing: Equatable {
        /// The person still has to agree. Nothing was sent.
        case confirm(PairingLink)
        case sending(PairingLink)
        /// The request may have arrived. Trying again uses the same credential.
        case uncertain(PairingLink, String)
        case waiting(PairingStatus)
        case failed(String)

        public var isBusy: Bool {
            switch self {
            case .sending, .waiting, .uncertain: true
            default: false
            }
        }
    }

    public private(set) var connection: Connection? {
        // Nothing of the service that was left stays on the pages of research.
        didSet { if oldValue !== connection, oldValue != nil { studies.dropService() } }
    }
    /// Behind `research`. It is there even where there is nothing to show yet.
    @ObservationIgnored let studies = Research()
    /// Research projects: those of this phone, and those of a service that opens them to phones.
    public var research: Research? { local != nil || connection?.info.investment?.phone == true ? studies : nil }
    /// Changes when there is another place to ask for research projects.
    public var researchPlaces: [SessionGeneration] { research == nil ? [] : [local?.id, connection?.id].compactMap(\.self) }
    /// 「最近关注」 on the page of research. It needs no service.
    public let recentFocus = RecentFocus()
    public let orgViews = OrgViews()
    /// The switch and the daily limit of all that is asked without a tap.
    public let spending = Spending()
    /// The library of this phone, once it was opened.
    public internal(set) var local: Connection?
    /// Whether the screens show it instead of the service, which goes on in the background.
    public internal(set) var showsLocal = false
    /// Keeps the library and the connected service alike, once the person agreed.
    public private(set) var librarySync: LibrarySync?
    public private(set) var pairing: Pairing?
    /// True until a saved credential has been checked.
    public private(set) var restoring = false
    public private(set) var restoreProblem: String?
    /// The system says that there is no network at all.
    public var isOffline = false
    public private(set) var notice: String?
    /// Whether this device keeps the credential after the app ends.
    public private(set) var remembers = false

    /// Where a handoff leads, until the screens have followed.
    public internal(set) var destination: Destination?
    public internal(set) var handoffProblem: String?
    /// What did not work, told on whatever page the person is by then.
    public var unfinished: String?
    @ObservationIgnored var waitingHandoff: SparkHandoffPayload?
    /// The days of the saved device are over, so it connects to nothing until the person pairs again.
    public private(set) var isExpired = false
    /// Whether this phone kept a credential, perhaps one that expired.
    public var hasSavedDevice: Bool { store.load() != nil }
    /// Changes of articles that would be deleted if somebody else paired now.
    public var unsaved: Int { DraftStore.count(in: notes) }
    /// No service could take what was collected, so it may go into the library without a question.
    var isAlone: Bool { connection == nil && store.isEmpty && !pairsService }
    /// A saved device may still connect, or a pairing is on its way.
    var isConnecting: Bool { store.load() != nil && !isExpired || pairsService }

    private let store: any DeviceStore
    /// Where the reading state of this phone lies. Without it the state ends with the app.
    private let notes: URL?
    public let library: LocalLibrary?
    /// Brings the library of the person's own Mac here. It stands beside a service and never takes its place.
    public let mac: MacSync?
    /// How many articles this device works on by itself.
    public var batchDevice = BatchLimit.Device.phone
    /// Large batches that wait for, or were handed to, a Team or Cloud service.
    public let serviceBatches: ServiceBatches
    /// The pairing with that Mac, while it goes on.
    private var macPairing: Task<Void, Never>?
    private var macClient: ReadingClient?
    /// A pairing with a service is on its way.
    private var pairsService: Bool { pairing?.isBusy == true && macPairing == nil }
    /// Only with a library, where their articles go.
    public let subscriptions: Subscriptions?
    /// The summaries that this phone writes, and the model that the person chose for them.
    public let episodes: Episodes?
    let readPage: Clipper.Read?
    let loadFeed: Subscriptions.Load?
    private let send: SparkTransport.Send
    let pause: @Sendable (Duration) async throws -> Void
    private var work: Task<Void, Never>?
    private var waiting: (client: ReadingClient, token: String, service: ServiceMode)?
    private var credential = ""
    /// The saved device that a pairing in progress would replace.
    private var replaced: SavedDevice?

    public init(store: any DeviceStore, notes: URL? = nil, library: LocalLibrary? = nil, mac: (any DeviceStore)? = nil, cable: CableLink? = nil, readPage: Clipper.Read? = nil,
                loadFeed: Subscriptions.Load? = nil, reviewPodcasts: Bool = false,
                keys: any KeyStore = KeychainKeys(service: "com.minxu.spark2.models"), askModel: @escaping Assistant.Load = Assistant.network,
                hear: @escaping Listener.Hear = Listener.hear, send: @escaping SparkTransport.Send = SparkTransport.send,
                pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.store = store
        self.notes = notes
        serviceBatches = ServiceBatches(folder: notes)
        (self.library, self.readPage, self.loadFeed) = (library, readPage, loadFeed)
        self.send = send
        self.pause = pause
        let load = loadFeed ?? (readPage == nil ? Subscriptions.network : Clipper.noLoad)
        subscriptions = library.map { Subscriptions(library: $0, load: load, reviewPodcasts: reviewPodcasts) }
        episodes = library.map { Episodes(library: $0, assistant: Assistant(folder: $0.root, keys: keys, load: askModel), load: load, hear: hear) }
        self.mac = library.flatMap { library in mac.map { MacSync(library: library, device: $0, cable: cable, send: send, pause: pause) } }
        subscriptions?.session = self
        studies.session = self
        self.mac?.session = self
        episodes?.session = self
    }

    // MARK: Opening a link

    /// Shows what the link asks for. Opening a link never contacts anyone.
    public func open(_ text: String) {
        // A link that arrives during a pairing must not throw away its one-time code,
        // and none may take the place of the one that the person is about to confirm.
        guard !(pairing?.isBusy ?? false) else { return }
        if case .confirm = pairing { return }
        do {
            pairing = .confirm(try PairingLink(text))
        } catch {
            pairing = .failed((error as? PairingLink.Problem)?.errorDescription ?? "无法读取配对信息。")
        }
    }

    /// Only for a service with a public certificate, because nobody can compare a fingerprint by hand.
    public func open(service: ServiceMode, address: String, code: String) {
        guard !(pairing?.isBusy ?? false) else { return }
        do {
            let url = try SparkV1Client.validateEndpoint(address.trimmingCharacters(in: .whitespacesAndNewlines))
            let route = try ServiceRoute(addresses: [url])
            pairing = .confirm(try PairingLink(service: service, route: route,
                                               code: code.trimmingCharacters(in: .whitespacesAndNewlines)))
        } catch {
            pairing = .failed("请核对服务地址和配对码。地址以 https:// 开头，配对码共43个字符。")
        }
    }

    // MARK: Pairing

    public func confirmPairing(label: String, remember: Bool) {
        let link: PairingLink
        switch pairing {
        case .confirm(let new):
            guard let fresh = try? DeviceCredential.make() else {
                pairing = .failed("这台设备暂时无法生成安全凭据，请稍后再试。")
                return
            }
            (link, credential) = (new, fresh)
        case .uncertain(let same, _): link = same
        default: return
        }
        pairing = .sending(link)
        let name = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        if link.service == .personal { return pairMac(link, label: name.isEmpty ? "手机" : name) }
        work?.cancel()
        work = Task { [credential, send] in
            do {
                let paired = try await ReadingClient.pair(link, label: name.isEmpty ? "手机" : name, credential: credential, send: send)
                guard !Task.isCancelled else { return }
                await wait(paired.client, token: paired.token, service: link.service, status: paired.status, remember: remember)
            } catch ReadingProblem.lost {
                guard !Task.isCancelled else { return }
                pairing = .uncertain(link, "没有收到服务的答复，配对可能已经送达。请重试，不用重新扫码。")
            } catch {
                guard !Task.isCancelled else { return }
                endPairing(Self.pairingMessage(error, link))
            }
        }
    }

    /// The Mac is asked in the same way as a service. Neither the connected service nor the check of a saved one is touched by it.
    private func pairMac(_ link: PairingLink, label: String) {
        guard let mac else {
            pairing = .failed("这台设备没有本机资料库，不能和 Mac 同步。")
            return
        }
        macPairing?.cancel()
        macPairing = Task { [credential, send] in
            @MainActor func end(_ message: String) {
                (self.credential, self.macPairing, self.macClient) = ("", nil, nil)
                self.pairing = .failed(message)
            }
            var paired: ReadingClient.Paired
            do { paired = try await ReadingClient.pair(link, label: label, credential: credential, send: send) } catch ReadingProblem.lost {
                guard !Task.isCancelled else { return }
                pairing = .uncertain(link, "没有收到 Mac 的答复，配对可能已经送达。请重试，不用重新扫码。")
                return
            } catch {
                guard !Task.isCancelled else { return }
                return end(Self.pairingMessage(error, link))
            }
            guard !Task.isCancelled else { return }
            let client = paired.client
            macClient = client
            var status = paired.status
            while !Task.isCancelled {
                switch status.state {
                case .allowed:
                    guard mac.adopt(SavedDevice(service: .personal, route: client.route, token: paired.token)) else {
                        end("无法把凭据存入钥匙串，没有完成配对。请解锁后重试。")
                        try? await client.leave()
                        return
                    }
                    (self.credential, macPairing, macClient, pairing) = ("", nil, nil, nil)
                    showLibrary()
                    mac.resume()
                    return
                case .denied: return end("配对被拒绝。请核对数字，重新生成二维码再试。")
                case .waiting:
                    guard status.digits != nil else { return end(Self.message(ReadingProblem.unreadable)) }
                    pairing = .waiting(status)
                }
                guard (try? await pause(.seconds(2))) != nil, !Task.isCancelled else { return }
                do { status = try await client.status() } catch let problem as ReadingProblem where problem.endsSession {
                    guard !Task.isCancelled else { return }
                    return end("配对请求已失效，或等待确认超过了五分钟。请在 Mac 上重新生成二维码。")
                } catch {}
            }
        }
    }

    private func wait(_ client: ReadingClient, token: String, service: ServiceMode, status first: PairingStatus,
                      remember: Bool) async {
        waiting = (client, token, service)
        replaced = store.load().flatMap { $0.token == token ? $0.earlier?.first : $0 }
        // Keep it now, so that an answer given while the app is closed is not lost.
        if remember { remembers = store.save(.init(service: service, route: client.route, token: token, earlier: replaced)) }
        var status = first
        while !Task.isCancelled {
            switch status.state {
            case .allowed:
                do {
                    try await finish(client, token: token, service: service, status: status, remember: remember)
                    return
                } catch ReadingProblem.unreachable, ReadingProblem.lost, ReadingProblem.refused(429, _), ReadingProblem.refused(500..., _) {
                    // Allowed, but the first reading call did not get through. Keep trying.
                } catch {
                    guard !Task.isCancelled else { return }
                    try? await client.leave()
                    endPairing(Self.message(error))
                    return
                }
            case .denied:
                endPairing("配对被拒绝。请核对数字，重新生成二维码再试。")
                return
            case .waiting:
                guard status.digits != nil else { return endPairing(Self.message(ReadingProblem.unreadable)) }
                pairing = .waiting(status)
            }
            guard (try? await pause(.seconds(2))) != nil, !Task.isCancelled else { return }
            do {
                status = try await client.status()
            } catch let problem as ReadingProblem where problem.endsSession {
                guard !Task.isCancelled else { return }
                // The clock only chooses the words. The answer may have been given while this phone was locked.
                let late = status.state == .waiting && Double(status.expires) < Date().timeIntervalSince1970
                endPairing(late ? "等待确认已超过五分钟。请重新生成二维码。" : "配对请求已失效。请重新生成二维码。")
                return
            } catch {
                // Without an answer from the service nobody knows whether the page allowed it.
            }
        }
    }

    private func finish(_ client: ReadingClient, token: String, service: ServiceMode, status: PairingStatus,
                        remember: Bool, isKnown: Bool = false, instead: Connection? = nil) async throws {
        let info = try await client.capabilities()
        try Task.checkCancellation()
        // The connection that this one takes the place of may have ended meanwhile.
        if let instead, connection !== instead { return }
        let remember = instead == nil ? remember : remembers
        guard info.parsedService == service, info.paired else { throw ReadingProblem.wrongService }
        let old = connection
        old?.keepEdits()
        let new = Connection(client: client, token: token, info: info, service: service, expires: status.expires, notes: notes,
                             isKnown: isKnown || [replaced?.route.place, old?.route.place].contains(client.route.place), earlier: old?.store, send: send)
        new.session = self
        if remember {
            remembers = store.save(.init(service: service, route: client.route, token: token))
        } else {
            store.clear()
            remembers = false
        }
        // The next start could not open them.
        if !remembers { new.offline.erase() }
        // This phone reads one space at a time, so it gives the earlier one back.
        let earlier = old?.client ?? replaced.map { ReadingClient(route: $0.route, token: $0.token, send: send) }
        if let earlier, old?.token != token { Task { await leave(earlier) } }
        // That one may itself have been about to take the place of another.
        if instead == nil, let first = replaced?.earlier?.first, first.token != token, first.token != old?.token {
            let client = ReadingClient(route: first.route, token: first.token, send: send)
            Task { await leave(client) }
        }
        old?.ended = true
        old?.sync.stop()
        local?.dismiss()
        if let old, old.store !== new.store { old.clear() } else { old?.hidePages() }
        ReadingStore.dropQuotes(in: notes, except: new.store.identity)
        DraftStore.erase(in: notes, except: new.store.identity)
        FoldedSources.erase(in: notes, except: new.store.identity)
        OfflineShelf.erase(in: notes, except: new.store.identity)
        connection = new
        isExpired = false
        waiting = nil
        replaced = nil
        // A link opened while a saved connection was being checked still waits for its answer.
        if pairsService {
            pairing = nil
            // The person asked for this service just now. Its materials stand among those of this phone.
            if library != nil { showLibrary() }
        }
        if macPairing == nil { credential = "" }
        restoring = false
        restoreProblem = nil
        notice = remember && !remembers ? "无法把凭据存入钥匙串，退出 App 后需要重新配对。" : nil
        new.sync.start()
        startLibrarySync(new)
        welcome(new)
        Task { await followHandoff() }
    }

    private func endPairing(_ message: String) {
        credential = ""
        keepEarlierDevice()
        pairing = .failed(message)
    }

    /// A pairing that did not work out leaves the earlier device as it was.
    private func keepEarlierDevice() {
        if let waiting, store.load()?.token == waiting.token { store.clear() }
        if let replaced { store.save(replaced) }
        waiting = nil
        replaced = nil
        remembers = store.load() != nil
        work = nil
        // The check of a saved device gave way to this pairing.
        if connection == nil { restore() }
    }

    /// Closes the pairing page. A request that is waiting is withdrawn.
    public func cancelPairing() {
        // Closing a page that has sent nothing leaves the check of a saved device alone.
        guard pairing?.isBusy ?? false else {
            pairing = nil
            return
        }
        if let stopped = macPairing {
            stopped.cancel()
            let client: ReadingClient? = switch pairing {
            case .sending(let link), .uncertain(let link, _): ReadingClient(route: link.route, token: credential, send: send)
            default: macClient
            }
            Task {
                await stopped.value
                try? await client?.leave()
            }
            (credential, macPairing, macClient, pairing) = ("", nil, nil, nil)
            return
        }
        let stopped = work
        stopped?.cancel()
        work = nil
        let client: ReadingClient? = switch pairing {
        // It may have been registered, so withdraw it with the credential it would have.
        case .sending(let link), .uncertain(let link, _): ReadingClient(route: link.route, token: credential, send: send)
        default: waiting?.client
        }
        if let client {
            Task {
                // Leaving before the request has gone out would withdraw nothing.
                await stopped?.value
                try? await client.leave()
            }
        }
        credential = ""
        pairing = nil
        keepEarlierDevice()
    }

    // MARK: Restarting, leaving and losing access

    public func restore() {
        // A service that was paired before is a part of the library too.
        if library?.wasOpen == true || library != nil && !store.isEmpty, !showsLocal { showLibrary() }
        guard connection == nil, work == nil else { return }
        guard let saved = store.load() else {
            // Without a credential nobody can open these, and nobody would tell this phone to delete them.
            if store.isEmpty { OfflineShelf.erase(in: notes) }
            return
        }
        restoring = true
        restoreProblem = nil
        remembers = true
        replaced = saved.earlier?.first
        let client = ReadingClient(route: saved.route, token: saved.token, send: send)
        work = Task {
            do {
                let status = try await client.status()
                guard !Task.isCancelled else { return }
                if status.state == .allowed {
                    try await finish(client, token: saved.token, service: saved.service, status: status, remember: true, isKnown: saved.earlier == nil)
                } else {
                    restoring = false
                    await wait(client, token: saved.token, service: saved.service, status: status, remember: true)
                    // A refusal may have started the check of the earlier device, which is the current work now.
                    return
                }
            } catch {
                guard !Task.isCancelled else { return }
                restoring = false
                if (error as? ReadingProblem)?.endsSession == true, let replaced {
                    // The app was closed during a pairing that came to nothing.
                    self.replaced = nil
                    store.save(replaced)
                    work = nil
                    return restore()
                } else if error as? ReadingProblem == .expired {
                    // Kept, so that a later start learns when the access itself was taken away.
                    (remembers, isExpired) = (false, true)
                    if waitingHandoff != nil { (waitingHandoff, handoffProblem) = (nil, Self.pairFirst) }
                    notice = Self.expiredNotice
                } else if (error as? ReadingProblem)?.endsSession == true {
                    store.clear()
                    ReadingStore.dropQuotes(in: notes)
                    DraftStore.erase(in: notes)
                    OfflineShelf.erase(in: notes)
                    FoldedSources.erase(in: notes)
                    remembers = false
                    notice = "这台设备的授权已结束，可能已过期或被解除。请重新配对。"
                } else if [.unreachable, .lost].contains(error as? ReadingProblem), let start = OfflineShelf.start(in: notes, token: saved.token) {
                    readOffline(client, saved, start)
                } else {
                    restoreProblem = Self.message(error)
                }
            }
            work = nil
        }
    }

    /// The network or the person came back. Asks again for a service that could not be reached at the start.
    public func reconnect() {
        guard connection == nil, restoreProblem != nil, !restoring else { return }
        restore()
    }

    /// Opens what this phone kept. The first answer of the service decides whether it may stay.
    private func readOffline(_ client: ReadingClient, _ saved: SavedDevice, _ start: OfflineShelf.Start) {
        guard start.service == saved.service else { return restoreProblem = Self.message(ReadingProblem.unreachable) }
        let new = Connection(client: client, token: saved.token, info: start.info, service: start.service, expires: start.expires, notes: notes, isKnown: true, send: send)
        new.session = self
        new.unconfirmed = true
        connection = new
        new.sync.start()
        startLibrarySync(new)
        welcome(new)
    }

    /// The lists of this phone show what the service has.
    private func welcome(_ service: Connection) {
        guard let library else { return }
        openLibrary()
        local?.welcome(Guests(service, local: local!, library: library))
    }

    private func startLibrarySync(_ connection: Connection) {
        librarySync?.stop()
        guard let library else { return }
        let sync = LibrarySync(library: library, connection: connection)
        librarySync = sync
        guard sync.isPossible else { return }
        openLibrary()
        connection.store.erased = { [weak sync] in sync?.forgetStates() }
        local?.store.erased = { [weak sync] in sync?.forgetStates() }
        local?.store.changed = { [weak sync] _ in sync?.soon() }
        Task { [weak sync] in
            await library.tell { [weak sync] in Task { @MainActor [weak sync] in sync?.soon() } }
            await sync?.resume()
        }
    }

    public func setRemember(_ on: Bool) {
        guard let connection else { return }
        if on {
            remembers = store.save(.init(service: connection.service, route: connection.route, token: connection.token))
            notice = remembers ? nil : "无法把凭据存入钥匙串，退出 App 后需要重新配对。"
        } else {
            remembers = !store.clear()
            if !remembers { connection.offline.erase() }
        }
    }

    /// Removes this device from the service and forgets everything it showed.
    public func disconnect() async {
        let saved = store.load()
        let client = connection?.client ?? saved.map { ReadingClient(route: $0.route, token: $0.token, send: send) }
        // A pairing that was cut short has left an earlier device behind, which ends as well.
        let earlier = saved?.earlier?.first.flatMap { $0.token == connection?.token ? nil : ReadingClient(route: $0.route, token: $0.token, send: send) }
        forget(connection?.token ?? saved?.token, nil)
        // A pairing that fails later must not bring it back.
        if !pairsService { replaced = nil }
        for each in [client, earlier].compactMap({ $0 }) { await leave(each) }
    }

    /// The person learns when the service did not hear of it, because the credential stays valid there.
    private func leave(_ client: ReadingClient) async {
        do {
            try await client.leave()
        } catch let problem as ReadingProblem where problem.endsSession {
        } catch {
            notice = "已在这台设备上断开，但原来的服务没有答复。请到那台电脑或服务的设备列表里解除这台设备。"
        }
    }

    private func forget(_ token: String?, _ message: String?, expired: Bool = false) {
        // A new pairing in progress does not depend on the connection that ended.
        if !pairsService {
            work?.cancel()
            work = nil
        }
        if expired { connection?.keepEdits() }
        isExpired = expired
        connection?.ended = true
        // At once, and not after the next reading.
        local?.dismiss()
        if !expired { librarySync?.cancelDownload() }
        librarySync?.stop()
        librarySync = nil
        connection?.clear(keepsQuotes: expired)
        if !expired { ReadingStore.dropQuotes(in: notes); DraftStore.erase(in: notes); OfflineShelf.erase(in: notes); FoldedSources.erase(in: notes) }
        connection = nil
        restoring = false
        restoreProblem = nil
        if replaced?.token == token { replaced = nil }
        // The saved credential of a device whose days are over still removes that device once this phone paired again.
        if store.load()?.token == token, !expired { store.clear() }
        remembers = false
        notice = message
    }

    public func clearNotice() { notice = nil }

    /// Before the app is put away.
    public func saveNotes() {
        connection?.store.flush()
        local?.store.flush()
    }

    /// What the reader did last goes to the service before the app sleeps.
    public func leave() async {
        await local?.clipper?.leave()
        saveNotes()
        mac?.rest()
        await connection?.sync.leave()
        saveNotes()
    }

    /// Asks whether this device may still read, without reading anything.
    public func recheck() async {
        guard let connection else { return }
        do {
            let status = try await connection.client.status()
            guard connection.unconfirmed, status.state == .allowed else { return }
            let info = try await connection.client.capabilities()
            guard connection === self.connection, connection.unconfirmed else { return }
            if info.allowsTheSame(as: connection.info), status.expires == connection.expires {
                connection.unconfirmed = false
                await connection.sync.resume()
                Task { await librarySync?.resume() }
                await followHandoff()
                // These were asked for without a network. A list that is asking right now came here by itself.
                Task { await local?.refreshGuests() }
                for list in [connection.today, connection.shelf] where list.problem != nil && !list.loading { await list.reload() }
                if connection.brief.problem != nil || connection.facets.problem != nil || connection.reading.problem != nil { await connection.refreshToday() }
            } else {
                // The role or the abilities changed, so the screens start anew.
                try await finish(connection.client, token: connection.token, service: connection.service, status: status, remember: true, isKnown: true, instead: connection)
            }
        } catch {
            await check(error, from: connection)
        }
    }

    /// A refused reading call may concern one item only, so ask about the credential itself before clearing.
    func check(_ problem: Error, from failed: Connection) async {
        guard (problem as? ReadingProblem)?.endsSession == true, connection === failed else { return }
        do {
            if try await failed.client.status().state == .allowed { return }
        } catch ReadingProblem.expired {
            guard connection === failed else { return }
            return forget(failed.token, Self.expiredNotice, expired: true)
        } catch let problem as ReadingProblem where problem.endsSession {
        } catch { return }
        guard connection === failed else { return }
        forget(failed.token, "这台设备的授权已结束，可能已过期或被解除。请重新配对。")
    }

    // MARK: Messages

    static let pairFirst = "请先在这台设备上配对同一个账号，才能接着看。"
    static let expiredNotice = "这台设备的授权满30天，已经到期。重新配对同一个账号后，这里的划线、笔记和待提交内容都还在。"

    static func pairingMessage(_ error: Error, _ link: PairingLink) -> String {
        switch error as? ReadingProblem {
        case .refused(_, "pairing_used"): "配对码已被使用。如果不是你操作的，请在电脑上拒绝那个请求，再重新生成二维码。"
        case .refused(_, "invalid_pairing"), .refused(_, "invalid_credential"): "配对码已过期或已作废。请重新生成二维码。"
        case .refused(_, "access_denied"): "这个账号不能配对设备，或已经失去访问权限。"
        case .certificate: link.route.certificate == nil
            ? "服务的证书不受信任，已停止连接。"
            : "服务的证书与二维码不一致，已停止连接，没有发出配对码。请回到电脑上重新生成二维码。"
        case .wrongService: "连到的服务与二维码写明的不一致，已撤销这次配对。"
        case .unreachable where link.service == .personal:
            "连不上 Mac 上的 Spark。请确认两台设备在同一个局域网、Mac 上的 Spark 开着，并在系统「设置 → 隐私与安全性 → 本地网络」里允许 Spark。"
        case .unreachable where link.route.certificate != nil:
            "连不上电脑上的 Spark Team。请确认手机和电脑在同一个局域网、Spark Team 正在运行，并在系统「设置 → 隐私与安全性 → 本地网络」里允许 Spark。"
        default: message(error)
        }
    }

    static func message(_ error: Error) -> String {
        if let problem = error as? LocalLibrary.Problem { return problem.localizedDescription }
        return switch error as? ReadingProblem {
        case .unreachable: "连不上服务，请检查网络后重试。"
        case .lost: "没有收到完整答复，请重试。"
        case .certificate: "服务的证书与配对时不一致，已停止连接。如果电脑更换过证书，请重新配对。"
        case .wrongService: "服务的类型与配对时不一致。"
        case .expired: "这台设备的授权已到期，请重新配对。"
        case .revised: "引用的原文已经改过，原来的摘录不再显示。"
        case .refused(413, "storage_limit"): "你的存储空间已满，请联系管理员提高上限。"
        case .refused(404, _): "找不到这份资料，它可能已被移除，或不再与你共享。"
        case .refused(409, _): "资料刚刚更新过，请重新打开。"
        case .refused(429, _): "请求太频繁，请稍后再试。"
        case .refused(403, _), .refused(401, _): "没有权限读取。"
        case .refused(507, _): "服务所在电脑的存储空间已满，这次没有保存。请联系管理员。"
        case .refused(let status, _) where status >= 500: "服务暂时出错，请稍后重试。"
        default: "服务的答复无法读取，请更新 Spark 后重试。"
        }
    }
}
