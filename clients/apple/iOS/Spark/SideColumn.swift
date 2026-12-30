import SparkCore
import SparkMobile
import SwiftUI

extension View {
    /// Puts a second column on the right of a list where the window is wide. In the half open state it lies beyond the fold.
    /// `topped` is false where the whole page was already moved down below the row of an iPad.
    func besideColumn(_ isShown: Bool = true, topped: Bool = true, washed: Bool = false, @ViewBuilder column: () -> some View) -> some View {
        modifier(BesideColumn(isShown: isShown, topped: topped, washed: washed, column: column()))
    }

    /// Puts the column away and brings it back.
    func columnButton(_ isShown: Bool = true) -> some View { modifier(ColumnButton(isShown: isShown)) }
}

extension EnvironmentValues {
    @Entry var padWindowWidth: CGFloat = 0
}

// The four columns start at different safe-area edges. Only their horizontal
// position belongs to the column. The tab draws the rule below its toolbar.
struct PadDividerKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

enum SideColumn {
    /// The column of a window as wide as an iPad on its side is 284, as the design draws it.
    static func width(in window: Double) -> Double { window >= 1100 ? 284 : min(284, max(248, window * 0.22)) }
}

private struct BesideColumn<Column: View>: ViewModifier {
    let isShown: Bool
    let topped: Bool
    /// Whether the column has the colour of the dark behind it, as the page beside it has.
    let washed: Bool
    let column: Column
    @Environment(\.colorScheme) private var scheme
    @Environment(Place.self) private var place
    @Environment(\.padWindowWidth) private var padWindowWidth
    @State private var width = 0.0
    @State private var left = 0.0
    @Environment(\.blueWash) private var isWash
    @Environment(\.isPadTop) private var isPadTop
    @Environment(\.isPhone) private var isPhone

    func body(content: Content) -> some View {
        let shows = isShown && place.showsColumn
        let fold = shows ? place.fold.map { Fold(start: $0.start - left, end: $0.end - left, window: width) }.flatMap { $0.start > 1 ? $0 : nil } : nil
        // The column starts below the row of an iPad, also where only the page inside has that row.
        let isPad = !isPhone && UIDevice.current.userInterfaceIdiom == .pad
        // The same view at every width, so that nothing is made anew when the window changes.
        HStack(spacing: 0) {
            content.environment(\.hasOuterColumn, isShown).environment(\.hasColumnBeside, shows)
                .frame(maxWidth: isPadTop ? BlueTopMeasure.widest : .infinity)
                // A page that does not start at the edge of the window keeps as much clear before the fold.
                .padding(.trailing, fold == nil ? 0 : left)
                // Both sides would share the room alike, which ends the first one short of the fold.
                .frame(minWidth: fold?.start, maxWidth: fold?.start ?? .infinity)
            if shows {
                if isPad {
                    Color.clear.frame(width: 1)
                        .background {
                            if isWash || (washed && scheme == .dark) {
                                Color.tone(.paper).overlay(alignment: .top) { BlueWash() }.ignoresSafeArea()
                            }
                        }
                        .anchorPreference(key: PadDividerKey.self, value: .bounds) { $0 }
                } else {
                    Color.tone(.rule).frame(width: 1).ignoresSafeArea()
                }
                if let fold { Color.clear.frame(width: fold.end - fold.start - 1) }
                column.environment(\.isAside, true).environment(\.blueWash, isWash || washed && scheme == .dark).safeAreaInset(edge: .top, spacing: 0) { if isPad, topped { Color.clear.frame(height: BlueTopMeasure.titleRow + BlueTopMeasure.cardGap + BlueTopMeasure.padGap) } }
                    .frame(width: isPad && fold == nil ? SideColumn.width(in: padWindowWidth) : nil)
                    .frame(maxWidth: isPad ? nil : (fold == nil ? SideColumn.width(in: width) : .infinity))
                    .background {
                        if washed, scheme == .dark {
                            Color.tone(.paper).overlay(alignment: .top) { BlueWash() }.ignoresSafeArea(edges: [.top, .bottom, .trailing])
                        }
                    }
            }
        }
        .onGeometryChange(for: Double.self) { $0.widthToEdge } action: { width = $0 }
        // The rail of an iPhone Duo stands beside this view, so the view does not end where the window does.
        .onGeometryChange(for: Double.self) { $0.frame(in: .global).minX } action: { left = $0 }
        // Clear where the page behind draws its own colour.
        .background(isWash ? Color.clear : Color.tone(.paper))
    }
}

private struct ColumnButton: ViewModifier {
    let isShown: Bool
    @Environment(Place.self) private var place

    func body(content: Content) -> some View {
        content.toolbar {
            if place.column, isShown {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(place.columnHidden ? "显示右栏" : "收起右栏", systemImage: "sidebar.right") { place.columnHidden.toggle() }
                }
            }
        }
    }
}

