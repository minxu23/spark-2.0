import CoreText
import Foundation
import PDFKit

/// Some PDFs position words without writing spaces. Only insert at measured gaps,
/// before any normalization changes PDFKit's UTF-16 offsets.
enum PDFWordSpacing {
    static func text(on page: PDFPage, cancelled: () -> Bool) throws -> String {
        guard let raw = page.string else { return "" }
        guard (2...32_768).contains(raw.utf16.count), raw.utf16.count == page.numberOfCharacters else { return raw }
        let glyphs = page.pageRef.map { PDFGaps.glyphs(on: $0) } ?? []
        if cancelled() { throw CancellationError() }
        if !glyphs.isEmpty { return try insert(into: raw, on: page, drawn: glyphs, cancelled: cancelled) }
        // Fonts without declared widths: only the boxes of the letters remain.
        // Request font information at most once, and only for plausible joined words.
        lazy var attributed: NSAttributedString? = {
            guard let value = page.attributedString, value.string.utf16.elementsEqual(raw.utf16) else { return nil }
            return value
        }()
        // `characterBounds` does not count the line breaks of `string`.
        let units = Array(raw.utf16)
        var breaks = [Int](repeating: 0, count: units.count)
        for i in units.indices.dropFirst() { breaks[i] = breaks[i - 1] + (units[i - 1] == 10 ? 1 : 0) }
        return try restore(raw, bounds: { page.characterBounds(at: $0 - breaks[$0]) }, fontText: { attributed }, cancelled: cancelled)
    }

    private typealias Letter = (at: Int, box: CGRect, bottom: CGFloat?)

