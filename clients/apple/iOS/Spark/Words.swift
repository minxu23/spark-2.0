import SparkCore
import SparkMobile
import SwiftUI

/// The reading style with everything that decides how a text is drawn.
struct Look: Equatable {
    var style = ReadingStyle()
    /// The chosen size, scaled with the text size of the system.
    var size = 19.0
    var dark = false
    var palette = Palette.cloud
    /// Moves on when a font arrives or leaves.
    var fonts = 0
    /// Bold text in the settings of the system.
    var bold = false

    func color(_ tone: Tone) -> UIColor { tone.color(palette, dark: dark) }
}

extension EnvironmentValues {
    @Entry var look = Look()
}

/// What the reader does with words, pictures and notes. One for each open page.
@Observable final class Marking {
    struct File: Identifiable {
        let name: String
        var id: String { name }
    }
    struct Note: Identifiable { let id: UUID }
    struct Footnote: Identifiable { let id: String }

    struct Undo: Identifiable {
        let id = UUID()
        let highlight: UUID
        /// Nil for one that was just made.
        var removed: Highlight?
    }

    /// Takes a highlight away and offers to bring it back.
    @MainActor func remove(_ highlight: UUID, from page: ReaderPage) {
        if let old = page.removeHighlight(highlight) { undo = Undo(highlight: highlight, removed: old) }
    }

    var undo: Undo?
    /// Why the words were not marked. Otherwise the tap would seem to do nothing.
    var failure: String?
    /// The sheet for the look of the text is open, and no other one could appear.
    var isStyling = false
    var note: Note? { didSet { if isStyling, note != nil { note = nil } } }
    var footnote: Footnote? { didSet { if isStyling, footnote != nil { footnote = nil } } }
    var file: File? { didSet { if isStyling, file != nil { file = nil } } }
}

/// One text of an article that can be selected, marked and tapped.
struct Words: View {
    enum Role: Equatable { case body, small, heading(Int), cell(first: Bool) }

    let source: String
    let path: [Int]
    let page: ReaderPage
    var role = Role.body
    var tone = Tone.ink
    @Environment(\.look) private var look
    @Environment(Marking.self) private var marking

    var body: some View {
        let marks = page.highlights(at: path).map { Drawing.Mark(id: $0.highlight.id, range: $0.range, noted: !$0.highlight.note.isEmpty) }
        let text = ArticleText.inline(source)
        let formulas = text.runs[FormulaAttribute.self].compactMap { display, range -> Drawing.Formula? in
            guard let display else { return nil }
            let tex = String(text[range].characters)
            return Formulas.shared.drawing(tex, display: display, size: look.size * scale, color: look.color(tone))
                .map { Drawing.Formula(tex: tex, image: $0.image, depth: $0.depth) }
        }
        let drawing = Drawing(text: text, role: role, tone: tone, look: look, marks: marks, formulas: formulas)
        let ascender = drawing.font.ascender
        MarkableText(drawing: drawing, mark: mark, open: open, actions: actions)
            .alignmentGuide(.firstTextBaseline) { _ in ascender }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var scale: Double { Drawing.scale(role, look) }

    private func mark(_ range: Range<Int>, _ note: Bool) -> Bool {
        let known = Set(page.record.highlights.map(\.id))
        guard let id = page.highlight(range, at: path) else {
            marking.failure = page.notesProblem ?? "这里没有可以划线的文字，请选中几个字再试。"
            return false
        }
        if note { marking.note = .init(id: id) } else if !known.contains(id) { marking.undo = .init(highlight: id) }
        return true
    }

    private func open(_ target: Drawing.Target) {
        switch target {
        case .mark(let id): marking.note = .init(id: id)
        case .footnote(let label): marking.footnote = .init(id: label)
        }
    }

    /// What can be done with a highlight that was tapped.
    private func actions(_ id: UUID) -> [UIAction] {
        guard let highlight = page.record.highlights.first(where: { $0.id == id }) else { return [] }
        let words = page.spots[id]?.quote ?? highlight.quote
        return [UIAction(title: highlight.note.isEmpty ? "写笔记" : "看笔记") { _ in marking.note = .init(id: id) }]
            + (words.map { words in [UIAction(title: "复制文字") { _ in UIPasteboard.general.string = words }] } ?? [])
            + [UIAction(title: highlight.note.isEmpty ? "删除划线" : "删除划线和笔记", attributes: .destructive) { _ in marking.remove(id, from: page) }]
    }
}

/// Everything one text needs to be drawn. Equal drawings leave the text view alone, so a selection survives.
struct Drawing: Equatable {
    struct Mark: Equatable { let id: UUID; let range: Range<Int>; let noted: Bool }
    struct Formula: Equatable { let tex: String; let image: UIImage; let depth: Double }
    enum Target { case mark(UUID), footnote(String) }

