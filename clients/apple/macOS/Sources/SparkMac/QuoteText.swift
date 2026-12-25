import SwiftUI

/// The one layout for quoted highlights and their comments, on every page that lists them.
enum QuoteMarkup {
    struct Block: Equatable {
        enum Kind: Equatable { case paragraph, heading, item(String) }
        let kind: Kind
        let text: String
    }

    /// A quote is a piece of the Markdown file. Its signs are dropped; bold text and lists stay.
    static func blocks(_ source: String) -> [Block] {
        source.split(whereSeparator: \.isNewline).compactMap { raw in
            var line = String(raw)
                .replacingOccurrences(of: #"!\[[^\]\n]*\]\((?:<[^>\n]*>|[^)\n]*)\)|\[\^[^\]\n]+\]|==|<br\s*/?>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^\s*(?:>\s?)+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            var kind = Block.Kind.paragraph
            if let match = line.prefixMatch(of: #/#{1,6}\s+/#) {
                kind = .heading
                line.removeSubrange(match.range)
            } else if let match = line.prefixMatch(of: #/[-*+]\s+/#) {
                kind = .item("•")
                line.removeSubrange(match.range)
            } else if let match = line.prefixMatch(of: #/(\d{1,3}[.)])\s+/#) {
                kind = .item(String(match.1))
                line.removeSubrange(match.range)
            }
            return line.isEmpty ? nil : Block(kind: kind, text: line)
        }
    }

    /// Bold and italic are kept. A link is read as its words.
    static func inline(_ text: String) -> AttributedString {
        var value = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        for run in value.runs where run.link != nil { value[run.range].link = nil }
        return value
    }

    static func plain(_ source: String) -> String {
        blocks(source).map { String(inline($0.text).characters) }.joined(separator: " ")
    }

    /// What a long quote shows while it is folded, and whether anything was left out.
    static func folded(_ blocks: [Block], characters: Int = 240, count: Int = 6) -> (blocks: [Block], cut: Bool) {
        var shown: [Block] = [], room = characters
        for block in blocks {
            guard shown.count < count, room > 0 else { return (shown, true) }
            // A little over the limit is shown whole, so that 「展开」 never reveals only a few words.
            if block.text.count <= room + 60 {
                shown.append(block)
                room -= block.text.count
            } else {
                var end = String(block.text.prefix(room))
                // Half of a pair of stars would be shown as stars.
                if end.components(separatedBy: "**").count % 2 == 0 { end += "**" }
                shown.append(Block(kind: block.kind, text: end + "…"))
                return (shown, true)
            }
        }
        return (shown, false)
    }
}

struct QuoteWords: View {
    let blocks: [QuoteMarkup.Block]
    var size: CGFloat = 15.5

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
        .font(.system(size: size)).lineSpacing(size * 0.4)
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
