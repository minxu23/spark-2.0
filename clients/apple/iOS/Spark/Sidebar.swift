import SparkCore
import SparkMobile
import SwiftUI

/// On an iPad every part of the app, one tap away: a list that floats over the page and is closed until asked for.
struct Sidebar: View {
    let connection: Connection
    @Environment(Place.self) private var place

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.2).ignoresSafeArea().onTapGesture { place.sidebar = false }.accessibilityHidden(true)
            List {
                Section {
                    ForEach(tabs, id: \.self) { tab in row(tab.name, image: tab.symbol, isChosen: place.tab == tab && (tab != .shelf || place.base == nil)) { (place.tab, place.base, place.shelf, place.today, place.topics) = (tab, nil, nil, nil, false) } }
                }
                // As on the shelf: its buttons, then its categories.
                Section {
                    if connection.hasLists { part(.starred, image: "star") }
                    ForEach(ShelfFilter.gathered, id: \.self) { category(ShelfFilter(category: $0)) }
                }
                TitledSection {
                    if connection.hasLists { part(.later, image: "clock") }
                    ForEach(connection.shelves, id: \.self) { category($0) }
                } header: { SectionTitle("分类") }
                if let shared = connection.facets.value?.lists?.shared, shared > 0, connection.hasLists {
                    Section { part(.shared, image: "person.2") }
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

    private func category(_ filter: ShelfFilter) -> some View {
        let unread = connection.unread(of: filter) ?? 0
        return row(filter.title, detail: unread > 0 ? unread.words : "", isChosen: isOpen(filter)) { place.open(filter) }
    }

    private func part(_ list: ShelfFilter.Collected, image: String) -> some View {
        let filter = ShelfFilter(list: list)
        return row(filter.title, image: image, isChosen: isOpen(filter)) { place.open(filter) }
    }

    private func row(_ title: String, image: String? = nil, detail: String = "", isChosen: Bool, open: @escaping () -> Void) -> some View {
        Button { open(); place.sidebar = false } label: {
            HStack(spacing: 12) {
                if let image { Image(systemName: image).foregroundStyle(Color.tone(.accent)).frame(width: 24).accessibilityHidden(true) }
                Text(title).lettered(.shelf).fontWeight(isChosen ? .bold : .medium).foregroundStyle(Color.tone(.ink))
                Spacer(minLength: 0)
                Text(detail).lettered(.status).foregroundStyle(Color.tone(.muted)).monospacedDigit()
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : []).plainRow()
    }
}
