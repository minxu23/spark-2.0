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
    fileprivate func image(isChosen: Bool) -> UIImage? {
        let filled = isChosen ? UIImage(systemName: symbol + ".fill") : nil
        return (filled ?? UIImage(systemName: symbol))?.withConfiguration(UIImage.SymbolConfiguration(weight: isChosen && filled == nil ? .heavy : .medium))
    }
}

extension View {
    /// Makes this the screen of a tab. `chosen` is the tab that is open now.
    func tab(_ tab: Place.Tab, chosen: Place.Tab) -> some View {
        background { SolidTabBar(palette: appearance.palette) }
            .tabItem { Label { Text(tab.name) } icon: { if let image = tab.image(isChosen: tab == chosen) { Image(uiImage: image) } } }
            .tag(tab)
    }
}

/// The system draws the bar of a phone as glass, and the words of a list shine through it. This makes it solid, in the colour that the palette has for bars.
/// `toolbarBackground` cannot, because the glass lies over it.
private struct SolidTabBar: UIViewControllerRepresentable {
    /// Named here, so that another palette brings the bar its new colour.
    let palette: Palette

    func makeUIViewController(context: Context) -> Finder { Finder() }

    func updateUIViewController(_ finder: Finder, context: Context) {
        finder.color = UIColor(Color.tone(.side))
        finder.paint()
    }

    final class Finder: UIViewController {
        var color: UIColor?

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
            bar.backgroundColor = bar.frame.width > bar.frame.height ? color : nil
        }
    }
}
