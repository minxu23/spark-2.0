import Foundation
import Testing
@testable import SparkCore

/// Compare request boundaries, not verdict quality. Only use previously receipted,
/// single-claim calls. No proposal can cross a gap or an ordinary review.
@MainActor struct BrainPacketReplayTests {
    struct Row: Decodable {
        struct Window: Decodable { let text:String }
        struct Assessment: Decodable { let origin, direction:String }
        let title:String
        let windows:[Window]
        let assessment:Assessment
    }
    struct Answer: Decodable { let part:Int; let claim, verdict:String }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_V58_REPLAY"] != nil))
    func replayPacketBoundaries() throws {
        let root = try #require(ProcessInfo.processInfo.environment["SPARK_V58_REPLAY"])
        var total = 0, clauses = 0, requests = 0, revise = 0
        for name in ["B1","B2","B3"] {
            let dir = URL(fileURLWithPath:root).appending(path:name)
            let rows = try JSONDecoder().decode([Row].self,from:Data(contentsOf:dir.appending(path:"rows.json")))
            let corpus = try ResearchCorpus(rows.map { row in
                .init(title:row.title, paragraphs:row.windows.map(\.text),
                      assessments:[1:row.assessment.origin+" · "+row.assessment.direction])
            })
            let engine = ResearchPipeline(question:"回放",corpus:corpus,limit:0,tracking:true,policy:.groupedCombined)
            engine.traceStart(corpus.batches.flatMap { $0 })
            let sources = ResearchPipeline.Sources(originals:engine.tracePassages,bank:[])
            var batch = [ResearchVersions.Item]()
            let first = total, start = requests
            for n in 1...121 {
                let base = dir.appending(path:"R\(n)")
                let hasReceipt = FileManager.default.fileExists(atPath:base.appendingPathExtension("usage").path)
                let raw = hasReceipt ? try JSONDecoder().decode([String].self,from:Data(contentsOf:base.appendingPathExtension("in"))) : []
                if raw.count != 3 || !raw[1].contains("逐分句") || !raw[1].contains("\"part\"") {
                    let planned = try engine.propositionGroups(batch,sources:sources)
                    #expect(planned.flatMap { $0 } == batch)
                    requests += planned.count
                    batch = []
                    continue
                }
                let answers = try JSONDecoder().decode([Answer].self,from:Data(contentsOf:base.appendingPathExtension("out")))
                let context = raw[2]
                let lines = context.components(separatedBy:"\n[E")[0].components(separatedBy:"\n")
                let head = lines[0].components(separatedBy:" ")
                let ids = context.matches(of:/(?m)^\[E([0-9]+)\] 资料[0-9]+《/).compactMap { Int($0.1) }
                let parts = lines.dropFirst().map { String($0.drop(while: { $0 != " " }).dropFirst()) }
                guard !parts.isEmpty, head.count >= 2, !ids.isEmpty, answers.allSatisfy({ $0.claim == head[0] }),
                      answers.map(\.part).sorted() == Array(1...parts.count),
                      context.hasSuffix(sources.text(ids)) else { throw ResearchFailure("原段或分句与回执不符") }
                batch.append(.init(id:head[0],section:1,kind:head[1],text:parts.joined(separator:"。")+"。",
                                   evidence:ids,dependencies:[],revision:1))
                total += 1; clauses += parts.count; revise += answers.filter { $0.verdict == "revise" }.count
            }
            #expect(engine.calls == 0 && batch.isEmpty)
            print("PacketReplay \(name) verified \(total-first) planned \(requests-start)")
        }
        print("PacketReplay requests \(total) clauses \(clauses) historical objections \(revise) planned \(requests)")
        #expect(total == 59 && clauses == 230 && revise == 11 && requests < total)
    }
}
