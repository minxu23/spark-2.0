import Foundation
import SparkCore

/// One piece of an article, with the number of the paragraph it came from.
/// The numbers are those of `SparkText.paragraphs`, which the service and every other client use for places and notes.
public struct ArticleBlock: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case heading(level: Int, String)
        case paragraph(String)
        case item(String, marker: String, depth: Int)
        case quote([ArticleBlock])
        case code(String)
        case table(header: [String], rows: [[String]])
        case image(alt: String, source: String)
        case rule
    }

    public let id: Int
    public let paragraph: Int
    public let kind: Kind

    public static func parse(_ text: String) -> [ArticleBlock] {
        var parser = Parser()
        return parser.parse(SparkText.normalizeLineEndings(text))
    }

    /// Leaves out a first heading that only repeats the title above the article.
    public static func parse(_ text: String, title: String) -> [ArticleBlock] {
        let blocks = parse(text)
        guard case .heading(1, let first) = blocks.first?.kind,
              first.trimmingCharacters(in: .whitespaces) == title.trimmingCharacters(in: .whitespaces) else { return blocks }
        return Array(blocks.dropFirst())
    }

    /// The attachment a picture names, or nil when it lies on the web or outside the document.
    public static func attachment(_ source: String) -> String? {
        guard source.range(of: #"^([A-Za-z][A-Za-z0-9+.-]*:|//|/)"#, options: .regularExpression) == nil else { return nil }
        let name = source.hasPrefix("attachments/") ? String(source.dropFirst("attachments/".count)) : source
        return name.removingPercentEncoding ?? name
    }

    /// The address when it is one the person may open. Nothing else in an article becomes a link.
    public static func webAddress(_ text: String) -> URL? {
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
        return url
    }

    private struct Parser {
        /// How many quotes surround this text.
        var depth = 0
        private var blocks = [ArticleBlock]()
        private var number = 0
        private var paragraph = [String](), quote = [String](), table = [String]()
        private var item: (text: String, marker: String, depth: Int)?
        private var indents = [Int]()
        private var start = 0

        private mutating func add(_ kind: Kind, at paragraph: Int) {
            blocks.append(.init(id: blocks.count, paragraph: paragraph, kind: kind))
        }

        private mutating func flush() {
            if let item {
                add(.item(item.text, marker: item.marker, depth: item.depth), at: start)
                self.item = nil
            }
            if !paragraph.isEmpty {
                add(.paragraph(paragraph.joined(separator: "\n")), at: start)
                paragraph = []
            }
            if !quote.isEmpty {
                // Each level calls this parser again, so a line made only of ">" must not decide how deep that goes.
                let text = quote.joined(separator: "\n")
                var inner = Parser(depth: depth + 1)
                add(depth < 6 ? .quote(inner.parse(text)) : .paragraph(text), at: start)
                quote = []
            }
            if !table.isEmpty {
                let line = #"^\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?$"#
                if table.count >= 2, table[1].range(of: line, options: .regularExpression) != nil {
                    add(.table(header: Self.cells(table[0]), rows: table.dropFirst(2).map(Self.cells)), at: start)
                } else {
                    add(.paragraph(table.joined(separator: "\n")), at: start)
                }
                table = []
            }
        }

        mutating func parse(_ text: String) -> [ArticleBlock] {
            let lines = text.components(separatedBy: "\n")
            var skip = 0
            if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { skip = end + 1 }
            var fence: (mark: String, lines: [String], at: Int)?
            var formula: (lines: [String], at: Int)?
            var comment = false
            var visible = false

            for (index, raw) in lines.enumerated() {
                // Paragraphs are counted on the text as it is stored, whatever is left out below.
                let blank = raw.allSatisfy { $0 == " " || $0 == "\t" }
                if blank {
                    if visible { number += 1 }
                    visible = false
                } else if SparkText.hasVisibleText(raw) {
                    visible = true
                }
                if index < skip { continue }
                if var open = fence {
                    if raw.trimmingCharacters(in: .whitespaces).hasPrefix(open.mark) {
                        add(.code(open.lines.joined(separator: "\n")), at: open.at)
                        fence = nil
                    } else {
                        open.lines.append(raw)
                        fence = open
                    }
                    continue
                }
                if var open = formula {
                    open.lines.append(raw)
                    if raw.contains("$$") {
                        add(.code(open.lines.joined(separator: "\n")), at: open.at)
                        formula = nil
                    } else {
                        formula = open
                    }
                    continue
                }
                let shown = Self.uncommented(raw, &comment)
                let line = shown.trimmingCharacters(in: .whitespaces)
                if !SparkText.hasVisibleText(line) {
                    flush()
                    continue
                }
                if line.hasPrefix("```") || line.hasPrefix("~~~") {
                    flush()
                    fence = (String(line.prefix(3)), [], number)
                    continue
                }
                if line.hasPrefix("$$"), !line.dropFirst(2).contains("$$") {
                    flush()
                    formula = ([line], number)
                    continue
                }
                read(line, indent: shown.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) })
            }
            // An unclosed block still shows its text.
            if let fence { add(.code(fence.lines.joined(separator: "\n")), at: fence.at) }
            if let formula { add(.code(formula.lines.joined(separator: "\n")), at: formula.at) }
            flush()
            return blocks
        }

        private mutating func read(_ line: String, indent: Int) {
            if line.hasPrefix("|") {
                if table.isEmpty { flush(); start = number }
                table.append(line)
                return
            }
            if !table.isEmpty { flush() }
            if line.hasPrefix(">") {
                if quote.isEmpty { flush(); start = number }
                var text = line.dropFirst()
                if text.first == " " { text = text.dropFirst() }
                // An Obsidian callout keeps its title and loses the type.
                if quote.isEmpty, let mark = text.range(of: #"^\[![A-Za-z-]+\][+-]?\s*"#, options: .regularExpression) {
                    let title = text[mark.upperBound...]
                    if !title.isEmpty { quote = ["**\(title)**", ""] }
                    return
                }
                quote.append(String(text))
                return
            }
            if !quote.isEmpty { flush() }
            if line.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil {
                flush()
                add(.rule, at: number)
                return
            }
            if let mark = line.range(of: #"^#{1,6} +"#, options: .regularExpression) {
                flush()
                let level = line.prefix { $0 == "#" }.count
                add(.heading(level: level, String(line[mark.upperBound...])), at: number)
                return
            }
            if let found = Self.image(line) {
                flush()
                add(.image(alt: found.alt, source: found.source), at: number)
                return
            }
            let bullet = line.range(of: #"^[-*+] +"#, options: .regularExpression)
            let ordered = line.range(of: #"^\d{1,4}[.)] +"#, options: .regularExpression)
            if let mark = bullet ?? ordered {
                flush()
                while let last = indents.last, last > indent { indents.removeLast() }
                if indents.last != indent { indents.append(indent) }
                var text = String(line[mark.upperBound...])
                var sign = bullet == nil ? line[mark].trimmingCharacters(in: .whitespaces) : "•"
                if bullet != nil, let box = text.range(of: #"^\[[ xX]\] +"#, options: .regularExpression) {
                    sign = text[box].hasPrefix("[ ]") ? "☐" : "☑"
                    text = String(text[box.upperBound...])
                }
                start = number
                item = (text, sign, min(indents.count - 1, 3))
                return
            }
            if let open = item, indent >= 2 {
                item = (open.text + "\n" + line, open.marker, open.depth)
                return
            }
            if item != nil { flush() }
            indents = []
            if paragraph.isEmpty { start = number }
            paragraph.append(line)
        }

        private static func uncommented(_ raw: String, _ open: inout Bool) -> String {
            guard open || raw.contains("<!--") else { return raw }
            var rest = raw[...], kept = ""
            while !rest.isEmpty {
                if open {
                    guard let end = rest.range(of: "-->") else { return kept }
                    rest = rest[end.upperBound...]
                    open = false
                } else if let begin = rest.range(of: "<!--") {
                    kept += rest[..<begin.lowerBound]
                    rest = rest[begin.upperBound...]
                    open = true
                } else {
                    kept += rest
                    break
                }
            }
            return kept
        }

        private static func image(_ line: String) -> (alt: String, source: String)? {
            if let match = line.wholeMatch(of: /!\[\[([^\]|]+)(?:\|([^\]]*))?\]\]/) {
                // The part after the bar is a width in Obsidian unless it is a word.
                let name = match.1.trimmingCharacters(in: .whitespaces)
                let alt = match.2.map(String.init) ?? ""
                return (alt.allSatisfy { $0.isNumber || $0 == "x" } ? "" : alt, name)
            }
            if let match = line.wholeMatch(of: /!\[([^\]]*)\]\((?:<([^>]+)>|([^)\s]+))(?:\s+"[^"]*")?\)/) {
                return (String(match.1), String(match.2 ?? match.3 ?? ""))
            }
            return nil
        }

        static func cells(_ line: String) -> [String] {
            var cells = [String](), cell = "", links = 0
            var signs = Array(line)
            if signs.first == "|" { signs.removeFirst() }
            if signs.last == "|", signs.dropLast().last != "\\" { signs.removeLast() }
            var index = 0
            while index < signs.count {
                let sign = signs[index]
                let following = index + 1 < signs.count ? signs[index + 1] : " "
                if sign == "\\", following == "|" {
                    cell.append("|")
                    index += 2
                    continue
                }
                if sign == "[", following == "[" { links += 1 }
                if sign == "]", following == "]", links > 0 { links -= 1 }
                if sign == "|", links == 0 {
                    cells.append(cell.trimmingCharacters(in: .whitespaces))
                    cell = ""
                } else {
                    cell.append(sign)
                }
                index += 1
            }
            return cells + [cell.trimmingCharacters(in: .whitespaces)]
        }
    }
}

