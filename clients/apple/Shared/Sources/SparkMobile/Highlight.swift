import CryptoKit
import Foundation
import SparkCore

/// Recognizes a passage without keeping its words, so nothing of another person's text has to stay on this phone.
public struct PassageSeal: Codable, Sendable, Equatable {
    public let length: Int
    /// One byte of a quick sum that can move along a text. The digest decides. The whole sum would spell out
    /// a short passage: that of one character is the character.
    let hint: UInt8
    let digest: String

    private static let factor: UInt64 = 1_099_511_628_211

    init(_ scalars: some Collection<UnicodeScalar>) {
        length = scalars.count
        hint = Self.hint(scalars.reduce(0) { $0 &* Self.factor &+ UInt64($1.value) })
        digest = Self.digest(scalars)
    }

    init(_ text: String) { self.init(Array(SparkText.nfc(text).unicodeScalars)) }

    private static func hint(_ sum: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: (sum &* 0x9E37_79B9_7F4A_7C15) >> 56) }

    private static func digest(_ scalars: some Collection<UnicodeScalar>) -> String {
        var text = String.UnicodeScalarView()
        text.append(contentsOf: scalars)
        return SparkTransport.fingerprint(Data(String(text).utf8))
    }

    func matches(_ scalars: ArraySlice<UnicodeScalar>) -> Bool { scalars.count == length && Self.digest(scalars) == digest }

    /// Every place in the text where the passage starts.
    func places(in scalars: [UnicodeScalar]) -> [Int] {
        guard length > 0, scalars.count >= length else { return [] }
        var top: UInt64 = 1
        for _ in 1..<length { top = top &* Self.factor }
        var running = scalars[..<length].reduce(UInt64(0)) { $0 &* Self.factor &+ UInt64($1.value) }
        var found = [Int]()
        for start in 0...(scalars.count - length) {
            if start > 0 {
                running = (running &- UInt64(scalars[start - 1].value) &* top) &* Self.factor &+ UInt64(scalars[start + length - 1].value)
            }
            if Self.hint(running) == hint, matches(scalars[start..<(start + length)]) { found.append(start) }
        }
        return found
    }
}

/// Words the reader marked, with a note when there is one.
public struct Highlight: Codable, Sendable, Equatable, Identifiable {
    /// As many characters as the service takes for one note, which counts Unicode scalars.
    public static let noteLimit = 2000

    /// What stays of a new note where the old one stood. Only what was put in is cut, never what was there,
    /// also when that is too long already, because it came together from two devices. The same on Android.
    public static func fitting(_ new: String, after old: String, limit: Int = noteLimit) -> String {
        if new.utf8.count <= limit { return new }
        let after = Array(new.unicodeScalars), before = Array(old.unicodeScalars), most = max(limit, before.count)
        if after.count <= most { return new }
        let start = zip(before, after).prefix { $0 == $1 }.count
        let end = zip(before.dropFirst(start).reversed(), after.reversed()).prefix { $0 == $1 }.count
        var fit = String.UnicodeScalarView()
        fit.append(contentsOf: after[..<(most - end)])
        fit.append(contentsOf: after[(after.count - end)...])
        return String(fit)
    }

    public let id: UUID
    public let section: ReadingSection
    public let paragraph: Int
    /// Which text of that paragraph, because a list is one paragraph with many items.
    let leaf: Int
    /// Counted in the characters the screen shows.
    let start: Int
    let seal: PassageSeal
    /// Kept only for the person's own material.
    public internal(set) var quote: String?
    public internal(set) var note: String
    public let created: Date
    public internal(set) var updated: Date
    // Older copies of the file have none of these.
    /// The name on the service, when another client chose it.
    var name: String?
    /// The note as this phone and the service last had it in common. Nil until the service has the highlight.
    var agreed: String?
    /// The note of the last attempt, whose reply may have been lost.
    var sent: String?
    /// Two devices changed the note, so both were kept.
    public internal(set) var doubled: Bool?

    /// The account whose words the note has, in the library of this phone. They do not go on to another one.
    var origin: String?
    /// Nil on older records. A different total invalidates even an unchanged offset.
    var occurrenceCount: Int?

    var key: String { name ?? id.uuidString }
    public var waits: Bool { agreed != note }
    /// Whether the service has it, perhaps with older words.
    public var isShared: Bool { agreed != nil }

    /// The same highlight where the numbers of the text before it have changed.
    func standing(paragraph: Int, leaf: Int) -> Highlight {
        var moved = Highlight(id: id, section: section, paragraph: paragraph, leaf: leaf, start: start, seal: seal, quote: quote, note: note,
                              created: created, updated: updated, occurrenceCount: occurrenceCount)
        (moved.name, moved.agreed, moved.sent, moved.doubled, moved.origin) = (name, agreed, sent, doubled, origin)
        return moved
    }

    /// A note of another device next to the one of this phone.
    func copy(note: String) -> Highlight {
        Highlight(id: UUID(), section: section, paragraph: paragraph, leaf: leaf, start: start, seal: seal, quote: quote, note: note,
                  created: created, updated: updated, doubled: true, occurrenceCount: occurrenceCount)
    }
}

/// One text on the screen that can be marked: a paragraph, an item, a cell or a line inside a quote.
public struct Passage: Sendable, Hashable {
    /// The block, then the way to the text inside it.
    public let path: [Int]
    public let paragraph: Int
    /// The position among the texts of the same paragraph.
    let leaf: Int
    let source: String

