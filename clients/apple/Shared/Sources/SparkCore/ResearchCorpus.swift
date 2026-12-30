import Foundation

/// Only text approved for this run enters the corpus. Source numbers are stable across batches.
public struct ResearchCorpus: Sendable {
    public struct Source: Sendable, Equatable {
        public let title: String
        public let paragraphs: [String]
        /// Optional triage labels by 1-based paragraph. Never part of the verbatim evidence.
        public let assessments: [Int:String]
        public init(title: String, paragraphs: [String], assessments: [Int:String] = [:]) {
            self.assessments = assessments
            self.title = title
            self.paragraphs = paragraphs
        }
    }

    public struct Passage: Sendable {
        public let id: Int
        public let source: Int
        public let paragraph: Int
        public let offset: Int
        public let title: String
        public let text: String

        public var assessment: String? = nil
        var citation: String {
            let note = assessment.map { "（选材初判，非原文，须复核：" + $0 + "）" } ?? ""
            return "[E\(id)] 资料\(source)《\(title)》第\(paragraph)段\(note)：\(text)"
        }

        var prompt: String {
            "〔片段\(id) · 资料\(source) · 第\(paragraph)段 · \(title)〕\n\(text)"
        }
    }

    public let batches: [[Passage]]
    public let sources: [Source]
    public let duplicates: [Int:Int]
    public let empty: [Int]

    public init(_ sources: [Source]) throws {
        var batches = [[Passage]](), current = [Passage](), size = 0, next = 1
        var seen = [[String]:Int](), duplicates = [Int:Int](), empty = [Int]()
        for (i, source) in sources.enumerated() {
            try Task.checkCancellation()
            let sourceID = i + 1
            if let first = seen[source.paragraphs] {
                duplicates[sourceID] = first
                continue
            }
            seen[source.paragraphs] = sourceID
            let before = next
            for (index, text) in source.paragraphs.enumerated() {
                guard text.contains(where: { !$0.isWhitespace }) else { continue }
                var start = text.startIndex, offset = 0
                while start < text.endIndex {
                    try Task.checkCancellation()
                    let end = text.index(start, offsetBy: 2400, limitedBy: text.endIndex) ?? text.endIndex
                    let passage = Passage(id: next, source: sourceID, paragraph: index + 1,
                                          offset: offset, title: String(source.title.prefix(140)),
                                          text: String(text[start..<end]),
                                          assessment: offset == 0 ? source.assessments[index + 1].map { String($0.prefix(80)) } : nil)
                    let length = max(passage.prompt.count, passage.citation.count) + 2
                    if !current.isEmpty && size + length > 12000 {
                        batches.append(current)
                        current = []
                        size = 0
                    }
                    current.append(passage)
                    size += length
                    next += 1
                    if end == text.endIndex { break }
                    start = text.index(end, offsetBy: -160)
                    offset += 2240
                }
            }
            if before == next { empty.append(sourceID) }
        }
        if !current.isEmpty { batches.append(current) }
        self.sources = sources
        self.batches = batches
        self.duplicates = duplicates
        self.empty = empty
    }
}

public struct ResearchFailure: LocalizedError, Sendable {
    public let errorDescription: String?
    let invalidResponse: Bool
    public init(_ message: String) { errorDescription = message; invalidResponse = false }
    init(invalidResponse message: String) { errorDescription = message; invalidResponse = true }
}
