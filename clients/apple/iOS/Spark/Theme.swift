import SparkMobile
import SwiftUI

/// How this device shows Spark. Every colour below follows it.
let appearance = Appearance()

extension Color {
    static func sparkPair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light) })
    }

    static var sparkStar: Color { .sparkPair(0xFFCA05, 0xFFDA10) }
    static var sparkGreen: Color { .sparkPair(0x007252, 0x5EE2B6) }
    static var sparkAmber: Color { .sparkPair(0xA54A00, 0xFFB064) }
    static var sparkPurple: Color { .sparkPair(0x7840C6, 0xC4A1FF) }


    static func tone(_ tone: Tone) -> Color { .tone(tone, of: appearance.palette) }

    /// Lies under what is chosen, and is the ground of a button.
    static var chosen: Color { tone(.side) }

    /// What is chosen on a bar. In the dark the bar itself has the colour above.
    static var chosenOnBar: Color { .tone(.side, dark: .segment, of: appearance.palette) }
}

extension ToggleStyle where Self == PaletteSwitch {
    static var palette: Self { PaletteSwitch(palette: appearance.palette) }
}

/// The small title of a bar. Over a background of its own, SwiftUI draws it black or white, whatever the appearance of the bar says.
/// Its size is fixed like that of the system, which shows it large on a long press.
struct SmallTitle: ToolbarContent {
    let title: String

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) { Self.words(title) }
    }

    static func words(_ title: String) -> some View {
        Text(simplified: title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.tone(.ink)).lineLimit(1).accessibilityAddTraits(.isHeader).accessibilityShowsLargeContentViewer()
    }
}

extension View {
    func smallTitle(_ title: String) -> some View {
        navigationTitle(title).navigationBarTitleDisplayMode(.inline).toolbar { SmallTitle(title: title) }
    }
}

/// UIKit draws these itself and asks for their colours only once: segmented controls, fields for a search and the large titles of an iPad.
@MainActor enum Paint {
    static func lay(_ palette: Palette) {
        dress(UISegmentedControl.appearance(), palette)
        dress(UISearchTextField.appearance(), palette)
        dress(UINavigationBar.appearance(), palette)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { repaint(window, palette) }
        }
    }

    private static func dress(_ control: UISegmentedControl, _ palette: Palette) {
        // On a card of a sheet the chosen part would vanish in a lighter ground.
        control.backgroundColor = .tone(.side, raised: .sheet, of: palette)
        control.selectedSegmentTintColor = .tone(.segment, of: palette)
        control.setTitleTextAttributes([.foregroundColor: UIColor.tone(.ink, of: palette)], for: .normal)
        control.setTitleTextAttributes([.foregroundColor: UIColor.tone(.accent, of: palette)], for: .selected)
    }

    private static func dress(_ field: UISearchTextField, _ palette: Palette) {
        field.backgroundColor = .tone(.side, of: palette)
        field.textColor = .tone(.ink, of: palette)
    }

    private static func dress(_ bar: UINavigationBar, _ palette: Palette) {
        bar.largeTitleTextAttributes = [.foregroundColor: UIColor.tone(.ink, of: palette)]
        // The titles of pages that have no words of their own there.
        bar.titleTextAttributes = [.font: UIFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: UIColor.tone(.ink, of: palette)]
    }

    /// What is on the screen already.
    private static func repaint(_ view: UIView, _ palette: Palette) {
        switch view {
        case let control as UISegmentedControl: dress(control, palette)
        case let field as UISearchTextField: dress(field, palette)
        case let bar as UINavigationBar: dress(bar, palette)
        default: break
        }
        for part in view.subviews { repaint(part, palette) }
    }
}

/// The sizes, the heights of the lines and the weights of `手机版新界面.md`, at the default text size.
extension EnvironmentValues {
    /// In a column beside a page, where the letters are smaller.
    @Entry var isAside = false
}

enum Lettering {
    case page, status, section, title, readTitle, summary, meta, shelf
    /// The brief on the blue of 「今天」, on a phone and on a wider window, and a field to write in there.
    case brief, wideBrief, roomyBrief, closedBrief, field
    /// The name in a button of 「书架」.
    case tile
    /// A sentence that stands large on the blue of 「复盘」, a line in one of its two cards, and the name of a report there.
    case headline, cardLine, reportName
    /// The judgement there, smaller, so that the box to ask in has its place below.
    case judgement
    /// The research of 「复盘」: the judgement on the blue, a long one, what stands at the right above it and its counts.
    case verdict, longVerdict, verdictState, tally
    /// Its two cards below: the heading and the judgement under the name of a project.
    case cardHead, preview
    /// 「读书笔记」: the sentence on the blue card, the note under it and the article it is from.
    case noteQuote, noteSaid, noteFrom
    /// Its heading, a card of an article, the line of the article it shows and the line of facts under it.
    case listName, cardTitle, excerpt, fine
    /// The page of one article: its title, the facts about it and the words that are pressed.
    case articleName, byline, action, reflectionName
    /// One of all tags.
    case tag
    /// The words above a part of 「我的」.
    case formHead