    static func all(in blocks: [ArticleBlock]) -> [Passage] {
        var result = [Passage](), paragraph = -1, leaf = 0
        func add(_ path: [Int], _ source: String, _ number: Int) {
            leaf = number == paragraph ? leaf + 1 : 0
            paragraph = number
            result.append(Passage(path: path, paragraph: number, leaf: leaf, source: source))
        }
        func visit(_ block: ArticleBlock, _ path: [Int], _ number: Int) {
            switch block.kind {
            case .heading(_, let text), .paragraph(let text), .item(let text, _, _), .footnote(_, let text): add(path, text, number)
            case .quote(let blocks): for inner in blocks { visit(inner, path + [inner.id], number) }
            case .table(_, let rows):
                for (row, cells) in rows.enumerated() {
                    for (column, cell) in cells.enumerated() where !cell.isEmpty { add(path + [row, column], cell, number) }
                }
            case .code, .image, .rule, .formula: break
            }
        }
        for block in blocks { visit(block, [block.id], block.paragraph) }
        return result
    }
}

/// Where a highlight stands in the text as it is now.
public struct Spot: Sendable, Equatable {
    public let path: [Int]
    public let range: Range<Int>
    public let quote: String
    /// The same highlight in the texts that follow, such as the next item of a list.
    var more = [Spot]()
    /// Which text of its paragraph, where the service named the place.
    var leaf: Int?

    var all: [Spot] { [self] + more }

    init(path: [Int], range: Range<Int>, quote: String, leaf: Int? = nil) {
        (self.path, self.range, self.quote, self.leaf) = (path, range, quote, leaf)
    }

    /// Two that stand at the same place are equal, wherever the place came from.
    public static func == (one: Spot, other: Spot) -> Bool {
        (one.path, one.range, one.quote) == (other.path, other.range, other.quote) && one.more == other.more
    }
}

extension Highlight {
    /// Finds the words again. A passage that stands in several places is not guessed.
    static func locate(_ highlights: [Highlight], in blocks: [ArticleBlock]) -> [UUID: Spot] {
        guard !highlights.isEmpty else { return [:] }
        let passages = Passage.all(in: blocks)
        var texts = [Int: [UnicodeScalar]]()
        func scalars(_ index: Int) -> [UnicodeScalar] {
            if let text = texts[index] { return text }
            let text = Array(ArticleText.plain(passages[index].source).unicodeScalars)
            texts[index] = text
            return text
        }
        func spot(_ index: Int, _ start: Int, _ length: Int) -> Spot {
            var words = String.UnicodeScalarView()
            words.append(contentsOf: scalars(index)[start..<(start + length)])
            return Spot(path: passages[index].path, range: start..<(start + length), quote: String(words))
        }
        var result = [UUID: Spot]()
        var totals = [String: Int]()
        for highlight in highlights where highlight.seal.length > 0 {
            if let expected = highlight.occurrenceCount {
                let seal = highlight.seal
                if totals[seal.digest] == nil {
                    totals[seal.digest] = passages.indices.reduce(0) { $0 + seal.places(in: scalars($1)).count }
                }
                guard totals[seal.digest] == expected else { continue }
            }
            let near = passages.indices.filter { passages[$0].paragraph == highlight.paragraph }
            let end = highlight.start + highlight.seal.length
            if let index = near.first(where: { passages[$0].leaf == highlight.leaf }), highlight.start >= 0, end <= scalars(index).count,
               highlight.seal.matches(scalars(index)[highlight.start..<end]) {
                result[highlight.id] = spot(index, highlight.start, highlight.seal.length)
                continue
            }
            for group in [near, Array(passages.indices)] {
                let found = group.flatMap { index in highlight.seal.places(in: scalars(index)).map { (index, $0) } }
                if found.isEmpty { continue }
                if found.count == 1 { result[highlight.id] = spot(found[0].0, found[0].1, highlight.seal.length) }
                break
            }
        }
        return result
    }
}

/// Converts between the characters of a text and the places in a system text view, where a drawn formula takes one place.
public struct TextMap: Sendable, Equatable {
    /// The place in the view at which each character starts, and the end.
    private var places = [0]

    public init() {}

    public mutating func add(_ text: String) {
        for scalar in text.unicodeScalars { places.append(places.last! + UTF16.width(scalar)) }
    }

    public mutating func addPicture(of text: String) {
        let place = places.last! + 1
        places.append(contentsOf: repeatElement(place, count: text.unicodeScalars.count))
    }

    public func view(_ range: Range<Int>) -> NSRange? {
        guard range.lowerBound >= 0, range.upperBound < places.count else { return nil }
        return NSRange(location: places[range.lowerBound], length: places[range.upperBound] - places[range.lowerBound])
    }

    /// All characters of the text.
    public var all: Range<Int> { 0..<places.count - 1 }

    /// Touching a formula takes all of it.
    public func text(_ range: NSRange) -> Range<Int>? {
        guard range.location != NSNotFound, range.length > 0, range.location + range.length <= places.last! else { return nil }
        let low = last(range.location), high = last(range.location + range.length)
        return low < high ? low..<high : nil
    }

    private func last(_ place: Int) -> Int { (places.firstIndex { $0 > place } ?? places.count) - 1 }
}
