import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainAtomicPipelineTests {
    typealias P = ResearchPipeline

    @Test func sentenceBankPreservesDecimalsAndAbbreviations() {
        let text = "Dr. Smith tested v1.2 with 3.2% gain, e.g. faster loops. Next phase added 12 days! 中文第一句。中文第二句？"
        let slices = P.SentenceBank.splitSentences(text)
        #expect(slices.count == 4)
        #expect(slices[0].text.contains("Dr. Smith") && slices[0].text.contains("3.2%"))
        #expect(slices[1].text == "Next phase added 12 days!")
        #expect(slices[2].text == "中文第一句。")
        #expect(slices[3].text == "中文第二句？")
    }

    @Test func numericGroundingDetectsInventedNumbersAndIgnoresEquations() {
        let source = ["新型变频压缩机能效提升 18%，中转断链损耗率仍为 6.5%。"]
        #expect(P.SentenceBank.ungroundedNumbers(in: "能效提升 18%，损耗 6.5%，差值 ⟦18 - 6.5 = 11.5⟧。", against: source).isEmpty)
        let bad = P.SentenceBank.ungroundedNumbers(in: "能效提升 25%，损耗 6.5%。", against: source)
        #expect(bad == ["25%"])
    }

    @Test func atomicPipelineSeparatesObservationsAssignsConfidenceAndConvergesUnder24Calls() async throws {
        let corpus = try ResearchCorpus([
            .init(title: "压缩机稳态测试", paragraphs: ["新型压缩机稳态能效提升 18%。装卸环节未纳入测试。"]),
            .init(title: "全程监控日志", paragraphs: ["全程断链损耗率为 6.5%，装卸等待时间未缩短。"])
        ])
        let p = P(question: "压缩机改造能否降低全程断链损耗", corpus: corpus, limit: 24, chapterLimit: 2, tracking: true, policy: .atomic)
        var calls = 0
        var sawSchema = false
        let report = try await p.runTeam(.init(research: "m", author: "m", critic: "m", editor: "m"), send: { _, req in
            calls += 1
            if req.jsonSchema != nil { sawSchema = true }
            switch req.stage {
            case .read:
                return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"厂商","metricOrScope":"稳态能效","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":2,"actor":"监控日志","metricOrScope":"断链损耗","evidenceKind":"实测"}]}"#
            case .challenge:
                return #"{"counters":[{"passage":2,"sentences":[1],"relation":"contradicts","summary":"装卸等待未缩短，限制端到端收益"}]}"#
            case .write:
                let ch = req.prompt.contains("只写第1章") ? 1 : 2
                if ch == 1 {
                    return #"{"chapter":1,"title":"稳态压缩机能效提升","paragraphs":[{"kind":"事实","observations":[{"text":"新型压缩机稳态能效提升 18%。","cardIDs":["F1"]}],"analysis":null}]}"#
                }
                return #"{"chapter":2,"title":"全程损耗受装卸约束","paragraphs":[{"kind":"观点","observations":[{"text":"全程断链损耗率为 6.5%，装卸等待时间未缩短。","cardIDs":["F2"]}],"analysis":"仅改造压缩机难以消除中转断链风险。"}]}"#
            case .review:
                return #"{"reviews":[{"id":"C1.1","observationsSupported":true,"reason":"忠实引用原句","counterStatus":[{"cardID":"X1","status":"unclosed","reason":"未提及装卸边界"}]},{"id":"C2.1","observationsSupported":true,"reason":"观测与推论分离合理","counterStatus":[{"cardID":"X1","status":"addressed","reason":"已说明装卸约束"}]}]}"#
            case .revise:
                return #"{"edits":[]}"#
            case .summary:
                return #"{"titles":["稳态压缩机能效提升","全程损耗受装卸约束"],"summary":[{"kind":"观点","text":"压缩机稳态能效提升 18%，但装卸未变时全程损耗仍需单独管控。","claims":["C1.1","C2.1"]}],"insights":[{"title":"局部与端到端差异","kind":"观点","text":"存在装卸边界约束时不宜外推全程收益。","claims":["C1.1","C2.1"]}]}"#
            default:
                throw ResearchFailure("意外阶段 \(req.stage.rawValue)")
            }
        })
        #expect(sawSchema)
        #expect(calls <= 24)
        let final = try #require(report.versions?.current)
        #expect(final.status == .partial && report.versions?.directPending == ["C1.1"])
        let c1 = try #require(final.sections[0].items.first)
        let c2 = try #require(final.sections[1].items.first)
        #expect(c1.confidence == .contested)
        #expect(c1.counterAnchors == [.init(passage: 2, sentence: 1)])
        #expect(c1.evidence == [1])
        #expect(p.trace.support?.contains(where: { $0.claim == c1.id }) == false)
        #expect(c2.confidence == .conditional)
        #expect(c2.analysis != nil)
        #expect(report.markdown.contains("存在未决反证"))
        let passages = try #require(report.notebook?.components(separatedBy: "## 原文依据").last?.components(separatedBy: "## 审阅记录").first)
        #expect(passages.contains("[E1] 资料") && passages.contains("[E2] 资料"))
    }

    @Test func legacyVersionItemWithoutOptionalAtomicFieldsStillDecodes() throws {
        let json = """
        {"id":"C1.1","section":1,"kind":"观点","text":"旧版判断。","evidence":[1],"dependencies":[],"revision":1}
        """
        let item = try JSONDecoder().decode(ResearchVersions.Item.self, from: Data(json.utf8))
        #expect(item.observations == nil && item.analysis == nil && item.confidence == nil && item.anchors == nil)
        #expect(item.line == "【观点】旧版判断。 [E1]")
    }
}
