import SparkMobile
import SwiftUI

extension Place.Tab {
    var name: String {
        switch self {
        case .today: "今天"
        case .shelf: "书架"
        case .review: "复盘"
        case .mine: "我的"
        }
    }

    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .shelf: "books.vertical"
        case .review: "clock.arrow.circlepath"
        case .mine: "person.crop.circle"
        }
    }

    /// Lines, and filled when it is chosen. The clock has no filled form, so it gets heavier instead.
    fileprivate func image(isChosen: Bool, size: CGFloat? = nil) -> UIImage? {
        let filled = isChosen ? UIImage(systemName: symbol + ".fill") : nil, weight = isChosen && filled == nil ? UIImage.SymbolWeight.heavy : .medium
        return (filled ?? UIImage(systemName: symbol))?.withConfiguration(size.map { UIImage.SymbolConfiguration(pointSize: $0, weight: weight) } ?? UIImage.SymbolConfiguration(weight: weight))
    }
}

extension View {
    /// Makes this the screen of a tab. `chosen` is the tab that is open now.
    func tab(_ tab: Place.Tab, chosen: Place.Tab) -> some View {
        modifier(TabPage())
            .tabItem { Label { Text(tab.name) } icon: { if let image = tab.image(isChosen: tab == chosen) { Image(uiImage: image) } } }
            .tag(tab)
    }
}

private struct TabPage: ViewModifier {
    @Environment(\.isPhone) private var isPhone
    @Environment(\.hasRail) private var hasRail
    @Environment(Place.self) private var place

    func body(content: Content) -> some View {
        // One page at a time at every width, as on a phone. So folding or turning the screen keeps the page and the place in it.
        content
            // The system leaves an article at its old width when the window turns under such a page, so it is laid out anew.
            // The article, what is open and the place in the text are kept above and are found again.
            // Only an iPad does this. A folding phone follows by itself and keeps all of the page.
            .id(UIDevice.current.userInterfaceIdiom == .pad ? place.relaid : 0)
            .overlayPreferenceValue(PadDividerKey.self) { anchor in
                if let anchor {
                    GeometryReader { area in
                        Color.tone(.rule)
                            .frame(width: 1)
                            .padding(.top, BlueTopMeasure.titleRow + BlueTopMeasure.cardGap + BlueTopMeasure.padGap)
                            .offset(x: area[anchor].minX)
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlayPreferenceValue(PadToolbarKey.self, alignment: .top) { toolbar in
                if (!isPhone || hasRail), UIDevice.current.userInterfaceIdiom == .pad, !place.isFull,
                   !(place.tab == .shelf && (place.topics || place.vault || place.base != nil)),
                   !(place.tab == .review && place.review != nil) { toolbar }
            }
            .environment(\.horizontalSizeClass, .compact)
            .background { SolidTabBar(fill: .tone(.bar), names: .tone(.muted)) }
            // Nothing but the text while somebody reads.
            // An iPad has the tabs of `PadTop` on its first pages, and none on the pages reached from them.
            .toolbar(isPhone && !hasRail || place.isFull || UIDevice.current.userInterfaceIdiom == .pad ? .hidden : .automatic, for: .tabBar)
    }
}

/// The bar of a phone. It floats over the page, solid, and the words of the page fade out before they reach it.
struct TabStrip: View {
    let tabs: [Place.Tab]
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session

    static let height = 62.0
    /// From the end of a page to the safe edge of the screen.
    static func room(hasHomeLine: Bool) -> Double { height + gap(hasHomeLine) + 17 }
    /// On a screen with a line for the home gesture the bar hangs below the safe edge.
    private static func gap(_ hasHomeLine: Bool) -> Double { hasHomeLine ? -11 : 12 }

    let hasHomeLine: Bool
    /// Tells which window this is, when an iPad shows several.
    @State private var anchor = UIView()

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                let isChosen = tab == place.tab
                Button { if isChosen { goBack() } else { place.tab = tab } } label: {
                    VStack(spacing: 2) {
                        if let image = tab.image(isChosen: isChosen, size: 19) { Image(uiImage: image).renderingMode(.template).frame(height: 24).accessibilityHidden(true)
                            .overlay(alignment: .topTrailing) { if waits(tab) { Circle().fill(.red).frame(width: 7, height: 7).offset(x: 5, y: 1) } }
                        }
                        Text(tab.name).font(.system(size: 10.5, weight: isChosen ? .semibold : .medium)).lineLimit(1)
                    }
                    .foregroundStyle(Color.tone(isChosen ? .accent : .ink))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(isChosen ? Color.chosenOnBar : .clear, in: Capsule())
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityValue(waits(tab) ? "有待复核" : "")
                .accessibilityShowsLargeContentViewer { Label(tab.name, systemImage: tab.symbol) }
            }
        }
        .padding(4).frame(maxWidth: 520).frame(height: Self.height)
        .floating()
        .padding(.horizontal, 21).padding(.bottom, Self.gap(hasHomeLine))
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            VStack(spacing: 0) { PaperFade(edge: .bottom).frame(height: 38); Color.tone(.paper) }
                .padding(.top, -33).ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
        }
        .background { Anchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true) }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isTabBar)
    }

    /// Whether something there is due.
    private func waits(_ tab: Place.Tab) -> Bool { tab == .review && (session.research?.dueCount ?? 0) > 0 }

    private struct Anchor: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    /// What the bar of the system does when the open tab is touched again: back to its first page, or to the top of it.
    private func goBack() {
        guard let window = anchor.window, let root = window.rootViewController else { return }
        func shown(_ controller: UIViewController) -> [UIViewController] {
            guard controller.viewIfLoaded?.window != nil else { return [] }
            return [controller] + controller.children.flatMap(shown)
        }
        if let stack = shown(root).compactMap({ $0 as? UINavigationController }).first(where: { $0.viewControllers.count > 1 }) {
            stack.popToRootViewController(animated: true)
            return
        }
        func lists(_ view: UIView) -> [UIScrollView] {
            guard !view.isHidden, view.window != nil else { return [] }
            return ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(lists)
        }
        let all = lists(root.view).filter { $0.scrollsToTop && $0.convert($0.bounds, to: window).intersects(window.bounds) }
        guard let list = all.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else { return }
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: -list.adjustedContentInset.top), animated: true)
    }
}

