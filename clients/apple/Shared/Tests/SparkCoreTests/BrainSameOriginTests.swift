import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainSameOriginTests {
    typealias S = ResearchCorpus.Source
    private func source(_ title:String, _ link:String?, _ body:String = "一号机功耗下降。") -> S {
        S(title:title, paragraphs:(link.map { ["- 来源：某站\n- 链接："+$0] } ?? []) + [body])
    }

    @Test func oneOriginalLinkIsOneGroup() {
        let groups = OriginGroups([
            source("整理稿", "https://www.youtube.com/watch?v=abcdefghijk&t=30"),
            source("字幕摘录", "https://youtu.be/abcdefghijk"),
            source("论文页", "https://arxiv.org/abs/2601.00001v2"),
            source("论文全文", "https://arxiv.org/pdf/2601.00001"),
            source("别的节目", "https://youtu.be/zzzzzzzzzzz"),
        ])
        #expect(groups.same == [[1,2],[3,4]])
        #expect(groups.maybe.isEmpty)
    }

    /// Citing the same primary is a clue, never a merge. A survey that names
    /// many papers says nothing about any one of them.
    @Test func citingTheSamePrimaryIsOnlyAPossibleMatch() {
        let groups = OriginGroups([
            source("解读甲", "https://a.example/1", "论文见 arxiv.org/abs/2601.00001。"),
            source("解读乙", "https://b.example/2", "原文 https://arxiv.org/pdf/2601.00001 指出下降。"),
            source("综述", "https://c.example/3", "arxiv.org/abs/2601.00001 arxiv.org/abs/2601.00002 arxiv.org/abs/2601.00003"),
            source("无关", "https://d.example/4"),
        ])
        #expect(groups.same.isEmpty)
        #expect(groups.maybe == [[1,2]])
    }

    @Test func theWriterTheReviewerAndTheReportAreTold() async throws {
        let corpus = try ResearchCorpus([source("整理稿","https://youtu.be/abcdefghijk"), source("摘录","https://www.youtube.com/watch?v=abcdefghijk","一号机功耗下降了。")])
        let p = ResearchPipeline(question:"能耗",corpus:corpus,limit:60,chapterLimit:1,tracking:true,policy:.atomic)
        var writing = "", reviewing = ""
        let report = try await p.runTeam(.init(research:"r",author:"a",critic:"c",editor:"e"),send:{ _,req in
            switch req.stage {
            case .read: return #"{"cards":[{"passage":2,"sentences":[1],"chapter":1,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"},{"passage":4,"sentences":[1],"chapter":1,"actor":"风场","metricOrScope":"功耗","evidenceKind":"实测"}]}"#
            case .challenge: return #"{"counters":[]}"#
            case .write:
                writing += req.context
                let n = req.prompt.contains("只写第1章") ? 1 : 2
                return #"{"chapter":\#(n),"title":"记录","paragraphs":[{"observations":[{"text":"一号机功耗下降。","cardIDs":["F1","F2"]}],"analysis":"下降值得复核。","analysisKind":"观点","dependsOn":[]}]}"#
            case .review,.recheck:
                reviewing += req.context
                throw ResearchFailure(invalidResponse:"到此为止")
            default: throw ResearchFailure(invalidResponse:"到此为止")
            }
        })
        #expect(writing.contains("E2、E4同一出处，只算一份证据"))
        #expect(reviewing.contains("E2、E4同一出处，只算一份证据"))
        #expect(report.markdown.contains("## 来源说明"))
        #expect(report.markdown.contains("资料1、资料2 同一出处"))
    }
}
