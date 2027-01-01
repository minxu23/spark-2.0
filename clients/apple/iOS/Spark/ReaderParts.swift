import SparkCore
import SparkMobile
import SwiftUI

/// Which of the texts is on the screen. Nothing where there is only one.
struct VersionCapsule: View {
    struct Entry: Identifiable {
        let title: String
        let isChosen: Bool
        let run: () -> Void
        var id: String { title }
    }

    /// What Spark has of this article, and then what this phone and the service have of it.
    /// Read here, so that a new chapter draws this one again and not the page.
    let groups: () -> [[Entry]]
    @Environment(\.isPhone) private var isPhone

    var body: some View {
        let groups = groups()
        let all = groups.flatMap(\.self)
        // With room they stand side by side, one tap each. Long titles of an article's versions go back into the menu.
        if !isPhone, all.count > 1, all.map(\.title.count).reduce(0, +) <= 16 {
            HStack(spacing: 2) {
                ForEach(all) { one in
                    Button { if !one.isChosen { one.run() } } label: {
                        Text(one.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            .foregroundStyle(Color.tone(one.isChosen ? .accent : .ink))
                            .padding(.horizontal, 12).frame(minWidth: 56, minHeight: 30)
                            .background(one.isChosen ? Color.chosen : .clear, in: Capsule())
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(one.isChosen ? .isSelected : [])
                    .accessibilityShowsLargeContentViewer { Text(one.title) }
                }
            }
            .fixedSize()
            .accessibilityElement(children: .contain).accessibilityLabel("版本")
        } else if let first = groups.first(where: { !$0.isEmpty }) {
            let title = first.first(where: \.isChosen)?.title ?? first[0].title
            Menu {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, entries in
                    Section { ForEach(entries) { one in Toggle(one.title, isOn: Binding(get: { one.isChosen }, set: { _ in if !one.isChosen { one.run() } })) } }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(title).lineLimit(1)
                    Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
                }
                // Like every title of a bar it does not grow. A long press shows it large.
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.tone(.ink))
                .padding(.horizontal, 14).frame(height: 32).background(Color.chosen, in: Capsule())
                .frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityLabel("版本").accessibilityValue(title).accessibilityHint("换一个版本")
            .accessibilityShowsLargeContentViewer { Text(title) }
        }
    }
}

/// The language of a translated article, in the middle of the bar where the text cannot scroll it away.
struct LanguageCapsule: View {
    let choice: Binding<Bilingual.Language>

    var body: some View {
        HStack(spacing: 0) {
            ForEach([Bilingual.Language.chinese, .original, .both], id: \.self) { one in
                let isChosen = one == choice.wrappedValue
                Button { choice.wrappedValue = one } label: {
                    Text(one.title).lineLimit(1)
                        // Like every title of a bar it does not grow. A long press shows it large.
                        .font(.system(size: 13, weight: isChosen ? .semibold : .regular)).foregroundStyle(Color.tone(isChosen ? .ink : .muted))
                        .padding(.horizontal, 8).frame(minWidth: 68).frame(height: 30)
                        .background { if isChosen { Capsule().fill(Color.chosen) } }
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityShowsLargeContentViewer { Text(one.title) }
            }
        }
        .padding(.horizontal, 3)
        .background { Capsule().fill(Color.tone(.soft)).frame(height: 36) }
        .fixedSize()
        .accessibilityElement(children: .contain).accessibilityLabel("语言")
    }
}

/// A heading's numbering and indentation are shared by the directory and the reading position.
private struct ReaderChapter: Identifiable {
    let heading: ReaderPage.Heading
    let depth: Int
    let number: String
    let sourceNumber: String?
    var id: Int { heading.id }
    var progress: String { sourceNumber ?? caption() }

    func caption(english: Bool = false) -> String {
        if depth == 0 { return english ? "Section \(number)" : "第 \(number) 节" }
        return english ? "Subsection \(number)" : "小节 \(number)"
    }

