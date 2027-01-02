import Foundation
import Observation
import os
import SparkCore

/// One of the topics that the person follows most these days.
public struct FocusTopic: Codable, Sendable, Equatable, Identifiable {
    /// An article of the person's own that a sentence rests on.
    public struct Article: Codable, Sendable, Equatable {
        let kind: String
        let id: String
        let isAway: Bool

        init(_ key: ShelfItem.Key) { (kind, id, isAway) = (key.kind.rawValue, key.id, key.isAway) }

        public var key: ShelfItem.Key? { ResourceKind(rawValue: kind).map { ShelfItem.Key(kind: $0, id: id, isAway: isAway) } }
    }

    /// One sentence about what changed, and where it comes from.
    public struct Line: Codable, Sendable, Equatable, Identifiable {
        public let text: String
        public let source: String
        /// As the source gave it. Empty where it gave none.
        public let date: String
        /// A page on the web, or nil for an article of the person's own.
        public let link: URL?
        public let article: Article?

        public var id: String { text }
    }

    public struct Project: Codable, Sendable, Equatable, Identifiable {
        public let name: String
        public let about: String
        public let link: URL

        public var id: String { name }
    }

    public var name: String
    public var words: [String]
    public var read: Int
    public var clipped: Int
    public var lines: [Line]
    public var judgement: String
    public var projects: [Project]

    public var id: String { name }
}

/// 「最近关注」: the three topics that the person read and clipped most in the last two weeks.
///
/// Off until the person turns it on, and the web until they turn that on too. At most once a day.
/// What goes where: the chosen model reads titles and beginnings of the person's own articles, as for the brief of the day.
/// Whatever searches the web, the model's own search and GitHub, is given the names and key words of the topics and nothing else.
@MainActor @Observable public final class RecentFocus {
    struct Saved: Codable, Equatable {
        var version = 1
        var isOn = false
        var usesWeb = false
        /// Names of topics that the person does not want to see.
        var dropped = [String]()
        var topics = [FocusTopic]()
        var made: Date?
        var tried: Date?
        var triedWithWeb: Date?
        /// Whether `topics` were written with what the web says.
        var fromWeb = false
        /// The accounts of services whose articles went into `topics`.
        var accounts = Set<String>()
        var problem: String?
        /// The chosen `ProjectOrder`. Nil before anything was chosen.
        var order: String?
    }

    public enum Status: Equatable, Sendable {
        case off, needsModel
        /// 「联网与花费」 is off.
        case needsSpending
        case working(String)
        case failed(String)
        /// Too little was read to speak of a topic.
        case tooFew
        case ready
    }

    private(set) var saved = Saved()
    private(set) var step: String?
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// A run that was stopped must not write over what came after it.
    @ObservationIgnored private var round = 0

    public init() {}

    public var isOn: Bool { saved.isOn }
    public var usesWeb: Bool { saved.usesWeb }
    public var made: Date? { saved.made }
    public var fromWeb: Bool { saved.fromWeb }
    public var isWorking: Bool { step != nil }
    public var dropped: [String] { saved.dropped }
    /// It counts from the next run on. Choosing pays for nothing.
    public var order: ProjectOrder {
        get { saved.order.flatMap(ProjectOrder.init) ?? .rising }
        set { change { $0.order = newValue.rawValue } }
    }

    // MARK: Keeping

    func open(_ folder: URL) {
        let new = folder.appending(path: "recent-focus.json")
        guard file != new else { return }
        (file, saved) = (nil, Saved())
        // One that cannot be read now, such as on a locked phone, is read again the next time.
        if FileManager.default.fileExists(atPath: new.path) {
            guard let old = Self.read(new) else { return }
            saved = old
        }
        file = new
    }