    /// Puts a space where the page leaves room for one. The places of the letters come from
    /// `selection(for:)`, whose positions are those of `string`. Its boxes are as high as their
    /// line, so the baseline is taken from `characterBounds`, which counts in its own way.
    private static func insert(into raw: String, on page: PDFPage, drawn: [PDFGaps.Glyph], cancelled: () -> Bool) throws -> String {
        let units = Array(raw.utf16)
        var lines = [[Letter]](), line = [Letter]()
        // How far `characterBounds` is behind: line breaks and joined letters have no box there.
        var behind = 0
        for (i, unit) in units.enumerated() {
            if i % 256 == 0, cancelled() { throw CancellationError() }
            if unit == 10, !line.isEmpty { lines.append(line); line = [] }
            // The second half of a pair of surrogates belongs to the first.
            guard !isBlank(unit), !(0xDC00...0xDFFF).contains(unit),
                  let selection = page.selection(for: NSRange(location: i, length: (0xD800...0xDBFF).contains(unit) ? min(2, units.count - i) : 1)),
                  selection.string?.utf16.contains(unit) == true else { continue }
            let box = selection.bounds(for: page)
            guard !box.isEmpty else { continue }
            var bottom: CGFloat?
            for step in [0, 1, 2, 3, -1, -2, 4, 5, 6] where behind + step >= 0 && i - behind - step >= 0 {
                let letter = page.characterBounds(at: i - behind - step)
                guard abs(letter.midX - box.midX) < 1, letter.midY > box.minY - 1, letter.midY < box.maxY + 1 else { continue }
                behind += step
                bottom = letter.minY
                break
            }
            // Lines that `string` does not break show as a step back to the left, or up or down.
            if let last = line.last, box.midX < last.box.midX - last.box.height || abs(box.midY - last.box.midY) > max(box.height, last.box.height) {
                lines.append(line)
                line = []
            }
            line.append((i, box, bottom))
        }
        if !line.isEmpty { lines.append(line) }

        // Baselines in half points.
        let baselines = Dictionary(grouping: drawn) { Int(($0.y * 2).rounded()) }
        let heights = baselines.keys.sorted()
        var spaces = Set<Int>()
        for letters in lines {
            if cancelled() { throw CancellationError() }
            // No line of print is longer, and the work below grows with the square of it.
            guard (2...1_000).contains(letters.count) else { continue }
            let frame = letters.dropFirst().reduce(letters[0].box) { $0.union($1.box) }
            // Most letters stand on the baseline, or all reach as far below it.
            let bottoms = letters.compactMap(\.bottom).sorted()
            guard !bottoms.isEmpty else { continue }
            let baseline = bottoms[bottoms.count / 2]
            guard baseline.isFinite, abs(baseline) < 1e6, frame.width.isFinite else { continue }
            var best: (height: Int, share: Double)?
            var low = 0, high = heights.count
            let first = Int((baseline * 2).rounded(.down)) - 8, last = first + 16 + Int(min(frame.height, 100))
            while low < high { let middle = (low + high) / 2; if heights[middle] < first { low = middle + 1 } else { high = middle } }
            func across(_ glyph: PDFGaps.Glyph) -> Bool { (glyph.x0 + glyph.x1) / 2 > frame.minX - 1 && (glyph.x0 + glyph.x1) / 2 < frame.maxX + 1 }
            for height in heights[low...].prefix(while: { $0 <= last }) {
                let glyphs = (baselines[height] ?? []).filter {
                    // The box of an embedded font ends at the ink, of another at the foot of the font.
                    (-0.15 * $0.size...0.35 * $0.size).contains($0.y - baseline) && across($0)
                }
                guard glyphs.count > 1, glyphs.count <= 2 * letters.count else { continue }
                let shown = glyphs.count { glyph in
                    let middle = (glyph.x0 + glyph.x1) / 2
                    return letters.contains { abs($0.box.midX - middle) < 0.2 * glyph.size }
                }
                let share = Double(shown) / Double(max(glyphs.count, letters.count))
                if share > best?.share ?? 0 { best = (height, share) }
            }
            guard let best, best.share >= 0.6, let main = baselines[best.height]?.first(where: across) else { continue }
            // Indices and exponents stand beside the line and fill what would look like room.
            let reach = Int(main.size * 2)
            var near = [PDFGaps.Glyph](), from = 0, to = heights.count
            while from < to { let middle = (from + to) / 2; if heights[middle] < best.height - reach { from = middle + 1 } else { to = middle } }
            for height in heights[from...].prefix(while: { $0 <= best.height + reach }) {
                near += (baselines[height] ?? []).filter { abs($0.y - main.y) < 0.6 * main.size && across($0) }
                guard near.count <= 4 * letters.count else { break }
            }
            let pairs = zip(letters, letters.dropFirst()).filter { a, b in
                b.at - a.at <= 2 && !units[a.at..<b.at].contains(where: isBlank) && b.box.midX > a.box.midX
                    && !isHan(units[a.at]) && !isHan(units[b.at]) && !closing.contains(units[b.at])
                    // A slanted letter of a formula leans away from its bracket.
                    && !(b.at - a.at == 2 && (0xD800...0xDBFF).contains(units[a.at]) && units[b.at] == 0x28)
            }
            for gap in PDFGaps.gaps(in: near) {
                let slack = 0.08 * gap.size, middle = (gap.left + gap.right) / 2
                var found: (next: Int, distance: CGFloat)?
                for (a, b) in pairs {
                    let x = (a.box.maxX + b.box.minX) / 2
                    // The two letters must stand where the two glyphs are drawn. PDFKit does not
                    // always place its boxes there, and a space in a wrong place breaks a word.
                    guard x >= gap.left - slack, x <= gap.right + slack, abs(a.box.midX - gap.before) < 0.25 * gap.size,
                          abs(b.box.midX - gap.after) < 0.25 * gap.size else { continue }
                    let distance = abs(x - middle)
                    if distance < found?.distance ?? .infinity { found = (b.at, distance) }
                }
                if let found { spaces.insert(found.next) }
            }
        }
        return with(spaces: spaces.sorted(), in: units) ?? raw
    }

    /// No space stands before these, also where an italic letter leaves room.
    private static let closing = Set(".,;:!?)]}’”".utf16)
    private static func isBlank(_ unit: UInt16) -> Bool { unit == 32 || unit == 10 || unit == 13 || unit == 9 || unit == 0xA0 || unit == 0x3000 }
    /// Chinese, Japanese and their punctuation are written without spaces, also where the page leaves room.
    private static func isHan(_ unit: UInt16) -> Bool {
        (0x2E80...0x9FFF).contains(unit) || (0xF900...0xFAFF).contains(unit) || (0xFF00...0xFFEF).contains(unit)
            || (0xD840...0xD8BF).contains(unit) || (0xAC00...0xD7AF).contains(unit)
    }

    private static func with(spaces: [Int], in units: [UInt16]) -> String? {
        guard !spaces.isEmpty else { return nil }
        var result = [UInt16](), previous = 0
        for offset in spaces {
            result.append(contentsOf: units[previous..<offset])
            result.append(32)
            previous = offset
        }
        result.append(contentsOf: units[previous...])
        return String(decoding: result, as: UTF16.self)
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
        return with(spaces: spaces, in: Array(raw.utf16)) ?? raw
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
