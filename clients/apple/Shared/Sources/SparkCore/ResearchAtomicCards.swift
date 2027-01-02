import Foundation

extension ResearchPipeline {
    /// Immutable sentence-level coordinate produced deterministically by Swift.
    /// Models reference `E<passage>#S<sentence>` integer coordinates and never copy quotes.
    public struct SentenceSpan: Codable, Sendable, Equatable {
        public let anchor: ResearchVersions.SentenceAnchor
        public let text: String
        public let startOffset: Int
        public let length: Int
        public let digest: String

        public var label: String { "E\(anchor.passage)#S\(anchor.sentence)" }
    }

    public struct SentenceBank: Sendable {
        public let spans: [SentenceSpan]
        public let byPassage: [Int: [SentenceSpan]]
        public let byAnchor: [ResearchVersions.SentenceAnchor: SentenceSpan]

        private static let abbreviations: Set<String> = [
            "dr", "prof", "mr", "mrs", "ms", "vs", "etc", "fig", "eq", "no", "al", "eg", "ie", "inc", "ltd", "co"
        ]

        public init(_ passages: [ResearchCorpus.Passage]) {
            var all = [SentenceSpan]()
            var grouped = [Int: [SentenceSpan]]()
            var lookup = [ResearchVersions.SentenceAnchor: SentenceSpan]()
            for p in passages {
                let slices = Self.splitSentences(p.text)
                var list = [SentenceSpan]()
                for (i, slice) in slices.enumerated() {
                    let anchor = ResearchVersions.SentenceAnchor(passage: p.id, sentence: i + 1)
                    let span = SentenceSpan(
                        anchor: anchor,
                        text: slice.text,
                        startOffset: slice.offset,
                        length: slice.text.count,
                        digest: ResearchArchive.fingerprint("sentence", [slice.text])
                    )
                    list.append(span)
                    all.append(span)
                    lookup[anchor] = span
                }
                grouped[p.id] = list
            }
            spans = all
            byPassage = grouped
            byAnchor = lookup
        }

        public static func splitSentences(_ text: String) -> [(offset: Int, text: String)] {
            guard !text.isEmpty else { return [] }
            let chars = Array(text)
            var result = [(offset: Int, text: String)]()
            var start = 0

            func isAbbreviation(before dotIndex: Int) -> Bool {
                var j = dotIndex - 1
                while j >= 0 && chars[j].isLetter { j -= 1 }
                let word = String(chars[(j + 1)..<dotIndex]).lowercased()
                if Self.abbreviations.contains(word) { return true }
                // Single uppercase initial like "J." or "e.g."
                if word.count == 1 && chars[j + 1].isASCII && chars[j + 1].isLetter { return true }
                if word == "g" && j >= 1 && chars[j] == "." && chars[j - 1].lowercased() == "e" { return true }
                if word == "e" && j >= 1 && chars[j] == "." && chars[j - 1].lowercased() == "i" { return true }
                return false
            }

            func emit(upTo end: Int) {
                var s = start
                var e = end
                while s < e && chars[s].isWhitespace { s += 1 }
                while e > s && chars[e - 1].isWhitespace { e -= 1 }
                guard e > s else { return }
                let piece = String(chars[s..<e])
                result.append((offset: s, text: piece))
            }

            var i = 0
            while i < chars.count {
                let c = chars[i]
                if c == "\n" {
                    emit(upTo: i)
                    start = i + 1
                } else if "。！？；".contains(c) {
                    emit(upTo: i + 1)
                    start = i + 1
                } else if c == "!" || c == "?" {
                    let atEnd = (i + 1 >= chars.count) || chars[i + 1].isWhitespace
                    if atEnd {
                        emit(upTo: i + 1)
                        start = i + 1
                    }
                } else if c == "." {
                    let prevDigit = i > 0 && chars[i - 1].isNumber
                    let nextDigit = i + 1 < chars.count && chars[i + 1].isNumber
                    let atBoundary = (i + 1 >= chars.count) || chars[i + 1].isWhitespace
                    if !(prevDigit && nextDigit) && atBoundary && !isAbbreviation(before: i) {
                        // Also keep "et al." glued until real end if followed by lowercase word
                        let followedByLower = (i + 2 < chars.count && chars[i + 1] == " " && chars[i + 2].isLowercase)
                        if !followedByLower {
                            emit(upTo: i + 1)
                            start = i + 1
                        }
                    }
                }
                i += 1
            }
            emit(upTo: chars.count)
            return result.isEmpty ? [(offset: 0, text: text.trimmingCharacters(in: .whitespacesAndNewlines))] : result
        }

        public func formatted(_ passages: [ResearchCorpus.Passage], includeAssessment: Bool = true) -> String {
            passages.map { p in
                let note = includeAssessment ? p.assessment.map { "（选材初判，非原文：" + $0 + "）" } ?? "" : ""
                let header = "[E\(p.id)] 资料\(p.source)《\(p.title)》第\(p.paragraph)段\(note)"
                let sentences = (byPassage[p.id] ?? []).map { "  [S\($0.anchor.sentence)] \($0.text)" }.joined(separator: "\n")
                return header + "\n" + sentences
            }.joined(separator: "\n\n")
        }

