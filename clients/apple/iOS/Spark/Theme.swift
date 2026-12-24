import SparkMobile
import SwiftUI

/// How this device shows Spark. Every colour below follows it.
let appearance = Appearance()

enum Tone: String {
    case paper = "Paper", ink = "Ink", muted = "Muted", rule = "Rule", side = "Side", soft = "Soft", control = "Control"
    case signal = "Signal", mark = "Mark", accent = "AccentColor", warm = "Warm", onControl = "OnControl"

    /// The light colours in which a palette differs from the asset catalog, which holds the first one. The values are those of the Mac.
    private func light(_ palette: Palette) -> UInt32? {
        switch (palette, self) {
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

    func color(_ palette: Palette, dark: Bool) -> UIColor {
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
        let (light, dark) = (tone.color(palette, dark: false), tone.color(palette, dark: true))
        // UIKit may ask for the colour away from the main thread.
        return Color(uiColor: UIColor { @Sendable traits in traits.userInterfaceStyle == .dark ? dark : light })
    }
}

extension Font {
    /// The text styles nearest to the visual guide: 29, 16 and 13 points at the default text size.
    static let pageTitle = Font.title.weight(.semibold)
    static let rowTitle = Font.callout.weight(.medium)
    static let meta = Font.footnote
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(Color.tone(.onControl))
            .background(Color.tone(.control).opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4),
                        in: RoundedRectangle(cornerRadius: 8))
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
        .padding(12)
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 8))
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
