import SparkMobile
import SwiftUI

/// The blue top that 「今天」, 「书架」 and 「复盘」 share. `手机版新界面.md`, 「三页共用的蓝色顶部」.
///
/// The list of such a page takes `bluePage`, and its first row is a `BlueTop`:
///
///     List {
///         BlueTop("复盘") { Button("搜索", image: .search) {} } lines: { EvidenceLines() } content: { … }
///         …
///     }
///     .pageList()
///     .bluePage("复盘") { ToolbarItem { … } }
struct BlueTop<Buttons: View, Lines: View, Content: View>: View {
    let title: String
    /// Top right, on a phone. A wider window has them in the bar of the system, which `bluePage` takes.
    @ViewBuilder let buttons: Buttons
    /// Lies behind everything over the whole width, faint and white. An empty view where there is none.
    @ViewBuilder let lines: Lines
    /// Under the title. It has the height that is left: what does not fit is cut off, and a `Spacer` holds something at the lower edge.
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder buttons: () -> Buttons, @ViewBuilder lines: () -> Lines, @ViewBuilder content: () -> Content) {
        (self.title, self.buttons, self.lines, self.content) = (title, buttons(), lines(), content())
    }

    @Environment(\.isPhone) private var isPhone
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.topRoom) private var room

    var body: some View {
        let height = BlueTopMeasure.height(isPhone: isPhone, size: size)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(title).lettered(.page).lineLimit(1).accessibilityAddTraits(.isHeader)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1).accessibilityShowsLargeContentViewer()
                Spacer(minLength: 0)
                // A row of a list with plain buttons would press all of them at once.
                if isPhone { HStack(spacing: 0) { buttons }.buttonStyle(RoundButton()).floating().fixedSize() }
            }
            .frame(minHeight: 51)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(Color.onBlue)
        .padding(.horizontal, 21).padding(.bottom, 18)
        .padding(.top, isPhone ? room : 6)
        .frame(height: height, alignment: .top)
        .background {
            ZStack {
                BlueGround()
                lines.foregroundStyle(.white).opacity(0.3).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .clipShape(.rect(cornerRadius: isPhone ? 0 : 24))
        .padding(.horizontal, isPhone ? 0 : 16).padding(.vertical, isPhone ? 0 : 8)
        .background {
            GeometryReader { Color.clear.preference(key: BlueTopEdgeKey.self, value: $0.frame(in: .global).minY) }
        }
        .selectionDisabled()
        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.tone(.paper))
    }
}

/// Where the upper edge of a `BlueTop` stands on the screen.
struct BlueTopEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = value ?? nextValue() }
}

enum BlueTopMeasure {
    /// The heights with letters of an ordinary size. The design may still move them.
    static let phone: CGFloat = 340, card: CGFloat = 244

    /// Of the screen's top on a phone, of the card on a wider window. It grows with very large letters only, and by their size alone,
    /// so that the three pages stay alike.
    static func height(isPhone: Bool, size: DynamicTypeSize) -> CGFloat {
        let growth: CGFloat = switch size {
        case .accessibility1: 1.15
        case .accessibility2: 1.3
        case .accessibility3: 1.5
        case .accessibility4: 1.7
        case .accessibility5: 1.9
        default: 1
        }
        return ((isPhone ? phone : card) * growth).rounded()
    }
}

/// The accent in the light, one wash of it that ends in the page in the dark.
struct BlueGround: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if scheme == .dark {
            LinearGradient(colors: [Color.tone(.accent).opacity(0.4), .clear], startPoint: .top, endPoint: .bottom).background(Color.tone(.paper))
        } else {
            Color.tone(.accent)
        }
    }
}

extension Color {
    /// Words on the blue top. In the dark those of the page.
    static var onBlue: Color { Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.tone(.ink, of: appearance.palette) : .white }) }
    /// Words of less weight there.
    static var onBlueFaint: Color { onBlue.opacity(0.78) }
    /// The ground of a button or a card that lies on the blue.
    static var onBlueFill: Color { Color.white.opacity(0.18) }
    /// A field to write or search in: white in the light.
    static var blueField: Color { Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.1) : .white }) }
}

