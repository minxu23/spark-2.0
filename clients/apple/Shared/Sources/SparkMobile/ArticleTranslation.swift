import Foundation
import NaturalLanguage

/// Puts a Chinese translation below every paragraph of an article, after Spark 1.0 (`ClipTranslate.swift`, d894c42).
/// The prompt is taken over word by word. Pictures, code, tables and formulas stay as they are, and so does every original.
public enum ArticleTranslation {
    static let batch = 6000

    static func prompt(_ numbered: String, from language: String) -> String {
        """
        把下面编号的\(language)段落翻译成中文，语言自然、准确，像中文作者写的，不要逐词硬译。人名、公司名、产品名和业内通用术语可以保留英文。保留行内的粗体和链接。

        严格按这个格式输出，每段一行，不要合并、不要漏段、不要解释：
        [编号] 译文

        ===== 原文 =====
        \(numbered)

        """
    }

    public struct Piece: Equatable, Sendable {
        let original: String
        /// The empty lines after it.
        var gap = ""
        /// 「## 」, 「- 」 or 「1. 」, which the translation begins with too.
        var marker = ""
        /// What a model is asked about. Empty for what is not translated.
        public internal(set) var source = ""
        /// The translation that stands below it already, with its own empty lines.
        var isTranslated = false
        public var wants: Bool { !source.isEmpty && !isTranslated }
    }

    private static func has(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
    /// Mostly other letters than Chinese ones, or Japanese. A Chinese paragraph needs no translation, and a quote below it is a quote.
    private static func isForeign(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        return letters.count { (0x4E00...0x9FFF).contains($0.value) } * 5 <= letters.count || letters.contains { (0x3040...0x30FF).contains($0.value) }
    }
    private static func isJapanese(_ text: String) -> Bool {
        let kana = text.unicodeScalars.count { (0x3040...0x30FF).contains($0.value) }
        return kana * 5 > text.unicodeScalars.count(where: \.properties.isAlphabetic)
    }
    /// Whether it would be known again as the translation of this piece. Otherwise the next try would pay for it again, and add another one.
    static func fits(_ translation: String, _ piece: Piece) -> Bool { isTranslation("> " + piece.marker + translation, of: piece) }
    public static func accepts(_ translation: String, for piece: Piece) -> Bool {
        TranslationRule.plausible(source: piece.source, translated: translation, heading: piece.marker.hasPrefix("#"))
            && fits(translation, piece)
    }

    /// The answer of a model as it goes into the article, or nil. With `settles`, a name or another short line that
    /// the model leaves in its own language stands for itself. Otherwise every later try would end at the same line.
    public static func usable(_ answer: String, for piece: Piece, settles: Bool = false) -> String? {
        let isHeading = piece.marker.hasPrefix("#")
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        // A heading with a full stop at its end is a good one without it.
        while isHeading, text.last == "。" { text.removeLast() }
        let isHeadingOfSentences = isHeading && has(piece.source.trimmingCharacters(in: CharacterSet(charactersIn: ".!? ")), "[.!?] ")
        let isPlausible = TranslationRule.plausible(source: piece.source, translated: isHeadingOfSentences ? text.replacing("。", with: "") : text, heading: isHeading)
        if !text.isEmpty, isPlausible, fits(text, piece) { return SpeechScript.zhPunctuation(text) }
        let isLeft = settles && !text.isEmpty && piece.source.count <= 80 && !piece.source.contains("\n") && !has(text, #"\p{Han}"#)
        return isLeft && fits(piece.source, piece) ? piece.source : nil
    }

    private static let item = #"^([-*+] |\d{1,3}[.)] )"#

    /// Whether a quote can be the translation of what stands above it: it has Chinese words, or it says the same letters, such as a name.
    private static func isTranslation(_ quote: String, of piece: Piece) -> Bool {
        // A quote in Japanese belongs to the article.
        if has(quote, #"\p{Han}"#) { return !isJapanese(quote) }
        func letters(_ text: String) -> String { String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter { $0.isASCII && $0.properties.isAlphabetic || (0x30...0x39).contains($0.value) })) }
        let own = letters(String(quote.dropFirst(2)))
        return has(own, "[a-z]") && [piece.source, piece.marker + piece.source].map(letters).contains(own)
    }

    /// The text in parts that make up the whole of it again when they are joined, except that every line ends in the same way.
    public static func pieces(_ text: String) -> [Piece] {
        var pieces = [Piece](), block = [Substring](), fence: String?
        func close(_ gap: String) {
            guard !block.isEmpty else {
                if let last = pieces.indices.last { pieces[last].gap += gap } else if !gap.isEmpty { pieces.append(Piece(original: "", gap: gap)) }
                return
            }
            // The items of a list stand on lines of their own, and each gets its own translation.
            let isList = block.count > 1 && block.allSatisfy { has(String($0), item) }
            if isList { for line in block.dropLast() { add(String(line), "\n") } }
            add(isList ? String(block.last!) : block.joined(separator: "\n"), gap)
            block = []
        }
        func add(_ original: String, _ gap: String) {
            let bare = original.trimmingCharacters(in: .whitespacesAndNewlines)
            if bare.hasPrefix("> "), let last = pieces.indices.last, pieces[last].wants, isTranslation(bare, of: pieces[last]) {
                pieces[last].isTranslated = true
                return pieces.append(Piece(original: original, gap: gap))
            }
            var piece = Piece(original: original, gap: gap)
            if fence == nil, !["![", "```", "~~~", "|", "$$", "\\[", "<!--", "[^"].contains(where: bare.hasPrefix), !original.hasPrefix("    "), !original.hasPrefix("\t"),
               has(bare, #"\p{L}{2}"#), isForeign(bare), !ArticleFacts.isFact(bare), !TranslationRule.isStageCue(bare), !has(bare, #"^(https?://\S+|<https?://[^>\s]+>)$"#) {
                let line = bare.hasPrefix("> ") ? String(bare.dropFirst(2)) : bare
                if let range = line.range(of: #"^(#{1,6} |[-*+] |\d{1,3}[.)] )"#, options: .regularExpression) { piece.marker = String(line[range]) }
                piece.source = String(line.dropFirst(piece.marker.count))
            }
            pieces.append(piece)
        }
        // Swift takes the two marks at the end of a line of Windows for one letter.
        let text = text.utf8.contains(13) ? text.replacing("\r\n", with: "\n") : text
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            let bare = line.trimmingCharacters(in: .whitespaces), ends = index + 1 < lines.count
            if let open = fence {
                block.append(line)
                if bare.hasPrefix(open), bare.allSatisfy({ $0 == open.first }) { close(ends ? "\n" : ""); fence = nil }
                continue
            }
            if bare.hasPrefix("```") || bare.hasPrefix("~~~"), !bare.dropFirst(3).contains("```") {
                if !block.isEmpty { close("\n") }
                // Only as many marks end it, so that code can show shorter ones.
                fence = String(bare.prefix { $0 == bare.first })
                block = [line]
            } else if bare.isEmpty {
                // The line break before it belongs to the gap.
                if block.isEmpty { close(line + (ends ? "\n" : "")) } else { close("\n" + line + (ends ? "\n" : "")) }
            } else { block.append(line) }
        }
        close("")
        return pieces
    }

    /// How many paragraphs have no translation yet.
    public static func missing(_ text: String) -> Int { pieces(text).count(where: \.wants) }

    /// The same text with translations, which are named by the places of their pieces.
    public static func joined(_ pieces: [Piece], _ translations: [Int: String]) -> String {
        pieces.enumerated().map { place, piece in
            guard let words = translations[place]?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return piece.original + piece.gap }
            let quote = words.replacing("<!--", with: "< !--").components(separatedBy: .newlines).map { "> " + $0 }.joined(separator: "\n").replacing("> ", with: "> " + piece.marker, maxReplacements: 1)
            // Without an empty line the next item would become a part of the quote.
            let gap = place + 1 < pieces.count && piece.gap.count { $0 == "\n" } < 2 ? "\n\n" : piece.gap
            return piece.original + "\n\n" + quote + gap
        }.joined()
    }

