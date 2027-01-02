import Foundation

/// The phone's guess at who speaks, which is Spark 1.0's, for the Mac as well.
public enum EpisodeSpeakers {
    public typealias Ask = @Sendable (_ prompt: String, _ maxTokens: Int, _ timeout: TimeInterval) async throws -> String

    /// One name for each paragraph, empty where it cannot be told. Nil when no speaker can be told at all.
    public static func label(title: String, show: String, description: String, paragraphs: [String], ask: @escaping Ask) async throws -> [String]? {
        guard case .labeled(let found) = try await SpeakerLabels.label(title: title, paragraphs: paragraphs.map { (0, $0) },
                description: description, showTitle: show, hostName: "", dialogue: true, ask: ask) else { return nil }
        return found.speakers.map { $0 == SpeakerLabels.unknown ? "" : $0 }
    }
}
