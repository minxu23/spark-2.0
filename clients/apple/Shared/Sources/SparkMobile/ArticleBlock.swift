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
        /// TeX without its delimiters.
        case formula(String)
        /// What a mark such as `[^1]` in the text refers to.
        case footnote(label: String, String)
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
        private var note: (label: String, text: String)?
        private var indents = [Int]()
        private var start = 0

        /// A picture with a link around it or in the middle of a line is drawn below its words. They stay as they are,
        /// because marks count paragraphs and their letters. Words that are nothing but pictures give way to them.
        private mutating func add(_ kind: Kind, at paragraph: Int) {
            // Some editors keep an empty line with a mark that nobody sees. It still counts as a paragraph, but it takes no room.
            if case .paragraph(let text) = kind, Self.isUnseen(text) { return }
            let texts: [String] = switch kind {
            case .paragraph(let text), .item(let text, _, _), .heading(_, let text), .footnote(_, let text): [text]
            case .table(let header, let rows): header + rows.flatMap { $0 }
            default: []
            }
            var pictures = [(alt: String, source: String)](), isOnlyPictures = !texts.isEmpty
            for text in texts {
                let (found, rest) = Self.pictures(in: text)
                pictures += found
                if !rest.allSatisfy(\.isWhitespace) { isOnlyPictures = false }
            }
            let isReplaced = isOnlyPictures && !pictures.isEmpty && { if case .paragraph = kind { true } else { false } }()
            if !isReplaced { blocks.append(.init(id: blocks.count, paragraph: paragraph, kind: kind)) }
            for picture in pictures { blocks.append(.init(id: blocks.count, paragraph: paragraph, kind: .image(alt: picture.alt, source: picture.source))) }
        }

        /// The pictures that a line names, and what is left without them. Code only speaks of them.
        private static func pictures(in text: String) -> (found: [(alt: String, source: String)], rest: String) {
            guard text.contains("![") else { return ([], text) }
            let shown = text.replacing(/`[^`\n]*`/, with: "code")
            var found = [(alt: String, source: String)]()
            let rest = shown.replacing(/\[?(?:!\[\[[^\[\]\n]{1,400}\]\]|!\[[^\[\]\n]{0,2000}\]\((?:<[^<>\n]{1,4000}>|[^)\s]{1,4000})(?:\s{1,8}"[^"\n]{0,1000}")?\))(?:\]\((?:<[^<>\n]{0,8000}>|[^)\s]{0,8000})\))?/) { match in
                var picture = match.output[...]
                if picture.first == "[" { picture = picture.dropFirst() }
                if let end = picture.range(of: "](", options: .backwards), picture[..<end.lowerBound].contains(")") { picture = picture[..<end.lowerBound] }
                guard let one = image(String(picture)) else { return String(match.output) }
                found.append(one)
                return ""
            }
            return (found, String(rest))
        }

        /// Nothing but spaces and marks without a shape, such as the word joiner.
        private static func isUnseen(_ text: String) -> Bool {
            text.unicodeScalars.allSatisfy { $0.properties.isWhitespace || [0xAD, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF].contains($0.value) }
        }

        private mutating func flush() {
            if let item {
                add(.item(item.text, marker: item.marker, depth: item.depth), at: start)
                self.item = nil
            }
            if let note {
                add(.footnote(label: note.label, note.text), at: start)
                self.note = nil
            }
            if !paragraph.isEmpty {
                add(.paragraph(paragraph.joined(separator: "\n")), at: start)
                paragraph = []
            }
            if !quote.isEmpty {
                // Each level calls this parser again, so a line made only of ">" must not decide how deep that goes.
                let text = quote.joined(separator: "\n")
                var inner = Parser(depth: depth + 1)
                let blocks = depth < 6 ? inner.parse(text) : []
                // A quote with nothing to show in it takes no room either.
                if depth >= 6 { add(.paragraph(text), at: start) } else if !blocks.isEmpty { add(.quote(blocks), at: start) }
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
            var formula: (end: String, lines: [String], at: Int)?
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
                    if raw.contains(open.end) {
                        let text = open.lines.joined(separator: "\n")
                        add(ArticleText.wholeFormula(text).map(Kind.formula) ?? .code(text), at: open.at)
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
                if line.hasPrefix("$$") && !line.dropFirst(2).contains("$$") || line == "\\[" {
                    flush()
                    formula = (line == "\\[" ? "\\]" : "$$", [line], number)
                    continue
                }
                if let tex = ArticleText.wholeFormula(line) {
                    flush()
                    add(.formula(tex), at: number)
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
            if let mark = line.wholeMatch(of: /\[\^([^\]\s]+)\]:\s*(.*)/) {
                flush()
                start = number
                note = (String(mark.1), String(mark.2))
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
            if let open = note {
                note = (open.label, open.text.isEmpty ? line : open.text + "\n" + line)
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

/// TeX inside a sentence. The characters of the run are the TeX itself, so a screen that cannot draw it still shows it.
/// The value says whether it was written as a formula of its own.
public enum FormulaAttribute: AttributedStringKey {
    public typealias Value = Bool
    public static let name = "spark.formula"
}

/// The label of the footnote that a run of text refers to.
public enum FootnoteAttribute: AttributedStringKey {
    public typealias Value = String
    public static let name = "spark.footnote"
}

public enum ArticleText {
    /// The styles inside one block. Only web addresses stay links.
    public static func inline(_ source: String) -> AttributedString {
        // Composed, because the ranges of highlights count these characters.
        let clean = SparkText.nfc(String(String.UnicodeScalarView(source.unicodeScalars.filter { !(0xE000...0xE007).contains($0.value) })))
        // No writer makes such a paragraph, and looking for styles in it could take minutes.
        guard clean.utf16.count <= 20_000 else { return AttributedString(clean) }
        var formulas = [(tex: String, display: Bool)]()
        let prepared = outsideCode(clean) { text in
            AddressSigns.hidden(takeFormulas(text, &formulas)).replacing(/!\[\[([^\[\]|\n]{1,400})(?:\|[^\[\]\n]{0,400})?\]\]/) { "［图片：\($0.1)］" }
                .replacing(/\[\[([^\[\]|\n]{1,400})\|([^\[\]\n]{1,400})\]\]/) { String($0.2) }
                .replacing(/\[\[([^\[\]\n]{1,400})\]\]/) { String($0.1) }
                .replacing(/<br\s*\/?>/) { _ in "\n" }
                // CommonMark refuses emphasis next to Chinese quotation marks, so bold is applied here.
                .replacing(/\*\*(\S|\S.{0,1500}?\S)\*\*/) { "\u{E000}\($0.1)\u{E001}" }
                .replacing(/==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?!=)/) { "\u{E002}\($0.1)\u{E003}" }
                .replacing(/\[\^([^\]\s]{1,100})\]/) { "\u{E006}\($0.1)\u{E007}" }
                // The addresses are whole again, for the links.
                .replacing("\u{E010}", with: "=")
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        var text = (try? AttributedString(markdown: prepared, options: options)) ?? AttributedString(prepared)
        apply("\u{E000}", "\u{E001}", to: &text) {
            for run in $0.runs { $0[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(.stronglyEmphasized) }
        }
        apply("\u{E002}", "\u{E003}", to: &text) { $0[HighlightAttribute.self] = true }
        apply("\u{E006}", "\u{E007}", to: &text) { $0[FootnoteAttribute.self] = String($0.characters) }
        apply("\u{E004}", "\u{E005}", to: &text) {
            guard let index = Int(String($0.characters)), formulas.indices.contains(index) else { return }
            $0 = AttributedString(formulas[index].tex)
            $0[FormulaAttribute.self] = formulas[index].display
        }
        for (link, range) in text.runs[\.link] where link != nil && ArticleBlock.webAddress(link!.absoluteString) == nil {
            text[range].link = nil
        }
        return text
    }

    /// The words of a block as the screen shows them, without their styles.
    public static func plain(_ source: String) -> String { String(inline(source).characters) }

    /// The same rules as on the Web. A dollar sign before a number that ends a pair is money.
    private static let formula = try! NSRegularExpression(pattern:
        #"\$\$([\s\S]{1,4000}?)\$\$|\\\[([\s\S]{1,4000}?)\\\]|\\\(([^\n]{1,2000}?)\\\)|(?<![\\$\d])\$(?!\s|\$)([^$\n]+?)(?<!\s)\$(?![\d$])"#)

    /// Clipped pages write an ordinary bracket as `\[`, so what stands between two of them must look like TeX.
    private static func looksLikeTeX(_ text: String) -> Bool { text.contains { "\\^_={}".contains($0) } }

    private static func takeFormulas(_ text: String, _ found: inout [(tex: String, display: Bool)]) -> String {
        guard text.contains("$") || text.contains("\\") else { return text }
        var result = "", cursor = text.startIndex
        for match in formula.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let group = (1...4).first(where: { match.range(at: $0).location != NSNotFound }),
                  let inner = Range(match.range(at: group), in: text) else { continue }
            let tex = text[inner].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tex.isEmpty, group == 1 || group == 4 || looksLikeTeX(tex) else { continue }
            result += text[cursor..<whole.lowerBound] + "\u{E004}\(found.count)\u{E005}"
            found.append((tex, group < 3))
            cursor = whole.upperBound
        }
        return result + text[cursor...]
    }

    /// The TeX of a block that is one formula and nothing else.
    static func wholeFormula(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let dollars = text.hasPrefix("$$") && text.hasSuffix("$$"), brackets = text.hasPrefix("\\[") && text.hasSuffix("\\]")
        guard text.count > 4, dollars || brackets else { return nil }
        let tex = text.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tex.isEmpty, !tex.contains(dollars ? "$$" : "\\]"), dollars || looksLikeTeX(tex) else { return nil }
        return tex
    }

    private static func outsideCode(_ text: String, _ change: (String) -> String) -> String {
        var result = "", cursor = text.startIndex
        // As `(`+)[^`]+?\1` finds them, but in one pass.
        var open: (count: Int, end: String.Index)?, place = text.startIndex
        while let start = text[place...].firstIndex(of: "`") {
            let end = text[start...].firstIndex { $0 != "`" } ?? text.endIndex
            var count = text.distance(from: start, to: end)
            if let before = open {
                let shared = min(before.count, count), begin = text.index(before.end, offsetBy: -shared), stop = text.index(start, offsetBy: shared)
                result += change(String(text[cursor..<begin])) + text[begin..<stop]
                cursor = stop
                count -= shared
            }
            open = count > 0 ? (count, end) : nil
            place = end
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
