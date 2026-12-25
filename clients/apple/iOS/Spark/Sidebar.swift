import SparkCore
import SparkMobile
import SwiftUI

/// On an iPad every part of the app, one tap away: a list that floats over the page and is closed until asked for.
struct Sidebar: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.2).ignoresSafeArea().onTapGesture { place.sidebar = false }.accessibilityHidden(true)
            List {
                Section {
                    ForEach(tabs, id: \.self) { tab in row(tab.name, image: tab.symbol, isChosen: place.tab == tab && (tab != .shelf || place.base == nil && place.research[.shelf] == nil)) { (place.tab, place.base, place.shelf, place.today, place.research) = (tab, nil, nil, nil, [:]) } }
                }
                TitledSection {
                    ForEach(connection.shelves, id: \.self) { filter in
                        let unread = connection.unread(of: filter) ?? 0
                        row(filter.title, detail: unread > 0 ? unread.words : "", isChosen: isOpen(filter)) { place.open(filter) }
                    }
                } header: { SectionTitle("分类") }
                if let research = session.connection?.research {
                    Section { row("研究项目", image: "text.magnifyingglass", detail: research.reviews.isEmpty ? "" : "\(research.reviews.count) 项待复核", isChosen: place.tab == .shelf && place.research[.shelf] != nil) { place.open(ShelfFilter()); place.base = nil; place.study(.projects, on: .shelf) } }
                }
                if connection.hasLists {
                    Section {
                        part(.starred, image: "star")
                        part(.later, image: "clock")
                        if let shared = connection.facets.value?.lists?.shared, shared > 0 { part(.shared, image: "person.2") }
                    }
                }
            }
            .pageList()
            .frame(width: 300)
            .background(Color.tone(.paper).shadow(.drop(color: .black.opacity(0.15), radius: 18, x: 4)), ignoresSafeAreaEdges: .all)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { place.sidebar = false }
        }
        .task { if connection.facets.value == nil { await connection.facets.load() } }
    }

    private var tabs: [Place.Tab] { [.today, .shelf] + (connection.hasReviews || connection.hasFilters ? [.review] : []) + [.mine] }

    private func isOpen(_ filter: ShelfFilter) -> Bool { place.tab == .shelf && place.base == filter }

    private func part(_ list: ShelfFilter.Collected, image: String) -> some View {
        let filter = ShelfFilter(list: list)
        return row(filter.title, image: image, isChosen: isOpen(filter)) { place.open(filter) }
    }

    private func row(_ title: String, image: String? = nil, detail: String = "", isChosen: Bool, open: @escaping () -> Void) -> some View {
        Button { open(); place.sidebar = false } label: {
            HStack(spacing: 12) {
                if let image { Image(systemName: image).foregroundStyle(Color.tone(.accent)).frame(width: 24).accessibilityHidden(true) }
                Text(title).lettered(.shelf).fontWeight(isChosen ? .bold : nil).foregroundStyle(Color.tone(.ink))
                Spacer(minLength: 0)
                Text(detail).lettered(.status).foregroundStyle(Color.tone(.muted)).monospacedDigit()
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : []).plainRow()
    }
}
