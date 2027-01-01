import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainBatchTests {
    private func pipeline(limit:Int = 9) throws -> ResearchPipeline {
        let corpus = try ResearchCorpus([.init(title:"原始实验",paragraphs:["运行八十分钟，返工二十分钟。"])])
        let p = ResearchPipeline(question:"复核周期",corpus:corpus,limit:limit,tracking:true)
        p.traceStart(corpus.batches.flatMap { $0 })
        return p
    }

    @Test func reversedCompletionKeepsInputOrderAndTwoSlotLimit() async throws {
        let p = try pipeline()
        p.overlapBatches = true
        var inflight = 0, peak = 0, views = [[Int]]()
        let values = try await p.independent([1,2,3,4],update:{ views.append($0) }) { n in
            inflight += 1
            peak = max(peak,inflight)
            defer { inflight -= 1 }
            try await Task.sleep(for:.milliseconds(n == 1 ? 80 : 1))
            return n
        }
        #expect(peak == 2)
        #expect(values == [1,2,3,4])
        #expect(views.count == 4)
        #expect(views.allSatisfy { $0 == $0.sorted() })
    }

    @Test func failureDrainsExistingSiblingAndStopsAdmission() async throws {
        let p = try pipeline()
        p.overlapBatches = true
        var began = Set<Int>(), seen = [Int]()
        do {
            _ = try await p.independent([1,2,3],update:{ seen = $0 }) { n in
                began.insert(n)
                if n == 1 { throw ResearchPipeline.Unavailable(503) }
                try await Task.sleep(for:.milliseconds(40))
                return n
            }
            Issue.record("错误被吞掉")
        } catch is ResearchPipeline.Unavailable {}
        #expect(began == [1,2])
        #expect(seen == [2])
    }

    @Test func attemptsAndBudgetAreDistinctFromAcceptedAnswers() async throws {
        let p = try pipeline(limit:2)
        var count = 0
        do {
            _ = try await p.request(.read,"选段","", { _ in
                count += 1
                #expect(p.stream.waiting.count == 1)
                if count == 1 { throw ResearchPipeline.OutputTruncated() }
                throw ResearchPipeline.Unavailable(503)
            },{_ in}) { $0 }
            Issue.record("失败请求被采信")
        } catch is ResearchPipeline.Unavailable {}
        #expect(count == 2)
        #expect(p.stream.waiting.isEmpty)
        #expect(p.trace.deliveries.map(\.outcome) == [.truncated,.interrupted])
        #expect(p.trace.deliveries.allSatisfy { $0.attemptMS != nil && $0.answered == false })
    }

    @Test func batchedAndSerialReceiveIdenticalPromptsAndPreserveFirstDraft() async throws {
        let team = ResearchPipeline.Team(research:"a",author:"b",critic:"c",editor:"d")
        var reference = Set<ResearchPipeline.Request>()
        for parallel in [false,true] {
            let p = try pipeline(limit:16)
            var writes = Set<ResearchPipeline.Request>()
            do {
                _ = try await p.runTeam(team,parallelBatches:parallel,send: { _, input in
                    switch input.stage {
                    case .read, .challenge: return #"["研究记录"]"#
                    case .adjudicate: return #"[{"title":"运行","task":"核对运行","evidence":[1]},{"title":"返工","task":"核对返工","evidence":[1]}]"#
                    case .write:
                        writes.insert(input)
                        if input.context.contains("本章：运行") {
                            try await Task.sleep(for:.milliseconds(40))
                            return #"{"title":"运行需要八十分钟","rows":[{"kind":"事实","text":"运行需要八十分钟。","evidence":[1]}]}"#
                        }
                        return #"{"title":"返工需要二十分钟","rows":[{"kind":"事实","text":"返工需要二十分钟。","evidence":[1]}]}"#
                    case .summary:
                        return #"{"title":"返工占用二十分钟","summary":[{"kind":"事实","text":"运行需要八十分钟。","claims":["C1.1"]}],"insights":[{"title":"返工增加二十分钟","kind":"事实","text":"返工需要二十分钟。","claims":["C2.1"]}]}"#
                    default: throw ResearchPipeline.Unavailable(503)
                    }
                })
                Issue.record("审阅中断不应交付")
            } catch is ResearchPipeline.Unavailable {}
            #expect(writes.count == 2)
            if parallel { #expect(reference == writes) } else { reference = writes }
            #expect(p.savedDraft?.sections.map(\.number) == [1,2])
            #expect(p.savedDraft?.status == .draft)
            #expect(!p.overlapBatches)
            #expect(p.stream.waiting.isEmpty)
        }
    }
}
