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
    struct Note: Identifiable {
        let id: UUID
        /// What was marked together with it just now.
        var made = [UUID]()
    }
    struct Footnote: Identifiable {
        let label: String
        /// The same number may stand in the summary and in the text.
        let section: ReadingSection
        var id: String { section.rawValue + label }
    }

    struct Undo: Identifiable {
        let id = UUID()
        /// The highlights of what was marked in one go.
        let highlights: [UUID]
        /// Empty for what was just made.
        var removed = [Highlight]()
    }

    /// Takes a highlight away and offers to bring it back.
    @MainActor func remove(_ highlights: [UUID], from page: ReaderPage) {
        let old = page.removeHighlights(highlights)
        if !old.isEmpty { undo = Undo(highlights: highlights, removed: old) }
    }

    var undo: Undo?
    /// Why the words were not marked. Otherwise the tap would seem to do nothing.
    var failure: String?
    /// The sheet for the look of the text is open, and no other one could appear.
    var isStyling = false
    var note: Note? { didSet { if isStyling, note != nil { note = nil } } }
    var footnote: Footnote? { didSet { if isStyling, footnote != nil { footnote = nil } } }
    var file: File? { didSet { if isStyling, file != nil { file = nil } } }
    /// Whether a connected service has research projects that words can go into.
    var offersResearch = false
    var gathering: ResearchExcerpt? { didSet { if isStyling, gathering != nil { gathering = nil } } }
}

/// One text of an article that can be selected, marked and tapped.
struct Words: View {
    enum Role: Equatable { case body, small, heading(Int), cell(first: Bool) }

    let source: String
    let path: [Int]
    let page: ReaderPage
    let section: ReadingSection
    var role = Role.body
    var tone = Tone.ink
    @Environment(\.look) private var look

    var body: some View {
        let drawing = Drawing(source, at: path, of: page, in: section, role: role, tone: tone, look: look)
        let ascender = drawing.font.ascender
        MarkedWords(texts: [.init(path: path, drawing: drawing)], page: page, section: section)
            .alignmentGuide(.firstTextBaseline) { _ in ascender }
    }
}

/// Paragraphs, items and quotes in one view, where a selection can go over several of them.
struct RunView: View {
    let pieces: [ReadingRow.Piece]
    let page: ReaderPage
    let section: ReadingSection
    /// How far below the top each text begins, for the place of the reader.
    let tops: ([CGFloat]) -> Void
    @Environment(\.look) private var look

    var body: some View {
        let gap = look.size * 1.2 * look.style.paragraphGap
        let texts = pieces.map { piece in
            var text = RunText(path: piece.path, drawing: Drawing(piece.text, at: piece.path, of: page, in: section, role: .body, tone: piece.style == .quote ? .muted : .ink, look: look), gap: gap)
            switch piece.style {
            case .body: break
            case .quote: (text.indent, text.quote) = (14, piece.block)
            case .item(let marker, let depth): (text.marker, text.indent, text.gap) = (marker, Double(depth) * look.size * 1.2, gap * 0.6)
            }
            return text
        }
        MarkedWords(texts: texts, page: page, section: section, tops: tops).padding(.bottom, texts.last?.gap ?? 0)
    }
}

/// What a tap and a selection do is the same for one text and for several.
private struct MarkedWords: View {
    let texts: [RunText]
    let page: ReaderPage
    let section: ReadingSection
    var tops: (([CGFloat]) -> Void)?
    @Environment(Marking.self) private var marking

