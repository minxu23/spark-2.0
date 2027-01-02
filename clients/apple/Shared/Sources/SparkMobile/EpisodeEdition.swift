import Foundation

/// The phone's way of writing up an episode, which is Spark 1.0's, for the Mac as well:
/// who is speaking, the summary, and the edited manuscript with its translation.
public enum EpisodeEdition {
    public typealias Ask = @Sendable (_ prompt: String, _ maxTokens: Int, _ timeout: TimeInterval) async throws -> String

    public struct Draft: Sendable {
        public let tldr: String
        public let guests, topics: [String]
        public let summary: String
        public let manuscript: String
        /// Whether the speakers of a conversation were told apart.
        public let speakers: [String]
    }

    public static func make(title: String, show: String, description: String, seconds: Int, paragraphs: [(Double, String)],
                            language: String, video: String?, ask: @escaping Ask) async throws -> Draft {
        var speakers: SpeakerLabels.Result?
        if case .labeled(let found) = try await SpeakerLabels.label(title: title, paragraphs: paragraphs, description: description,
                                                                    showTitle: show, hostName: "", dialogue: true, ask: ask) {
            speakers = found
        }
        // The summary can only say who holds which view when the text says who is talking.
        let named = paragraphs.enumerated().map { index, part -> (Double, String) in
            guard let speakers, speakers.speakers.indices.contains(index), speakers.speakers[index] != SpeakerLabels.unknown else { return part }
            return (part.0, speakers.speakers[index] + "：" + part.1)
        }
        let summary = EpisodePrompt.parse(try await ask(EpisodePrompt.episode(title: title, seconds: seconds, paragraphs: named), 8000, 600))
        guard let script = try await SpeechScript.generate(title: title, paragraphs: paragraphs, lang: language, speakers: speakers, ask: ask) else {
            throw SpeechScript.Failure("整理稿没有写成，请重试。")
        }
        if let problem = script.problem { throw problem }
        return Draft(tldr: summary.tldr, guests: summary.guests, topics: summary.topics,
                     summary: EpisodePrompt.contained(EpisodePrompt.linked(summary.body, video: video)),
                     manuscript: EpisodePrompt.contained(script.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                     speakers: SpeakerLabels.names(speakers?.speakers ?? []))
    }
}
