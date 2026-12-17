import Foundation
import Testing
@testable import SparkMac

struct LocalSummaryTests {
    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_CAPTION_LOCAL_MODEL"] != nil))
    func probeModel() async throws {
        let model=try #require(ProcessInfo.processInfo.environment["SPARK_CAPTION_LOCAL_MODEL"])
        let notes=EpisodeNotes("A computer company started a supply chain that connected businesses with manufacturers. Computers then entered schools and universities.")
        let text=try await notes.localSummary(model:model)
        #expect(text?.isEmpty == false)
    }
}
