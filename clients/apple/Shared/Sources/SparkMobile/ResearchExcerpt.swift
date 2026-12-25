import Foundation
import SparkCore

/// Words of an article that somebody selected to put them into a research project.
public struct ResearchExcerpt: Identifiable, Sendable {
    public let id = UUID()
    /// As they stood on the screen.
    public let words: String
    let section: ReadingSection
    /// All paragraphs of the section, as they are stored on this phone.
    let paragraphs: [String]
    /// The paragraphs that hold the words.
    let range: ClosedRange<Int>
    /// Where the words stand in the paragraph, when there is only one. Counted in Unicode scalars of the composed text.
    let exact: Range<Int>?

    /// The place in the copy of the service, as narrow as it can be told for certain.
    /// Nil when the copy does not have these paragraphs, or has them more than once.
    func place(in text: InvestmentText) -> InvestmentValue? {
        let wanted = paragraphs[range].map(Self.plain)
        guard wanted.contains(where: { !$0.isEmpty }) else { return nil }
        for section in [section, section == .body ? .summary : .body] {
            let theirs = text.paragraphs(section.rawValue)
            let first: Int
            if section == self.section, theirs.count == paragraphs.count, zip(theirs, paragraphs).allSatisfy({ $0 == $1 }) {
                // The same text, where a sentence that stands there twice is no riddle.
                first = range.lowerBound
            } else {
                let clear = theirs.map(Self.plain)
                let places = clear.indices.filter { at in at + wanted.count <= clear.count && zip(clear[at...], wanted).allSatisfy { $0 == $1 } }
                guard places.count < 2 else { return nil }
                guard let place = places.first else { continue }
                first = place
            }
            var place: [String: InvestmentValue] = ["section": .text(section.rawValue), "paragraph": .int(first)]
            if wanted.count > 1 {
                place["through"] = .int(first + wanted.count - 1)
            } else if let exact, theirs[first].unicodeScalars.elementsEqual(SparkText.nfc(paragraphs[range.lowerBound]).unicodeScalars) {
                // The service counts its own signs. In a text that is written otherwise the whole paragraph is quoted.
                (place["start"], place["end"]) = (.int(exact.lowerBound), .int(exact.upperBound))
            }
            return .object(place)
        }
        return nil
    }

    private static func plain(_ text: String) -> String {
        SparkText.nfc(ArticleText.plain(text)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension ReaderPage {
    /// What was selected, by the texts of the screen that hold it.
    public func excerpt(_ parts: [RunMap.Part], in section: ReadingSection) -> ResearchExcerpt? {
        guard !isGlance, let texts = paragraphs[section], let all = blocks[section] else { return nil }
        let chosen = Set(parts.compactMap(\.path.first)), blocks = all.filter { chosen.contains($0.id) }
        guard let low = blocks.map(\.paragraph).min(), let high = blocks.map(\.paragraph).max(), low >= 0, high < texts.count else { return nil }
        // The texts of one paragraph are told apart by their order, so all of its blocks are needed.
        let near = all.filter { (low...high).contains($0.paragraph) }
        let sources = Dictionary(Passage.all(in: near).map { ($0.path, $0.source) }) { first, _ in first }
        let words = parts.compactMap { part -> String? in
            guard let source = sources[part.path] else { return nil }
            let scalars = Array(ArticleText.plain(source).unicodeScalars)
            guard part.range.upperBound <= scalars.count else { return nil }
            var text = String.UnicodeScalarView()
            text.append(contentsOf: scalars[part.range])
            return String(text)
        }.joined(separator: "\n")
        guard SparkText.hasVisibleText(words) else { return nil }
        var maps = MarkPlaces.Maps()
        let source = low == high ? MarkPlaces([section: texts], [section: near]).source(section, parts.map { ($0.path, $0.range) }, &maps) : nil
        return ResearchExcerpt(words: words, section: section, paragraphs: texts, range: low...high, exact: source?.range)
    }
}

/// The stored text of a material, as pages or as paragraphs.
public struct ResearchPassages: Sendable {
    public let title: String
    public let parts: [String]
    /// Which of them a proof quotes.
    public let quoted: ClosedRange<Int>?

    public init(_ text: ResearchText, at position: InvestmentValue?) {
        let all = InvestmentText(body: text.body, summary: text.summary), page = position?["page"]?.integer
        let parts = page != nil ? all.pages : all.paragraphs(position?.text("section") == "summary" ? "summary" : "body")
        (title, self.parts) = (text.title, parts.map(Self.plain))
        let first = page.map { $0 - 1 } ?? position?["paragraph"]?.integer, last = position?["through"]?.integer ?? first
        quoted = first.flatMap { first in last.flatMap { last in first <= last && parts.indices.contains(first) && parts.indices.contains(last) ? first...last : nil } }
    }

    /// Words of a stored text without the signs of its format. Code keeps its lines, and a table has one line for each row.
    public static func plain(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if text.hasPrefix("```") { return lines.dropFirst().prefix { !$0.hasPrefix("```") }.joined(separator: "\n") }
        if lines.count > 1, lines.allSatisfy({ $0.hasPrefix("|") }) {
            return lines.filter { $0.contains { !"|-: \t".contains($0) } }.map { row in
                row.split(separator: "|").map { words($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }.joined(separator: "，")
            }.joined(separator: "\n")
        }
        return words(text)
    }

    private static func words(_ text: String) -> String { ArticleText.plain(text.replacing(/^[ \t]*(?:>[ \t]?|#{1,6}[ \t]+|[-*+][ \t]+)+/.anchorsMatchLineEndings(), with: "")).trimmingCharacters(in: .whitespacesAndNewlines) }
}
