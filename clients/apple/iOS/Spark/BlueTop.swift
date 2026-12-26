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
struct BlueTop<Buttons: View, Lines: View, Content: View, Bar: View>: View {
    let title: String
    /// Top right, on a phone. A wider window has them in the bar of the system, which `bluePage` takes.
    @ViewBuilder let buttons: Buttons
    /// Lies behind everything over the whole width, faint and white. An empty view where there is none.
    @ViewBuilder let lines: Lines
    /// Under the title. It has the height that is left: what does not fit is cut off, and a `Spacer` holds something at the lower edge.
    @ViewBuilder let content: Content

    /// The long white box of the page. It stands at the lower edge, whatever is above it, so that it never moves between the pages.
    @ViewBuilder let bar: Bar

    private var whole: BlueTopWhole?

    /// The whole blue is one button, and what the title and the content say is heard as its name. The buttons and the box stay their own.
    func opening(_ whole: BlueTopWhole) -> Self {
        var one = self
        one.whole = whole
        return one
    }

    init(_ title: String, @ViewBuilder buttons: () -> Buttons, @ViewBuilder lines: () -> Lines, @ViewBuilder content: () -> Content, @ViewBuilder bar: () -> Bar) {
        (self.title, self.buttons, self.lines, self.content, self.bar) = (title, buttons(), lines(), content(), bar())
    }

    @Environment(\.isPhone) private var isOnePage
    @Environment(\.hasRail) private var hasRail
    /// Whether the top is that of a phone.
    private var isPhone: Bool { isOnePage && !hasRail }
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.topRoom) private var room
    @Environment(\.blueWash) private var isWash
    @Environment(\.isPadTop) private var isPadTop

    var body: some View {
        // In the light a wider window has a card with its title above it. In the dark no window has one.
        let isCard = !isPhone && !isWash
        let height = BlueTopMeasure.height(isPhone: isPhone, size: size)
        VStack(spacing: 0) {
            if isPadTop {
                // The title stands in the row of `PadTop`, which stays.
                Color.clear.frame(height: BlueTopMeasure.titleRow + BlueTopMeasure.cardGap + BlueTopMeasure.padGap).accessibilityHidden(true)
            } else if !isPhone {
                titleRow.foregroundStyle(Color.tone(.ink)).padding(.horizontal, BlueTopMeasure.margin)
                    .padding(.top, BlueTopMeasure.openTop).padding(.bottom, BlueTopMeasure.cardGap + 2)
            }
            VStack(alignment: .leading, spacing: 0) {
                if isPhone { titleRow.foregroundStyle(Color.onBlue) }
                // Given no more than what is left, so that it can not push the box down.
                content.frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading).foregroundStyle(Color.onBlue)
                    // What stands on a card is laid out for one, on a closed Duo too.
                    .environment(\.isPhone, isPhone)
                    // Touches go through to the button behind.
                    .allowsHitTesting(whole == nil).accessibilityHidden(whole != nil)
                bar.environment(\.isPhone, isPhone)
            }
            // The same without a card, in the dark.
            .padding(.horizontal, isPhone ? BlueTopMeasure.margin : 22)
            // The design starts the title 54 below the edge, also where the status bar ends sooner.
            .padding(.top, isPhone ? max(room, BlueTopMeasure.titleTop) : 20)
            .padding(.bottom, BlueTopMeasure.foot)
            .frame(height: height, alignment: .top)
            .background {
                ZStack {
                    // In the dark the colour is painted behind the whole list, by `bluePage`.
                    if !isWash { Color.tone(.accent) }
                    lines.foregroundStyle(.white).opacity(0.3).allowsHitTesting(false).accessibilityHidden(true)
                        // Without a card the lines must not end in an edge.
                        .mask(LinearGradient(stops: [.init(color: isWash && !isPhone ? .clear : .black, location: 0), .init(color: .black, location: 0.12),
                                                     .init(color: .black, location: 0.88), .init(color: isWash && !isPhone ? .clear : .black, location: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                    if let whole {
                        whole.art
                        Button(action: whole.action) { Color.clear.contentShape(.rect) }
                            .buttonStyle(PressedShade()).disabled(!whole.isOn).accessibilityLabel(whole.name).accessibilityHint(whole.hint)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: isCard ? BlueTopMeasure.radius : 0, style: .continuous))
            .padding(.horizontal, isPhone ? 0 : BlueTopMeasure.margin)
        }
        .padding(.bottom, isPhone ? 0 : 8)
        .background {
            GeometryReader { Color.clear.preference(key: BlueTopEdgeKey.self, value: $0.frame(in: .global).minY) }
        }
        .selectionDisabled()
        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(PageRowGround())
    }

    private var titleRow: some View {
        HStack(spacing: 12) {
            Text(title).lettered(.page).lineLimit(1).accessibilityAddTraits(.isHeader).allowsHitTesting(whole == nil)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1).accessibilityShowsLargeContentViewer()
                .padding(.top, 7)
            Spacer(minLength: 0)
            // A row of a list with plain buttons would press all of them at once.
            if isPhone { HStack(spacing: 0) { buttons }.buttonStyle(RoundButton()).floating().fixedSize() }
        }
        .frame(minHeight: BlueTopMeasure.titleRow, alignment: .top)
    }
}

/// What makes the whole blue of a page one button.
struct BlueTopWhole {
    let name, hint: String
    var isOn = true
    /// Lies behind the words, over the whole blue.
    let art: AnyView
    let action: () -> Void
}

private struct PressedShade: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.background(.black.opacity(configuration.isPressed ? 0.08 : 0)) }
}

