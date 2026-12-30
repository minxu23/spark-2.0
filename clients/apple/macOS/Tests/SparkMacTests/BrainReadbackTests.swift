import Foundation
import SparkCore
import Testing
@testable import SparkMac

/// Explicit local fixture only. No broker, no vault access, no model transport.
/// Print counts and elapsed time only. The original checkpoint is read-only.
@MainActor struct BrainReadbackTests {
    struct Row: Decodable {
        let id, title: String
        let windows: [ResearchIndex.Passage]
        let assessment: ResearchRetrieval.Appraisal
    }
    struct Saved: Decodable { let attempts: Int; let draft: ResearchVersions.Version }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_V58_REPLAY"] != nil))
    func replaySuspendedRuns() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["SPARK_V58_REPLAY"])
        for name in ["A1","A2","A3","B1","B2","B3"] {
            let start = ContinuousClock.now
            let dir = URL(fileURLWithPath:root).appending(path:name)
            let state = dir.appending(path:"state")
            let file = try #require(try FileManager.default.contentsOfDirectory(at:state, includingPropertiesForKeys:nil)
                .first { $0.pathExtension == "resume" })
            let original = try Data(contentsOf:file)
            let saved = try JSONDecoder().decode(Saved.self, from:original)
            let rows = try JSONDecoder().decode([Row].self,from:Data(contentsOf:dir.appending(path:"rows.json")))
            let corpus = try ResearchCorpus(rows.map { row in
                .init(title:row.title,paragraphs:row.windows.map(\.text),
                      assessments:[1:row.assessment.origin.rawValue+" · "+row.assessment.direction.rawValue])
            })
            let model = "gpt-6.2-sol"
            let team = ResearchPipeline.Team(research:model,author:model,critic:model,editor:model)
            let engine = ResearchPipeline(question:"面向RSI的Infra",corpus:corpus,limit:120,chapterLimit:3,
                                          tracking:true,policy:name.hasPrefix("A") ? .baseline : .propositions)
            let read = try await engine.readCheckpoint(team,directory:state,identity:name,sourceIDs:rows.map(\.id))
            let stream = try #require(read)
            let draft = try #require(stream.draft)
            #expect(stream.phase == .paused && stream.result == nil)
            #expect(draft.markdown == saved.draft.markdown)
            #expect(engine.calls == saved.attempts)
            #expect(try Data(contentsOf:file) == original)
            #expect(draft.items.flatMap(\.evidence).allSatisfy { stream.passages[$0] != nil })
            print("Replay \(name) passages \(stream.passages.count) items \(draft.items.count) changes \(stream.changes.count) elapsed \(start.duration(to:.now))")
        }
    }
}
