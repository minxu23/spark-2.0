import Testing
import Foundation
@testable import SparkMac

/// Names the speakers in a copy of one organized episode, for the owner to look at.
/// Runs only when SPARK_EPISODE_SAMPLE names an episode file. It calls a paid model and never writes into the library.
struct SpeakerSampleTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if:environment["SPARK_EPISODE_SAMPLE"] != nil)) func writeSample() async throws {
        let source = URL(fileURLWithPath:try #require(Self.environment["SPARK_EPISODE_SAMPLE"]))
        let output = URL(fileURLWithPath:try #require(Self.environment["SPARK_EPISODE_SAMPLE_OUT"]))
        let connection = ModelConnection(provider:.router,model:try #require(Self.environment["SPARK_EPISODE_SAMPLE_MODEL"]),podcast:true)
        let original = try String(contentsOf:source,encoding:.utf8)
        let marked = try await SpeakerMarks.added(to:original) { prompt,limit,timeout in
            try await connection.manuscriptText(prompt,maxTokens:limit,timeout:timeout)
        }
        #expect(marked != original)
        try marked.write(to:output,atomically:true,encoding:.utf8)
    }
}