    /// Nil when it cannot be read, or a newer build wrote it.
    private static func read(_ file: URL) -> Saved? {
        guard let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Saved.self, from: data), kept.version == 1 else { return nil }
        return kept
    }

    /// Whether what was changed is on the disk now.
    @discardableResult private func change(_ change: (inout Saved) -> Void) -> Bool {
        guard let file else { return false }
        // What cannot be read is not written over.
        if FileManager.default.fileExists(atPath: file.path), Self.read(file) == nil { return false }
        change(&saved)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try JSONEncoder().encode(saved).write(to: file, options: LocalLibrary.options) } catch { return false }
        return true
    }

    private func stop() {
        work?.cancel()
        (work, step) = (nil, nil)
        round += 1
    }

    /// Turning it off takes away what was written.
    func turn(on: Bool) {
        if !on { stop() }
        change {
            $0.isOn = on
            if !on { ($0.topics, $0.made, $0.accounts, $0.fromWeb, $0.problem) = ([], nil, [], false, nil) }
        }
    }

    func turn(web: Bool) {
        if !web { stop() }
        change { $0.usesWeb = web }
    }

    /// Another account is connected than the one whose articles were read. Nothing of it stays, not even a name.
    /// The day that was paid for still counts.
    func leave(unless here: Set<String>) {
        guard !here.isEmpty, !saved.accounts.isSubset(of: here) else { return }
        stop()
        change { ($0.topics, $0.dropped, $0.made, $0.accounts, $0.fromWeb, $0.problem) = ([], [], nil, [], false, nil) }
    }

    /// 「不关注这个」.
    public func drop(_ name: String) {
        change {
            if !$0.dropped.contains(name) { $0.dropped.append(name) }
            $0.topics.removeAll { $0.name == name }
        }
    }

    public func restore(_ name: String) { change { $0.dropped.removeAll { $0 == name } } }

    // MARK: A run

    func isDue(canSearch: Bool, now: Date = .now) -> Bool {
        guard saved.isOn, work == nil else { return false }
        let day = PhoneBrief.day(now)
        // A clock that was wrong must not keep it away for ever.
        func isOld(_ date: Date?) -> Bool { date.map { $0 < day || $0 > now.addingTimeInterval(86_400) } ?? true }
        if isOld(saved.tried) { return true }
        // The web was turned on after today's topics were written without it.
        return saved.usesWeb && canSearch && !saved.fromWeb && isOld(saved.triedWithWeb)
    }

    struct Input: Sendable {
        let articles: [FocusWriting.Seen]
        let quotes: [String]
        let accounts: Set<String>
    }

    /// Runs one round. `stillAllowed` is asked before every paid request.
    func start(client asked: ModelClient, now: Date = .now, input: @escaping @MainActor () async throws -> Input,
               stillAllowed: @escaping @MainActor () -> Bool) {
        // Whether the service answered once, which it may have been paid for.
        let answered = OSAllocatedUnfairLock(initialState: false)
        let client = ModelClient(choice: asked.choice, key: asked.key) { request in
            let answer = try await asked.load(request)
            if answer.status == 200 { answered.withLock { $0 = true } }
            return answer
        }
        var search = saved.usesWeb ? FocusSearch(client) : nil
        search?.order = order
        round += 1
        let mine = round
        step = "正在挑选最近读过的内容"
        work = Task { [weak self] in
            // The notes of an earlier round of today, which was paid for.
            var before: (tried: Date?, web: Date?) = (nil, nil)
            do {
                let input = try await input()
                guard let self, self.round == mine else { return }
                guard input.articles.count >= FocusWriting.fewest else {
                    // Nothing was asked, so another look later today costs nothing.
                    self.change { ($0.topics, $0.made, $0.accounts, $0.problem) = ([], now, [], nil) }
                    self.finish(mine)
                    return
                }
                before = (self.saved.tried, self.saved.triedWithWeb)
                let isNoted = self.change {
                    $0.tried = now
                    // Also when this service cannot search: changing the service later is no new round.
                    if $0.usesWeb { $0.triedWithWeb = now }
                }
                // Without this note on the disk, the same day could be paid for again and again.
                guard isNoted else { self.finish(mine); return }
                let writing = FocusWriting(client: client, search: search, now: now) { words in
                    guard self.round == mine, stillAllowed() else { throw CancellationError() }
                    self.step = words
                }
                let topics = try await writing.topics(input.articles, quotes: input.quotes, dropped: self.saved.dropped)
                guard self.round == mine else { return }
                self.change { saved in
                    let dropped = saved.dropped
                    (saved.topics, saved.made, saved.accounts, saved.fromWeb, saved.problem) = (topics.filter { !dropped.contains($0.name) }, now, input.accounts, search != nil, nil)
                }
            } catch is CancellationError {
            } catch {
                guard let self, self.round == mine else { return }
                let broken = error as? ModelClient.Interrupted
                self.change {
                    $0.problem = broken?.reason ?? error.localizedDescription
                    // Without a network, or stopped by the limit, before the first answer nothing was paid, and it goes on by itself.
                    if broken.map({ !$0.isBroken }) ?? (error is Spending.Stopped || error is Spending.Unsent), !answered.withLock({ $0 }) { ($0.tried, $0.triedWithWeb) = before }
                }
            }
            self?.finish(mine)
        }
    }

    private func finish(_ mine: Int) {
        guard round == mine else { return }
        (work, step) = (nil, nil)
    }

    /// Waits for the round that goes on.
    func settled() async { await work?.value }

    /// The person asks for another try after one that did not work.
    func forgetTry() { change { ($0.tried, $0.triedWithWeb, $0.problem) = (nil, nil, nil) } }
}

