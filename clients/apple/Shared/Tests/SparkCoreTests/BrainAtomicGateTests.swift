import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainAtomicGateTests {
    typealias P = ResearchPipeline
    enum Fault: CaseIterable {
        case clean, empty, omitted, duplicate, unknown, wrongNumber, unauthorizedEdit
        case repair, ungroundedEdit, failedRecheck, missingSign, refusedSign, schema, reversal, title, limit, reserve
    }

    @Test func signedOnlyAfterExactReviewAndCheckedRepair() async throws {
        for fault in Fault.allCases {
            let corpus = try ResearchCorpus([
                .init(title:"压测", paragraphs:["单机吞吐提升 18%。"]),
                .init(title:"复验", paragraphs:["集群吞吐未提升。"])
            ])
            let p = P(question:"压测",corpus:corpus,limit:fault == .limit ? 4 : 16,chapterLimit:2,tracking:true,policy:.atomic)
            var stages = [P.Stage]()
            let repair = [.repair,.failedRecheck,.ungroundedEdit,.unauthorizedEdit].contains(fault)
            let report: P.Report
            do {
            report = try await p.runTeam(.init(research:"r",author:"a",critic:"c",editor:"e", reserve:fault == .reserve ? "b" : nil),send:{ _, request in
                stages.append(request.stage)
                switch request.stage {
                case .read:
                    if fault == .reserve && stages.count == 1 { throw P.Unavailable(429) }
                    if fault == .schema {
                        if stages.count == 1 { throw P.SchemaRejected() }
                        #expect(request.jsonSchema == nil)
                    }
                    return #"{"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"压测","metricOrScope":"吞吐","evidenceKind":"实测"},{"passage":2,"sentences":[1],"chapter":2,"actor":"复验","metricOrScope":"吞吐","evidenceKind":"实测"}]}"#
                case .challenge: return #"{"counters":[]}"#
                case .write:
                    if request.prompt.contains("只写第1章") {
                        let text = fault == .wrongNumber ? "单机吞吐提升 28%。" : (repair || fault == .reversal ? "单机吞吐下降 18%。" : "单机吞吐提升 18%。")
                        return #"{"chapter":1,"title":"单机吞吐变化","paragraphs":[{"kind":"事实","observations":[{"text":"\#(text)","cardIDs":["F1"]}],"analysis":null}]}"#
                    }
                    return #"{"chapter":2,"title":"集群吞吐未提升","paragraphs":[{"kind":"事实","observations":[{"text":"集群吞吐未提升。","cardIDs":["F2"]}],"analysis":null}]}"#
                case .review:
                    let first = #"{"id":"C1.1","observationsSupported":\#(!repair),"reason":"原段方向","counterStatus":[]}"#
                    let second = #"{"id":"C2.1","observationsSupported":true,"reason":"集群结果一致","counterStatus":[]}"#
                    let values: [String]
                    switch fault {
                    case .empty: values = []
                    case .omitted: values = [first]
                    case .duplicate: values = [first,second,first]
                    case .unknown: values = [first,second.replacingOccurrences(of:"C2.1",with:"C3.1")]
                    default: values = [first,second]
                    }
                    return "{\"reviews\":[" + values.joined(separator:",") + "]}"
                case .revise:
                    if fault == .wrongNumber || fault == .reversal { return #"{"edits":[]}"# }
                    if fault == .ungroundedEdit {
                        return #"{"edits":[{"id":"C1.1","kind":"事实","observations":[{"text":"单机吞吐提升 36%。","cardIDs":["F1"]}]}]}"#
                    }
                    let target = fault == .unauthorizedEdit ? "C2.1" : "C1.1"
                    return #"{"edits":[{"id":"\#(target)","kind":"事实","observations":[{"text":"单机吞吐提升 18%。","cardIDs":["F1"]}],"analysis":null}]}"#
                case .recheck:
                    #expect(request.context.contains("下降") && request.context.contains("提升"))
                    return #"{"reviews":[{"id":"C1.1","observationsSupported":\#(fault != .failedRecheck),"reason":"复核方向","counterStatus":[]}]}"#
                case .summary:
                    let heading = fault == .title ? "提升 999% [E999]" : "单机收益未在集群复现"
                    return #"{"titles":["单机吞吐提升","集群吞吐未提升"],"summary":[{"kind":"观点","text":"两次测试有差异。","claims":["C1.1","C2.1"]}],"insights":[{"title":"\#(heading)","kind":"观点","text":"需要区分部署条件。","claims":["C1.1","C2.1"]}]}"#
                case .crossCheck:
                    if fault == .missingSign { return #"{"checks":[]}"# }
                    let checks = ["H1","H2","S1","I1"].map { id in
                        #"{"id":"\#(id)","pass":\#(fault != .refusedSign),"reason":"核对范围与方向"}"#
                    }
                    return "{\"checks\":[" + checks.joined(separator:",") + "]}"
                default: throw ResearchFailure("意外阶段")
                }
            })
            } catch is ResearchFailure where fault == .limit {
                #expect(p.calls == 4 && p.stream.event?.phase == .paused)
                #expect(p.savedDraft != nil && p.stream.event?.latest != nil)
                continue
            }
            let final = try #require(report.versions?.current)
            let accepted = [Fault.clean,.repair,.schema,.reserve].contains(fault)
            #expect((final.status == .published) == accepted, "\(fault)")
            #expect(final.sections.count == 2 && final.sections[1].items[0].text == "集群吞吐未提升。")
            #expect(p.calls == stages.count && p.trace.deliveries.count == p.calls)
            #expect(p.stream.milestones.draftMS != nil && p.stream.event?.phase == .finished)
            #expect((p.trace.milestones?.publishedMS != nil) == accepted)
            if accepted { #expect(p.trace.milestones?.mainReviewMS != nil) }
            if fault == .ungroundedEdit {
                #expect(final.sections[0].items[0].revision == 1 && !stages.contains(.recheck))
                #expect(report.versions?.log.contains(where: { $0.contains("C1.1 退修未采纳") && $0.contains("36%") }) == true)
            }
            if fault == .repair || fault == .failedRecheck {
                #expect(stages.filter { $0 == .recheck }.count == 1)
                #expect(report.versions?.issues.first?.closed == (fault == .repair))
            }
            if fault == .empty { #expect(report.versions?.scannedClaims == [] && p.trace.support == []) }
            if fault == .unauthorizedEdit { #expect(final.sections[0].items[0].revision == 1) }
            if fault == .schema { #expect(stages.filter { $0 == .read }.count == 2) }
        }
    }
}