    static func outline(_ headings: [ReaderPage.Heading]) -> [Self] {
        guard let top = headings.map(\.level).min() else { return [] }
        let sourcePrefixes: [Regex<Substring>] = [
            #/^第\s*[0-9０-９零〇一二三四五六七八九十百千两]+\s*[卷篇部章节回段]/#,
            #/^(?i:chapter|section|part|appendix)\s+(?:[0-9]+(?:\.[0-9]+)*|[IVXLCDMivxlcdm]+|[A-Za-z])(?=$|[\s、.．:：)）—–-])/#,
            #/^[（(](?:[0-9０-９]+(?:[.．][0-9０-９]+)*|[IVXLCDM]+|[Ⅰ-Ⅻⅰ-ⅻ]+|[零〇一二三四五六七八九十百千两]+|[A-Za-z])[）)]/#,
            #/^(?:[0-9０-９]+(?:[.．][0-9０-９]+)*|[IVXLCDM]+(?=\s*(?:$|[、:：)）—–.．-]))|[Ⅰ-Ⅻⅰ-ⅻ]+)(?=$|[\s、:：)）—–-]|[.．](?![0-9０-９]))/#,
            #/^(?:[零〇一二三四五六七八九十百千两]+|[A-Za-z])(?=[、.．:：)）])/#,
        ]

        // Before the first main heading, nested headings can have their own sequence.
        var path = [(level: top, ordinal: 0)]
        return headings.map { heading in
            var previous = 0
            while let last = path.last, last.level >= heading.level {
                previous = path.removeLast().ordinal
            }
            path.append((heading.level, previous + 1))
            let number = path.drop(while: { $0.ordinal == 0 }).map { String($0.ordinal) }.joined(separator: ".")
            let title = heading.title.drop(while: \.isWhitespace)
            let sourceNumber = sourcePrefixes.lazy.compactMap { title.prefixMatch(of: $0).map { String($0.output) } }.first
            return Self(heading: heading, depth: path.count - 1, number: number, sourceNumber: sourceNumber)
        }
    }
}

/// Where the person reads, for the button in the middle below. The page itself does not observe it, or every new chapter would stop the text under the finger.
@Observable final class Whereabouts {
    private(set) var words = "目录"
    /// The chapter, by its block.
    private(set) var chapter: Int?
    private(set) var isSummary = false
    @ObservationIgnored var chapters = [ReaderPage.Heading]() {
        didSet { outline = ReaderChapter.outline(chapters) }
    }
    @ObservationIgnored private var outline = [ReaderChapter]()
    /// The end of the text stands in the upper half of the screen, where the last lines may still be the first ones in view.
    @ObservationIgnored var isAtEnd = false { didSet { if isAtEnd != oldValue { move(to: part) } } }
    @ObservationIgnored private var part = Part.head

    enum Part: Equatable { case head, summary, text(Int), end }

    func move(to part: Part) {
        self.part = part
        var found: Int?, words = "目录"
        switch isAtEnd && part != .head ? .end : part {
        case .head: break
        case .summary: words = "摘要"
        case .end: (found, words) = (outline.last?.id, "文末")
        case .text(let block):
            if let current = outline.last(where: { $0.id <= block }) {
                (found, words) = (current.id, current.progress)
            }
        }
        if words != self.words { self.words = words }
        if found != chapter { chapter = found }
        if isSummary != (part == .summary) { isSummary = part == .summary }
    }
}

/// The line above the summary. It has no way to fold one that is short.
struct SummaryBar: View {
    static let height = 48.0
    /// Nil when it cannot be folded.
    let isOpen: Bool?
    let paper: Color
    let turn: () -> Void

    var body: some View {
        if let isOpen {
            Button(action: turn) {
                HStack(spacing: 4) {
                    title
                    Spacer()
                    Text(isOpen ? "收起" : "展开")
                    Image(systemName: "chevron.down").imageScale(.small).rotationEffect(.degrees(isOpen ? 180 : 0)).accessibilityHidden(true)
                }
                .foregroundStyle(Color.tone(.accent)).line(paper)
            }
            .buttonStyle(.plain).accessibilityLabel(isOpen ? "收起摘要" : "展开摘要").accessibilityAddTraits(.isHeader).accessibilityShowsLargeContentViewer { Text(isOpen ? "收起摘要" : "展开摘要") }
        } else { HStack { title; Spacer() }.line(paper).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader) }
    }

    private var title: some View { Text("摘要").font(.footnote.weight(.medium)).foregroundStyle(Color.tone(.muted)) }
}

private extension View {
    /// It lies over the text, which must not shine through, and stays one line however large the letters are.
    func line(_ paper: Color) -> some View {
        font(.subheadline.weight(.semibold)).lineLimit(1).dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .frame(height: SummaryBar.height).background(paper).contentShape(.rect)
    }
}

/// One sentence and four lines of what follows.
struct FoldedSummary: View {
    let summary: ArticleSummary
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 10 + look.lead) {
            if let sentence = summary.sentence { words(sentence, .semibold) }
            if !summary.rest.isEmpty { words(summary.rest, .regular).lineLimit(4) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).onTapGesture(perform: open)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityHint("展开摘要")
    }

    private func words(_ text: String, _ weight: UIFont.Weight) -> some View {
        Text(simplified: text).font(Font(look.words(weight))).lineSpacing(look.lead).foregroundStyle(Color.tone(.ink))
    }
}

extension Look {
    func words(_ weight: UIFont.Weight) -> UIFont { FontShelf.shared.font(style.body, size: size, weight: weight) }
    /// Between two lines of the text.
    var lead: Double { max(0, size * (style.line - 1.28)) }