extension LocalLibrary {
    /// What is read of an article of this phone: its summary or else its text. The line of the list alone says too little.
    func beginning(of entry: Entry) -> String {
        guard let stored = entries[entry.id], stored.page == nil, let parts = try? LibraryText(stored, in: folder(entry.id)).parts() else { return entry.summary }
        let found = parts.summary.isEmpty ? parts.text : parts.summary
        return found.isEmpty ? entry.summary : found
    }

    /// What the person read or clipped since `since`, newest first. Their own notes, reports and what others share are left out.
    ///
    /// Another kind of material, such as what followed firms wrote lately, would be gathered beside this one.
    func seen(since: Date, _ own: [String: State], _ there: Guests.Snapshot?, here: Set<String> = []) throws -> [FocusWriting.Seen] {
        try load()
        let (lists, states) = lists(own, there)
        let begin = Int(since.timeIntervalSince1970)
        return try lists.present(by: .newest).compactMap { entry -> FocusWriting.Seen? in
            guard !["报告", "简报", "随手记"].contains(entry.category) else { return nil }
            let row = lists.isAway(entry.id) ? lists.rows[entry.id] : nil
            guard row?.away != .shared else { return nil }
            let state = states[entry.id]
            // Nothing is sent of an account that is not connected.
            if row == nil, !Self.services(try accounts(of: [entry.id], states)).isSubset(of: here) { return nil }
            let opened = state?.opened.flatMap { $0 >= since ? Int($0.timeIntervalSince1970) : nil }
            // What was moved here from elsewhere keeps the day on which it was collected.
            let clipped = entry.category == "剪藏" && min(entry.created, entry.updated) >= begin ? min(entry.created, entry.updated) : nil
            guard let moment = [opened, clipped].compactMap({ $0 }).max() else { return nil }
            let words = row == nil ? beginning(of: entry) : entry.summary
            return FocusWriting.Seen(key: row?.key ?? ShelfItem.Key(kind: .doc, id: entry.id), title: entry.title, source: entry.source, words: words,
                                     moment: moment, isClipped: clipped != nil, isMarked: !(state?.marks.isEmpty ?? true))
        }
        .sorted { ($0.moment, $0.key.name) > ($1.moment, $1.key.name) }
    }
}

extension MobileSession {
    private var focusAssistant: Assistant? { episodes?.assistant }

    /// The model that writes the brief of the day writes this too. None is taken that the person did not choose.
    public var focusModel: ModelChoice? { focusAssistant?.briefChoice }

    /// Whether the model that was chosen can search the web itself, with the key that is there.
    public var focusCanSearch: Bool { focusModel.map { FocusSearch.works(with: $0.provider) } ?? false }

