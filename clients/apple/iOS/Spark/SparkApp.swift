import Network
import SparkCore
import SparkMobile
import SwiftUI

@main struct SparkApp: App {
    @State private var session = MobileSession(store: KeychainStore(service: "com.minxu.spark2.beta.device"),
                                              notes: .applicationSupportDirectory.appending(path: "Reading"),
                                              library: LocalLibrary(.applicationSupportDirectory.appending(path: "Local")),
                                              mac: KeychainStore(service: "com.minxu.spark2.beta.mac"),
                                              cable: CableLink())
    @State private var inbox = Inbox(folder: (Bundle.main.object(forInfoDictionaryKey: "SparkAppGroup") as? String).flatMap(InboxFolder.shared(group:)))
    @State private var vault = Vault(.applicationSupportDirectory.appending(path: "Vault"))
    @Environment(\.scenePhase) private var phase

    init() { Paint.lay(appearance.palette) }

    var body: some Scene {
        WindowGroup {
            SceneView()
                .environment(session)
                .environment(inbox)
                .environment(vault)
                .tint(Color.tone(.accent))
                .background { Shading(shade: appearance.shade) }
                .onChange(of: appearance.palette) { Paint.lay($1) }
                // The share sheet looks the same.
                .onChange(of: [appearance.palette.rawValue, appearance.shade.rawValue], initial: true) { inbox.folder?.look = (appearance.palette, appearance.shade) }
                .simplifiedChinese()
                // The system camera opens the same link as the scanner inside Spark. It is read once and never stored.
                .onOpenURL { session.open($0.absoluteString) }
                .onContinueUserActivity(SparkHandoffPayload.activityType) { session.take(SparkHandoffPayload(userInfo: $0.userInfo ?? [:])) }
                .task { session.restore() }
                .task { session.batchDevice = batchDevice }
                .task(id: session.connection?.id) { await session.runServiceBatches() }
                // A tablet, or a phone that unfolds to the size of one.
                .onGeometryChange(for: Bool.self) { min($0.size.width, $0.size.height) >= 560 } action: {
                    if $0 || UIDevice.current.userInterfaceIdiom == .pad { session.mac?.takesLarge = true }
                }
                .task {
                    // Pages that waited while Spark stayed open.
                    var network: String?
                    for await path in NWPathMonitor() {
                        let now = path.availableInterfaces.map(\.name).joined(separator: " ")
                        let changed = network != nil && network != now && path.status == .satisfied
                        if path.status == .satisfied { network = now }
                        if changed { session.episodes?.networkChanged() }
                        session.isOffline = path.status != .satisfied
                        // A cable needs no network.
                        session.mac?.resume()
                        guard !session.isOffline else { continue }
                        session.reconnect()
                        // On its own, so that a long queue holds nothing else up.
                        Task { await session.runServiceBatches() }
                        session.episodes?.resume()
                        await session.local?.clipper?.run()
                        await session.librarySync?.resume()
                        await session.local?.refreshGuests(always: false)
                        await session.writeBrief()
                    }
                }
                .task(id: session.mac == nil) {
                    // Asked about Wi-Fi alone: with a VPN the usual path may not say what lies under it.
                    for await path in NWPathMonitor(requiredInterfaceType: .wifi) {
                        session.mac?.isOnWiFi = path.status == .satisfied && !path.isExpensive
                    }
                }
                .onChange(of: session.episodes?.isWorking) { if let episodes = session.episodes { LongWork.follow(episodes) } }
                .onChange(of: session.episodes?.isAwaited == true || vault.isBringing || (session.mac?.progress?.all ?? 0) > 20) { UIApplication.shared.isIdleTimerDisabled = $1 }
                .onChange(of: vault.isOpen) { if !$1 { Formulas.shared.forget() } }
                .onChange(of: phase) {
                    switch phase {
                    case .active:
                        vault.back()
                        session.reconnect()
                        session.connection?.store.refresh()
                        session.connection?.drafts.load()
                        session.local?.store.refresh()
                        session.local?.drafts.load()
                        inbox.reload()
                        session.mac?.resume()
                        Task {
                            await session.connection?.sync.resume()
                            await session.librarySync?.resume()
                        }
                        Task {
                            await session.runServiceBatches()
                        }
                        // Pages that waited for a network.
                        Task {
                            await session.local?.clipper?.comeBack()
                            await session.local?.clipper?.run()
                            await session.subscriptions?.checkIfDue()
                            session.episodes?.resume()
                            await session.writeBrief()
                        }
                        session.episodes?.comeBack()
                    case .background:
                        vault.leave()
                        session.episodes?.leave()
                        leave()
                    default:
                        vault.cover()
                        session.saveNotes()
                    }
                }
        }
    }