        public func resolve(passage: Int, sentences: [Int]) -> [SentenceSpan]? {
            guard !sentences.isEmpty, let list = byPassage[passage] else { return nil }
            let unique = Set(sentences).sorted()
            var found = [SentenceSpan]()
            for s in unique {
                guard s >= 1 && s <= list.count else { return nil }
                found.append(list[s - 1])
            }
            return found
        }

        public func text(for anchors: [ResearchVersions.SentenceAnchor]) -> String {
            anchors.compactMap { byAnchor[$0]?.text }.joined(separator: "")
        }

        /// Extracts numeric literals (including decimals and percentages) for deterministic grounding verification.
        public static func numericTokens(in text: String) -> Set<String> {
            let cleaned = text.replacing(/⟦[^⟧]*⟧/, with: "")
                .replacingOccurrences(of: ",", with: "")
                .replacingOccurrences(of: "，", with: "")
                // "资料8作者" and "假设H1" number a source or a hypothesis, not a quantity.
                .replacing(/资料\s*[0-9]+(?=\s*的?(?:作者|《|称|主张|认为|指出|提出))/, with: "资料")
                .replacing(/(假设|猜想)\s*H[0-9](?![0-9])/, with: "假设")
            var values = Set<String>()
            for m in cleaned.matches(of: /[0-9]+(?:\.[0-9]+)?%?/) {
                let raw = String(m.0)
                values.insert(raw)
            }
            return values
        }

        /// Narrow deterministic veto for an unambiguous change of direction.
        /// Mixed effects or a paraphrase still require semantic review.
        static func reversesDirection(_ statement: String, against sources: [String]) -> Bool {
            func directions(_ text: String) -> Set<String> {
                var result = Set<String>()
                for m in text.lowercased().matches(of: /(并未|没有|未曾|未|不|无|not )?(提升|增加|提高|上升|升高|增长|上涨|下降|缩短|减少|降低|下滑|下跌|increased|decreased)/) {
                    let up = ["提升","增加","提高","上升","升高","增长","上涨","increased"].contains(String(m.2))
                    result.insert((m.1 == nil ? "" : "not-") + (up ? "up" : "down"))
                }
                return result
            }
            let original = directions(sources.joined(separator: "\n"))
            let current = directions(statement)
            guard original.count == 1, current.count == 1, let a = original.first, let b = current.first else { return false }
            return a != b && (a.hasSuffix(b) || b.hasSuffix(a) || (!a.hasPrefix("not-") && !b.hasPrefix("not-")))
        }