    /// Whether the whole summary takes no more than six lines, so that folding it would hide next to nothing.
    func isShort(_ summary: ArticleSummary, width: Double) -> Bool {
        // One without words to show folded stands there whole.
        if summary.sentence == nil, summary.rest.isEmpty { return true }
        guard width > 0 else { return false }
        func lines(_ text: String?, _ weight: UIFont.Weight) -> Int {
            guard let text, !text.isEmpty else { return 0 }
            let font = words(weight)
            let height = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil).height
            return Int((height / font.lineHeight).rounded())
        }
        return lines(summary.sentence, .semibold) + lines(summary.rest, .regular) + summary.left <= 6
    }
}

/// The chapters of an article, or what was marked in it.
struct ContentsView: View {
    enum Goal { case summary, text, end, related }

    let page: ReaderPage
    let chapters: [ReaderPage.Heading]
    /// Read in here, so that a new chapter draws the list again and not the page.
    let whereabouts: Whereabouts
    private var here: Int? { whereabouts.isSummary ? nil : whereabouts.chapter ?? chapters.first?.id }
    let hasRelated: Bool
    let go: (Goal) -> Void
    let openNotes: () -> Void
    @ScaledMetric(relativeTo: .body) private var quoteSize: CGFloat = 17
    let follow: () -> Void
    @State private var showsMarks = false
    @ReadingLanguage private var label

    var body: some View {
        let marked = page.marked, outline = ReaderChapter.outline(chapters)
        return ScrollViewReader { reader in
            List {
                Picker("", selection: $showsMarks) {
                    Text(label("章节", "Chapters")).tag(false)
                    Text(label("划线\(marked.count)", "Marks (\(marked.count))")).tag(true)
                }
                .pickerStyle(.segmented).controlSize(.large).labelsHidden().plainRow()
                if showsMarks {
                    if marked.isEmpty { Note(text: "还没有划线。长按正文里的文字，选「划线」或「写批注」。").plainRow() }
                    ForEach(marked) { one in
                        line(one.quote ?? "找不到这处原文", detail: one.note, isQuote: one.quote != nil) {
                            if let block = page.spots[one.id]?.path.first { page.go(to: one.last.section, block: block); follow() } else { openNotes() }
                        }
                    }
                    Button(label("全部笔记", "All notes"), action: openNotes).buttonStyle(RoomyButton()).plainRow()
                } else {
                    if page.summary != nil { line(label("摘要", "Summary"), isHere: whereabouts.isSummary) { go(.summary); follow() } }
                    if chapters.isEmpty { line(label("正文", "Text")) { go(.text); follow() } }
                    ForEach(outline) { one in
                        line(one.heading.title, isHere: one.id == here, indent: min(3, one.depth),
                             caption: one.sourceNumber == nil ? one.caption(english: label.english) : nil) {
                            page.go(to: page.text, block: one.id)
                            follow()
                        }.id(one.id)
                    }
                    line(label("读后感和笔记", "Reflection and notes")) { go(.end); follow() }
                    if hasRelated { line(label("相关推荐", "Related")) { go(.related); follow() } }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
            .onChange(of: showsMarks ? nil : here, initial: true) { if let id = $1 { reader.scrollTo(id, anchor: .center) } }
        }
    }

    private func line(_ title: String, detail: String = "", isHere: Bool = false, indent: Int = 0, isQuote: Bool = false, caption: String? = nil, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(alignment: .leading, spacing: 5) {
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(Color.tone(.muted))
                }
                Text(simplified: title).font(isQuote ? .passage(quoteSize) : .subheadline).fontWeight(isHere ? .semibold : nil)
                    .foregroundStyle(Color.tone(isHere ? .accent : .ink)).lineLimit(isQuote ? 3 : nil)
                if !detail.isEmpty { Text(simplified: detail).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(3) }
            }
            .multilineTextAlignment(.leading).padding(.leading, Double(indent) * 16)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.tone(.accent).opacity(isHere ? 0.10 : 0), in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isHere ? .isSelected : []).plainRow()
    }
}

struct ArticleTitle: View {
    let text: String
    @Environment(\.look) private var look
    @Environment(\.sparkForm) private var form

    var body: some View {
        Text(simplified: text)
            .font(Font(FontShelf.shared.font(look.style.heading, size: look.size * (form == .pad ? 1.8 : 5.0 / 3.0) * look.style.headings.scale, weight: .semibold)))
            .lineSpacing(look.size * 0.28)
            .foregroundStyle(Color.tone(look.style.tinted ? .accent : .ink))
            .accessibilityAddTraits(.isHeader)
            .textSelection(.enabled)
    }
}