    var body: some View {
        let research: (([RunMap.Part]) -> Bool)? = marking.offersResearch ? { gather($0) } : nil
        return MarkableText(texts: texts, canMark: !page.isGlance, mark: mark, gather: research, open: open, actions: actions, tops: tops).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func mark(_ parts: [RunMap.Part], _ note: Bool) -> Bool {
        let known = Set(page.record.highlights.map(\.id)), ids = page.highlight(parts, in: section)
        guard let last = ids.last else {
            marking.failure = page.notesProblem ?? "这里没有可以划线的文字，请选中几个字再试。"
            return false
        }
        let new = ids.filter { !known.contains($0) }
        if note { marking.note = .init(id: last, made: new.contains(last) ? new : []) } else if !new.isEmpty { marking.undo = .init(highlights: new) }
        return true
    }

    private func gather(_ parts: [RunMap.Part]) -> Bool {
        marking.gathering = page.excerpt(parts, in: section)
        if marking.gathering == nil, !marking.isStyling { marking.failure = "这里没有可以加入研究的文字，请选中几个字再试。" }
        return marking.gathering != nil
    }

    private func open(_ target: Drawing.Target) {
        switch target {
        case .mark(let id): marking.note = .init(id: page.marked(with: id)?.last.id ?? id)
        case .footnote(let label): marking.footnote = .init(label: label, section: section)
        }
    }

    /// What can be done with a highlight that was tapped.
    private func actions(_ id: UUID) -> [UIAction] {
        guard let marked = page.marked(with: id) else { return [] }
        return [UIAction(title: marked.note.isEmpty ? "写批注" : "看批注") { _ in marking.note = .init(id: marked.last.id) }]
            + (marked.quote.map { words in [UIAction(title: "拷贝") { _ in UIPasteboard.general.string = words }] } ?? [])
            + [UIAction(title: marked.note.isEmpty ? "取消划线" : "取消划线和批注", attributes: .destructive) { _ in marking.remove(marked.ids, from: page) }]
    }
}

/// One text among those of a view, with what stands around it.
struct RunText: Equatable {
    let path: [Int]
    var drawing: Drawing
    /// Below it, when another one follows.
    var gap = 0.0
    var indent = 0.0
    var marker: String?
    /// The block of the quote it belongs to.
    var quote: Int?

    var unmarked: RunText {
        var text = self
        text.drawing.marks = []
        return text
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
    var marks: [Mark]
    let formulas: [Formula]

    init(_ source: String, at path: [Int], of page: ReaderPage, in section: ReadingSection, role: Words.Role, tone: Tone, look: Look) {
        let text = ArticleText.inline(source), size = look.size * Self.scale(role, look)
        (self.text, self.role, self.tone, self.look) = (text, role, tone, look)
        marks = page.highlights(at: path, in: section).map { Mark(id: $0.highlight.id, range: $0.range, noted: !$0.highlight.note.isEmpty) }
        formulas = text.runs[FormulaAttribute.self].compactMap { display, range in
            guard let display else { return nil }
            let tex = String(text[range].characters)
            return Formulas.shared.drawing(tex, display: display, size: size, color: look.color(tone)).map { Formula(tex: tex, image: $0.image, depth: $0.depth) }
        }
    }

    static func scale(_ role: Words.Role, _ look: Look) -> Double {
        switch role {
        case .body: 1
        case .small: 0.85
        case .heading(let level): (level <= 2 ? 1.21 : 1.08) * look.style.headings.scale
        case .cell: 0.9
        }
    }

    private var isHeading: Bool { if case .heading = role { true } else { false } }
    private var weight: UIFont.Weight { isHeading ? (look.bold ? .semibold : .medium) : role == .cell(first: true) ? (look.bold ? .bold : .semibold) : look.bold ? .semibold : .regular }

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
        // In a text whose face has no bold of its own, as 霞鹜文楷, strong words are set in the system's: 苹方 and SF Pro, as in Spark 1.0.
        let borrows = !isHeading && face != ReadingStyle.systemFont && !FontShelf.shared.hasBold(face)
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
            if intent.contains(.stronglyEmphasized), borrows {
                style[.font] = UIFont.systemFont(ofSize: base.pointSize, weight: look.bold ? .bold : .semibold)
                style[.strokeWidth] = nil
            } else if intent.contains(.stronglyEmphasized) {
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
                result.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: look.color(.warm)], range: range)
            }
            // A web address inside a highlight still opens.
            result.enumerateAttribute(.link, in: range) { link, part, _ in
                if link == nil, let own = Self.link("mark", mark.id.uuidString) { result.addAttribute(.link, value: own, range: part) }
            }
        }
        return (result, map)
    }
}

extension NSAttributedString.Key {
    /// The colour of the line beside a quote.
    nonisolated static let quoteLine = NSAttributedString.Key("spark.quote")
}

