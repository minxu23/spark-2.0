import SparkCore
import SparkMobile
import SwiftUI

extension View {
    /// Puts a second column on the right of a list where the window is wide. In the half open state it lies beyond the fold.
    /// `topped` is false where the whole page was already moved down below the row of an iPad.
    func besideColumn(_ isShown: Bool = true, topped: Bool = true, @ViewBuilder column: () -> some View) -> some View {
        modifier(BesideColumn(isShown: isShown, topped: topped, column: column()))
    }

    /// Puts the column away and brings it back.
    func columnButton(_ isShown: Bool = true) -> some View { modifier(ColumnButton(isShown: isShown)) }
}

enum SideColumn {
    static func width(in window: Double) -> Double { min(284, max(248, window * 0.22)) }
}

private struct BesideColumn<Column: View>: ViewModifier {
    let isShown: Bool
    let topped: Bool
    let column: Column
    @Environment(Place.self) private var place
    @State private var width = 0.0
    @Environment(\.blueWash) private var isWash
    @Environment(\.isPadTop) private var isPadTop
    @Environment(\.isPhone) private var isPhone

    func body(content: Content) -> some View {
        let shows = isShown && place.showsColumn
        let fold = shows ? place.fold?.inView(width: width) : nil
        // The column starts below the row of an iPad, also where only the page inside has that row.
        let isPad = !isPhone && UIDevice.current.userInterfaceIdiom == .pad
        // The same view at every width, so that nothing is made anew when the window changes.
        HStack(spacing: 0) {
            content.environment(\.hasOuterColumn, isShown).frame(maxWidth: isPadTop ? BlueTopMeasure.widest : .infinity).frame(maxWidth: fold.map { $0.start } ?? .infinity)
            if shows {
                Color.tone(.rule).frame(width: 1).ignoresSafeArea()
                if let fold { Color.clear.frame(width: fold.end - fold.start - 1) }
                column.environment(\.isAside, true).safeAreaInset(edge: .top, spacing: 0) { if isPad, topped { Color.clear.frame(height: BlueTopMeasure.titleRow + BlueTopMeasure.cardGap) } }
                    .frame(maxWidth: fold == nil ? SideColumn.width(in: width) : .infinity)
            }
        }
        .onGeometryChange(for: Double.self) { $0.widthToEdge } action: { width = $0 }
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
            }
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
                let shelves = connection.shelves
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

/// Beside 「复盘」: what Spark suggests and the parts of the shelf, as beside 「今天」.
struct ReviewColumn: View {
    let connection: Connection
    @Environment(Place.self) private var place

    var body: some View {
        let picks = (connection.picks ?? []).map { connection.merged($0.item) }
        let unread = connection.facets.value?.lists?.unread
        List {
            if !picks.isEmpty, unread != 0 {
                TitledSection {
                    ForEach(picks, id: \.key) { item in
                        Button { place.review = .report(item.key) } label: { BegunRow(item: item, part: nil, isBold: false) }
                            .buttonStyle(.plain).linedRow(isLast: item.key == picks.last?.key)
                    }
                } header: {
                    SectionTitle("推荐", action: unread ?? 0 > picks.count { $0.read != true } ? ("换一批", { Task { await connection.pick(others: true) } }) : nil)
                }
            }
            ShelfCategories(connection: connection)
        }
        .pageList()
        .task { if connection.facets.value == nil { await connection.facets.load() } }
    }
}

/// Beside 「书架」 and its parts: what was opened last and what Spark suggests.
struct ShelfColumn: View {
    let connection: Connection
    @Environment(Place.self) private var place

    var body: some View {
        let opened = Array(connection.opened.prefix(5))
        let picks = (connection.picks ?? []).map { connection.merged($0.item) }
        List {
            if !opened.isEmpty {
                TitledSection {
                    ForEach(opened, id: \.key) { one in row(one.key, one.title, isLast: one.key == opened.last?.key) }
                } header: { SectionTitle("最近打开") }
            }
            if !picks.isEmpty {
                TitledSection {
                    ForEach(picks, id: \.key) { one in row(one.key, one.title, isLast: one.key == picks.last?.key) }
                } header: { SectionTitle("推荐") }
            }
        }
        .pageList()
        .task(id: connection.stamp) { await connection.loadOpened() }
    }

    private func row(_ key: ShelfItem.Key, _ title: String, isLast: Bool) -> some View {
        Button { if place.base == nil { place.visit = key } else { place.shelf = key } } label: {
            Text(simplified: title).lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(2).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).linedRow(top: 4, bottom: 4, isLast: isLast)
    }
}
