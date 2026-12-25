import Foundation

/// The one layout for quoted highlights and their comments, on every page that lists them.
public enum QuoteMarkup {
    public struct Block: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case paragraph, heading, item(String) }
        public let kind: Kind
        public let text: String
    }

    /// A quote is a piece of the Markdown file. Its signs are dropped; bold text and lists stay.
    public static func blocks(_ source: String) -> [Block] {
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
    public static func inline(_ text: String) -> AttributedString {
        var value = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        for run in value.runs where run.link != nil { value[run.range].link = nil }
        return value
    }

    /// What was marked on a phone is the words as they were shown, and a star or a sign in them is one of theirs.
    /// Only a quote that shows signs a reader would not see on the screen is read as Markdown.
    public static func isMarked(_ source: String) -> Bool {
        source.contains(/\*\*\S|\]\(https?:|\[\^[^\]\s]+\]|(?:^|\n)\s*(?:#{2,6}|>|[-*+])[ \t]/)
    }

    /// The lines as they are.
    public static func literal(_ source: String) -> [Block] {
        source.split(whereSeparator: \.isNewline).compactMap { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : Block(kind: .paragraph, text: text)
        }
    }

    public static func plain(_ source: String) -> String {
        blocks(source).map { String(inline($0.text).characters) }.joined(separator: " ")
    }

    /// What a long quote shows while it is folded, and whether anything was left out.
    public static func folded(_ blocks: [Block], characters: Int = 240, count: Int = 6) -> (blocks: [Block], cut: Bool) {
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