extension [RunText] {
    /// All the texts below each other, as they stand in one view.
    @MainActor func draw() -> (text: NSAttributedString, map: RunMap, starts: [Int]) {
        let result = NSMutableAttributedString()
        var map = RunMap(), starts = [Int]()
        for (place, text) in enumerated() {
            let (words, own) = text.drawing.draw(), start = result.length, look = text.drawing.look
            var hang = text.indent
            if let marker = text.marker {
                let style: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: look.size, weight: .regular), .foregroundColor: look.color(.muted)]
                let drawn = NSMutableAttributedString(string: marker + "\t", attributes: style)
                hang += (marker as NSString).size(withAttributes: style).width.rounded(.up) + 8
                if let paragraph = words.length > 0 ? words.attribute(.paragraphStyle, at: 0, effectiveRange: nil) : nil { drawn.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: drawn.length)) }
                result.append(drawn)
            }
            map.add(own, at: result.length, path: text.path)
            starts.append(start)
            result.append(words)
            let isLast = place == count - 1
            if !isLast { result.append(NSAttributedString(string: "\n", attributes: words.length > 0 ? words.attributes(at: words.length - 1, effectiveRange: nil).filter { [.font, .paragraphStyle].contains($0.key) } : [.font: text.drawing.font])) }
            guard count > 1 || hang > 0 else { continue }
            let all = NSRange(location: start, length: result.length - start), string = result.string as NSString
            var line = start
            while line < NSMaxRange(all) {
                let range = string.paragraphRange(for: NSRange(location: line, length: 0))
                let style = (result.attribute(.paragraphStyle, at: line, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                (style.firstLineHeadIndent, style.headIndent) = (line == start ? text.indent : hang, hang)
                if text.marker != nil { (style.tabStops, style.defaultTabInterval) = ([NSTextTab(textAlignment: .natural, location: hang)], look.size * 2) }
                // A text may break its lines itself. The gap comes below all of them, where a space between lines is already.
                style.paragraphSpacing = NSMaxRange(range) >= NSMaxRange(all) && !isLast ? Swift.max(0, text.gap - style.lineSpacing) : 0
                result.addAttribute(.paragraphStyle, value: style, range: NSIntersectionRange(range, all))
                line = NSMaxRange(range)
            }
            if text.quote != nil {
                // Two quotes that follow each other have two lines.
                let goesOn = !isLast && self[place + 1].quote == text.quote
                result.addAttribute(.quoteLine, value: look.color(.rule), range: NSRange(location: start, length: all.length - (isLast || goesOn ? 0 : 1)))
            }
        }
        return (result, map, starts)
    }
}

/// Keeps the colour behind words off the space between the lines, which TextKit counts to the line above it,
/// and draws the line beside a quote.
private nonisolated final class LineBackgrounds: NSLayoutManager {
    /// The space below this line, which its own paragraph decides.
    private func spacing(_ line: NSRange) -> Double {
        guard NSMaxRange(line) < numberOfGlyphs, let storage = textStorage else { return 0 }
        let place = characterIndexForGlyph(at: line.location)
        return place < storage.length ? (storage.attribute(.paragraphStyle, at: place, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0 : 0
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<CGRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: UIColor) {
        guard let container = textContainers.first else { return }
        color.setFill()
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, line, _ in
            guard let part = line.intersection(glyphs) else { return }
            var area = self.boundingRect(forGlyphRange: part, in: container)
            area.size.height -= self.spacing(line)
            UIRectFillUsingBlendMode(area, .normal)
        }
    }

    override func drawBackground(forGlyphRange shown: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: shown, at: origin)
        guard let storage = textStorage, storage.length > 0 else { return }
        storage.enumerateAttribute(.quoteLine, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let color = value as? UIColor else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0, NSIntersectionRange(glyphs, shown).length > 0 else { return }
            let top = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            var line = NSRange()
            let end = lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: &line).maxY - spacing(line)
            color.setFill()
            UIRectFill(CGRect(x: origin.x, y: origin.y + top, width: 2, height: end - top))
        }
    }
}

/// Says where its texts begin once it has laid them out.
private final class RunTextView: UITextView {
    var starts = [Int]()
    var tops: (([CGFloat]) -> Void)?
    private var told = [CGFloat]()

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let tops, starts.count > 1, textStorage.length > 0 else { return }
        let new = starts.map { layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min($0, textStorage.length - 1)), effectiveRange: nil).minY }
        guard new != told else { return }
        told = new
        // SwiftUI is in the middle of its own layout.
        DispatchQueue.main.async { tops(new) }
    }
}