    let text: AttributedString
    let role: Words.Role
    let tone: Tone
    let look: Look
    let marks: [Mark]
    let formulas: [Formula]

    static func scale(_ role: Words.Role, _ look: Look) -> Double {
        switch role {
        case .body: 1
        case .small: 0.85
        case .heading(let level): (level <= 2 ? 1.21 : 1.08) * look.style.headings.scale
        case .cell: 0.9
        }
    }

    private var isHeading: Bool { if case .heading = role { true } else { false } }
    private var weight: UIFont.Weight { isHeading || role == .cell(first: true) ? (look.bold ? .bold : .semibold) : look.bold ? .semibold : .regular }

    var font: UIFont {
        FontShelf.shared.font(isHeading ? look.style.heading : look.style.body, size: look.size * Self.scale(role, look), weight: weight)
    }

    private static let scheme = "spark-text"

    static func target(_ url: URL) -> Target? {
        guard url.scheme == scheme, let id = url.pathComponents.last?.removingPercentEncoding else { return nil }
        return url.host() == "mark" ? UUID(uuidString: id).map(Target.mark) : .footnote(id)
    }

    private static func link(_ host: String, _ id: String) -> URL? {
        URL(string: "\(scheme)://\(host)/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
    }

    /// The Mac counts whole lines. A system line is about 1.28 times the type size high.
    var spacing: Double { isHeading ? font.pointSize * 0.25 : max(0, font.pointSize * (look.style.line - 1.28)) }

    private static func isLatin(_ text: AttributedString.CharacterView) -> Bool {
        var latin = 0, chinese = 0
        for character in text.prefix(600) {
            guard let value = character.unicodeScalars.first?.value else { continue }
            if (0x41...0x5a).contains(value) || (0x61...0x7a).contains(value) { latin += 1 } else if (0x2e80...0x9fff).contains(value) { chinese += 1 }
        }
        return latin >= 20 && chinese * 10 < latin
    }

    func draw() -> (text: NSAttributedString, map: TextMap) {
        let result = NSMutableAttributedString(), base = font
        var map = TextMap()
        let paragraph = NSMutableParagraphStyle()
        // Latin letters are lower than Chinese ones and need less room between the lines.
        let isLatin = Self.isLatin(text.characters)
        let latin = max(0, font.pointSize * (look.style.line * 0.86 - 1.28))
        paragraph.lineSpacing = isLatin && !isHeading ? latin : spacing
        if isLatin, look.style.justified { paragraph.hyphenationFactor = 1 }
        paragraph.alignment = look.style.justified && !isHeading ? .justified : .natural
        paragraph.lineBreakStrategy = isHeading ? .pushOut : .standard
        let color = look.color(isHeading && look.style.tinted ? .accent : tone)
        // Many Chinese fonts have one weight only.
        let face = isHeading ? look.style.heading : look.style.body
        let thin = look.bold && face != ReadingStyle.systemFont && base == FontShelf.shared.font(face, size: base.pointSize, weight: .regular)
        for run in text.runs {
            let words = String(text[run.range].characters), intent = run.inlinePresentationIntent ?? []
            var style: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: color, .paragraphStyle: paragraph,
                                                      // The text view does not take the language from SwiftUI.
                                                      .languageIdentifier: isLatin ? "en" : "zh-Hans"]
            if thin { style[.strokeWidth] = -2 }
            if run[FormulaAttribute.self] != nil, let formula = formulas.first(where: { $0.tex == words }) {
                let picture = NSTextAttachment(image: formula.image)
                picture.bounds = CGRect(origin: CGPoint(x: 0, y: -formula.depth), size: formula.image.size)
                picture.accessibilityLabel = "公式 " + words
                let drawn = NSMutableAttributedString(attachment: picture)
                drawn.addAttributes(style, range: NSRange(location: 0, length: drawn.length))
                result.append(drawn)
                map.addPicture(of: words)
                continue
            }
            if intent.contains(.stronglyEmphasized) {
                let bold = FontShelf.shared.font(isHeading ? look.style.heading : look.style.body, size: base.pointSize, weight: .bold)
                style[.font] = bold
                if bold == base { style[.strokeWidth] = look.bold ? -5 : -3 }
            }
            if intent.contains(.emphasized) { style[.obliqueness] = 0.16 }
            if intent.contains(.strikethrough) { style[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if intent.contains(.code) {
                style[.font] = UIFont.monospacedSystemFont(ofSize: base.pointSize * 0.88, weight: .regular)
                style[.backgroundColor] = look.color(.side)
            }
            if run[HighlightAttribute.self] == true { style[.backgroundColor] = look.color(.mark) }
            if let link = run.link {
                style[.link] = link
                if run[HighlightAttribute.self] == true { style[.underlineStyle] = NSUnderlineStyle.single.rawValue } else { style[.foregroundColor] = look.color(.accent) }
            }
            if let label = run[FootnoteAttribute.self], let link = Self.link("footnote", label) {
                style[.link] = link
                style[.foregroundColor] = look.color(.accent)
                style[.font] = base.withSize(base.pointSize * 0.7)
                style[.baselineOffset] = base.pointSize * 0.35
            }
            result.append(NSAttributedString(string: words, attributes: style))
            map.add(words)
        }
        for mark in marks {
            guard let range = map.view(mark.range) else { continue }
            // The accent colour is too weak on this one in the dark, so a link inside shows by its line.
            result.enumerateAttribute(.link, in: range) { link, part, _ in
                if link != nil { result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: part) }
            }
            result.addAttributes([.backgroundColor: look.color(.mark), .foregroundColor: color], range: range)
            if mark.noted {
                result.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: look.color(.warm)], range: range)
            }
            // A web address inside a highlight still opens.
            result.enumerateAttribute(.link, in: range) { link, part, _ in
                if link == nil, let own = Self.link("mark", mark.id.uuidString) { result.addAttribute(.link, value: own, range: part) }
            }
        }
        return (result, map)
    }
}