extension View {
    /// An open Duo keeps the buttons of a page in the bar at its side, which takes them from what stands at that edge.
    /// Where a column stands around the page, the column has to bring them.
    func edgeButtons(@ViewBuilder _ buttons: () -> some View) -> some View { modifier(EdgeButtons(buttons: buttons())) }
}

private struct EdgeButtons<Buttons: View>: ViewModifier {
    let buttons: Buttons
    @Environment(\.isPhone) private var isPhone
    @Environment(Place.self) private var place

    func body(content: Content) -> some View {
        if !isPhone, UIDevice.current.userInterfaceIdiom != .pad {
            NavigationStack {
                content.ignoresSafeArea(.container, edges: .top)
                    .contentMargins(.top, BlueTopMeasure.openTop, for: .scrollContent)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { buttons }
                        if place.column {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button(place.columnHidden ? "显示右栏" : "收起右栏", systemImage: "sidebar.right") { place.columnHidden.toggle() }
                            }
                        }
                    }
                    .navigationBarTitleDisplayMode(.inline)
                    .modifier(ClearStack())
            }
        } else {
            content
        }
    }
}

/// Lets the colour behind the column through the stack that brings its buttons.
private struct ClearStack: ViewModifier {
    @Environment(\.blueWash) private var isWash

    func body(content: Content) -> some View {
        if #available(iOS 18, *), isWash {
            content.containerBackground(.clear, for: .navigation)
        } else {
            content
        }
    }
}

/// The parts of the shelf, as a column beside a page lists them.
struct ShelfCategories: View {
    let connection: Connection
    @Environment(Place.self) private var place

    var body: some View {
        if connection.facets.value != nil {
            TitledSection {
                let shelves = ShelfFilter.gathered.map { ShelfFilter(category: $0) } + connection.shelves
                ForEach(shelves, id: \.self) { filter in
                    let unread = connection.unread(of: filter) ?? 0
                    Button { place.open(filter) } label: {
                        HStack {
                            Text(filter.title).lettered(.summary).foregroundStyle(Color.tone(.ink))
                            Spacer(minLength: 0)
                            if unread > 0 { Text(unread.words).lettered(.status).foregroundStyle(Color.tone(.muted)).monospacedDigit() }
                        }
                        .frame(minHeight: 40).contentShape(.rect)
                    }
                    // No lines between them.
                    .buttonStyle(.plain).linedRow(top: 0, bottom: 0, isLast: true)
                }
            } header: { SectionTitle("分类") }
        }
    }
}

/// What Spark suggests, where a column has it.
private struct PicksSection: View {
    let connection: Connection
    let open: (ShelfItem.Key) -> Void

    var body: some View {
        let picks = (connection.picks ?? []).map { connection.merged($0.item) }
        let unread = connection.facets.value?.lists?.unread
        if !picks.isEmpty, unread != 0 {
            TitledSection {
                ForEach(picks, id: \.key) { item in
                    Button { open(item.key) } label: { BegunRow(item: item, part: nil, isBold: false) }
                        .buttonStyle(.plain).linedRow(isLast: item.key == picks.last?.key)
                }
            } header: {
                SectionTitle("推荐", action: unread ?? 0 > picks.count { $0.read != true } ? ("换一批", { Task { await connection.pick(others: true) } }) : nil)
            }
        }
    }
}

/// Beside 「复盘」 and the pages under the other two: what Spark suggests and the parts of the shelf, as beside 「今天」.
struct ReviewColumn: View {
    let connection: Connection
    var open: ((ShelfItem.Key) -> Void)?
    @Environment(Place.self) private var place

    var body: some View {
        List {
            PicksSection(connection: connection, open: open ?? { place.review = .report($0) })
            ShelfCategories(connection: connection)
        }
        .pageList()
        .task { if connection.facets.value == nil { await connection.facets.load() } }
    }
}

/// Beside 「书架」: what was opened last and what Spark suggests. Beside its pages what stands beside the other pages.
struct ShelfColumn: View {
    let connection: Connection
    @Environment(Place.self) private var place

    var body: some View {
        if place.base == nil, !place.topics {
            let opened = Array(connection.opened.prefix(5))
            List {
                if !opened.isEmpty {
                    TitledSection {
                        ForEach(opened, id: \.key) { one in
                            Button { visit(one.key) } label: {
                                if let item = one.item {
                                    BegunRow(item: connection.merged(item), part: nil, isBold: false)
                                } else {
                                    Text(simplified: one.title).lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(2).multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                                }
                            }
                            .buttonStyle(.plain).linedRow(isLast: one.key == opened.last?.key)
                        }
                    } header: { SectionTitle("最近打开") }
                }
                PicksSection(connection: connection, open: visit)
            }
            .pageList()
            .task(id: connection.stamp) { await connection.loadOpened() }
        } else {
            ReviewColumn(connection: connection, open: visit)
        }
    }

    private func visit(_ key: ShelfItem.Key) {
        if place.base == nil { place.visit = key } else { place.shelf = key }
    }
}
