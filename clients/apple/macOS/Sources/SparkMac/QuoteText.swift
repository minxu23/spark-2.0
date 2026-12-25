import SparkMobile
import SwiftUI

struct QuoteWords: View {
    @Environment(ReaderPreferences.self) private var prefs: ReaderPreferences?
    let blocks: [QuoteMarkup.Block]
    var size: CGFloat = 15.5

    /// A quote is set in the face of the article it comes from.
    private var face: String { prefs?.layout.body ?? ReaderPreferences.Layout().body }

    private func words(_ text: String) -> AttributedString {
        var value = QuoteMarkup.inline(text)
        guard ReaderPreferences.hasNoBold(face, imported: prefs?.trialFonts[face] != nil) else { return value }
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
                        Text(words(block.text))
                    }
                } else {
                    Text(words(block.text)).fontWeight(block.kind == .heading ? .semibold : .regular)
                }
            }
        }
        .font(face == "system" ? .system(size: size) : .custom(face, fixedSize: size))
        .chineseSigns(face).lineSpacing(size * 0.4)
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
