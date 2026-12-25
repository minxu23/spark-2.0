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

/// Where the person reads, for the button in the middle below. The page itself does not observe it, or every new chapter would stop the text under the finger.
@Observable final class Whereabouts {
    private(set) var words = "目录"
    /// The chapter, by its block.
    private(set) var chapter: Int?
    private(set) var isSummary = false
    @ObservationIgnored var chapters = [ReaderPage.Heading]()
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
        case .end: (found, words) = (chapters.last?.id, "文末")
        case .text(let block):
            if let place = chapters.lastIndex(where: { $0.id <= block }) { (found, words) = (chapters[place].id, "第 \(place + 1) 节") }
        }
        if words != self.words { self.words = words }
        if found != chapter { chapter = found }
        if isSummary != (part == .summary) { isSummary = part == .summary }
    }
}

/// The three things that are needed while reading. Everything else is under 「更多」.
struct ReaderTools: View {
    let page: ReaderPage
    /// Nil where the text has no parts, as in what was said.
    let whereabouts: Whereabouts?
    let style: () -> Void
    let contents: () -> Void

    var body: some View {
        let isStarred = page.state.starred == true
        HStack(spacing: 12) {
            round("阅读与外观", style) { Text(verbatim: "Aa").font(.system(size: 18, weight: .semibold)) }
            Spacer(minLength: 0)
            if let whereabouts {
                Button(action: contents) {
                    Text(whereabouts.words).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                        .foregroundStyle(Color.tone(.ink)).padding(.horizontal, 22).frame(minHeight: 48).floating().contentShape(.capsule)
                }
                .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .accessibilityLabel(whereabouts.words == "目录" ? "目录" : "目录，现在在\(whereabouts.words)").accessibilityShowsLargeContentViewer()
            }
            Spacer(minLength: 0)
            round("星标", { page.set(.starred, !isStarred) }) {
                Image(.star).foregroundStyle(Color.tone(isStarred ? .accent : .ink)).padding(5)
                    .background(Color.tone(.mark).opacity(isStarred ? 1 : 0), in: Circle())
            }
            .accessibilityAddTraits(isStarred ? .isSelected : [])
        }
        .padding(.horizontal, 21).padding(.top, 8).padding(.bottom, 4)
        .frame(maxWidth: 562)
        .frame(maxWidth: .infinity)
    }

    private func round(_ title: String, _ run: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: run) { label().foregroundStyle(Color.tone(.ink)).frame(width: 48, height: 48).floating().contentShape(.circle) }
            .buttonStyle(.plain).accessibilityLabel(title).accessibilityShowsLargeContentViewer { Text(title) }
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

    private var title: some View { Text("摘要").foregroundStyle(Color.tone(.ink)) }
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
    private var here: Int? { whereabouts.chapter }
    let hasRelated: Bool
    let go: (Goal) -> Void
    let openNotes: () -> Void
    @ScaledMetric(relativeTo: .body) private var quoteSize: CGFloat = 17
    /// Beside the text, where it stays.
    var isBeside = false
    @State private var showsMarks = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if isBeside {
            list
        } else {
            NavigationStack {
                list.smallTitle("目录")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    /// Dismissing from beside the text would leave the article.
    private func leave() { if !isBeside { dismiss() } }

    private var list: some View {
        let marked = page.marked, top = chapters.map(\.level).min() ?? 1
        return ScrollViewReader { reader in
                List {
                    Picker("", selection: $showsMarks) {
                        Text("章节").tag(false)
                        Text("划线 \(marked.count)").tag(true)
                    }
                    .pickerStyle(.segmented).controlSize(.large).labelsHidden().plainRow()
                    if showsMarks {
                        if marked.isEmpty { Note(text: "还没有划线。长按正文里的文字，选「划线」或「写批注」。").plainRow() }
                        ForEach(marked) { one in
                            line(one.quote ?? "找不到这处原文", detail: one.note, isQuote: one.quote != nil) {
                                if let spot = page.spots[one.id] { page.go(to: one.last.section, block: spot.path[0]) } else { openNotes() }
                            }
                        }
                        Button("全部笔记") { leave(); openNotes() }.buttonStyle(RoomyButton()).plainRow()
                    } else {
                        if page.summary != nil { line("摘要") { go(.summary) } }
                        if chapters.isEmpty { line("正文") { go(.text) } }
                        ForEach(chapters) { one in
                            line(one.title, isHere: one.id == here, indent: min(3, one.level - top)) { page.go(to: page.text, block: one.id) }
                        }
                        line("读后感和笔记") { go(.end) }
                        if hasRelated { line("相关推荐") { go(.related) } }
                    }
                }
                .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
                .onAppear { if let here { reader.scrollTo(here, anchor: .center) } }
        }
    }

    private func line(_ title: String, detail: String = "", isHere: Bool = false, indent: Int = 0, isQuote: Bool = false, run: @escaping () -> Void) -> some View {
        Button { leave(); run() } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(simplified: title).font(isQuote ? .passage(quoteSize) : .body).fontWeight(isHere ? .semibold : nil).foregroundStyle(Color.tone(isHere ? .accent : .ink)).lineLimit(3)
                if !detail.isEmpty { Text(simplified: detail).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(3) }
            }
            .multilineTextAlignment(.leading).padding(.leading, Double(indent) * 16)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isHere ? .isSelected : []).plainRow()
    }
}

struct ArticleTitle: View {
    let text: String
    @Environment(\.look) private var look

    var body: some View {
        Text(simplified: text)
            .font(Font(FontShelf.shared.font(look.style.heading, size: look.size * 1.42 * look.style.headings.scale, weight: .semibold)))
            .lineSpacing(look.size * 0.28)
            .foregroundStyle(Color.tone(look.style.tinted ? .accent : .ink))
            .accessibilityAddTraits(.isHeader)
            .textSelection(.enabled)
    }
}