/// Keeps the colour behind words off the space between the lines, which TextKit counts to the line above it.
private nonisolated final class LineBackgrounds: NSLayoutManager {
    var spacing = 0.0

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<CGRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: UIColor) {
        guard let container = textContainers.first else { return }
        color.setFill()
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil), end = numberOfGlyphs
        enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, line, _ in
            guard let part = line.intersection(glyphs) else { return }
            var area = self.boundingRect(forGlyphRange: part, in: container)
            // The last line has no space below it.
            if NSMaxRange(line) < end { area.size.height -= self.spacing }
            UIRectFillUsingBlendMode(area, .normal)
        }
    }
}

/// The system text view, because SwiftUI does not tell which words are selected.
private struct MarkableText: UIViewRepresentable {
    let drawing: Drawing
    let mark: (Range<Int>, _ note: Bool) -> Bool
    let open: (Drawing.Target) -> Void
    let actions: (UUID) -> [UIAction]

    final class Coordinator: NSObject, UITextViewDelegate {
        let storage = NSTextStorage(), layout = LineBackgrounds()
        var drawing: Drawing?
        var map = TextMap()
        var mark: (Range<Int>, Bool) -> Bool = { _, _ in false }
        var open: (Drawing.Target) -> Void = { _ in }
        var actions: (UUID) -> [UIAction] = { _ in [] }

        func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let words = map.text(range) else { return UIMenu(children: suggestedActions) }
            func action(_ title: String, note: Bool) -> UIAction {
                UIAction(title: title) { [weak self, weak view] _ in
                    view?.selectedTextRange = nil
                    _ = self?.mark(words, note)
                }
            }
            return UIMenu(children: [action("划线", note: false), action("写笔记", note: true)] + suggestedActions)
        }

        func textView(_ view: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = item.content else { return nil }
            guard let target = Drawing.target(url) else { return ArticleBlock.webAddress(url.absoluteString) == nil ? nil : defaultAction }
            // Without an action of its own a tap shows the menu.
            if case .mark = target { return nil }
            return UIAction { [weak self] _ in self?.open(target) }
        }

        func textView(_ view: UITextView, menuConfigurationFor item: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = item.content else { return nil }
            if case .mark(let id)? = Drawing.target(url) { return .init(preview: nil, menu: UIMenu(children: actions(id))) }
            guard Drawing.target(url) == nil else { return nil }
            // No preview: it would load the page before anyone asked for it.
            return .init(preview: nil, menu: defaultMenu)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        context.coordinator.layout.addTextContainer(container)
        context.coordinator.storage.addLayoutManager(context.coordinator.layout)
        let view = UITextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        // Every run brings its own colour.
        view.linkTextAttributes = [:]
        view.adjustsFontForContentSizeCategory = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.mark, coordinator.open, coordinator.actions) = (mark, open, actions)
        guard coordinator.drawing != drawing else { return }
        coordinator.drawing = drawing
        let (text, map) = drawing.draw()
        coordinator.map = map
        coordinator.layout.spacing = drawing.spacing
        view.attributedText = text
        view.tintColor = drawing.look.color(.accent)
        if case .heading = drawing.role { view.accessibilityTraits.insert(.header) }
        // Selecting words is hard without seeing them, so VoiceOver can mark all of this text at once.
        let whole = map.all
        view.accessibilityCustomActions = whole.isEmpty ? nil : [("划线整段", false), ("给整段写笔记", true)].map { title, note in
            UIAccessibilityCustomAction(name: title) { [weak coordinator] _ in
                coordinator?.mark(whole, note) ?? false
            }
        }
        view.accessibilityHint = drawing.marks.isEmpty ? nil : drawing.marks.contains(where: \.noted) ? "有笔记" : "有划线"
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: height.rounded(.up))
    }
}