extension BlueTop where Bar == EmptyView {
    init(_ title: String, @ViewBuilder buttons: () -> Buttons, @ViewBuilder lines: () -> Lines, @ViewBuilder content: () -> Content) {
        self.init(title, buttons: buttons, lines: lines, content: content) { EmptyView() }
    }
}

/// Where the upper edge of a `BlueTop` stands on the screen.
struct BlueTopEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = value ?? nextValue() }
}

/// The measures of the design that the three pages share. `手机版设计原则与开发规范`, 2026-12-26.
enum BlueTopMeasure {
    /// The heights with letters of an ordinary size: of the screen's top on a phone, of the card on a wider window.
    static let phone: CGFloat = 340, card: CGFloat = 244
    /// The corners of the card, continuous.
    static let radius: CGFloat = 26
    /// The long white box of the three pages, and what lies under it. So it stands 268 below the upper edge of a phone
    /// and 172 below that of a card, whatever is above it. 「三页白色长条的位置」.
    static let barHeight: CGFloat = 52, foot: CGFloat = 20
    /// At both sides of a page, and of the card.
    static let margin: CGFloat = 21
    /// Above the title on an open Duo.
    static let openTop: CGFloat = 12
    /// What the pages of a Duo add to the margins: they are 24 from the sides.
    static let duoSide: CGFloat = 3
    /// The row of the large title, and what lies between it and a card.
    static let titleRow: CGFloat = 51, cardGap: CGFloat = 10
    /// Where the row of the title begins on a phone, and how much more lies over a card on an iPad.
    static let titleTop: CGFloat = 54, padGap: CGFloat = 4
    /// The widest a page without a column gets: 660 between its margins.
    static let widest: CGFloat = 660 + 2 * margin
    /// How far down the colour of the dark reaches, from the upper edge of the screen.
    static let wash: CGFloat = 640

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

/// The colour of the dark appearance: it starts at the upper edge of the screen and ends in the page.
struct BlueWash: View {
    var body: some View {
        LinearGradient(stops: zip(Self.stops(appearance.palette), [0, 0.45, 0.75, 1]).map { .init(color: $0, location: $1) },
                       startPoint: .top, endPoint: .bottom)
            .frame(height: BlueTopMeasure.wash)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// The colour that stands this far below the upper edge of the screen.
    static func colour(at y: CGFloat) -> Color {
        let places: [CGFloat] = [0, 0.45, 0.75, 1]
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let colours = stops(appearance.palette).map { UIColor($0).resolvedColor(with: dark) }
        let part = min(max(y / BlueTopMeasure.wash, 0), 1)
        let next = places.firstIndex { $0 >= part } ?? places.count - 1
        guard next > 0 else { return Color(colours[0]) }
        let share = (part - places[next - 1]) / (places[next] - places[next - 1])
        func parts(_ colour: UIColor) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            colour.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return (red, green, blue)
        }
        let (a, b) = (parts(colours[next - 1]), parts(colours[next]))
        return Color(red: a.red + (b.red - a.red) * share, green: a.green + (b.green - a.green) * share, blue: a.blue + (b.blue - a.blue) * share)
    }

    /// The last is the colour of the page.
    static func stops(_ palette: Palette) -> [Color] {
        let hex: [UInt32] = switch palette {
        case .cloud: [0x2C4274, 0x283557, 0x232A3C]
        case .pine: [0x1F5240, 0x20423A, 0x212F30]
        case .ocean: [0x23457F, 0x1C335F, 0x162342]
        case .forest: [0x1D5B4D, 0x1A453C, 0x162D2A]
        }
        return hex.map { Color(red: Double($0 >> 16) / 255, green: Double($0 >> 8 & 255) / 255, blue: Double($0 & 255) / 255) } + [Color.tone(.paper)]
    }
}

/// The page colour behind a row, or nothing where the colour of the dark is painted behind the list.
struct PageRowGround: View {
    @Environment(\.blueWash) private var isWash
    /// A page that was pushed over such a page has no colour of its own.
    @Environment(\.isPresented) private var isPresented