    /// The system lets an app finish within a few seconds.
    private func leave() {
        session.saveNotes()
        let ending = Ending()
        ending.task = UIApplication.shared.beginBackgroundTask { ending.finish() }
        Task {
            await session.leave()
            ending.finish()
        }
    }

    private final class Ending {
        var task = UIBackgroundTaskIdentifier.invalid

        func finish() {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
    }
}

/// One window. On an iPad there may be several, and each has its own place and width.
private struct SceneView: View {
    @State private var place = Place()

    var body: some View { RootView().environment(place) }
}

/// Where the person is. It lives above the layout, so folding, rotating or resizing changes the layout and nothing else.
@Observable final class Place {
    enum Tab: Hashable { case today, shelf, review, mine }

    var tab = Tab.today
    var today: ShelfItem.Key?
    var shelf: ShelfItem.Key?
    /// Opened from beside the overview of the shelf. Back leads there, not to a list.
    var visit: ShelfItem.Key?
    /// The open part of the shelf. Nothing is open when a phone shows the overview.
    var base: ShelfFilter?
    /// What is open on top of the research projects under 「复盘」. Kept here, so that turning an iPad keeps it.
    /// It is only in memory, like what those pages show.
    var studies = [ResearchSpot]()
    /// The project or judgement that was opened from 「复盘」 itself, so that back leads there. Nil when all projects are open.
    var studied: ResearchSpot?
    /// The page of each project that was looked at last.
    var parts = [String: ResearchPart]()
    var review: ReviewChoice? { didSet { if review != .research { (studies, studied) = ([], nil) } } }
    /// The topics are open on the shelf.
    var topics = false
    /// 「保险箱」 is open on the shelf, and the file of its article that is shown on top.
    var vault = false { didSet { if !vault { vaultItem = nil } } }
    var vaultItem: Vault.Item?
    /// The part of the shelf that keeps the meeting or programme chosen for it.
    var keptSteps: ShelfFilter?
    var search = ""
    var searching = false
    /// The search of a phone, which lies over everything.
    var finding: Finding?
    /// The last step that can be taken back.
    var undo: Undo?
    /// All articles of one source, on the shelf.
    func open(source: String, category: String?, feedID: UUID? = nil) {
        if let category, !source.isEmpty, MediaIndex.Kind(rawValue: category) != nil {
            openGathering(category, source, feedID: feedID)
        } else {
            open(ShelfFilter(source: source))
        }
    }
    /// Opens all research projects, or one of them or a judgement alone.
    func study(_ spot: ResearchSpot? = nil) {
        review = .research
        (studies, studied) = ([], spot)
    }
    func open(_ part: ShelfFilter) {
        mediaLink = nil
        (tab, shelf, visit, base, finding) = (.shelf, nil, nil, part, nil)
        (topics, vault) = (false, false)
    }

    struct MediaLink: Equatable {
        let category: String
        let name: String
        let feedID: UUID?
    }
    var mediaLink: MediaLink?

    /// One meeting or one programme, on the shelf.
    func openGathering(_ category: String, _ name: String, feedID: UUID? = nil) {
        open(ShelfFilter(category: category))
        search = ""
        searching = false
        steps = GatheredSteps()
        keptSteps = nil
        mediaLink = MediaLink(category: category, name: name, feedID: feedID)
    }

    /// Keep the current stack (including Cloud), but leave the previous reader and track.
    func selectGathering(_ category: String, _ name: String) {
        shelf = nil
        visit = nil
        steps = category == "会议" ? GatheredSteps(meeting: name) : GatheredSteps(show: name)
    }

    /// Room for three columns: the overview, the list and an article, or the list, an article and its notes.
    var wide = false
    /// Room for an article and its notes, when the list leaves.
    var roomy = false
    /// No room for two columns: a list would lie over the article.
    var narrow = false
    /// Where the window is folded in the middle, when it stands half open.
    var fold: Fold?
    /// The window is wide and lower than wide: a second column stands on the right, beside a list or an article.
    var column = false
    /// The person has put it away.
    var columnHidden = false
    var mediaReview = false
    /// The floating sidebar of an iPad.
    var sidebar = false
    /// The width the window last came to rest at.
    var settledWidth = 0.0
    /// How often an iPad came to rest at another width.
    var relaid = 0
    /// A half folded screen has its right page whatever was chosen, so that nothing runs across the fold.
    var showsColumn: Bool { column && (!columnHidden || fold != nil) }
    /// The article on each tab whose notes stand beside it. They take the room of the overview, or of the list as well.
    var notesOwners = [Tab: UUID]()