/// The system text view, because SwiftUI does not tell which words are selected.
private struct MarkableText: UIViewRepresentable {
    let texts: [RunText]
    /// What was only fetched to look at keeps no marks.
    let canMark: Bool
    let mark: ([RunMap.Part], _ note: Bool) -> Bool
    /// Nil where there are no research projects.
    let gather: (([RunMap.Part]) -> Bool)?
    let open: (Drawing.Target) -> Void
    let actions: (UUID) -> [UIAction]
    let tops: (([CGFloat]) -> Void)?

    final class Coordinator: NSObject, UITextViewDelegate {
        let storage = NSTextStorage(), layout = LineBackgrounds()
        var texts = [RunText]()
        var map = RunMap()
        var canMark = true
        /// Marks that came from another device while the person was selecting words.
        var isHeld = false
        /// Draws what the page last gave.
        var show = {}
        var mark: ([RunMap.Part], Bool) -> Bool = { _, _ in false }
        var gather: (([RunMap.Part]) -> Bool)?
        var open: (Drawing.Target) -> Void = { _ in }
        var actions: (UUID) -> [UIAction] = { _ in [] }

        func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let words = map.parts(range)
            guard canMark, !words.isEmpty else { return UIMenu(children: suggestedActions) }
            func action(_ title: String, note: Bool) -> UIAction {
                UIAction(title: title) { [weak self, weak view] _ in
                    view?.selectedTextRange = nil
                    _ = self?.mark(words, note)
                }
            }
            let research = gather == nil ? [] : [UIAction(title: "加入研究") { [weak self, weak view] _ in
                view?.selectedTextRange = nil
                _ = self?.gather?(words)
            }]
            return UIMenu(children: [action("划线", note: false), action("写批注", note: true)] + research + suggestedActions)
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            guard view.selectedRange.length == 0, isHeld else { return }
            // The system is in the middle of its own change.
            DispatchQueue.main.async {
                if self.isHeld { self.show() }
            }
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

    func makeUIView(context: Context) -> RunTextView {
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        context.coordinator.layout.addTextContainer(container)
        context.coordinator.storage.addLayoutManager(context.coordinator.layout)
        let view = RunTextView(frame: .zero, textContainer: container)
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

    func updateUIView(_ view: RunTextView, context: Context) {
        let coordinator = context.coordinator
        let gathered = (coordinator.gather == nil) != (gather == nil)
        (coordinator.canMark, coordinator.mark, coordinator.gather, coordinator.open, coordinator.actions) = (canMark, mark, gather, open, actions)
        view.tops = tops
        coordinator.show = { [weak view] in if let view { show(in: view, coordinator) } }
        guard coordinator.texts != texts else {
            if gathered { offer(in: view, coordinator) }
            return coordinator.isHeld = false
        }
        // New text would take the selection away. Other marks can wait for its end.
        if view.selectedRange.length > 0, texts.map(\.unmarked) == coordinator.texts.map(\.unmarked) {
            return coordinator.isHeld = true
        }
        show(in: view, coordinator)
    }

    private func show(in view: RunTextView, _ coordinator: Coordinator) {
        coordinator.isHeld = false
        guard let drawing = texts.first?.drawing else { return }
        coordinator.texts = texts
        let (text, map, starts) = texts.draw()
        coordinator.map = map
        view.starts = starts
        view.attributedText = text
        view.tintColor = drawing.look.color(.accent)
        if case .heading = drawing.role { view.accessibilityTraits.insert(.header) }
        offer(in: view, coordinator)
        let marks = texts.flatMap(\.drawing.marks)
        view.accessibilityHint = marks.isEmpty ? nil : marks.contains(where: \.noted) ? "有笔记" : "有划线"
        view.invalidateIntrinsicContentSize()
    }

    /// Selecting words is hard without seeing them, so VoiceOver can mark all of this text at once. Several paragraphs are no single one.
    private func offer(in view: RunTextView, _ coordinator: Coordinator) {
        let whole = canMark && texts.count == 1 ? coordinator.map.all : []
        guard !whole.isEmpty else { return view.accessibilityCustomActions = nil }
        view.accessibilityCustomActions = [("划线整段", false), ("给整段写批注", true)].map { title, note in
            UIAccessibilityCustomAction(name: title) { [weak coordinator] _ in
                coordinator?.mark(whole, note) ?? false
            }
        } + (gather == nil ? [] : [UIAccessibilityCustomAction(name: "整段加入研究") { [weak coordinator] _ in coordinator?.gather?(whole) ?? false }])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RunTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: height.rounded(.up))
    }
}
