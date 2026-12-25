import SparkMobile
import SwiftUI

struct QuoteWords: View {
    @Environment(ReaderPreferences.self) private var prefs: ReaderPreferences?
    let blocks: [QuoteMarkup.Block]
    var size: CGFloat = 15.5

    /// A quote is set in the face of the article it comes from.
    private var face: String { prefs?.layout.body ?? ReaderPreferences.Layout().body }

    private var noBold: Bool { ReaderPreferences.hasNoBold(face, imported: prefs?.trialFonts[face] != nil) }

    private func words(_ block: QuoteMarkup.Block) -> AttributedString {
        var value = QuoteMarkup.inline(block.text)
        guard noBold else { return value }
        if block.kind == .heading { value.font = .custom(ReaderPreferences.boldStandIn, fixedSize: size) }
        for run in value.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            value[run.range].inlinePresentationIntent = nil
            value[run.range].font = .custom(ReaderPreferences.boldStandIn, fixedSize: size)
        }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.4) {
            ForEach(blocks.indices, id: \.self) { index in
                let block = blocks[index]
                if case .item(let marker) = block.kind {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).frame(minWidth: 12, alignment: .trailing)
                        Text(words(block))
                    }
                } else {
                    Text(words(block)).fontWeight(block.kind == .heading ? .semibold : nil)
                }
            }
        }
        .font(face == "system" ? .system(size: size) : .custom(face, fixedSize: size))
        .evenLines(noBold ? NSFont(name: face, size: size) : nil)
        .chineseSigns(face).lineSpacing(size * 0.4)
    }
}

private extension View {
    /// 苹方 is taller than the face around it, and a line with bold words would stand further from the next.
    @ViewBuilder func evenLines(_ font: NSFont?) -> some View {
        if #available(macOS 26, *), let font {
            lineHeight(.exact(points: NSLayoutManager().defaultLineHeight(for: font)))
        } else {
            self
        }
    }
}

/// A comment, in a grey box under its quote.
struct CommentBox: View {
    let text: String
    var size: CGFloat = 14

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("批注").font(.system(size: size - 1.5)).foregroundStyle(Theme.muted)
            Text(verbatim: text).font(.system(size: size)).lineSpacing(5).foregroundStyle(Theme.ink)
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Theme.comment, in: RoundedRectangle(cornerRadius: 8))
    }
}