    public static func sourceLanguage(_ text: String) -> String {
        let sample = text.prefix(12000).split(whereSeparator: \.isNewline).filter {
            !$0.hasPrefix(">") && !$0.hasPrefix("![") && !$0.hasPrefix("# ")
        }.joined(separator: "\n").replacing(/https?:\/\/\S+/, with: " ")
        return NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue ?? "und"
    }

    /// Keep the numbered batches and paragraph validation identical on Mac and phone.
    public static func translatedBody(_ body: String, ask: @escaping @Sendable (String, String) async throws -> String) async throws -> String {
        let parts = pieces(body), places = parts.indices.filter { parts[$0].wants }
        guard !places.isEmpty else { return body }
        let sources = places.map { parts[$0].source }
        guard sources.allSatisfy({ $0.count <= 12000 }), sources.joined().count <= 120000 else {
            throw ModelClient.Failure("文章过长，未进行翻译。")
        }
        let language = sourceLanguage(sources.joined(separator: "\n"))
        let name = language == "und" ? "外文" : SpeechScript.langName(language)
        let (answers, failure) = try await SpeechScript.translated(sources, langName: name, batch: batch,
            prompt: { $0 }, ask: { numbered, _, _ in
                try await ask(prompt("", from: name), numbered)
            })
        try Task.checkCancellation()
        if let failure { throw failure }
        var translations = [Int:String]()
        for (i, place) in places.enumerated() {
            guard let answer = answers[i + 1], fits(answer, parts[place]),
                  !answer.contains("!["), !answer.contains("%%"), !answer.contains("=="),
                  !answer.contains("[^note-"), !answer.contains("<!--") else {
                throw ModelClient.Failure("译文不完整，未修改原文。")
            }
            translations[place] = SpeechScript.zhPunctuation(answer)
        }
        return joined(parts, translations)
    }

    /// The article without the translations below its paragraphs. A model gets every sentence once.
    public static func original(_ text: String) -> String {
        guard text.contains("\n> ") else { return text }
        let pieces = pieces(text)
        return pieces.enumerated().filter { $0.offset == 0 || !pieces[$0.offset - 1].isTranslated }.map { $0.element.original + $0.element.gap }.joined()
    }
}
