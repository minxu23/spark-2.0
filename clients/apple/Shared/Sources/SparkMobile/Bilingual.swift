import Foundation

/// An article in which translations stand below their paragraphs as quotes, after Spark 1.0 (`Markdown.swift`, d894c42).
/// Nothing is translated here. The person only chooses which of the two is on the screen.
public struct Bilingual: Sendable, Equatable {
    public enum Language: String, CaseIterable, Sendable {
        case both, chinese, original

        public var title: String { switch self { case .both: "对照"; case .chinese: "中文"; case .original: "原文" } }
    }

    /// The blocks of the translations by those of their originals, and the other way round.
    private let translations: [Int: Int]
    private let originals: [Int: ArticleBlock]

    /// Nil for an article that merely quotes something here and there.
    public init?(_ blocks: [ArticleBlock]) {
        var pairs = [Int: Int](), originals = [Int: ArticleBlock](), paragraphs = 0, translated = 0
        for (index, block) in blocks.enumerated() {
            var isPair = false
            if index + 1 < blocks.count, let original = Self.text(block), Self.isForeign(original),
               case .quote(let inner) = blocks[index + 1].kind, Self.hasHan(inner.compactMap(Self.text).joined()) {
                (pairs[block.id], originals[blocks[index + 1].id], isPair) = (blocks[index + 1].id, block, true)
            }
            if case .paragraph = block.kind {
                paragraphs += 1
                if isPair { translated += 1 }
            }
        }
        // A short piece of news has only one or two paragraphs, and then every one of them must have its translation.
        guard pairs.count >= 3 && pairs.count * 10 >= paragraphs * 3 || paragraphs > 0 && translated == paragraphs else { return nil }
        (translations, self.originals) = (pairs, originals)
    }

    public func shows(_ id: Int, in language: Language) -> Bool {
        switch language {
        case .both: true
        case .chinese: translations[id] == nil
        case .original: originals[id] == nil
        }
    }

    /// The block to go to when this one is not on the screen.
    public func visible(_ id: Int, in language: Language) -> Int {
        shows(id, in: language) ? id : translations[id] ?? originals[id]?.id ?? id
    }

    /// What stands in the quote of a translation, in the form of its original. Nil for everything else, and where the original is a quote itself.
    public func body(of block: ArticleBlock) -> [ArticleBlock]? {
        guard let original = originals[block.id], case .quote(let inner) = block.kind else { return nil }
        if case .quote = original.kind { return nil }
        guard inner.count == 1, case .paragraph(let text) = inner[0].kind else { return inner }
        let kind: ArticleBlock.Kind = switch original.kind {
        case .heading(let level, _): .heading(level: level, text)
        case .item(_, let marker, let depth): .item(text, marker: marker, depth: depth)
        default: inner[0].kind
        }
        return [ArticleBlock(id: inner[0].id, paragraph: inner[0].paragraph, kind: kind)]
    }

    private static func text(_ block: ArticleBlock) -> String? {
        switch block.kind {
        case .paragraph(let text), .heading(_, let text), .item(let text, _, _): text
        case .quote(let inner): inner.compactMap(text).joined(separator: "\n")
        default: nil
        }
    }

    private static func isHan(_ letter: Unicode.Scalar) -> Bool { (0x4E00...0x9FFF).contains(letter.value) }
    private static func hasHan(_ text: String) -> Bool { text.unicodeScalars.contains(where: isHan) }

    /// Below a Chinese paragraph a quote is a quote. Japanese has its own letters beside the Chinese ones.
    private static func isForeign(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        return !letters.isEmpty && (letters.count(where: isHan) * 5 <= letters.count || letters.contains { (0x3040...0x30FF).contains($0.value) })
    }
}
