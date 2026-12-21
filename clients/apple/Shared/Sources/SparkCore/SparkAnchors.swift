import Foundation

public enum SparkText {
    /// Matches `_EDGE` in `packages/foundation/reading.py` (ECMAScript trim including BOM).
    private static func isEdgeWhitespace(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if (0x2000...0x200A).contains(v) { return true }
        switch v {
        case 0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020,
             0x00A0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    public static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    public static func trimECMAScriptWhitespace(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var start = 0
        var end = scalars.count
        while start < end && isEdgeWhitespace(scalars[start]) { start += 1 }
        while end > start && isEdgeWhitespace(scalars[end - 1]) { end -= 1 }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[start..<end])
        return String(view)
    }

    public static func hasVisibleText(_ text: String) -> Bool {
        !trimECMAScriptWhitespace(text).isEmpty
    }

    /// Normalizes line endings and splits on blank lines (`\n[ \t]*\n+`), discarding empty blocks.
    public static func paragraphs(_ text: String) -> [String] {
        let normalized = normalizeLineEndings(text)
        guard !normalized.isEmpty else { return [] }
        let pattern = try! NSRegularExpression(pattern: "\\n[ \\t]*\\n+")
        let fullRange = NSRange(normalized.startIndex..., in: normalized)
        var result: [String] = []
        var cursor = normalized.startIndex
        for match in pattern.matches(in: normalized, range: fullRange) {
            if let range = Range(match.range, in: normalized) {
                let chunk = String(normalized[cursor..<range.lowerBound])
                if hasVisibleText(chunk) {
                    result.append(chunk)
                }
                cursor = range.upperBound
            }
        }
        let tail = String(normalized[cursor...])
        if hasVisibleText(tail) {
            result.append(tail)
        }
        return result
    }

    public static func nfc(_ text: String) -> String {
        normalizeLineEndings(text).precomposedStringWithCanonicalMapping
    }
}

/// Half-open `[start, end)` range measured in Unicode scalar values over NFC-normalized text.
public struct UnicodeScalarRange: Hashable, Codable, Sendable {
    public let start: Int
    public let end: Int

    public init?(start: Int, end: Int) {
        guard start >= 0, end >= start else { return nil }
        self.start = start
        self.end = end
    }

    public func slice(in text: String) -> String? {
        let scalars = Array(SparkText.nfc(text).unicodeScalars)
        guard end <= scalars.count else { return nil }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[start..<end])
        return String(view)
    }

    public static func allOccurrences(of needle: String, in haystack: String) -> [UnicodeScalarRange] {
        let hay = Array(SparkText.nfc(haystack).unicodeScalars)
        let sub = Array(SparkText.nfc(needle).unicodeScalars)
        guard !sub.isEmpty, sub.count <= hay.count else { return [] }
        var matches: [UnicodeScalarRange] = []
        var index = 0
        while index <= hay.count - sub.count {
            var matched = true
            for offset in 0..<sub.count {
                if hay[index + offset] != sub[offset] {
                    matched = false
                    break
                }
            }
            if matched, let range = UnicodeScalarRange(start: index, end: index + sub.count) {
                matches.append(range)
                index += 1
            } else {
                index += 1
            }
        }
        return matches
    }
}

public struct TextAnchor: Hashable, Codable, Sendable {
    public let quote: String
    public let prefix: String
    public let suffix: String
    public let scalarRange: UnicodeScalarRange

    public init(quote: String, prefix: String = "", suffix: String = "", scalarRange: UnicodeScalarRange) {
        self.quote = SparkText.nfc(quote)
        self.prefix = SparkText.nfc(prefix)
        self.suffix = SparkText.nfc(suffix)
        self.scalarRange = scalarRange
    }

    public func resolve(in text: String) -> AnchorMatch {
        let normalized = SparkText.nfc(text)
        if scalarRange.slice(in: normalized) == quote {
            return .exact(scalarRange)
        }
        let candidates = UnicodeScalarRange.allOccurrences(of: quote, in: normalized)
        guard !candidates.isEmpty else { return .missing }
        if candidates.count == 1 {
            return .relocated(candidates[0])
        }
        // Disambiguate using surrounding prefix/suffix context when multiple occurrences exist.
        let scalars = Array(normalized.unicodeScalars)
        let prefixScalars = Array(prefix.unicodeScalars)
        let suffixScalars = Array(suffix.unicodeScalars)
        let narrowed = candidates.filter { range in
            let prefixOK: Bool
            if prefixScalars.isEmpty {
                prefixOK = true
            } else if range.start >= prefixScalars.count {
                prefixOK = Array(scalars[(range.start - prefixScalars.count)..<range.start]) == prefixScalars
            } else {
                prefixOK = false
            }
            let suffixOK: Bool
            if suffixScalars.isEmpty {
                suffixOK = true
            } else if range.end + suffixScalars.count <= scalars.count {
                suffixOK = Array(scalars[range.end..<(range.end + suffixScalars.count)]) == suffixScalars
            } else {
                suffixOK = false
            }
            return prefixOK && suffixOK
        }
        if narrowed.count == 1 {
            return .relocated(narrowed[0])
        }
        return .ambiguous(narrowed.isEmpty ? candidates : narrowed)
    }
}

public enum AnchorMatch: Equatable, Sendable {
    case exact(UnicodeScalarRange)
    case relocated(UnicodeScalarRange)
    case ambiguous([UnicodeScalarRange])
    case missing
}
