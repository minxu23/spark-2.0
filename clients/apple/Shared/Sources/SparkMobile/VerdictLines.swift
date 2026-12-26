import CoreText
import Foundation

/// The lines of a judgement set large, as they are to be drawn. They are broken here and not by the label, so that the size
/// can follow the number of lines, and the last line is never left with a letter or two.
public enum VerdictLines {
    /// The lines of `text` in this font and width.
    public static func broken(_ text: String, font: CTFont, width: CGFloat) -> [String] {
        let words = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                                  NSAttributedString.Key(kCTLanguageAttributeName as String): "zh-Hans"])
        let setter = CTTypesetterCreateWithAttributedString(words), all = text as NSString
        var lines: [String] = [], start = 0
        while start < all.length, width > 0 {
            let count = max(1, CTTypesetterSuggestLineBreak(setter, start, Double(width)))
            let line = all.substring(with: NSRange(location: start, length: min(count, all.length - start))).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { lines.append(line) }
            start += count
        }
        return lines
    }

    /// As many lines as `broken` gives, the last with three letters or more: the lines before it give some up where it has less.
    public static func balanced(_ text: String, font: CTFont, width: CGFloat) -> [String] {
        let lines = broken(text, font: font, width: width)
        guard lines.count > 1, letters(lines.last) < 3 else { return lines }
        var narrower = width - 2
        while narrower > width / 2 {
            let again = broken(text, font: font, width: narrower)
            if again.count != lines.count { break }
            if letters(again.last) >= 3 { return again }
            narrower -= 2
        }
        return lines
    }

    /// No more than `most` lines. The last then holds all that is left, for the label to cut with an ellipsis.
    public static func cut(_ lines: [String], to most: Int) -> [String] {
        guard lines.count > most else { return lines }
        return lines.prefix(most - 1) + [lines.dropFirst(most - 1).joined()]
    }

    /// Punctuation does not count: 「期。」 is one word left alone.
    private static func letters(_ line: String?) -> Int { line?.filter { $0.isLetter || $0.isNumber }.count ?? 0 }
}
