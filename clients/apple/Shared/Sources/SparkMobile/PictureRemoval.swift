import Foundation

/// Takes a picture out of the Markdown of an article, such as an advertisement that was collected with it.
/// Only the picture goes: the words, marks, notes and footnotes around it stay as they are.
public enum PictureRemoval {
    public struct Reference {
        /// With the link around it.
        public let range: Range<String.Index>
        /// What stands in the text as the picture's place.
        public let target: String
        public let line: Int
    }

    private static let alt = #"(?:[^\[\]\n]|\[[^\[\]\n]*\])*"#
    private static let destination = #"(?:<([^<>\n]*)>|((?:[^()\n]|\([^()\n]*\))+?))(?:[ \t]+"[^"\n]*")?"#
    private static let picture = "!\\[" + alt + "\\]\\(" + destination + "\\)"
    private static let patterns: [NSRegularExpression] = [
        // A picture that is a link goes with its link.
        "\\[" + picture + "\\]\\((?:<[^<>\\n]*>|(?:[^()\\n]|\\([^()\\n]*\\))*)\\)",
        picture,
        #"!\[\[([^\[\]|\n]+)(?:\|[^\[\]\n]*)?\]\]"#,
        #"<img\b[^>\n]*?\bsrc[ \t]*=[ \t]*["']([^"'\n]+)["'][^>\n]*>"#,
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    /// The pictures of the text in their order. Code only speaks of them.
    public static func references(in text: String) -> [Reference] {
        var found = [Reference](), fence: Substring?
        for (number, line) in lines(of: text).enumerated() {
            let start = line.drop { $0 == " " || $0 == "\t" || $0 == ">" }
            if let open = fence {
                if start.hasPrefix(open) { fence = nil }
                continue
            }
            let marker = start.prefix { $0 == start.first }
            if marker.count >= 3, marker.first == "`" || marker.first == "~" { fence = marker; continue }
            guard line.contains("![") || line.range(of: "<img", options: .caseInsensitive) != nil else { continue }
            let string = String(line), whole = NSRange(string.startIndex..., in: string)
            var here = [(range: Range<String.Index>, target: String)]()
            for pattern in patterns {
                for match in pattern.matches(in: string, range: whole) {
                    guard let range = Range(match.range, in: string), !here.contains(where: { $0.range.overlaps(range) }),
                          string[..<range.lowerBound].filter({ $0 == "`" }).count.isMultiple(of: 2),
                          let target = (1..<match.numberOfRanges).lazy.compactMap({ Range(match.range(at: $0), in: string) }).first else { continue }
                    here.append((range, String(string[target])))
                }
            }
            for one in here.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                let low = string.utf8.distance(from: string.startIndex, to: one.range.lowerBound)
                let length = string.utf8.distance(from: one.range.lowerBound, to: one.range.upperBound)
                let from = text.utf8.index(line.startIndex, offsetBy: low), to = text.utf8.index(from, offsetBy: length)
                found.append(.init(range: from..<to, target: one.target, line: number))
            }
        }
        return found
    }

    /// As Unicode counts them: to Swift a line end of Windows is one character, which `split` would not see.
    private static func lines(of text: String) -> [Substring] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { Substring($0) }
    }

    /// A page escapes what the text may write plainly.
    public static func plain(_ target: String) -> String {
        let text = target.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "&amp;", with: "&")
        return text.removingPercentEncoding ?? text
    }

    /// The text without every picture of this place. Nil when none stands there.
    public static func removing(_ target: String, from text: String) -> String? {
        let wanted = plain(target)
        let places = references(in: text).enumerated().filter { plain($0.element.target) == wanted }.map(\.offset)
        return places.isEmpty ? nil : removing(at: Set(places), from: text)
    }

    /// The text without the pictures of these numbers, counted as `references` does.
    public static func removing(at places: Set<Int>, from text: String) -> String {
        let all = references(in: text)
        let originals = Self.lines(of: text)
        var lines = originals.map(String.init)
        var byLine = [Int: [Reference]]()
        for (number, reference) in all.enumerated() where places.contains(number) { byLine[reference.line, default: []].append(reference) }
        func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
        // From the end, so that the numbers of the lines above stay good.
        for number in byLine.keys.sorted(by: >) {
            let line = originals[number]
            var rest = "", cursor = line.startIndex
            for reference in byLine[number] ?? [] {
                rest += line[cursor..<reference.range.lowerBound]
                cursor = reference.range.upperBound
            }
            rest += line[cursor...]
            // Nothing stays but the signs of a quote or of a list.
            guard rest.wholeMatch(of: /[ \t\r>]*(?:(?:[-*+]|\d{1,3}[.)])[ \t\r]*)?/) != nil else { lines[number] = rest; continue }
            lines.remove(at: number)
            // The picture was a paragraph of its own: one blank line is enough between the others.
            if number < lines.count, isBlank(lines[number]), number == 0 || isBlank(lines[number - 1]) { lines.remove(at: number) }
            else if number == lines.count, number > 0, isBlank(lines[number - 1]) { lines[number - 1] = lines[number - 1].hasSuffix("\r") ? "\r" : "" }
        }
        return lines.joined(separator: "\n")
    }
}
