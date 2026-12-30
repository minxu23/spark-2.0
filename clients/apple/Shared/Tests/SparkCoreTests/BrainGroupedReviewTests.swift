import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainGroupedReviewTests {
    private func study() throws -> (ResearchPipeline,ResearchPipeline.Sources,[ResearchVersions.Item]) {
        let corpus = try ResearchCorpus([
            .init(title:"第一项",paragraphs:["第一次测得六小时。"]),
            .init(title:"第二项",paragraphs:["第二次测得三小时。"])])
        let engine = ResearchPipeline(question:"实验耗时",corpus:corpus,limit:12,tracking:true,policy:.groupedPropositions)
        engine.traceStart(corpus.batches.flatMap { $0 })
        let sources = ResearchPipeline.Sources(originals:engine.tracePassages,bank:[1,2])
        let rows = ["第一次测得六小时。","第二次测得三小时。","第一次测得六小时。","第二次测得三小时。"].enumerated().map { n,text in
            ResearchVersions.Item(id:"C1.\(n+1)",section:1,kind:"事实",text:text,evidence:[n%2+1],dependencies:[],revision:1)
        }
        return (engine,sources,rows)
    }

    private func row(_ id:Int,_ source:Int) -> String {
        let quote = source == 1 ? "第一次测得六小时" : "第二次测得三小时"
        return #"{"claim":"C1.\#(id)","part":1,"verdict":"pass","reason":"报告列明时间","evidence":\#(source),"basis":"\#(quote)"}"#
    }

    @Test func fourClaimsOneRequest() async throws {
        let (engine,sources,items) = try study()
        let response = "["+[row(1,1),row(2,2),row(3,1),row(4,2)].joined(separator:",")+"]"
        let findings = try await engine.checkPropositions(items,sources:sources,ask:{ req in
            #expect(req.context.components(separatedBy:"第一次测得六小时。").count == 2)
            #expect(req.context.contains("C1.3 事实 只可引用 [E1]"))
            return response
        },progress:{_ in})
        #expect(engine.calls == 1 && findings.isEmpty)
    }

    @Test func repairOnlyMissingOrWrongSource() async throws {
        let (engine,sources,items) = try study()
        let first = "["+[row(1,1),row(2,1),row(4,2)].joined(separator:",")+"]"
        let correction = #"{"claim":"C1.3","part":1,"verdict":"revise","reason":"未控制条件","evidence":0,"basis":""}"#
        let second = "["+row(2,2)+","+correction+"]"
        let findings = try await engine.checkPropositions(items,sources:sources,ask:{ req in
            if engine.calls == 1 { return first }
            #expect(!req.context.contains("C1.1") && !req.context.contains("C1.4"))
            #expect(req.context.contains("C1.2") && req.context.contains("C1.3"))
            return second
        },progress:{_ in})
        #expect(engine.calls == 2)
        #expect(findings.map(\.id) == ["C1.3"])
    }

    @Test func singleRemainderAlsoNeedsALiteralQuote() async throws {
        let (engine,sources,items) = try study()
        let falseQuote = row(1,1).replacingOccurrences(of:"六小时",with:"三小时")
        _ = try await engine.checkPropositions([items[0]],sources:sources,ask:{ _ in
            "[" + (engine.calls == 1 ? falseQuote : row(1,1)) + "]"
        },progress:{_ in})
        #expect(engine.calls == 2)
    }

    @Test func splitAtClauseAndCharacterLimitsWithoutDroppingRows() throws {
        let (engine,sources,items) = try study()
        func units(_ text:String) -> [ResearchVersions.Item] {
            items.map { .init(id:$0.id,section:1,kind:$0.kind,text:text,evidence:$0.evidence,dependencies:[],revision:1) }
        }
        let clauses = units(String(repeating:"分句。", count:7))
        let groups = try engine.propositionGroups(clauses, sources:sources)
        #expect(groups.map(\.count) == [2,2])
        #expect(groups.flatMap { $0 } == clauses)
        let longer = units(String(repeating:"字", count:6100))
        let singles = try engine.propositionGroups(longer,sources:sources)
        #expect(singles.map(\.count) == [1,1,1,1])
        #expect(singles.flatMap { $0 } == longer)
    }

    @Test func duplicateOrMissingCannotPass() async throws {
        let (engine,sources,items) = try study()
        let response = "["+[row(1,1),row(1,1),row(2,2),row(3,1),row(4,2)].joined(separator:",")+"]"
        do {
            _ = try await engine.checkPropositions(items,sources:sources,ask:{_ in response},progress:{_ in})
            Issue.record("重复判断不得通过")
        } catch { #expect(engine.calls == 2) }
    }
}