    /// Its size, line and weight in a column beside a page, where that differs.
    fileprivate var aside: (size: CGFloat, line: CGFloat, weight: Font.Weight)? {
        switch self {
        case .section, .title, .readTitle: (15, 22, .semibold)
        case .summary, .shelf: (15, 22.5, .regular)
        case .meta, .status: (12.5, 17, .regular)
        default: nil
        }
    }

    fileprivate var measures: (size: CGFloat, line: CGFloat, weight: Font.Weight, style: Font.TextStyle) {
        switch self {
        case .page: (34, 44, .bold, .largeTitle)
        case .status: (14, 20, .regular, .subheadline)
        case .section: (20, 28, .bold, .title3)
        case .title: (17, 26, .semibold, .body)
        case .readTitle: (17, 26, .regular, .body)
        case .summary: (14.5, 22, .regular, .subheadline)
        case .meta: (13, 18, .regular, .footnote)
        case .shelf: (17, 26, .medium, .body)
        case .brief: (17, 25, .regular, .body)
        case .wideBrief: (17, 25, .regular, .body)
        case .roomyBrief: (18, 25, .regular, .body)
        case .closedBrief: (17, 25, .regular, .body)
        case .field: (16, 24, .regular, .callout)
        case .tile: (16, 22, .semibold, .callout)
        case .headline: (27, 38, .bold, .title)
        case .judgement: (24, 31, .bold, .title)
        case .verdict: (25, 34, .bold, .title)
        case .longVerdict: (21, 28, .bold, .title3)
        case .verdictState: (14, 22, .regular, .subheadline)
        case .tally: (13, 18, .regular, .footnote)
        case .cardHead: (17, 25.5, .bold, .body)
        case .preview: (14.5, 21, .regular, .subheadline)
        case .cardLine: (15, 22, .regular, .subheadline)
        case .reportName: (16.5, 24, .semibold, .callout)
        case .noteQuote: (18, 28, .bold, .body)
        case .noteSaid: (14.5, 23, .regular, .subheadline)
        case .noteFrom: (12.5, 18, .regular, .footnote)
        case .listName: (19, 28, .bold, .title3)
        case .cardTitle: (16, 23, .bold, .callout)
        case .excerpt: (13.5, 21, .regular, .subheadline)
        case .fine: (12, 18, .regular, .caption)
        case .articleName: (22, 31, .bold, .title2)
        case .byline: (13, 20, .regular, .footnote)
        case .action: (14.5, 22, .semibold, .subheadline)
        case .reflectionName: (15, 22, .bold, .subheadline)
        case .tag: (16, 24, .medium, .callout)
        case .formHead: (14, 21, .semibold, .subheadline)
        }
    }
}

private struct Lettered: ViewModifier {
    private let lettering: Lettering
    private let scaled: CGFloat
    @Environment(\.isAside) private var isAside
    private let weight: Font.Weight
    @ScaledMetric private var size: CGFloat
    @ScaledMetric private var line: CGFloat

    init(_ lettering: Lettering, scaled: CGFloat = 1) {
        self.lettering = lettering
        self.scaled = scaled
        let measures = lettering.measures
        weight = measures.weight
        _size = ScaledMetric(wrappedValue: measures.size, relativeTo: measures.style)
        _line = ScaledMetric(wrappedValue: measures.line, relativeTo: measures.style)
    }

    func body(content: Content) -> some View {
        // A column beside a page: its headings and titles are 15, and the facts under a title 12.5.
        let aside = isAside ? lettering.aside : nil
        // With the letters of an ordinary size these are the sizes above; larger ones grow as the others do.
        let scale = aside.map { _ in size / lettering.measures.size } ?? 1
        let shown = (aside.map { $0.size * scale } ?? size) * scaled, height = (aside.map { $0.line * scale } ?? line) * scaled
        let words = content.font(.system(size: shown, weight: aside?.weight ?? weight))
        if #available(iOS 26, *) {
            words.lineHeight(.exact(points: height))
        } else {
            // Chinese letters bring about 1.4 times their size along.
            words.lineSpacing(max(0, height - shown * 1.4))
        }
    }
}

extension View {
    func lettered(_ lettering: Lettering, scaled: CGFloat = 1) -> some View { modifier(Lettered(lettering, scaled: scaled)) }

    /// Round with a faint shadow, for the bars and buttons that float over the page.
    func floating() -> some View {
        background {
            Capsule().fill(Color.tone(.bar))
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
            .foregroundStyle(configuration.role == .destructive ? Color.red : .tone(.accent))
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

/// The system's own grey is too weak on the colours of Spark.
struct QuietContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent { configuration.content.lettered(.status).foregroundStyle(Color.tone(.muted)) } label: { configuration.label }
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
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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

/// Reserved for the single next step in a collection or subscription sheet.
struct SubscriptionAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(Color.sparkPair(0xFFFFFF, 0x111C30))
            .background(Color.sparkPair(0x1758BB, 0x95BDFF), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(.rect)
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.42)
    }
}
