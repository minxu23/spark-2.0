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
        // What a model wrote stands above, and the facts on the article above that.
        let start = blocks.lastIndex { if case .heading(2, let title) = $0.kind { ["原文", "整理稿"].contains(title) } else { false } } ?? 0
        for (index, block) in blocks.enumerated() {
            // A translation has none of its own.
            guard originals[block.id] == nil, let words = Self.text(block) else { continue }
            // A picture inside the paragraph is drawn between it and its translation.
            let next = blocks[(index + 1)...].first { if case .image = $0.kind { false } else { true } }
            if let next, Self.isForeign(words), case .quote(let inner) = next.kind, let translation = Self.text(next), Self.isTranslation(translation, of: words) {
                (pairs[block.id], originals[next.id]) = (next.id, block)
                // Several items of a list may have their translations in one quote.
                let items = inner.count { if case .item = $0.kind { true } else { false } }
                for earlier in blocks[..<index].reversed().prefix(max(0, items - 1)) {
                    guard case .item = block.kind, case .item(let text, _, _) = earlier.kind, pairs[earlier.id] == nil, Self.isForeign(text) else { break }
                    pairs[earlier.id] = next.id
                }
            }
            if index >= start, case .paragraph(let text) = block.kind, !ArticleFacts.isFact(text), !text.hasPrefix("*由 ") {
                paragraphs += 1
                if pairs[block.id] != nil { translated += 1 }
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

    /// Addresses say nothing about the language around them.
    static func words(_ text: String) -> String {
        text.contains("://") ? text.replacing(/\]\(<[^<>]{0,8000}>\)|\]\([^)\]\s]{0,8000}\)|https?:\/\/[^\s)>]+/, with: "]") : text
    }

    /// Mostly Chinese, or beside its Chinese only names that the original has too.
    private static func isTranslation(_ text: String, of original: String) -> Bool {
        guard hasHan(words(text)) else { return false }
        if !isForeign(text) { return true }
        func names(_ text: String) -> Set<String> {
            Set(words(text).lowercased().split { !($0.isLetter && !$0.unicodeScalars.contains(where: isHan)) }.map(String.init))
        }
        return names(text).isSubset(of: names(original))
    }

    /// Below a Chinese paragraph a quote is a quote. Japanese has its own letters beside the Chinese ones.
    private static func isForeign(_ text: String) -> Bool {
        let letters = words(text).unicodeScalars.filter(\.properties.isAlphabetic)
        return !letters.isEmpty && (letters.count(where: isHan) * 5 <= letters.count || letters.contains { (0x3040...0x30FF).contains($0.value) })
    }
}
