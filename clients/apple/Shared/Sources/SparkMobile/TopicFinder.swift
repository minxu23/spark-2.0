import Foundation

/// The search by topic of the reports, for articles that are held in memory. The words of the topic are widened by a model,
/// every article is scored here, and the model judges the best ones.
public enum TopicFinder {
    public struct Article: Sendable {
        public let id, title, kind, source: String
        public let day: Date?
        public let text: String
        public init(id: String, title: String, kind: String, source: String, day: Date?, text: String) {
            (self.id, self.title, self.kind, self.source, self.day, self.text) = (id, title, kind, source, day, text)
        }
    }

    /// `relevance` is from 2 to 5. From `chosen` on an article is taken without being asked.
    public struct Hit: Sendable, Equatable { public let id: String; public let relevance: Int }
    public static let chosen = 3
    /// So many calls at most: the words, twice when the answer cannot be read, and one for every batch that is judged.
    public static var calls: Int { 2 + (TopicSearch.defaultCandidates + TopicSearch.screenBatch - 1) / TopicSearch.screenBatch }

    /// `remark` says so when the topic can mean several things.
    @concurrent public static func find(_ topic: String, in articles: [Article], now: Date = .now,
                                        ask: @escaping @Sendable (_ prompt: String, _ most: Int) async throws -> String) async throws -> (hits: [Hit], remark: String) {
        let texts = articles.map { LibraryText(id: $0.id, title: $0.title, category: $0.kind, source: $0.source, day: $0.day, text: $0.text) }
        let question: SpeechScript.Ask = { prompt, most, _ in try await ask(prompt, most) }
        let sought = try await TopicSearch.seek(topic, in: texts, now: now, ask: question)
        let candidates = try TopicSearch.candidates(sought, in: texts)
        let judged = try await TopicSearch.screen(topic, candidates, meaning: sought.meaning, ask: question)
        return (judged.filter { $0.relevance >= 2 }.map { Hit(id: $0.id, relevance: $0.relevance) }, sought.remark)
    }
}
