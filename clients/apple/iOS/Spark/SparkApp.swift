import SparkCore
import SparkMobile
import SwiftUI

@main struct SparkApp: App {
    @State private var session = MobileSession(store: KeychainStore(service: "com.minxu.spark2.beta.device"))
    @State private var place = Place()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(place)
                .tint(Color(.accent))
                .simplifiedChinese()
                // The system camera opens the same link as the scanner inside Spark. It is read once and never stored.
                .onOpenURL { session.open($0.absoluteString) }
                .task { session.restore() }
        }
    }
}

/// Where the person is. It lives above the layout, so folding, rotating or resizing changes the layout and nothing else.
@Observable final class Place {
    enum Tab: Hashable { case today, shelf, mine }

    var tab = Tab.today
    var today: ShelfItem.Key?
    var shelf: ShelfItem.Key?
    var search = ""
    var searching = false

    func reset() {
        (tab, today, shelf, search, searching) = (.today, nil, nil, "", false)
    }
}