/// The tabs of an iPad, words only, in the middle of the row at the top.
struct TopTabs: View {
    @Environment(\.tabs) private var tabs
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { tab in
                let isChosen = tab == place.tab
                Button { place.tab = tab } label: {
                    Text(tab.name).font(.system(size: 15, weight: isChosen ? .semibold : .medium)).lineLimit(1)
                        .foregroundStyle(Color.tone(isChosen ? .accent : .ink))
                        .frame(width: 66, height: 36)
                        .background(isChosen ? Color.chosenOnBar : .clear, in: Capsule())
                        .overlay(alignment: .topTrailing) {
                            if tab == .review, (session.research?.dueCount ?? 0) > 0 { Circle().fill(.red).frame(width: 7, height: 7).offset(x: -9, y: 7) }
                        }
                        .padding(.vertical, 4).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityShowsLargeContentViewer { Label(tab.name, systemImage: tab.symbol) }
            }
        }
        .padding(.horizontal, 4).floating().fixedSize()
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isTabBar)
    }
}

/// The system draws the bar of a phone as glass, and the words of a list shine through it. This makes it solid, in the colour that the palette has for bars.
/// `toolbarBackground` cannot, because the glass lies over it.
private struct SolidTabBar: UIViewControllerRepresentable {
    let fill: Color
    /// For the tabs that are not chosen. Only systems before the glass ask for it, and their own grey is too weak.
    let names: Color

    func makeUIViewController(context: Context) -> Finder { Finder() }

    func updateUIViewController(_ finder: Finder, context: Context) {
        (finder.fill, finder.names) = (UIColor(fill), UIColor(names))
        finder.paint()
    }

    final class Finder: UIViewController {
        var fill: UIColor?, names: UIColor?

        /// Only now is it certain that the tabs are around it.
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            paint()
        }

        /// Folding and turning move the bar.
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            paint()
        }

        func paint() {
            guard let bar = tabBarController?.tabBar else { return }
            // At the side of a fold, the bar also has the buttons of the page and the clock, which a colour would cover.
            bar.backgroundColor = bar.frame.width > bar.frame.height ? fill : nil
            bar.unselectedItemTintColor = names
        }
    }
}
