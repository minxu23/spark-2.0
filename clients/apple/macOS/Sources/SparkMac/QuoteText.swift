import SparkMobile
import SwiftUI

struct QuoteWords: View {
    @Environment(ReaderPreferences.self) private var prefs: ReaderPreferences?
    let blocks: [QuoteMarkup.Block]
    var size: CGFloat = 15.5

    /// A quote is set in the face of the article it comes from.
    private var face: Font {
        let name = prefs?.layout.body ?? ReaderPreferences.Layout().body
        return name == "system" ? .system(size: size) : .custom(name, fixedSize: size)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.4) {
            ForEach(blocks.indices, id: \.self) { index in
                let block = blocks[index]
                if case .item(let marker) = block.kind {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).frame(minWidth: 12, alignment: .trailing)
                        Text(QuoteMarkup.inline(block.text))
                    }
                } else {
                    Text(QuoteMarkup.inline(block.text)).fontWeight(block.kind == .heading ? .semibold : .regular)
                }
            }
        }
        .font(face).lineSpacing(size * 0.4)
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
