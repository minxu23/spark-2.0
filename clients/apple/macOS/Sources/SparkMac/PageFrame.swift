import AppKit
import SwiftUI

/// Where the parts of a page stand at the width that the sidebar leaves.
struct PageShape: Equatable {
    /// Below this the right column has no room, and what it holds goes into the text.
    static let minimum: CGFloat = 900
    static let text: CGFloat = 840

    let width: CGFloat
    let column: CGFloat
    var hasColumn: Bool { column > 0 }
    var margin: CGFloat { hasColumn ? 64 : 32 }
    /// Where the text begins, from the left edge. Pages that spread further to the right begin here too.
    var lead: CGFloat { max(margin, (width - column - Self.text) / 2) }

    init(width: CGFloat, open: Bool) {
        self.width = width
        column = open && width >= Self.minimum ? min(320, max(272, (width + 212) * 0.185)) : 0
    }
}

/// Where a page that can be come back to was left. It is written at every step of a scroll, so SwiftUI does not watch it.
@MainActor final class ScrollSpot {
    /// How far down the page was. An id of a row alone cannot say this: at the top it would name the first row, far below the title.
    var offset: CGFloat = 0
    /// The first row that began in sight, and how far below the top of the window. Rows that were never drawn only have
    /// guessed heights, so far down the same offset can show another row.
    var row: String?
    var below: CGFloat = 0

    /// Back to the top, as for a list that was never seen.
    func reset() {
        offset = 0
        row = nil
        below = 0
    }
}

/// What a page knows while it is on screen. It is kept out of what SwiftUI watches.
@MainActor final class PageSeen {
    var offset: CGFloat = 0
    var height: CGFloat = 0
    /// Where the tops of the drawn rows are, from the top of the window.
    var rows: [String: CGFloat] = [:]
    /// The place the page was taken to. Before it got there, the page does not count as moved.
    weak var recording: ScrollSpot?
    /// The place of what is on the page now. Rows of a new list are laid out before the page has been taken to its place.
    weak var current: ScrollSpot?
    var touched = false

    func record() {
        guard let spot = recording, spot === current else { return }
        spot.offset = offset
        let first = offset < 1 ? nil : rows.filter { $0.value >= 0 && $0.value < height }.min { $0.value < $1.value }
        spot.row = first?.key
        spot.below = first?.value ?? 0
    }
}

extension EnvironmentValues {
    @Entry var pageSeen: PageSeen?
}

private struct PlacedRow: ViewModifier {
    @Environment(\.pageSeen) private var seen
    let id: String

    func body(content: Content) -> some View {
        content.id(id)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY.rounded() } action: { top in
                seen?.rows[id] = top
                seen?.record()
            }
            .onDisappear { seen?.rows[id] = nil }
    }
}

extension View {
    /// Names a row of a page, so that the page can be found again at this row.
    func placed(_ id: String) -> some View { modifier(PlacedRow(id: id)) }
}

@MainActor final class ScrollSpots<Key: Hashable> {
    private var spots: [Key: ScrollSpot] = [:]

    func callAsFunction(_ key: Key) -> ScrollSpot {
        if let spot = spots[key] { return spot }
        let spot = ScrollSpot()
        spots[key] = spot
        return spot
    }
}

/// A page of the window: the text in the middle, an optional column at the right, and one scroll bar at the edge.
struct PageFrame<Content: View, Column: View>: View {
    @Environment(ReaderPreferences.self) private var prefs
    var column = true
    var spot: ScrollSpot?
    @ViewBuilder let content: (PageShape) -> Content
    @ViewBuilder let side: () -> Column
    @State private var scroll = ScrollPosition()
    @State private var seen = PageSeen()

