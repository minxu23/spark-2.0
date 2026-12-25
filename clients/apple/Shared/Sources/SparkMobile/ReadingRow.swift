import Foundation

/// What the reader shows below each other: a block of its own, or texts that share one text view,
/// so that a selection can go over several of them. The limits are those of Spark 1.0 (`MarkRun.swift`).
public enum ReadingRow: Sendable, Equatable, Identifiable {
    case block(ArticleBlock)
    case run([Piece])

    public struct Piece: Sendable, Equatable {
        public enum Style: Sendable, Equatable { case body, quote, item(marker: String, depth: Int) }
        /// The block it belongs to, by which the reader keeps its place.
        public let block: Int
        /// The same as `Passage.path`.
        public let path: [Int]
        public let text: String
        public let style: Style
    }

    /// All of an article in one view would make a long one slow. Counted in bytes, which a text knows of itself.
    static let mostBlocks = 40, mostBytes = 24_000

    public var id: Int {
        switch self { case .block(let block): block.id; case .run(let pieces): pieces[0].block }
    }

    /// `start` begins a row of its own, because the reader can only go to the beginning of one.
    /// `body` gives what stands for a block instead of itself, such as a translation alone.
    public static func rows(_ blocks: some Sequence<ArticleBlock>, start: Int?, body: (ArticleBlock) -> [ArticleBlock]? = { _ in nil }) -> [ReadingRow] {
        var rows = [ReadingRow](), run = [Piece](), first: ArticleBlock?, count = 0, size = 0
        func close() {
            // One alone needs no view for several, and a very long quote gets a view for each of its paragraphs.
            if count == 1, let first, run.count == 1 || size > mostBytes || run.count > 2 * mostBlocks { rows.append(.block(first)) } else if count > 0 { rows.append(.run(run)) }
            (run, first, count, size) = ([], nil, 0, 0)
        }
        for block in blocks {
            guard let pieces = pieces(of: block, body(block)) else {
                close()
                rows.append(.block(block))
                continue
            }
            let more = pieces.reduce(0) { $0 + $1.text.utf8.count }
            if block.id == start || count == mostBlocks || size + more > mostBytes || run.count + pieces.count > 2 * mostBlocks { close() }
            if first == nil { first = block }
            run += pieces
            count += 1
            size += more
        }
        close()
        return rows
    }

    /// Whether a selection can go on from this block to the next one.
    static func isText(_ block: ArticleBlock) -> Bool { pieces(of: block, nil) != nil }

    /// Nil for what is no plain text: a heading, a picture, a table, or a quote that holds one.
    private static func pieces(of block: ArticleBlock, _ body: [ArticleBlock]?) -> [Piece]? {
        func piece(_ inner: ArticleBlock, _ path: [Int], isQuote: Bool) -> Piece? {
            switch inner.kind {
            case .paragraph(let text): Piece(block: block.id, path: path, text: text, style: isQuote ? .quote : .body)
            case .item(let text, let marker, let depth) where !isQuote: Piece(block: block.id, path: path, text: text, style: .item(marker: marker, depth: depth))
            default: nil
            }
        }
        if let body {
            let found = body.compactMap { piece($0, [block.id, $0.id], isQuote: false) }
            return found.count == body.count && !found.isEmpty ? found : nil
        }
        if case .quote(let inner) = block.kind {
            let found = inner.compactMap { piece($0, [block.id, $0.id], isQuote: true) }
            return found.count == inner.count && !found.isEmpty ? found : nil
        }
        return piece(block, [block.id], isQuote: false).map { [$0] }
    }
}

/// Leads from a selection in a view with several texts to the words of each of them.
public struct RunMap: Sendable, Equatable {
    public struct Part: Sendable, Equatable {
        public let path: [Int]
        public let range: Range<Int>

        public init(path: [Int], range: Range<Int>) { (self.path, self.range) = (path, range) }
    }

    private var texts = [(path: [Int], start: Int, map: TextMap)]()

    public init() {}

    public static func == (one: RunMap, other: RunMap) -> Bool {
        one.texts.count == other.texts.count && zip(one.texts, other.texts).allSatisfy { $0 == $1 }
    }

    /// `start` is the place in the view where the text begins, after a mark such as that of a list.
    public mutating func add(_ map: TextMap, at start: Int, path: [Int]) { texts.append((path, start, map)) }

    /// What lies between the texts belongs to none of them.
    public func parts(_ range: NSRange) -> [Part] {
        texts.compactMap { path, start, map in
            guard let end = map.view(map.all).map({ start + $0.length }) else { return nil }
            let low = max(range.location, start), high = min(range.location + range.length, end)
            guard low < high else { return nil }
            return map.text(NSRange(location: low - start, length: high - low)).map { Part(path: path, range: $0) }
        }
    }

    public var all: [Part] { texts.compactMap { $0.map.all.isEmpty ? nil : Part(path: $0.path, range: $0.map.all) } }
}
