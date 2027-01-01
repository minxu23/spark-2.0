import CoreText
import Foundation
import PDFKit

/// Some PDFs position words without writing spaces. Only insert at measured gaps,
/// before any normalization changes PDFKit's UTF-16 offsets.
enum PDFWordSpacing {
    static func text(on page: PDFPage, cancelled: () -> Bool) throws -> String {
        guard let raw = page.string else { return "" }
        guard (4...32_768).contains(raw.utf16.count), raw.utf16.count == page.numberOfCharacters else { return raw }
        // Request font information at most once, and only for plausible joined words.
        lazy var attributed: NSAttributedString? = {
            guard let value = page.attributedString, value.string.utf16.elementsEqual(raw.utf16) else { return nil }
            return value
        }()
        return try restore(raw, bounds: { page.characterBounds(at: $0) }, fontText: { attributed }, cancelled: cancelled)
    }

    static func restore(_ raw: String, bounds: (Int) -> CGRect, fontText: () -> NSAttributedString?,
                        cancelled: () -> Bool) throws -> String {
        var spaces = [Int]()
        for match in raw.matches(of: /[A-Za-z]{4,}/) {
            if cancelled() { throw CancellationError() }
            let start = match.range.lowerBound, end = match.range.upperBound
            // Skip identifiers, formulas, addresses and the components of hyphenated words.
            if start != raw.startIndex {
                let before = raw[raw.index(before: start)]
                guard before.isWhitespace || "“‘\"".contains(before) else { continue }
            }
            if end != raw.endIndex {
                let after = raw[end]
                guard after.isWhitespace || ".,!?:;”’\"".contains(after) else { continue }
                let next = raw.index(after: end)
                if ".,:".contains(after), next < raw.endIndex, raw[next].isLetter || raw[next].isNumber { continue }
            }
            let range = NSRange(match.range, in: raw)
            guard range.length <= 512, match.output.contains(where: \.isLowercase) else { continue }
            let boxes = (range.location..<NSMaxRange(range)).map(bounds)
            guard let gaps = lineGaps(boxes) else { continue }
            let offsets: [Int]
            if gaps.allSatisfy({ abs($0) < 0.01 }) {
                guard let attributed = fontText() else { continue }
                offsets = sharedGaps(boxes, in: attributed, range: range)
            } else {
                // A clear gap between two tightly set pairs, never a whole line of tracked letters.
                offsets = (2..<(boxes.count - 1)).filter { i in
                    (0.24...0.85).contains(gaps[i - 1]) && abs(gaps[i - 2]) < 0.08 && abs(gaps[i]) < 0.08
                }
            }
            spaces.append(contentsOf: offsets.map { range.location + $0 })
        }
        guard !spaces.isEmpty else { return raw }
        let units = Array(raw.utf16)
        var result = [UInt16](), previous = 0
        for offset in spaces {
            result.append(contentsOf: units[previous..<offset])
            result.append(32)
            previous = offset
        }
        result.append(contentsOf: units[previous...])
        return String(decoding: result, as: UTF16.self)
    }

    /// Fractions of the taller glyph. Reject line, column, direction and script changes.
    private static func lineGaps(_ boxes: [CGRect]) -> [CGFloat]? {
        var gaps = [CGFloat]()
        for (a, b) in zip(boxes, boxes.dropFirst()) {
            let height = max(a.height, b.height)
            let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
            let gap = (b.minX - a.maxX) / height
            guard !a.isEmpty, !b.isEmpty, height.isFinite, b.midX > a.midX,
                  overlap >= 0.5 * height, (-0.25...0.85).contains(gap) else { return nil }
            gaps.append(gap)
        }
        return gaps
    }

    /// PDFKit often places the boundary halfway between the ink of adjacent glyphs,
    /// sharing an omitted space equally between their boxes. Compare interior boxes
    /// with that same midpoint model for unspaced text in the actual font.
    private static func sharedGaps(_ boxes: [CGRect], in text: NSAttributedString, range: NSRange) -> [Int] {
        var effective = NSRange()
        let key = NSAttributedString.Key(kCTFontAttributeName as String)
        guard let value = text.attribute(key, at: range.location, longestEffectiveRange: &effective, in: range),
              effective == range, CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID() else { return [] }
        let font = value as! CTFont
        let em = CTFontGetSize(font)
        guard em > 0, em.isFinite else { return [] }
        let letters = Array((text.string as NSString).substring(with: range).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: letters.count)
        guard CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count) else { return [] }
        var ink = [CGRect](repeating: .zero, count: letters.count)
        var advances = [CGSize](repeating: .zero, count: letters.count)
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, &ink, letters.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, letters.count)

        var excess = [CGFloat](repeating: 0, count: boxes.count)
        for i in 1..<(boxes.count - 1) {
            let left = (ink[i - 1].maxX - advances[i - 1].width + ink[i].minX) / 2
            let right = (ink[i].maxX + advances[i].width + ink[i + 1].minX) / 2
            excess[i] = (boxes[i].width - (right - left)) / em
        }
        // Require ordinary spacing elsewhere in the run. An incompatible substitute font,
        // uniform letter spacing or an unmatched expansion is not a word boundary.
        guard excess.dropFirst().dropLast().count(where: { abs($0) < 0.015 }) >= max(2, boxes.count / 5) else { return [] }
        var offsets = [Int]()
        var i = 1
        clusters: while i < boxes.count - 1 {
            guard excess[i] >= 0.045 else { i += 1; continue }
            let start = i
            while i < boxes.count - 1, excess[i] >= 0.045 { i += 1 }
            guard abs(excess[start - 1]) < 0.02, abs(excess[i]) < 0.02 else { continue }
            // A single-letter word receives half a gap on each side. Subtract the
            // preceding half and accept the group only when the last half balances.
            var preceding: CGFloat = 0
            var proposed = [Int]()
            for j in start..<i {
                let next = excess[j] - preceding
                if abs(next) <= 0.01 { preceding = 0; continue }
                guard (0.045...0.18).contains(next) else { continue clusters }
                proposed.append(j + 1)
                preceding = next
            }
            if preceding == 0 { offsets.append(contentsOf: proposed) }
        }
        return offsets
    }
}
