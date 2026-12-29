import SwiftUI

struct ShelfBannerBackground: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = prefs.palette
        let start = Theme.adaptive(palette.accent, palette.accent)
        let end = Theme.adaptive(palette.control, palette.control)
        let dark = scheme == .dark
        return LinearGradient(stops: [
            .init(color: start.opacity(dark ? 0.44 : 0.14), location: 0),
            .init(color: start.opacity(dark ? 0.54 : 0.19), location: 0.48),
            .init(color: end.opacity(dark ? 0.56 : 0.33), location: 1)
        ], startPoint: .trailing, endPoint: .leading)
        .background(dark ? Theme.paper : Theme.soft)
    }
}
