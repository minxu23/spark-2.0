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
                            language: String, video: String?,
                            progress: @Sendable (String) async -> Void = { _ in },
                            forget: @escaping @Sendable ([String]) async -> Void = { _ in }, ask: @escaping Ask) async throws -> Draft {
        // `forget` names prompts whose answers were of no use, so that a caller who keeps answers asks them again.
        let asked = Asked()
        let recorded: Ask = { prompt, limit, timeout in
            await asked.add(prompt)
            return try await ask(prompt, limit, timeout)
        }
        await progress("正在区分发言人")
        var speakers: SpeakerLabels.Result?
        let outcome = try await SpeakerLabels.label(title: title, paragraphs: paragraphs, description: description,
                                                    showTitle: show, hostName: "", dialogue: true, ask: recorded)
        if case .labeled(let found) = outcome { speakers = found }
        if outcome.missed { await forget(await asked.take()) }
        _ = await asked.take()
        // The summary can only say who holds which view when the text says who is talking.
        let named = paragraphs.enumerated().map { index, part -> (Double, String) in
            guard let speakers, speakers.speakers.indices.contains(index), speakers.speakers[index] != SpeakerLabels.unknown else { return part }
            return (part.0, speakers.speakers[index] + "：" + part.1)
        }
        await progress("正在写单集小结")
        let summary = EpisodePrompt.parse(try await recorded(EpisodePrompt.episode(title: title, seconds: seconds, paragraphs: named), 8000, 600))
        let summaryPrompts = await asked.take()
        // A refusal or stray text has no sections.
        guard !summary.tldr.isEmpty, summary.body.contains("本期要点") else {
            await forget(summaryPrompts)
            throw SpeechScript.Failure("单集小结没有按格式写成，请重试。")
        }
        await progress("正在整理并翻译全文")
        let script: SpeechScript.Result
        do {
            guard let written = try await SpeechScript.generate(title: title, paragraphs: paragraphs, lang: language,
                                                                speakers: speakers, ask: recorded) else {
                throw SpeechScript.Failure("整理稿没有写成，请重试。")
            }
            script = written
        } catch {
            await forget((error as? SpeechScript.Failure)?.prompts ?? [])
            throw error
        }
        if script.problem != nil || (language != "zh" && untranslated(script.text)) {
            await forget(await asked.take())
            throw script.problem ?? SpeechScript.Failure("译文没有写全，请重试。")
        }
        return Draft(tldr: summary.tldr, guests: summary.guests, topics: summary.topics,
                     summary: section(EpisodePrompt.linked(summary.body, video: video)),
                     manuscript: section(script.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                     speakers: SpeakerLabels.names(speakers?.speakers ?? []))
    }

    /// A passage of some length without the quoted translation under it.
    static func untranslated(_ text: String) -> Bool {
        let parts = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.enumerated().contains { index, part in
            part.count > 80 && !part.hasPrefix(">") && !part.hasPrefix("#")
                && !(index + 1 < parts.count && parts[index + 1].hasPrefix(">"))
        }
    }

    private actor Asked {
        private var prompts = [String]()
        func add(_ prompt: String) { prompts.append(prompt) }
        func take() -> [String] { defer { prompts = [] }; return prompts }
    }

    /// A first or second level heading would begin another part of the file.
    private static func section(_ text: String) -> String {
        EpisodePrompt.contained(text).replacingOccurrences(of: #"(?m)^#{1,2}[ \t]+"#, with: "### ", options: .regularExpression)
    }
}
