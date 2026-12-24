import Foundation
import SparkCore

/// Finds the place of words on the screen in the Markdown of their paragraph, and the other way round.
///
/// The parser does not remember where a character came from, and many rules change the text on its way to the screen.
/// So this asks the parser itself: it puts a character that no text contains at one place of the source and looks where
/// it comes out. A place where that changes anything else, such as inside `**` or an address, does not count.
final class SourceMap {
    /// A text of the paragraph and a character in it.
    private struct Place: Comparable {
        let leaf, offset: Int
        static func < (one: Place, other: Place) -> Bool { (one.leaf, one.offset) < (other.leaf, other.offset) }
    }

    private static let probe: UnicodeScalar = "\u{E00F}"
    /// Enough for a long paragraph full of addresses. One that needs more stays unmapped instead of holding the phone.
    private static let limit = 4000

    private let scalars: [UnicodeScalar]
    private let texts: [String]
    /// Texts at the start that the article leaves out, because they repeat its title.
    private let skipped: Int
    private var known = [Int: [UnicodeScalar]]()
    private var asked = [Int: Place?]()
    /// Places inside addresses. Nothing there reaches the screen, and asking about every letter of them takes most of the time.
    private lazy var silent: IndexSet = {
        let shown = texts.indices.map { Self.string(words($0)) }
        var result = IndexSet(), index = 0
        while index + 1 < scalars.count {
            guard scalars[index] == "]", scalars[index + 1] == "(" else { index += 1; continue }
            let start = index + 2
            guard let end = scalars[start...].firstIndex(where: { "()<> \t\n".unicodeScalars.contains($0) }), scalars[end] == ")", end - start >= 8 else { index = start; continue }
            // One that stands in the text itself, such as inside code, is no address.
            let address = Self.string(scalars[start..<end])
            if !shown.contains(where: { $0.contains(address) }) { result.insert(integersIn: start + 1..<end) }
            index = end
        }
        return result
    }()

    /// Nil when the paragraph reads differently by itself, such as inside a block of code.
    init?(paragraph: String, texts expected: [String]) {
        let paragraph = SparkText.nfc(paragraph), found = Self.texts(paragraph), expected = expected.map(SparkText.nfc)
        guard !expected.isEmpty, found.count >= expected.count, !paragraph.unicodeScalars.contains(Self.probe),
              Array(found.suffix(expected.count)) == expected else { return nil }
        (scalars, texts, skipped) = (Array(paragraph.unicodeScalars), found, found.count - expected.count)
    }

    private static func texts(_ paragraph: String) -> [String] {
        Passage.all(in: ArticleBlock.parse(paragraph)).map { SparkText.nfc($0.source) }
    }

    private static func string(_ scalars: some Sequence<UnicodeScalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private func words(_ leaf: Int) -> [UnicodeScalar] {
        if let words = known[leaf] { return words }
        let words = Array(ArticleText.plain(texts[leaf]).unicodeScalars)
        known[leaf] = words
        return words
    }

    /// What stands on the screen right after this place of the source.
    private func place(_ position: Int) -> Place? {
        if let known = asked[position] { return known }
        guard !silent.contains(position), asked.count < Self.limit else { return nil }
        let place = ask(position)
        asked[position] = .some(place)
        return place
    }

    private func ask(_ position: Int) -> Place? {
        let found = Self.texts(Self.string(scalars[..<position] + [Self.probe] + scalars[position...]))
        guard found.count == texts.count, let leaf = found.firstIndex(where: { $0.unicodeScalars.contains(Self.probe) }), leaf >= skipped,
              found.indices.allSatisfy({ $0 == leaf || found[$0] == texts[$0] }) else { return nil }
        var words = Array(ArticleText.plain(found[leaf]).unicodeScalars)
        guard let offset = words.firstIndex(of: Self.probe) else { return nil }
        words.remove(at: offset)
        return words == self.words(leaf) ? Place(leaf: leaf, offset: offset) : nil
    }

    /// The first place of the source that counts and fits. They come in the order of the screen.
    private func first(_ fits: (Place) -> Bool) -> Int? {
        var low = 0, high = scalars.count + 1, best: Int?
        while low < high {
            let middle = (low + high) / 2
            var next = middle
            while next < high, place(next) == nil { next += 1 }
            if next == high {
                high = middle
            } else if fits(place(next)!) {
                (best, high) = (next, middle)
            } else {
                low = next + 1
            }
        }
        return best
    }

    private func last(before end: Int) -> Int? {
        var next = min(end, scalars.count + 1) - 1
        while next >= 0, place(next) == nil { next -= 1 }
        return next >= 0 ? next : nil
    }

    /// Where words of one text stand in the Markdown.
    func source(leaf: Int, _ range: Range<Int>) -> (range: Range<Int>, quote: String)? {
        let leaf = leaf + skipped
        guard texts.indices.contains(leaf), !range.isEmpty, range.lowerBound >= 0, range.upperBound <= words(leaf).count else { return nil }
        let start = Place(leaf: leaf, offset: range.lowerBound), end = Place(leaf: leaf, offset: range.upperBound)
        let wanted = Array(words(leaf)[range])
        func result(_ range: Range<Int>) -> (Range<Int>, String)? { quote(range).map { (range, $0) } }
        // Most words have no marks inside.
        var tries = 0
        if scalars.count >= wanted.count {
            for at in 0...(scalars.count - wanted.count) where scalars[at] == wanted[0] && scalars[at..<(at + wanted.count)].elementsEqual(wanted) {
                if place(at) == start, place(at + wanted.count) == end { return result(at..<(at + wanted.count)) }
                tries += 1
                if tries == 30 { break }
            }
        }
        guard let outerStart = first({ $0 >= start }), place(outerStart) == start,
              let innerStart = last(before: first { $0 > start } ?? scalars.count + 1), place(innerStart) == start,
              let innerEnd = first({ $0 >= end }), place(innerEnd) == end,
              let outerEnd = last(before: first { $0 > end } ?? scalars.count + 1), place(outerEnd) == end, innerStart < innerEnd else { return nil }
        // Prefer a quote that reads the same by itself, so that no half of a `**` is left over.
        let text = Self.string(wanted)
        for (from, to) in [(innerStart, innerEnd), (innerStart, outerEnd), (outerStart, innerEnd), (outerStart, outerEnd)]
        where ArticleText.plain(Self.string(scalars[from..<to])) == text {
            return result(from..<to)
        }
        return result(innerStart..<innerEnd)
    }

    func quote(_ range: Range<Int>) -> String? {
        guard range.lowerBound >= 0, range.upperBound <= scalars.count, range.count <= 5000 else { return nil }
        let quote = Self.string(scalars[range])
        return SparkText.hasVisibleText(quote) ? quote : nil
    }

    /// Which words of which texts the screen shows for a part of the Markdown.
    func shown(_ range: Range<Int>) -> [(leaf: Int, range: Range<Int>)] {
        guard range.lowerBound >= 0, range.upperBound <= scalars.count else { return [] }
        guard let from = (range.lowerBound..<range.upperBound).first(where: { place($0) != nil }),
              let to = last(before: range.upperBound + 1), from < to, let start = place(from), let end = place(to) else { return [] }
        return (start.leaf...max(start.leaf, end.leaf)).compactMap { leaf in
            let low = leaf == start.leaf ? start.offset : 0, high = leaf == end.leaf ? end.offset : words(leaf).count
            return low < high ? (leaf - skipped, low..<high) : nil
        }
    }
}
