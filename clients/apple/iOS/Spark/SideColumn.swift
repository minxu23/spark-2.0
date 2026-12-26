import SparkCore
import SparkMobile
import SwiftUI

extension View {
    /// Puts a second column on the right of a list where the window is wide. In the half open state it lies beyond the fold.
    func besideColumn(_ isShown: Bool = true, @ViewBuilder column: () -> some View) -> some View {
        modifier(BesideColumn(isShown: isShown, column: column()))
    }

    /// Puts the column away and brings it back.
    func columnButton() -> some View { modifier(ColumnButton()) }
}

enum SideColumn {
    static func width(in window: Double) -> Double { min(284, max(248, window * 0.22)) }
}

private struct BesideColumn<Column: View>: ViewModifier {
    let isShown: Bool
    let column: Column
    @Environment(Place.self) private var place
    @State private var width = 0.0
    @Environment(\.blueWash) private var isWash
    @Environment(\.isPadTop) private var isPadTop

    func body(content: Content) -> some View {
        let shows = isShown && place.showsColumn
        let fold = shows ? place.fold?.inView(width: width) : nil
        // The same view at every width, so that nothing is made anew when the window changes.
        HStack(spacing: 0) {
            content.frame(maxWidth: isPadTop ? BlueTopMeasure.widest : .infinity).frame(maxWidth: fold.map { $0.start } ?? .infinity)
            if shows {
                Color.tone(.rule).frame(width: 1).ignoresSafeArea()
                if let fold { Color.clear.frame(width: fold.end - fold.start - 1) }
                column.safeAreaInset(edge: .top, spacing: 0) { if isPadTop { Color.clear.frame(height: BlueTopMeasure.titleRow + BlueTopMeasure.cardGap) } }
                    .frame(maxWidth: fold == nil ? SideColumn.width(in: width) : .infinity)
            }
        }
        .onGeometryChange(for: Double.self) { $0.widthToEdge } action: { width = $0 }
        // Clear where the page behind draws its own colour.
        .background(isWash ? Color.clear : Color.tone(.paper))
    }
}

private struct ColumnButton: ViewModifier {
    @Environment(Place.self) private var place

    func body(content: Content) -> some View {
        content.toolbar {
            if place.column {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(place.columnHidden ? "显示右栏" : "收起右栏", systemImage: "sidebar.right") { place.columnHidden.toggle() }
                }
            }
        }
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
            Text(simplified: title).lettered(.summary).foregroundStyle(Color.tone(.ink)).lineLimit(2).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).linedRow(top: 4, bottom: 4, isLast: isLast)
    }
}
