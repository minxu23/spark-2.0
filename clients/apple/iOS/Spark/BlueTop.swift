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
        .selectionDisabled()
        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.tone(.paper))
    }
}

enum BlueTopMeasure {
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
        return ((isPhone ? 390 : 296) * growth).rounded()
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

/// Rings around a point beyond the upper right corner, for 「今天」. None in the dark.
struct TopRings: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width - 34, y: 46)
            for radius in stride(from: CGFloat(26), through: 250, by: 28) {
                context.stroke(Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)), with: .foreground, lineWidth: 1)
            }
        }
        .opacity(scheme == .dark ? 0 : 1)
    }
}

/// A row of book spines along the top that comes out from left to right, for 「书架」.
struct TopSpines: View {
    var body: some View {
        Canvas { context, size in
            let widths: [CGFloat] = [16, 11, 22, 13, 18, 9, 15], heights: [CGFloat] = [104, 86, 118, 94, 110, 78, 98]
            var x: CGFloat = 8, number = 0
            while x < size.width {
                let width = widths[number % widths.count], height = heights[number % heights.count]
                context.stroke(Path(roundedRect: CGRect(x: x, y: -6, width: width, height: height + 6), cornerRadius: 2), with: .foreground, lineWidth: 1)
                x += width + 5
                number += 1
            }
        }
        .mask(LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing))
    }
}

/// What stands in a button on the blue of 「书架」: an icon, a name and, at the right, a count or 「离线」.
///
///     Button { … } label: { BlueTileLabel("星标", image: .starred, words: "3") }.buttonStyle(FixedTileStyle())
///     Button { … } label: { BlueTileLabel("云端", image: …, words: isOffline ? "离线" : "2 篇新") }.buttonStyle(JoinedTileStyle(isOffline: isOffline))
struct BlueTileLabel: View {
    let title: String
    let image: Image
    var words: String?
    @Environment(\.tileIcon) private var icon

    init(_ title: String, image: Image, words: String? = nil) {
        (self.title, self.image, self.words) = (title, image, words)
    }

    var body: some View {
        HStack(spacing: 9) {
            image.foregroundStyle(icon).accessibilityHidden(true)
            Text(title).lettered(.shelf).lineLimit(1)
            Spacer(minLength: 4)
            if let words { Text(words).lettered(.meta).lineLimit(1).monospacedDigit().opacity(0.72) }
        }
    }
}

/// The buttons that are always there: white, with the icon in the accent. In the dark a light plate.
struct FixedTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.tileIcon, Color(UIColor.tone(.accent, of: appearance.palette).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))))
            .foregroundStyle(Color(UIColor { UIColor.tone($0.userInterfaceStyle == .dark ? .paper : .ink, of: appearance.palette).resolvedColor(with: $0) }))
            .padding(.horizontal, 13).frame(maxWidth: .infinity, minHeight: 46, maxHeight: .infinity)
            .background(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.93, alpha: 1) : .white }), in: .rect(cornerRadius: 14))
            .contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The buttons that a connected service adds: see-through, with a thin white edge. Without a network the edge fades.
struct JoinedTileStyle: ButtonStyle {
    var isOffline = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.tileIcon, .onBlue)
            .foregroundStyle(Color.onBlue)
            .padding(.horizontal, 13).frame(maxWidth: .infinity, minHeight: 46, maxHeight: .infinity)
            .background(Color.onBlueFill, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(isOffline ? 0.18 : 0.6), lineWidth: 1) }
            .contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension EnvironmentValues {
    @Entry fileprivate var tileIcon = Color.primary
}