        public static func ungroundedNumbers(in statement: String, against sources: [String]) -> [String] {
            let claimed = numericTokens(in: statement)
            guard !claimed.isEmpty else { return [] }
            let original = sources.joined(separator: " ")
            var available = numericTokens(in: original)
            // A source may spell a count out: "four out of 11". "One" is left
            // out because it rarely states a quantity.
            let words = ["two","three","four","five","six","seven","eight","nine","ten","eleven","twelve"]
            for word in original.lowercased().split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0 == "-")) }) {
                if let i = words.firstIndex(of: String(word)) { available.insert(String(i+2)) }
            }
            let strippedAvailable = Set(available.map { $0.hasSuffix("%") ? String($0.dropLast()) : $0 })
            return claimed.filter { token in
                if available.contains(token) { return false }
                let bare = token.hasSuffix("%") ? String(token.dropLast()) : token
                // Allow a bare number that already appears with/without % in the same source.
                if !token.hasSuffix("%") && strippedAvailable.contains(bare) { return false }
                return true
            }.sorted()
        }
    }

    public struct AtomicFactCard: Codable, Sendable, Equatable {
        public let id: String
        public let passage: Int
        public let sentences: [Int]
        public let chapter: Int
        public let actor: String
        public let metricOrScope: String
        public let evidenceKind: String
        public var anchors: [ResearchVersions.SentenceAnchor] {
            Set(sentences).sorted().map { .init(passage: passage, sentence: $0) }
        }
        public func rendered(using bank: SentenceBank) -> String {
            let text = bank.text(for: anchors)
            let refs = anchors.map { "E\($0.passage)#S\($0.sentence)" }.joined(separator: ",")
            return "[\(id)]（\(evidenceKind) · 章\(chapter) · \(actor) · \(metricOrScope) · \(refs)）\(text)"
        }
    }

    public struct AtomicCounterCard: Codable, Sendable, Equatable {
        public enum Relation: String, Codable, Sendable {
            case contradicts, bounds, sameOrigin
        }
        public let id: String
        public let passage: Int
        public let sentences: [Int]
        public let relation: Relation
        public let summary: String
        public var anchors: [ResearchVersions.SentenceAnchor] {
            Set(sentences).sorted().map { .init(passage: passage, sentence: $0) }
        }
        public func rendered(using bank: SentenceBank) -> String {
            let text = bank.text(for: anchors)
            let refs = anchors.map { "E\($0.passage)#S\($0.sentence)" }.joined(separator: ",")
            return "[\(id)]（\(relation.rawValue) · \(refs)）\(summary)｜原句：\(text)"
        }
    }

    /// Strict JSON Schema strings passed to Ollama/Strata (`format`) or OpenAI-compatible APIs (`response_format`).
    enum AtomicSchemas {
        static let sign = """
        {"type":"object","properties":{"checks":{"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"pass":{"type":"boolean"},"reason":{"type":"string"}},"required":["id","pass","reason"],"additionalProperties":false}}},"required":["checks"],"additionalProperties":false}
        """
        static let factCards = """
        {"type":"object","properties":{"cards":{"type":"array","items":{"type":"object","properties":{"passage":{"type":"integer"},"sentences":{"type":"array","items":{"type":"integer"}},"chapter":{"type":"integer"},"actor":{"type":"string"},"metricOrScope":{"type":"string"},"evidenceKind":{"type":"string","enum":["实测","一手陈述","二手转述","模拟推演"]}},"required":["passage","sentences","chapter","actor","metricOrScope","evidenceKind"],"additionalProperties":false}}},"required":["cards"],"additionalProperties":false}
        """
        static let counterCards = """
        {"type":"object","properties":{"counters":{"type":"array","items":{"type":"object","properties":{"passage":{"type":"integer"},"sentences":{"type":"array","items":{"type":"integer"}},"relation":{"type":"string","enum":["contradicts","bounds","sameOrigin"]},"summary":{"type":"string"}},"required":["passage","sentences","relation","summary"],"additionalProperties":false}}},"required":["counters"],"additionalProperties":false}
        """
        static let chapter = """
        {"type":"object","properties":{"chapter":{"type":"integer"},"title":{"type":"string"},"paragraphs":{"type":"array","items":{"type":"object","properties":{"observations":{"type":"array","items":{"type":"object","properties":{"text":{"type":"string"},"cardIDs":{"type":"array","items":{"type":"string"}}},"required":["text","cardIDs"],"additionalProperties":false}},"analysis":{"type":["string","null"]},"dependsOn":{"type":"array","items":{"type":"integer"}},"analysisKind":{"type":"string","enum":["无","观点","假设"]}},"required":["analysisKind","observations","analysis","dependsOn"],"additionalProperties":false}}},"required":["chapter","title","paragraphs"],"additionalProperties":false}
        """
        static let review = """
        {"type":"object","properties":{"reviews":{"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"observationsSupported":{"type":"boolean"},"parts":{"type":"array","items":{"type":"object","properties":{"part":{"type":"string"},"supported":{"type":"boolean"},"problem":{"type":"string","enum":["none","unsupported","wording"]},"reason":{"type":"string"}},"required":["part","supported","problem","reason"],"additionalProperties":false}},"reason":{"type":"string"},"counterStatus":{"type":"array","items":{"type":"object","properties":{"cardID":{"type":"string"},"status":{"type":"string","enum":["addressed","unclosed","irrelevant"]},"relation":{"type":"string","enum":["contradicts","bounds","sameOrigin"]},"reason":{"type":"string"}},"required":["cardID","status","relation","reason"],"additionalProperties":false}},"irrelevant":{"type":"array","items":{"type":"string"}},"irrelevantReason":{"type":"string"}},"required":["id","observationsSupported","parts","reason","counterStatus","irrelevant","irrelevantReason"],"additionalProperties":false}}},"required":["reviews"],"additionalProperties":false}
        """
        static let repair = """
        {"type":"object","properties":{"edits":{"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"observations":{"type":"array","items":{"type":"object","properties":{"text":{"type":"string"},"cardIDs":{"type":"array","items":{"type":"string"}}},"required":["text","cardIDs"],"additionalProperties":false}},"analysis":{"type":["string","null"]},"analysisKind":{"type":"string","enum":["无","观点","假设"]}},"required":["id","analysisKind","observations","analysis"],"additionalProperties":false}}},"required":["edits"],"additionalProperties":false}
        """
        static let edition = """
        {"type":"object","properties":{"titles":{"type":"array","items":{"type":"string"}},"summary":{"type":"array","items":{"type":"object","properties":{"kind":{"type":"string","enum":["事实","观点","假设"]},"text":{"type":"string"},"claims":{"type":"array","items":{"type":"string"}}},"required":["kind","text","claims"],"additionalProperties":false}},"insights":{"type":"array","items":{"type":"object","properties":{"title":{"type":"string"},"kind":{"type":"string","enum":["事实","观点","假设"]},"text":{"type":"string"},"claims":{"type":"array","items":{"type":"string"}}},"required":["title","kind","text","claims"],"additionalProperties":false}}},"required":["titles","summary","insights"],"additionalProperties":false}
        """
        static let topicCards = """
        {"type":"object","properties":{"title":{"type":"string"},"summary":{"type":"string"},"cards":{"type":"array","items":{"type":"object","properties":{"kind":{"type":"string","enum":["事实","观点","假设"]},"statement":{"type":"string"},"falsification":{"type":"string"},"cardIDs":{"type":"array","items":{"type":"string"}}},"required":["kind","statement","falsification","cardIDs"],"additionalProperties":false}}},"required":["title","summary","cards"],"additionalProperties":false}
        """
    }
}