    public var focusStatus: RecentFocus.Status {
        if !recentFocus.isOn { return .off }
        if focusModel == nil { return .needsModel }
        if !spending.isOn { return .needsSpending }
        if let step = recentFocus.step { return .working(step) }
        if let problem = recentFocus.saved.problem { return .failed(problem) }
        // Nothing is said before a first round has come to an end.
        // Those that the person dropped, or that another account brought, say nothing about how much was read.
        return recentFocus.saved.topics.isEmpty && recentFocus.saved.dropped.isEmpty && recentFocus.made != nil ? .tooFew : .ready
    }

    var focusAccounts: Set<String> { Set([local?.guests?.service.identity.file, connection?.identity.file].compactMap { $0 }) }

    /// Those of another account are not shown.
    public var focusTopics: [FocusTopic] {
        guard recentFocus.isOn else { return [] }
        return recentFocus.saved.accounts.isSubset(of: focusAccounts) ? recentFocus.saved.topics : []
    }

    /// Reads what was kept. Cheap, and safe to call again.
    public func openFocus() {
        openLibrary()
        if let library {
            recentFocus.open(library.root)
            spending.open(library.root)
        }
    }

    /// 「联网与花费」. Turning it off stops what goes on; turning it on begins what is due.
    public func setSpending(on: Bool) {
        openFocus()
        openOrgViews()
        spending.turn(on: on)
        if !on {
            recentFocus.turn(web: false)
            return
        }
        Task {
            await updateFocus()
            await updateOrgViews()
        }
    }

    public func setFocus(on: Bool) {
        openFocus()
        recentFocus.turn(on: on)
        Task { await updateFocus() }
    }

    public func retryFocus() {
        recentFocus.forgetTry()
        Task { await updateFocus() }
    }

    /// Writes the topics of the day when it is time for that.
    public func updateFocus(now: Date = .now) async {
        openFocus()
        guard !isOffline, let local, let assistant = focusAssistant else { return }
        assistant.reload()
        guard spending.isOn else { return }
        // Searching the web is what that switch allows.
        if !recentFocus.usesWeb { recentFocus.turn(web: true) }
        guard let chosen = assistant.briefClient else { return }
        let client = ModelClient(choice: chosen.choice, key: chosen.key, load: spending.metered(chosen.load))
        guard recentFocus.isDue(canSearch: focusCanSearch, now: now) else { return }
        for _ in 0..<150 where restoring { try? await pause(.milliseconds(200)) }
        await local.refreshGuests(always: false)
        recentFocus.leave(unless: focusAccounts)
        // Another call may have been quicker.
        guard recentFocus.isDue(canSearch: focusCanSearch, now: now) else { return }
        let here = focusAccounts
        recentFocus.start(client: client, now: now) { [weak self] in
            guard let self, let library = self.library, let local = self.local else { throw LocalLibrary.Problem.closed }
            let since = now.addingTimeInterval(-FocusWriting.window), states = local.store.states
            let articles = try await library.seen(since: since, states, local.guests?.snapshot, here: here)
            var accounts = try await library.accounts(of: articles.filter { !$0.key.isAway }.map(\.key.id), states)
            if articles.contains(where: \.key.isAway), let service = local.guests?.service { accounts.insert(service.identity.file) }
            // Only the highlights are sent, so only their accounts count.
            let interests = await local.interests(now: now, projects: false)
            let marked = LocalLibrary.services(interests.accounts)
            let isOurs = marked.isSubset(of: here)
            return .init(articles: articles, quotes: isOurs ? interests.quotes : [], accounts: LocalLibrary.services(accounts).union(isOurs ? marked : []))
        } stillAllowed: { [weak assistant] in
            assistant?.allows(client.choice) == true
        }
    }

    /// The article of the person's own that a sentence rests on, ready to read. Nil when it is gone.
    public func focusPage(_ article: FocusTopic.Article) async -> ReaderPage? {
        guard let local, let library, let key = article.key else { return nil }
        guard let item = try? await library.listed([key], local.store.states, local.guests?.snapshot)[key] else { return nil }
        return local.page(item)
    }
}
