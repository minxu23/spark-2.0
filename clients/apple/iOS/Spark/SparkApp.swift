import Network
import SparkCore
import SparkMobile
import SwiftUI

@main struct SparkApp: App {
    @State private var session = MobileSession(store: KeychainStore(service: "com.minxu.spark2.beta.device"),
                                              notes: .applicationSupportDirectory.appending(path: "Reading"),
                                              library: LocalLibrary(.applicationSupportDirectory.appending(path: "Local")))
    @State private var inbox = Inbox(folder: (Bundle.main.object(forInfoDictionaryKey: "SparkAppGroup") as? String).flatMap(InboxFolder.shared(group:)))
    @Environment(\.scenePhase) private var phase

    init() { Paint.lay(appearance.palette) }

    var body: some Scene {
        WindowGroup {
            SceneView()
                .environment(session)
                .environment(inbox)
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
                .task {
                    // Pages that waited while Spark stayed open.
                    for await path in NWPathMonitor() where path.status == .satisfied {
                        session.reconnect()
                        session.episodes?.resume()
                        await session.local?.clipper?.run()
                        await session.librarySync?.resume()
                    }
                }
                .onChange(of: session.episodes?.isWorking) { if let episodes = session.episodes { LongWork.follow(episodes) } }
                .onChange(of: session.episodes?.isAwaited) { UIApplication.shared.isIdleTimerDisabled = $1 == true }
                .onChange(of: phase) {
                    switch phase {
                    case .active:
                        session.reconnect()
                        session.connection?.store.refresh()
                        session.connection?.drafts.load()
                        session.local?.store.refresh()
                        session.local?.drafts.load()
                        inbox.reload()
                        Task {
                            await session.connection?.sync.resume()
                            await session.librarySync?.resume()
                        }
                        // Pages that waited for a network.
                        Task {
                            await session.local?.clipper?.comeBack()
                            await session.local?.clipper?.run()
                            await session.subscriptions?.checkIfDue()
                            session.episodes?.resume()
                        }
                        session.episodes?.comeBack()
                    case .background:
                        session.episodes?.leave()
                        leave()
                    default: session.saveNotes()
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
    /// The open part of the shelf. Nothing is open when a phone shows the overview.
    var base: ShelfFilter?
    var review: ReviewChoice?
    var search = ""
    var searching = false
    /// All articles of one source, on the shelf.
    func open(source: String) { (tab, shelf, base) = (.shelf, nil, ShelfFilter(source: source)) }

    /// Room for three columns: the overview, the list and an article, or the list, an article and its notes.
    var wide = false
    /// Room for an article and its notes, when the list leaves.
    var roomy = false
    /// No room for two columns: a list would lie over the article.
    var narrow = false
    /// Where the window is folded in the middle, when it stands half open.
    var fold: Fold?
    /// The article on each tab whose notes stand beside it. They take the room of the overview, or of the list as well.
    var notesOwners = [Tab: UUID]()

    /// The narrowest window with that room.
    nonisolated static let threeColumns = 1100.0
    /// The widest window with a single column.
    nonisolated static let singleColumn = 740.0
    /// The narrowest window that leaves about 600 points for the text beside the notes.
    nonisolated static let notesColumn = 940.0

    /// Whether the article, or the article and its notes, leave no room for the list on this tab.
    func leavesList(on tab: Tab) -> Bool { notesOwners[tab] != nil && !wide || narrow && reads(on: tab) }

    /// The articles on the screen. Under 「我的」 no selection tells of them.
    var readers = 0
    /// The lists of which several rows are being chosen. Their bar takes the place of the tabs.
    var pickers = Set<ObjectIdentifier>()
    var isPicking: Bool { !pickers.isEmpty }
    /// Whether a phone shows something that needs the whole screen.
    var isFull: Bool { isPicking || (tab == .mine ? readers > 0 : reads(on: tab)) }

    private func reads(on tab: Tab) -> Bool {
        switch tab {
        case .today: today != nil
        case .shelf: shelf != nil
        case .review: review != nil
        case .mine: false
        }
    }

    func go(to destination: MobileSession.Destination) {
        switch destination {
        case .article(let key): (tab, today) = (.today, key)
        case .review(let id): (tab, review) = (.review, .session(id))
        case .tasks: tab = .mine
        }
    }

    func reset() {
        (tab, today, shelf, search, searching) = (.today, nil, nil, "", false)
        (base, review) = (nil, nil)
    }

    /// Leaves an article that is gone. False when the open tab shows it on top of something else.
    func close(_ key: ShelfItem.Key) -> Bool {
        let shows = switch tab {
        case .today: today == key
        case .shelf: shelf == key
        case .review: review == .report(key)
        case .mine: false
        }
        if today == key { today = nil }
        if shelf == key { shelf = nil }
        if review == .report(key) { review = nil }
        return shows
    }

    /// Searches everything, wherever the person was.
    func searchAll() {
        (tab, base, shelf, searching) = (.shelf, ShelfFilter(), nil, true)
    }
}
