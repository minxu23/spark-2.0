import Foundation
import SparkCore

/// The summary in front of an article. It stands in a draft of its own, or in the text between the facts and what it sums up.
/// The reader folds it, and shows the text below it. The rules are those of Android's `Digest.kt`.
public struct ArticleSummary: Sendable, Equatable {
    public let section: ReadingSection
    /// Where it stands among the blocks of its draft.
    let places: Range<Int>
    /// The one sentence at its beginning.
    public let sentence: String?
    /// What follows as plain words, for the folded summary.
    public let rest: String
    /// About how many lines stand in it that `rest` leaves out, such as headings and tables.
    public let left: Int

    /// Those that a model wrote, and what stands above the text itself after one of them.
    private static let names = ["小结", "导读", "摘要"], texts = ["整理稿", "原文", "节目简介"]
    private static let preview = 1200

    private static func words(_ block: ArticleBlock) -> String? {
        switch block.kind { case .paragraph(let text), .item(let text, _, _): text; default: nil }
    }
    private static func isNamed(_ block: ArticleBlock, _ all: [String]) -> Bool {
        if case .heading(2, let text) = block.kind { all.contains(text.trimmingCharacters(in: .whitespaces)) } else { false }
    }
    private static func isSignature(_ block: ArticleBlock) -> Bool {
        guard case .paragraph(let text) = block.kind else { return false }
        let words = text.trimmingCharacters(in: .whitespaces)
        return words.hasPrefix("*由 ") && words.hasSuffix("写成，可能有误。*")
    }

    /// Nil where nothing would be left to read below it.
    init?(in blocks: [ReadingSection: [ArticleBlock]]) {
        let body = blocks[.body] ?? [], summary = blocks[.summary] ?? []
        guard !body.isEmpty else { return nil }
        if let first = summary.first {
            self.init(.summary, summary, Self.isNamed(first, Self.names) ? 1..<summary.count : 0..<summary.count)
        } else {
            guard let start = body.firstIndex(where: { Self.isNamed($0, Self.names + Self.texts) }), Self.isNamed(body[start], Self.names),
                  // Without one of these nobody can tell where a summary ends, and it may be a chapter of the author.
                  let end = body[(start + 1)...].firstIndex(where: { Self.isNamed($0, Self.texts) }), end < body.count - 1 else { return nil }
            self.init(.body, body, (start + 1)..<end)
        }
    }

    private init?(_ section: ReadingSection, _ all: [ArticleBlock], _ range: Range<Int>) {
        let places = range.last.map { Self.isSignature(all[$0]) } == true ? range.lowerBound..<(range.upperBound - 1) : range
        guard let first = places.first else { return nil }
        let bold = Self.words(all[first])?.trimmingCharacters(in: .whitespaces)
        let sentence = bold.flatMap { $0.count > 4 && $0.hasPrefix("**") && $0.hasSuffix("**") && !$0.dropFirst(2).dropLast(2).contains("**") ? ArticleText.plain($0) : nil }
        var lines = [String](), size = 0, left = 0
        for place in places where size <= Self.preview && (place != first || sentence == nil) {
            guard let words = Self.words(all[place]) else {
                if case .heading = all[place].kind { left += 1 } else { left += 6 }
                continue
            }
            if words.hasPrefix("嘉宾：") || words.hasPrefix("话题：") { left += 1; continue }
            lines.append(ArticleText.plain(words))
            size += lines[lines.count - 1].count + 1
        }
        (self.section, self.places, self.sentence, self.rest, self.left) = (section, places, sentence, String(lines.joined(separator: "\n").prefix(Self.preview)), left)
    }

    /// The places of the text that the page leaves out, because it says the same elsewhere: the facts on the article, which stand above
    /// its title, the names of the parts, and who wrote the summary. The text itself keeps all of it.
    static func said(_ blocks: [ArticleBlock], _ summary: ArticleSummary?, _ facts: ArticleFacts, _ original: URL?) -> Set<Int> {
        var said = Set<Int>()
        for (place, block) in blocks.enumerated() where place < 3 || place == blocks.count - 1 {
            if case .paragraph(let text) = block.kind, text.split(separator: "\n", omittingEmptySubsequences: false).allSatisfy({ facts.isKnown(String($0), original) }) { said.insert(place) }
        }
        if let summary, summary.section == .body {
            said.insert(summary.places.lowerBound - 1)
            let end = blocks[summary.places.upperBound...].firstIndex { isNamed($0, texts) } ?? summary.places.upperBound - 1
            said.formUnion(summary.places.upperBound..<(end + 1))
        } else if summary != nil, let first = blocks.first, isNamed(first, texts) { said.insert(0) }
        // An article of facts alone would be an empty page.
        return said.count + (summary?.section == .body ? summary?.places.count ?? 0 : 0) >= blocks.count ? [] : said
    }
}

extension ArticleFacts {
    /// Whether a line tells nothing but what the page has from it: these facts and the address of the original.
    func isKnown(_ line: String, _ original: URL?) -> Bool {
        guard line.utf8.count <= 1000 else { return false }
        if line.hasPrefix("原网页：") { return original != nil && line.dropFirst(4).trimmingCharacters(in: .whitespaces) == original?.absoluteString }
        return line.components(separatedBy: " · ").allSatisfy { part in
            guard let found = part.prefixMatch(of: Self.label) else { return false }
            let value = Self.value(part[found.range.upperBound...])
            return switch found.1.lowercased() {
            // A name that was shortened or put in order is not the same words.
            case "作者", "author": value == author
            case "时长": seconds != nil && FeedReader.seconds(value) == seconds
            default: published != nil && value.wholeMatch(of: /\d{4}[-\/年]\d{1,2}[-\/月]\d{1,2}/) != nil && Self.moment(value) == published
            }
        }
    }
}
