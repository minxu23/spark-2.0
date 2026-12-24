import SparkCore
import SparkMobile
import SwiftUI

@main struct SparkApp: App {
    @State private var session = MobileSession(store: KeychainStore(service: "com.minxu.spark2.beta.device"),
                                              notes: .applicationSupportDirectory.appending(path: "Reading"))
    @State private var place = Place()
    @State private var inbox = Inbox(folder: (Bundle.main.object(forInfoDictionaryKey: "SparkAppGroup") as? String).flatMap(InboxFolder.shared(group:)))
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(place)
                .environment(inbox)
                .tint(Color.tone(.accent))
                .simplifiedChinese()
                // The system camera opens the same link as the scanner inside Spark. It is read once and never stored.
                .onOpenURL { session.open($0.absoluteString) }
                .task { session.restore() }
                .onChange(of: phase) {
                    if phase == .active { session.connection?.store.refresh(); inbox.reload() } else { session.saveNotes() }
                }
        }
    }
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
    /// The narrowest window for a list and an article beside it.
    nonisolated static let twoColumns = 700.0
    /// The narrowest window that leaves about 600 points for the text beside the notes.
    nonisolated static let notesColumn = 940.0

    /// Whether the article, or the article and its notes, leave no room for the list on this tab.
    func leavesList(on tab: Tab) -> Bool { notesOwners[tab] != nil && !wide || narrow && reads(on: tab) }

    private func reads(on tab: Tab) -> Bool {
        switch tab {
        case .today: today != nil
        case .shelf: shelf != nil
        case .review: review != nil
        case .mine: false
        }
    }

    func reset() {
        (tab, today, shelf, search, searching) = (.today, nil, nil, "", false)
        (base, review) = (nil, nil)
    }

    /// Searches everything, wherever the person was.
    func searchAll() {
        (tab, base, shelf, searching) = (.shelf, ShelfFilter(), nil, true)
    }
}
