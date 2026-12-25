import SparkMobile
import SwiftUI

/// How this device shows Spark. Every colour below follows it.
let appearance = Appearance()

enum Tone: String {
    case paper = "Paper", ink = "Ink", muted = "Muted", rule = "Rule", side = "Side", soft = "Soft", control = "Control"
    case signal = "Signal", mark = "Mark", accent = "AccentColor", warm = "Warm", onControl = "OnControl"

    /// The light colours in which a palette differs from the asset catalog. The catalog holds those that the Mac and the Web show at first.
    private func light(_ palette: Palette) -> UInt32? {
        switch (palette, self) {
        // Only on phones and tablets, after `手机版新界面.md`.
        case (.cloud, .paper): 0xF7F6F2
        case (.cloud, .ink): 0x1F201E
        case (.cloud, .muted): 0x686761
        case (.cloud, .rule): 0xE3E1DA
        case (.cloud, .side): 0xEAE8E1
        case (.cloud, .soft): 0xFFFFFF
        case (.ocean, .paper): 0xF6F8FC
        case (.ocean, .side): 0xEDF1F8
        case (.ocean, .ink): 0x172842
        case (.ocean, .muted): 0x586B84
        case (.ocean, .rule): 0xDBE3EF
        case (.ocean, .accent): 0x184A9D
        case (.forest, .paper): 0xFCFDFD
        case (.forest, .side): 0xEFF3F3
        case (.forest, .ink): 0x18292C
        case (.forest, .muted): 0x576E6A
        case (.forest, .rule): 0xDCE6E3
        case (.forest, .accent): 0x155B4E
        // Rows and notes are white there, which the page almost is as well.
        case (.ocean, .soft): 0xE2EBFE
        case (.forest, .soft): 0xDCF1E9
        case (.pine, .accent), (.pine, .signal), (.forest, .signal): 0x006E48
        // Darker than on the Mac, because white words stand on it.
        case (.pine, .control), (.forest, .control): 0x00704B
        default: nil
        }
    }

    /// The dark colours of the first palette. The others keep those of the catalog.
    private var dark: UInt32? {
        switch self {
        case .paper: 0x181916
        case .ink: 0xE8E6DF
        case .muted: 0xA3A198
        case .rule: 0x34352F
        case .side: 0x2A2B27
        case .soft: 0x232420
        case .accent: 0xA3BDEE
        case .signal, .control: 0x7FA3E8
        case .mark: 0x57481F
        case .warm: 0xDDA07F
        case .onControl: nil
        }
    }

    /// A sheet is lighter than the page under it, because no shadow shows in the dark.
    fileprivate func raised(_ palette: Palette) -> UIColor {
        switch (palette, self) {
        case (.cloud, .paper): UIColor(hex: 0x22231F)
        case (.cloud, .soft): UIColor(hex: 0x2A2B27)
        default: color(palette, dark: true)
        }
    }

    func color(_ palette: Palette, dark: Bool) -> UIColor {
        if dark, palette == .cloud, let hex = self.dark { return UIColor(hex: hex) }
        if dark, palette.isGreen, [.accent, .signal, .control].contains(self) { return UIColor(hex: 0x74DEB1) }
        if !dark, let hex = light(palette) { return UIColor(hex: hex) }
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        return UIColor(named: rawValue)?.resolvedColor(with: traits) ?? .label
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }
}

extension Color {
    static func tone(_ tone: Tone) -> Color {
        let palette = appearance.palette
        return changing(tone.color(palette, dark: false), tone.color(palette, dark: true), raised: tone.raised(palette))
    }

    /// Lies under what is chosen, on the page as well as on a bar.
    static var chosen: Color {
        let ink = Tone.ink, palette = appearance.palette
        return changing(ink.color(palette, dark: false).withAlphaComponent(0.075), ink.color(palette, dark: true).withAlphaComponent(0.11))
    }

    /// Lies under what a search found. Yellow is for what the reader marked.
    static var hit: Color {
        guard appearance.palette == .cloud else { return tone(.mark).opacity(0.45) }
        return changing(UIColor(hex: 0xD5DFF0), UIColor(hex: 0x2D3B57))
    }

    /// Of the bars and buttons that float over the page.
    static var bar: Color {
        let palette = appearance.palette
        return changing(Tone.soft.color(palette, dark: false), (palette == .cloud ? Tone.side : .soft).color(palette, dark: true))
    }