    private var scroller: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    var body: some View {
        seen.current = spot
        return GeometryReader { geometry in
            let shape = PageShape(width: geometry.size.width, open: column && prefs.layout.column != false)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) { content(shape) }
                    .scrollTargetLayout()
                    .frame(maxWidth: PageShape.text, alignment: .leading)
                    .padding(.horizontal, shape.margin).padding(.top, 20).padding(.bottom, 90)
                    .frame(maxWidth: .infinity)
                    .padding(.trailing, shape.column)
                    .background(ScrollBoundary())
            }
            .scrollPosition($scroll)
            .environment(\.pageSeen, seen)
            .onScrollGeometryChange(for: Window.self) { Window(height: $0.containerSize.height, offset: $0.contentOffset.y + $0.contentInsets.top) } action: { _, now in
                seen.height = now.height
                seen.offset = now.offset
                seen.record()
            }
            .onScrollPhaseChange { _, phase in if phase == .interacting { seen.touched = true } }
            // The same view can go on to show another list, which has its own place.
            .task(id: spot.map(ObjectIdentifier.init)) { await restore() }
            .overlay(alignment: .trailing) {
                if shape.hasColumn {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) { side() }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 32)
                    }
                    .scrollIndicators(.never)
                    .frame(width: shape.column)
                    .background(Theme.paper)
                    .overlay(alignment: .leading) { Theme.rule.frame(width: 1) }
                    .padding(.trailing, scroller)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("右栏")
                }
            }
        }
    }
}

/// How tall the window on a page is, and how far down it stands.
private struct Window: Equatable {
    let height: CGFloat
    let offset: CGFloat
}

extension PageFrame {
    /// Takes the page to where this list was left, which for a new list is the top.
    /// It can be shorter than it was until its rows are there, so this tries for a while.
    @MainActor private func restore() async {
        guard let spot else { return }
        seen.recording = nil
        seen.touched = false
        // Within the first screen all preceding rows are already measured. Seeking by
        // row here can leave a lazy stack pinned to a header after a scroll back to zero.
        let offset = spot.offset, row = spot.offset < max(seen.height, 500) ? nil : spot.row, below = spot.below
        var moved = false, sought = 0
        // What the scroll view is asked for is not always what it shows, so each step makes up what the last one missed.
        var asked: CGFloat?
        func move(_ distance: CGFloat) {
            let next = (asked ?? seen.offset) + distance
            asked = next
            scroll.scrollTo(y: next)
        }
        for _ in 0..<20 where !seen.touched {
            // The row is brought to the top first, and then moved to where it was.
            if let row, let top = seen.rows[row] {
                if abs(top - below) < 1 { break }
                move(top - below)
            } else if let row, sought < 5 {
                sought += 1
                asked = nil
                scroll.scrollTo(id: row, anchor: .top)
            } else {
                // A page that was left at no row, or whose row is gone.
                if abs(seen.offset - offset) < 1 { break }
                move(offset - seen.offset)
            }
            moved = true
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        // A position that is still set would take the page back there after it moved on.
        if moved { scroll = ScrollPosition() }
        seen.recording = spot
        seen.record()
    }
}

struct PageTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 34, weight: .bold)).lineLimit(1).truncationMode(.middle)
            .frame(minHeight: 44).accessibilityAddTraits(.isHeader)
    }
}

/// The line under a title: what there is, and what can be done with it.
struct PageStatus<Tools: View>: View {
    let text: String
    @ViewBuilder let tools: () -> Tools

    var body: some View {
        HStack(spacing: 16) {
            Text(text).foregroundStyle(Theme.muted).lineLimit(1)
            Spacer(minLength: 0)
            tools()
        }.font(.system(size: 14)).frame(minHeight: 28).padding(.top, 4)
    }
}

struct PageHeading<Tools: View>: View {
    let text: String
    @ViewBuilder let tools: () -> Tools

    var body: some View {
        HStack {
            Text(text).font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            tools()
        }.frame(minHeight: 28).padding(.top, 34).padding(.bottom, 4)
    }
}

extension PageHeading where Tools == EmptyView {
    init(_ text: String) { self.init(text: text) { EmptyView() } }
}

/// A heading in the right column.
struct ColumnHeading<Tools: View>: View {
    let text: String
    @ViewBuilder let tools: () -> Tools

    var body: some View {
        HStack {
            Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            tools()
        }.frame(minHeight: 28)
    }
}