    var body: some View { isWash && !isPresented ? Color.clear : Color.tone(.paper) }
}

extension Color {
    /// Words on the blue top. In the dark those of the page.
    static var onBlue: Color { Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.tone(.ink, of: appearance.palette) : .white }) }
    /// Words of less weight there.
    static var onBlueFaint: Color { Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.tone(.muted, of: appearance.palette) : UIColor(white: 1, alpha: 0.78) }) }
    /// The ground of a button or a card that lies on the blue.
    static var onBlueFill: Color { Color.white.opacity(0.17) }
    /// A field to write or search in: white in the light.
    static var blueField: Color { Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.tone(.bar, of: appearance.palette) : .white }) }
    /// The icon of a button there: in the dark the accent.
    static var blueIcon: Color { Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.tone(.accent, of: appearance.palette) : .white }) }
    /// The disc of a source in the brief.
    static var sourceMark: Color { Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.tone(.accent, of: appearance.palette) : UIColor(white: 1, alpha: 0.92) }) }
    /// The box to ask in on 「今天」.
    static var askField: Color { Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.tone(.soft, of: appearance.palette) : .white }) }
}

/// Five wide rings around a point near the upper right buttons, for 「今天」. None in the dark.
struct TopRings: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isPhone) private var isOnePage
    @Environment(\.hasRail) private var hasRail
    /// Whether the top is that of a phone.
    private var isPhone: Bool { isOnePage && !hasRail }
    @Environment(\.topRoom) private var room

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width - 95, y: isPhone ? max(room, BlueTopMeasure.titleTop) + 89 : 143)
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

/// Light that falls from above on the middle of a blue card. None in the dark.
struct TopLight: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            // An ellipse that reaches 1.3 widths to the sides and 1.1 heights down.
            let radius = size.width * 1.3
            guard radius > 0 else { return }
            context.translateBy(x: size.width / 2, y: 0)
            context.scaleBy(x: 1, y: size.height * 1.1 / radius)
            let light = Gradient(stops: [.init(color: .white.opacity(0.24), location: 0), .init(color: .white.opacity(0.08), location: 0.55), .init(color: .white.opacity(0), location: 1)])
            context.fill(Path(CGRect(x: -radius, y: 0, width: radius * 2, height: radius * 2)), with: .radialGradient(light, center: .zero, startRadius: 0, endRadius: radius))
        }
        .opacity(scheme == .dark ? 0 : 1).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Three bands that hang from the upper edge at the right, for 「书架」. None in the dark.
struct TopDrapes: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            // White from 0.13 just above the edge down to nothing. The whole layer is shown at three tenths.
            let paint = GraphicsContext.Shading.linearGradient(Gradient(colors: [.white.opacity(0.13 / 0.3), .white.opacity(0)]),
                                                               startPoint: CGPoint(x: 0, y: -12), endPoint: CGPoint(x: 0, y: 220))
            // How far left of the right edge, how wide, and where each ends.
            for (right, width, foot) in [(168, 30, 128), (122, 50, 228), (58, 34, 168)] as [(CGFloat, CGFloat, CGFloat)] {
                context.fill(Path(roundedRect: CGRect(x: size.width - right, y: -20, width: width, height: foot + 20), cornerRadius: 10), with: paint)
            }
        }
        .opacity(scheme == .dark ? 0 : 1)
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
            HStack(spacing: 0) {
                image.foregroundStyle(icon).accessibilityHidden(true).padding(.trailing, 10)
                name.fixedSize()
                Spacer(minLength: 6)
                count
            }
            // A narrow column first draws the three closer together.
            HStack(spacing: 0) {
                image.foregroundStyle(icon).accessibilityHidden(true).padding(.trailing, 4)
                name.fixedSize()
                Spacer(minLength: 2)
                count
            }
            // The icon says what the word at the right says, so with very large letters that word goes and the name stays whole.
            if keepsIcon {
                HStack(spacing: 4) {
                    image.foregroundStyle(icon).accessibilityHidden(true)
                    name.fixedSize()
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 4) {
                if keepsIcon { image.foregroundStyle(icon).accessibilityHidden(true) }
                name.minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                count.layoutPriority(1)
            }
        }
    }

    private var name: some View { Text(title).lettered(.tile).lineLimit(1) }
    @ViewBuilder private var count: some View {
        if let words { Text(words).lettered(.status).lineLimit(1).monospacedDigit().opacity(0.78) }
    }
}

/// The buttons that are always there, on the blue: a little lighter than it, with white words and a white icon.
struct FixedTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.tileIcon, .blueIcon)
            .foregroundStyle(Color.onBlue)
            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 50)
            .background { TileGround() }
            .contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The same look as white at 17 of 100 over the blue, but opaque in the light, so that the drapes of the shelf pass behind.
private struct TileGround: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            if scheme == .light { shape.fill(Color.tone(.accent)) }
            shape.fill(Color.onBlueFill)
        }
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
            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.tone(isOpen ? .side : .soft), in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension EnvironmentValues {
    @Entry fileprivate var tileIcon = Color.primary
}