/// Five wide rings around a point near the upper right buttons, for 「今天」. None in the dark.
struct TopRings: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isPhone) private var isPhone
    @Environment(\.topRoom) private var room

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width - 95, y: (isPhone ? room : 6) + 86)
            // Fainter outwards. The whole layer is shown at three tenths, so these are 0.12 to 0.042 in the end.
            for (radius, strength) in [(15.75, 0.40), (45, 0.33), (74.25, 0.27), (103.5, 0.20), (127, 0.14)] as [(CGFloat, Double)] {
                var ring = context
                ring.opacity = strength
                ring.stroke(Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)), with: .foreground, lineWidth: 12.4)
            }
        }
        .opacity(scheme == .dark ? 0 : 1)
    }
}

/// A row of book spines that stand on one line and come out from left to right, for 「书架」.
struct TopSpines: View {
    @Environment(\.isPhone) private var isPhone
    @Environment(\.topRoom) private var room

    var body: some View {
        Canvas { context, size in
            // They stand just above what follows the title: 117 from the top of a screen with 62 above its title, 55 from the top of a card.
            let foot = (isPhone ? room : 0) + 55
            var x: CGFloat = 0, number = 0
            while x < size.width {
                let width = CGFloat(7 + number * 37 % 17), height = CGFloat(70 + number * 53 % 95)
                context.stroke(Path(roundedRect: CGRect(x: x, y: foot - height, width: width, height: height), cornerRadius: 1.5), with: .foreground, lineWidth: 1)
                x += width + 3
                number += 1
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0.24), .init(color: .black, location: 0.62)], startPoint: .leading, endPoint: .trailing))
    }
}

/// What stands in a button on the blue of 「书架」: an icon, a name and, at the right, a count or 「离线」.
///
///     Button { … } label: { BlueTileLabel("星标", image: .starred, words: "3") }.buttonStyle(FixedTileStyle())
struct BlueTileLabel: View {
    let title: String
    let image: Image
    var words: String?
    /// The icon says something that nothing else in the button says, so it stays in a narrow column.
    var keepsIcon = false
    @Environment(\.tileIcon) private var icon

    init(_ title: String, image: Image, words: String? = nil, keepsIcon: Bool = false) {
        (self.title, self.image, self.words, self.keepsIcon) = (title, image, words, keepsIcon)
    }

    var body: some View {
        // In a narrow column the icon goes first, and then the letters shrink.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) {
                image.foregroundStyle(icon).accessibilityHidden(true)
                name.fixedSize()
                Spacer(minLength: 4)
                count
            }
            HStack(spacing: 4) {
                if keepsIcon { image.foregroundStyle(icon).accessibilityHidden(true) }
                name.minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                count.layoutPriority(1)
            }
        }
    }

    private var name: some View { Text(title).lettered(.shelf).lineLimit(1) }
    @ViewBuilder private var count: some View {
        if let words { Text(words).lettered(.meta).lineLimit(1).monospacedDigit().opacity(0.72) }
    }
}

/// The buttons that are always there, on the blue: a little lighter than it, with white words and a white icon.
struct FixedTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.tileIcon, .onBlue)
            .foregroundStyle(Color.onBlue)
            .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.onBlueFill, in: .rect(cornerRadius: 14))
            .contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The buttons that a connected service adds, under the categories: the ground of the cards there. Without a network the icon turns grey.
struct JoinedTileStyle: ButtonStyle {
    var isOffline = false
    var isOpen = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.tileIcon, Color.tone(isOffline ? .muted : .accent))
            .foregroundStyle(Color.tone(.ink))
            .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.tone(isOpen ? .side : .soft), in: .rect(cornerRadius: 16))
            .contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension EnvironmentValues {
    @Entry fileprivate var tileIcon = Color.primary
}