extension ColumnHeading where Tools == EmptyView {
    init(_ text: String) { self.init(text: text) { EmptyView() } }
}

/// Sets the parts of the right column apart.
struct ColumnRule: View {
    var body: some View { Theme.rule.frame(height: 1).padding(.top, 20).padding(.bottom, 16) }
}

struct PageLink: View {
    @Environment(ReaderPreferences.self) private var prefs
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(prefs.accent)
                .lineLimit(1).fixedSize().frame(minHeight: 28).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// A line of the right column with a number or a state at its end.
struct ColumnLine: View {
    let title: String
    var detail = ""
    var id: String?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(detail).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted).fixedSize()
            }
            .padding(.horizontal, 10).frame(minHeight: 34)
            .background(hovered ? Theme.sidebar : .clear, in: .rect(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, -10)
        .onHover { hovered = $0 }
        .accessibilityLabel(title).accessibilityValue(detail)
        .accessibilityIdentifier(id ?? "")
    }
}

/// Something in the right column that opens, with a line of facts below its title.
struct ColumnItem: View {
    @Environment(ReaderPreferences.self) private var prefs
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14.5, weight: .semibold)).lineSpacing(4).lineLimit(3)
                    .foregroundStyle(hovered ? prefs.accent : Theme.ink)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8).padding(.bottom, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help(title)
    }
}

/// The capsules under a title. They stay at the top while the list moves below.
struct PageTabs: View {
    @Environment(ReaderPreferences.self) private var prefs
    let names: [String]
    var counts: [String: Int] = [:]
    @Binding var choice: String

    var body: some View {
        FlowRow(spacing: 2) {
            ForEach(names, id: \.self) { name in
                let isOn = name == choice, count = counts[name] ?? 0
                Button { choice = name } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(name).font(.system(size: 15, weight: isOn ? .semibold : .regular)).foregroundStyle(isOn ? prefs.accent : Theme.ink)
                        if count > 0 { Text(String(count)).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.muted) }
                    }
                    .lineLimit(1).fixedSize().padding(.horizontal, 12).frame(height: 34)
                    .background(isOn ? Theme.soft : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name).accessibilityValue(count > 0 ? "\(count) 篇未读" : "")
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .accessibilityIdentifier("page.tab." + name)
            }
        }
        .padding(.leading, -12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Theme.paper.padding(.horizontal, -12) }
    }
}

/// Sets its views in a row, and in further rows where they do not fit.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (places: [CGPoint], size: CGSize) {
        var places = [CGPoint](), x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += height + spacing
                height = 0
            }
            places.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            height = max(height, size.height)
            widest = max(widest, x - spacing)
        }
        return (places, CGSize(width: widest, height: y + height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, rows(bounds.width, subviews).places) {
            view.place(at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: .unspecified)
        }
    }
}

/// A lazy stack may adjust its estimated height as the user reaches the first row.
/// Keep the explicit top position through that layout pass, unless a new gesture starts.
private struct ScrollBoundary: NSViewRepresentable {
    final class Probe: NSView {
        private var correction: Task<Void, Never>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            correction?.cancel()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: nil)
            center.removeObserver(self, name: NSScrollView.didEndLiveScrollNotification, object: nil)
            guard window != nil else { return }
            center.addObserver(self, selector: #selector(began), name: NSScrollView.willStartLiveScrollNotification, object: nil)
            center.addObserver(self, selector: #selector(ended), name: NSScrollView.didEndLiveScrollNotification, object: nil)
        }

        @objc private func began(_ notice: Notification) {
            if notice.object as? NSScrollView === enclosingScrollView { correction?.cancel() }
        }

        @objc private func ended(_ notice: Notification) {
            guard let scroll = notice.object as? NSScrollView, scroll === enclosingScrollView else { return }
            correction?.cancel()
            let clip = scroll.contentView
            guard abs(clip.bounds.minY) < 1 else { return }
            correction = Task { @MainActor [weak self, weak scroll] in
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                guard let self, let scroll, self.window != nil, scroll === self.enclosingScrollView,
                      scroll.contentView.bounds.minY > 1 else { return }
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}