/// Text the reader marked with `==`. The screen chooses the colour.
public enum HighlightAttribute: AttributedStringKey {
    public typealias Value = Bool
    public static let name = "spark.highlight"
}

public enum ArticleText {
    /// The styles inside one block. Only web addresses stay links.
    public static func inline(_ source: String) -> AttributedString {
        let clean = String(source.unicodeScalars.filter { !(0xE000...0xE003).contains($0.value) }.map(Character.init))
        let prepared = outsideCode(clean) { text in
            text.replacing(/!\[\[([^\]|]+)(?:\|[^\]]*)?\]\]/) { "［图片：\($0.1)］" }
                .replacing(/\[\[([^\]|]+)\|([^\]]+)\]\]/) { String($0.2) }
                .replacing(/\[\[([^\]]+)\]\]/) { String($0.1) }
                .replacing(/<br\s*\/?>/) { _ in "\n" }
                // CommonMark refuses emphasis next to Chinese quotation marks, so bold is applied here.
                .replacing(/\*\*(\S|\S.*?\S)\*\*/) { "\u{E000}\($0.1)\u{E001}" }
                .replacing(/==(\S|\S.*?\S)==/) { "\u{E002}\($0.1)\u{E003}" }
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        var text = (try? AttributedString(markdown: prepared, options: options)) ?? AttributedString(prepared)
        apply("\u{E000}", "\u{E001}", to: &text) {
            for run in $0.runs { $0[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(.stronglyEmphasized) }
        }
        apply("\u{E002}", "\u{E003}", to: &text) { $0[HighlightAttribute.self] = true }
        for (link, range) in text.runs[\.link] where link != nil && ArticleBlock.webAddress(link!.absoluteString) == nil {
            text[range].link = nil
        }
        return text
    }

    private static func outsideCode(_ text: String, _ change: (String) -> String) -> String {
        var result = "", cursor = text.startIndex
        for match in text.matches(of: /(`+)[^`]+?\1/) {
            result += change(String(text[cursor..<match.range.lowerBound])) + text[match.range]
            cursor = match.range.upperBound
        }
        return result + change(String(text[cursor...]))
    }

    private static func apply(_ open: String, _ close: String, to text: inout AttributedString,
                              _ style: (inout AttributedString) -> Void) {
        while let begin = text.range(of: open) {
            guard let end = text[begin.upperBound...].range(of: close) else {
                text.removeSubrange(begin)
                continue
            }
            var part = AttributedString(text[begin.upperBound..<end.lowerBound])
            style(&part)
            text.replaceSubrange(begin.lowerBound..<end.upperBound, with: part)
        }
        while let end = text.range(of: close) { text.removeSubrange(end) }
    }
}
