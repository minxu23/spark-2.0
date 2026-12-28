import Foundation

/// The HTML inside a feed as the Markdown that the reading page shows. After the converter of Spark 1.0 for the phone.
/// Remote pictures become Markdown image references.
enum FeedText {
    private struct Open {
        enum Kind: Equatable { case text, link(String), quote, code, bold }
        let kind: Kind
        var text = ""
    }

    private static let blocks: Set<String> = ["p", "div", "section", "article", "header", "footer", "figure", "figcaption", "table", "tr", "ul", "ol",
                                              "dl", "dd", "dt", "center", "main", "aside", "h1", "h2", "h3", "h4", "h5", "h6", "hr"]
    private static let skipped: Set<String> = ["script", "style", "noscript", "svg", "iframe", "form", "button", "select", "textarea", "template", "nav"]
    /// At most this much of one text is read.
    private static let limit = 1_000_000
    /// Deeper marks are read as if they were not there. Without a limit a small hostile text grows without end.
    private static let depth = 64, quotes = 8
    /// Each of these passes over a character once, whatever is left open.
    private static let tags = try! NSRegularExpression(pattern: #"<!--(?:[\s\S]*?-->|[\s\S]*+$)|<(/?)([A-Za-z][A-Za-z0-9-]*+)((?:[^>"']|"[^"]*+(?:"|$)|'[^']*+(?:'|$))*+)(?:(>)|$)"#)
    private static let plainTags = try! NSRegularExpression(pattern: #"<(/?)([A-Za-z][A-Za-z0-9-]*+)([^<>]*+)>"#)

    private static func marks(in html: String, _ source: NSString) -> [NSTextCheckingResult] {
        let all = NSRange(location: 0, length: source.length)
        var found = tags.matches(in: html, range: all)
        // A mark or a quotation that never ends would take the rest of the text with it.
        if let last = found.last, last.range(at: 4).location == NSNotFound, last.range(at: 2).location != NSNotFound || !html.hasSuffix("-->"), last.range.upperBound == source.length {
            found.removeLast()
            found += plainTags.matches(in: html, range: NSRange(location: last.range.location, length: source.length - last.range.location))
        }
        return found
    }

    static func markdown(_ html: String, base: URL?) -> String {
        var room = limit
        return markdown(html, base: base, room: &room)
    }

    /// `room` is how much the addresses and the marks of quotes may still add in a whole feed. A short link can become a long one. Where it ends, only the words stay.
    static func markdown(_ html: String, base: URL?, room: inout Int) -> String {
        guard html.utf16.count <= limit else { return "" }
        let base = base.flatMap { $0.absoluteString.utf8.count <= FeedSource.longest ? $0 : nil }
        var left = min(room, limit)
        let whole = left
        defer { room -= whole - left }
        /// Counted where an address is written, because a picture inside a link has it written once more.
        func pays(_ address: String) -> Bool { left -= address.utf8.count; return left > 0 }
        func address(_ name: String, _ attributes: String) -> URL? {
            resolve(attribute(name, attributes))
        }
        func resolve(_ raw: String?) -> URL? {
            guard left > 0, let text = raw, text.utf8.count <= FeedSource.longest,
                  let url = URL(string: text, relativeTo: base)?.absoluteURL else { return nil }
            return url.absoluteString.utf8.count <= FeedSource.longest ? url : nil
        }
        // Show notes are often plain lines.
        guard html.contains(/<[A-Za-z\/!]/) else {
            return tidy(entities(html).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        }
        let source = html as NSString
        var open = [Open(kind: .text)], lists = [String](), hidden: (tag: String, depth: Int)?, code = 0, last = 0

        func add(_ text: String) { open[open.count - 1].text += text }
        /// By its bytes, because a letter may carry marks without end and is then read from its beginning every time.
        func ends(_ mark: String) -> Bool { open[open.count - 1].text.utf8.suffix(mark.utf8.count).elementsEqual(mark.utf8) }
        func endBlock() {
            guard !open[open.count - 1].text.isEmpty, !ends("\n\n") else { return }
            add(ends("\n") ? "\n" : "\n\n")
        }
        func write(_ raw: String) {
            guard hidden == nil, !raw.isEmpty else { return }
            let text = entities(raw)
            guard code == 0 else { return add(text) }
            var words = text.replacing(/\s+/, with: " ")
            if open[open.count - 1].text.isEmpty || ends("\n") || ends(" ") { words = String(words.drop { $0 == " " }) }
            add(words)
        }
        /// Ends the innermost element of this kind and everything that the page left open inside it.
        func close(_ matches: (Open.Kind) -> Bool) {
            guard let start = open.lastIndex(where: { matches($0.kind) }) else { return }
            while open.count > start {
                let ended = open.removeLast(), inner = ended.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let trail = ended.text.utf8.last == 0x20 ? " " : ""
                switch ended.kind {
                case .text: add(ended.text)
                case .link(let address):
                    add(inner.isEmpty || address.isEmpty || inner.contains("\n") || inner.contains("](") || !pays(address) ? ended.text
                        : "[" + inner.replacing("[", with: "（").replacing("]", with: "）") + "](<\(address)>)" + trail)
                case .bold: add(inner.isEmpty || inner.contains("\n") || inner.contains("**") || inner.hasPrefix("![") ? ended.text : "**\(inner)**" + trail)
                case .code: add(inner.isEmpty || inner.contains("`") || inner.contains("\n") ? ended.text : "`\(inner)`" + trail)
                case .quote:
                    endBlock()
                    // Many short lines inside many quotes would become far longer than the text.
                    left -= 2 * (1 + inner.utf8.count { $0 == 0x0A })
                    if !inner.isEmpty { add(left > 0 ? inner.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") : inner) }
                    endBlock()
                }
            }
        }

        func begin(_ kind: Open.Kind) { if open.count < depth { open.append(Open(kind: kind)) } }

        for match in marks(in: html, source) {
            write(source.substring(with: NSRange(location: last, length: match.range.location - last)))
            last = match.range.upperBound
            guard match.range(at: 2).location != NSNotFound else { continue }
            let isEnd = match.range(at: 1).length > 0, name = source.substring(with: match.range(at: 2)).lowercased()
            let more = source.substring(with: match.range(at: 3))
            if let now = hidden {
                if name == now.tag {
                    let depth = now.depth + (isEnd ? -1 : more.hasSuffix("/") ? 0 : 1)
                    hidden = depth == 0 ? nil : (name, depth)
                }
                continue
            }
            if skipped.contains(name) {
                if !isEnd, !more.hasSuffix("/") { hidden = (name, 1) }
                continue
            }
            let lazyPicture = !isEnd && name != "img" && attribute("data-src", more) != nil
                && attribute("class", more)?.contains(/(?i:image|img|picture|photo)/) == true
                && attribute("class", more)?.contains(/(?i:avatar|byline|author-info|author-card|news__source)/) != true
            switch lazyPicture ? "img" : name {
            case "br": add("\n")
            case "h1", "h2", "h3", "h4", "h5", "h6":
                endBlock()
                if !isEnd { add(name <= "h2" ? "## " : "### ") }
            case "hr": endBlock(); add("---"); endBlock()
            case "img":
                let alt = (attribute("alt", more) ?? "").split { "[]".contains($0) || $0.isWhitespace }.joined(separator: " ")
                // Faces stand in the text. What is as small as a point only counts readers.
                if attribute("class", more)?.contains(/emoji|smiley/) == true { write(alt); continue }
                guard !isEnd, code == 0, !["width", "height"].contains(where: { attribute($0, more).flatMap { Int($0) }.map { $0 < 40 } == true }),
                      let address = resolve(pictureSource(more)), address.scheme?.lowercased() == "https",
                      !address.absoluteString.contains(where: { "<>".contains($0) || $0.isWhitespace }), pays(address.absoluteString) else { continue }
                let picture = "![\(alt)](<\(address.absoluteString)>)"
                guard lists.isEmpty else { add(picture); continue }
                // It stands alone, so the link or the bold words around it end before it and go on after it.
                var around = [Open.Kind]()
                while let kind = open.last?.kind, kind != .text, kind != .quote { around.append(kind); close { $0 == kind } }
                let mark = ["### ", "## "].first(where: ends) ?? ""
                open[open.count - 1].text.removeLast(mark.count)
                endBlock(); add(picture); endBlock(); add(mark)
                for kind in around.reversed() { begin(kind) }
            case "pre":
                if isEnd, code > 0 { code -= 1; add("\n```"); endBlock() } else if !isEnd { endBlock(); code += 1; add("```\n") }
            case "strong", "b":
                if isEnd { close { $0 == .bold } } else if code == 0 { begin(.bold) }
            case "code":
                if isEnd { close { $0 == .code } } else if code == 0 { begin(.code) }
            case "a":
                if isEnd { close { if case .link = $0 { true } else { false } } } else if code == 0 {
                    let address = address("href", more)
                    let isWeb = ["http", "https"].contains(address?.scheme?.lowercased() ?? "")
                    begin(.link(isWeb ? address!.absoluteString : ""))
                }
            case "blockquote":
                if isEnd { close { $0 == .quote } } else { endBlock(); if open.count(where: { $0.kind == .quote }) < quotes { begin(.quote) } }
            case "ul", "ol":
                if isEnd { _ = lists.popLast() } else { lists.append(name) }
                if lists.isEmpty || !isEnd && lists.count == 1 { endBlock() }
            case "li":
                guard !isEnd else { continue }
                if !open[open.count - 1].text.isEmpty, !ends("\n") { add("\n") }
                let inset = left > 0 ? min(8, max(0, lists.count - 1)) : 0
                left -= 2 * inset
                add(String(repeating: "  ", count: inset) + (lists.last == "ol" ? "1. " : "- "))
            case "td", "th": if !isEnd, !ends("\n") { add("　") }
            // A paragraph inside a list item would tear it from its mark.
            default: if blocks.contains(name), lists.isEmpty || !["p", "div"].contains(name) { endBlock() }
            }
        }
        write(source.substring(from: last))
        while open.count > 1 { let kind = open[open.count - 1].kind; close { $0 == kind } }
        if code > 0 { add("\n```") }
        return PagePictures.apart(tidy(open[0].text))
    }

    private static func pictureSource(_ attributes: String) -> String? {
        let sources = [attribute("data-src", attributes), attribute("src", attributes)].compactMap { $0 }.filter { !$0.isEmpty }
        if let source = sources.first(where: { !$0.lowercased().hasPrefix("data:") }) { return source }
        return [attribute("srcset", attributes), attribute("data-srcset", attributes)].compactMap { $0 }.lazy.compactMap(bestSrcset).first
    }

    /// CDN transform paths may contain commas. Only comma followed by whitespace separates candidates.
    private static func bestSrcset(_ text: String) -> String? {
        var best: String?
        var score = 0.0
        for candidate in text.replacing(/,\s+/, with: "\u{1}").split(separator: "\u{1}") {
            let fields = candidate.split(whereSeparator: \.isWhitespace)
            guard let url = fields.first, !url.lowercased().hasPrefix("data:") else { continue }
            let descriptor = fields.dropFirst().first
            let size = descriptor.flatMap { field -> Double? in
                guard let unit = field.last, unit == "w" || unit == "x" else { return nil }
                return Double(field.dropLast())
            } ?? 1
            if size.isFinite, size > score { best = String(url); score = size }
        }
        return best
    }

    /// Made once, because a page has many thousands of marks.
    private static let attributes = Dictionary(uniqueKeysWithValues: ["href", "src", "data-src", "srcset", "data-srcset", "alt", "class", "width", "height", "rel", "type", "title", "name", "content", "property"].map { ($0, pattern($0)) })
    private static func pattern(_ name: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "(?:^|\\s)" + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#, options: .caseInsensitive)
    }

    static func attribute(_ name: String, _ attributes: String) -> String? {
        guard attributes.utf8.contains(0x3D) else { return nil }
        let pattern = Self.attributes[name] ?? Self.pattern(name)
        let text = attributes as NSString
        guard let match = pattern.firstMatch(in: attributes, range: NSRange(location: 0, length: text.length)) else { return nil }
        for group in 1...3 where match.range(at: group).location != NSNotFound {
            return entities(text.substring(with: match.range(at: group))).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func tidy(_ text: String) -> String {
        var isCode = false
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if line.hasPrefix("```") { isCode.toggle(); return String(line) }
            guard !isCode else { return String(line) }
            var line = String(line)
            while line.last?.isWhitespace == true { line.removeLast() }
            return line.wholeMatch(of: /#{1,6}|\s*(?:-|1\.)/) != nil ? "" : line
        }
        return lines.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let names = ["nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "ldquo": "“", "rdquo": "”", "lsquo": "‘",
                                "rsquo": "’", "mdash": "—", "ndash": "–", "hellip": "…", "middot": "·", "bull": "•", "copy": "©"]

    static func entities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        // In one pass, so that an escaped mark is not read a second time.
        return text.replacing(/&(?:#[xX]([0-9a-fA-F]{1,6})|#([0-9]{1,7})|([A-Za-z]{2,8}));/) { match -> String in
            if let name = match.3 { return names[String(name)] ?? String(match.0) }
            let number = match.1.flatMap { UInt32($0, radix: 16) } ?? match.2.flatMap { UInt32($0) }
            return number.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.0)
        }
    }
}

extension StringProtocol {
    /// The beginning for a title or a line. One letter can carry a million marks.
    func short(_ count: Int) -> String {
        let begin = prefix(count)
        return begin.unicodeScalars.count <= 4 * count ? String(begin) : String(String.UnicodeScalarView(begin.unicodeScalars.prefix(4 * count)))
    }
}