    /// The narrowest window with that room.
    nonisolated static let threeColumns = 1100.0
    /// The widest window with a single column.
    nonisolated static let singleColumn = 740.0
    /// The narrowest window that leaves about 600 points for the text beside the notes.
    nonisolated static let notesColumn = 940.0
    /// The narrowest window with a column on the right.
    nonisolated static let columnWindow = 900.0

    /// Whether the article, or the article and its notes, leave no room for the list on this tab.
    func leavesList(on tab: Tab) -> Bool { notesOwners[tab] != nil && !wide || narrow && reads(on: tab) }

    /// The articles on the screen. Under 「我的」 no selection tells of them.
    var readers = 0
    var steps = GatheredSteps()
    /// The lists of which several rows are being chosen. Their bar takes the place of the tabs.
    var pickers = Set<ObjectIdentifier>()
    var isPicking: Bool { !pickers.isEmpty }
    /// Whether a phone shows something that needs the whole screen.
    var isFull: Bool { isPicking || (tab == .shelf && (visit != nil || steps.article != nil || readers > 0)) || (tab == .mine ? readers > 0 : tab == .review ? review?.isReading == true || readers > 0 : reads(on: tab)) }

    private func reads(on tab: Tab) -> Bool {
        switch tab {
        case .today: today != nil
        case .shelf: shelf != nil
        case .review: review != nil
        case .mine: false
        }
    }

    func go(to destination: MobileSession.Destination) {
        finding = nil
        switch destination {
        case .article(let key): (tab, today) = (.today, key)
        case .review(let id): (tab, review) = (.review, .session(id))
        case .tasks: tab = .mine
        }
    }

    func reset() {
        mediaLink = nil
        (tab, today, shelf, visit, search, searching) = (.today, nil, nil, nil, "", false)
        (base, review, finding, undo, sidebar, steps, parts) = (nil, nil, nil, nil, false, GatheredSteps(), [:])
        (topics, vault) = (false, false)
    }

    /// The service was left. What came from it closes, and so does a step that only it could take back.
    func leaveService() {
        if today?.isAway == true { today = nil }
        if shelf?.isAway == true { shelf = nil }
        if visit?.isAway == true { visit = nil }
        if steps.article?.isAway == true { steps.article = nil }
        if case .report(let key) = review, key.isAway { review = nil }
        if case .session = review { review = nil }
        if review == .research { review = nil }
        if base?.list == .shared || base?.list == .cloud || base?.owned == .others || base?.source.isEmpty == false || base?.fold.isEmpty == false { base = nil }
        (finding, undo, parts) = (nil, nil, [:])
    }

    /// Another text of the same article. False when the open tab shows it on top of something else.
    func swap(_ key: ShelfItem.Key, for other: ShelfItem.Key) -> Bool {
        guard finding == nil else { return false }
        switch tab {
        case .today where today == key: today = other
        case .shelf where visit == key: visit = other
        case .shelf where shelf == key: shelf = other
        default: return false
        }
        return true
    }

    /// Leaves an article that is gone. False when the open tab shows it on top of something else.
    func close(_ key: ShelfItem.Key) -> Bool {
        let isOpen = switch tab {
        case .today: today == key
        case .shelf: shelf == key
        case .review: review == .report(key)
        case .mine: false
        }
        if today == key { today = nil }
        if shelf == key { shelf = nil }
        if review == .report(key) { review = nil }
        return isOpen && finding == nil
    }

    /// A phone has a page for it. Elsewhere the list on the shelf has a field of its own.
    func search(_ part: ShelfFilter, isPhone: Bool) {
        if isPhone { finding = Finding(part: part) } else { (tab, base, shelf, searching) = (.shelf, part, nil, true) }
    }
}

struct Finding: Identifiable, Equatable {
    let id = UUID()
    let part: ShelfFilter
}

struct Undo: Identifiable {
    let id = UUID()
    let text: String
    let run: @MainActor () -> Void
}
