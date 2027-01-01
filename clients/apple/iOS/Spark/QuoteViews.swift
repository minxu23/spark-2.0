import SparkMobile
import SwiftUI

/// The one layout for a quoted highlight and its comment, on every page that lists them: a yellow dot, the words
/// without the signs of Markdown, and the comment in a grey box below. A long one is folded.
struct QuoteRecord: View {
    let words: String?
    var note = ""
    /// Opens the passage. The control that unfolds a long one stays outside of it.
    var open: (() -> Void)?
    @State private var expanded = false
    @State private var hovered = false
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 16

    var body: some View {
        let marked = QuoteMarkup.isMarked(words ?? "")
        let all = marked ? QuoteMarkup.blocks(words ?? "") : QuoteMarkup.literal(words ?? "")
        let folded = QuoteMarkup.folded(all)
        VStack(alignment: .leading, spacing: 0) {
            if let open {
                Button(action: open) { text(expanded ? all : folded.blocks, marked) }.buttonStyle(.plain)
            } else {
                text(expanded ? all : folded.blocks, marked)
            }
            if folded.cut {
                Button(expanded ? "收起" : "展开") { expanded.toggle() }
                    .buttonStyle(.plain).font(.system(size: size - 3, weight: .semibold)).foregroundStyle(Color.tone(.accent))
                    .frame(minHeight: 44).contentShape(.rect).padding(.leading, 19)
            }
        }
        .background(hovered ? Color.tone(.ink).opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovered = $0 }
    }

    private func text(_ blocks: [QuoteMarkup.Block], _ marked: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(Color.quoteDot).frame(width: 7, height: 7).padding(.top, size * 0.45).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: size * 0.4) {
                    ForEach(blocks.indices, id: \.self) { line(blocks[$0], marked) }
                }
                .font(.passage(size)).lineSpacing(size * 0.35).foregroundStyle(Color.tone(.ink)).quotedLettering()
                if !note.isEmpty { CommentBox(text: note, size: size - 1.5) }
            }
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
    }

    /// The same for bold words of a quote as in the article: a face without a bold of its own hands them to the system's.
    private func strong(_ words: AttributedString, all: Bool) -> AttributedString {
        guard !FontShelf.shared.hasBold(appearance.style.body) else { return words }
        var words = words
        for run in words.runs where all || run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            words[run.range].font = .system(size: size, weight: .semibold)
        }
        return words
    }

    @ViewBuilder private func line(_ block: QuoteMarkup.Block, _ marked: Bool) -> some View {
        // No language mark: with it, these faces leave a wide gap after ， and 。, unlike in the article.
        let words = Text(strong(marked ? QuoteMarkup.inline(block.text) : AttributedString(block.text), all: block.kind == .heading))
        if case .item(let marker) = block.kind {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).frame(minWidth: 12, alignment: .trailing)
                words
            }
        } else {
            words.fontWeight(block.kind == .heading ? .semibold : .regular)
        }
    }
}

/// A comment, in a grey box under its quote.
struct CommentBox: View {
    let text: String
    var size: CGFloat = 14.5

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("批注").font(.system(size: size - 1.5)).foregroundStyle(Color.tone(.muted))
            Text(simplified: text).font(.system(size: size)).lineSpacing(5).foregroundStyle(Color.tone(.ink))
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.tone(.ink).opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

extension View {
    /// For words quoted from an article in its face. The window marks its texts as Chinese, and `Text` then leaves a
    /// wide gap after ， and 。 in these faces, which the article itself does not. The system's face keeps the mark,
    /// so that it draws the Chinese forms.
    func quotedLettering() -> some View {
        typesettingLanguage(appearance.style.body == ReadingStyle.systemFont ? .explicit(.init(languageCode: .chinese, script: .hanSimplified)) : .automatic)
    }
}

extension Font {
    /// The face of the article's text, for words quoted from it. `size` is already scaled with the text size of the system.
    static func passage(_ size: CGFloat) -> Font { Font(FontShelf.shared.font(appearance.style.body, size: size, weight: .regular)) }
}

private extension Color {
    static let quoteDot = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.78, green: 0.62, blue: 0.27, alpha: 1) : UIColor(red: 0.89, green: 0.72, blue: 0.31, alpha: 1) })
}