    private static func changing(_ light: UIColor, _ dark: UIColor, raised: UIColor? = nil) -> Color {
        // UIKit may ask for the colour away from the main thread.
        Color(uiColor: UIColor { @Sendable traits in
            traits.userInterfaceStyle != .dark ? light : traits.userInterfaceLevel == .elevated ? raised ?? dark : dark
        })
    }
}

/// The sizes, the heights of the lines and the weights of `手机版新界面.md`, at the default text size.
enum Lettering {
    case page, status, section, title, readTitle, summary, meta, shelf

    fileprivate var measures: (size: CGFloat, line: CGFloat, weight: Font.Weight, style: Font.TextStyle) {
        switch self {
        case .page: (34, 44, .bold, .largeTitle)
        case .status: (14, 20, .regular, .subheadline)
        case .section: (20, 28, .bold, .title3)
        case .title: (17, 26, .semibold, .body)
        case .readTitle: (17, 26, .regular, .body)
        case .summary: (14.5, 22, .regular, .subheadline)
        case .meta: (13, 18, .regular, .footnote)
        case .shelf: (17, 24, .medium, .body)
        }
    }
}

private struct Lettered: ViewModifier {
    private let weight: Font.Weight
    @ScaledMetric private var size: CGFloat
    @ScaledMetric private var line: CGFloat

    init(_ lettering: Lettering) {
        let measures = lettering.measures
        weight = measures.weight
        _size = ScaledMetric(wrappedValue: measures.size, relativeTo: measures.style)
        _line = ScaledMetric(wrappedValue: measures.line, relativeTo: measures.style)
    }

    func body(content: Content) -> some View {
        let words = content.font(.system(size: size, weight: weight))
        if #available(iOS 26, *) {
            words.lineHeight(.exact(points: line))
        } else {
            // Chinese letters bring about 1.4 times their size along.
            words.lineSpacing(max(0, line - size * 1.4))
        }
    }
}

extension View {
    func lettered(_ lettering: Lettering) -> some View { modifier(Lettered(lettering)) }

    /// White and round with a faint shadow, for the bars and buttons that float over the page.
    func floating() -> some View {
        background {
            Capsule().fill(Color.bar)
                .overlay { Capsule().strokeBorder(Color.tone(.ink).opacity(0.08), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.09), radius: 9, y: 4)
        }
    }
}

extension Font {
    /// 28, 17 and 13 points at the default text size.
    static let pageTitle = Font.title.weight(.bold)
    static let rowTitle = Font.body.weight(.semibold)
    static let meta = Font.footnote
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, 18).frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(Color.tone(.accent))
            .background(Color.chosen, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

/// Words that answer a tap all around them. A frame outside a button only moves its neighbours away.
struct RoomyButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(.rect)
            .foregroundStyle(Color.tone(configuration.role == .destructive ? .warm : .accent))
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

/// The system's own grey is too weak on the colours of Spark.
struct QuietContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent { configuration.content.foregroundStyle(Color.tone(.muted)) } label: { configuration.label }
            .labeledContentStyle(.automatic)
    }
}

/// The words above or below a part of a form.
struct FormWords: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View { Text(simplified: text).foregroundStyle(Color.tone(.muted)) }
}

/// A short message with what to do next.
struct Note: View {
    let text: String
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(simplified: text).fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action.title, action: action.run).buttonStyle(RoomyButton()).fontWeight(.medium)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 16))
    }
}

extension Text {
    /// A message made at run time. In a sheet the setting below does not reach it.
    init(simplified text: String) {
        var text = AttributedString(text)
        text.languageIdentifier = "zh-Hans"
        self.init(text)
    }
}

extension View {
    /// Simplified forms of the characters, whatever language the system uses.
    func simplifiedChinese() -> some View {
        typesettingLanguage(.init(languageCode: .chinese, script: .hanSimplified))
    }
}

/// Gives its window the chosen appearance. With `preferredColorScheme`, a sheet that is open stays as it was when the choice goes back to the system.
struct Shading: UIViewRepresentable {
    let shade: Appearance.Shade

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) {
        view.style = switch shade { case .system: .unspecified; case .light: .light; case .dark: .dark }
    }

    final class Anchor: UIView {
        var style = UIUserInterfaceStyle.unspecified { didSet { window?.overrideUserInterfaceStyle = style } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }
}
