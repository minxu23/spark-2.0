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

    /// The prompts whose answers were of no use, so that a caller who keeps answers asks them again.
    public static func useless(_ error: any Error) -> [String] { (error as? SpeechScript.Failure)?.prompts ?? [] }

    public static func make(title: String, show: String, description: String, seconds: Int, paragraphs: [(Double, String)],
                            language: String, video: String?,
                            progress: @Sendable (String) async -> Void = { _ in }, ask: @escaping Ask) async throws -> Draft {
        await progress("正在区分发言人")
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
        await progress("正在写单集小结")
        let summary = EpisodePrompt.parse(try await ask(EpisodePrompt.episode(title: title, seconds: seconds, paragraphs: named), 8000, 600))
        await progress("正在整理并翻译全文")
        guard let script = try await SpeechScript.generate(title: title, paragraphs: paragraphs, lang: language, speakers: speakers, ask: ask) else {
            throw SpeechScript.Failure("整理稿没有写成，请重试。")
        }
        if let problem = script.problem { throw problem }
        return Draft(tldr: summary.tldr, guests: summary.guests, topics: summary.topics,
                     summary: section(EpisodePrompt.linked(summary.body, video: video)),
                     manuscript: section(script.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                     speakers: SpeakerLabels.names(speakers?.speakers ?? []))
    }

    /// A first or second level heading would begin another part of the file.
    private static func section(_ text: String) -> String {
        EpisodePrompt.contained(text).replacingOccurrences(of: #"(?m)^#{1,2}[ \t]+"#, with: "### ", options: .regularExpression)
    }
}
