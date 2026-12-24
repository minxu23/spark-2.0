import Foundation
import SparkCore

/// Leads from exact marks, whose places count the stored Markdown, to the words on a screen, and back.
/// The Mac shows and makes marks with it as well.
public struct MarkPlaces: Sendable {
    /// Where words stand in the stored text.
    public struct Source: Sendable, Equatable {
        public let paragraph: Int
        /// Counted in Unicode scalars of the composed paragraph.
        public let range: Range<Int>
        public let quote: String
    }

    /// What was found out about paragraphs, because asking the parser takes time.
    struct Maps { fileprivate var known = [ReadingSection: [Int: SourceMap?]]() }

    private let texts: [ReadingSection: [String]]
    private let passages: [ReadingSection: [Int: [Passage]]]

    /// The paragraphs as `SparkText.paragraphs` counts them, and the blocks on the screen.
    public init(_ texts: [ReadingSection: [String]], _ blocks: [ReadingSection: [ArticleBlock]]) {
        self.texts = texts
        passages = blocks.mapValues { Dictionary(grouping: Passage.all(in: $0), by: \.paragraph) }
    }

    private func map(_ section: ReadingSection, _ paragraph: Int, _ maps: inout Maps) -> (map: SourceMap, passages: [Passage])? {
        guard let passages = passages[section]?[paragraph] else { return nil }
        if let known = maps.known[section]?[paragraph] { return known.map { ($0, passages) } }
        let map = texts[section].flatMap { $0.indices.contains(paragraph) ? SourceMap(paragraph: $0[paragraph], texts: passages.map(\.source)) : nil }
        maps.known[section, default: [:]][paragraph] = .some(map)
        return map.map { ($0, passages) }
    }

    public func shown(_ marks: [String: ExactMark]) -> [String: Spot] {
        var maps = Maps(), result = [String: Spot]()
        for (name, mark) in marks {
            guard let range = mark.range, let number = mark.paragraph, let (map, passages) = map(mark.section, number, &maps) else { continue }
            let spots = map.shown(range).compactMap { leaf, range -> Spot? in
                guard passages.indices.contains(leaf) else { return nil }
                let words = Array(ArticleText.plain(passages[leaf].source).unicodeScalars)
                guard range.upperBound <= words.count else { return nil }
                var text = String.UnicodeScalarView()
                text.append(contentsOf: words[range])
                return Spot(path: passages[leaf].path, range: range, quote: String(text), leaf: leaf)
            }
            guard var first = spots.first else { continue }
            first.more = Array(spots.dropFirst())
            result[name] = first
        }
        return result
    }

    /// The Markdown of words that were selected in one text of the screen.
    public func source(_ section: ReadingSection, path: [Int], range: Range<Int>) -> Source? {
        var maps = Maps()
        return source(section, [(path, range)], &maps)
    }

    /// `parts` are words in texts of the same paragraph that follow each other.
    func source(_ section: ReadingSection, _ parts: [(path: [Int], range: Range<Int>)], _ maps: inout Maps) -> Source? {
        guard let first = parts.first,
              let number = passages[section]?.first(where: { $0.value.contains { $0.path == first.path } })?.key,
              let (map, passages) = map(section, number, &maps) else { return nil }
        let ranges = parts.compactMap { part in
            passages.firstIndex { $0.path == part.path }.flatMap { map.source(leaf: $0, part.range)?.range }
        }
        guard ranges.count == parts.count, let low = ranges.map(\.lowerBound).min(), let high = ranges.map(\.upperBound).max(),
              let quote = map.quote(low..<high) else { return nil }
        return Source(paragraph: number, range: low..<high, quote: quote)
    }
}

extension Spot {
    /// The part of the highlight that one text of the screen shows.
    public func range(at path: [Int]) -> Range<Int>? { all.first { $0.path == path }?.range }
    /// The words in all the texts it covers.
    public var words: String { all.map(\.quote).joined(separator: "\n") }
}
