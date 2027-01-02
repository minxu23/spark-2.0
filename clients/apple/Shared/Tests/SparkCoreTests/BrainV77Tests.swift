import Foundation
import Testing
@testable import SparkCore

@MainActor struct BrainV77Tests {
    typealias P = ResearchPipeline
    let team = P.Team(research:"r",author:"a",critic:"c",editor:"e")
    struct Offline: Error {}
    struct Stop: Error {}

    private func facts(_ chapters:[Int]) -> String {
        let rows = chapters.enumerated().map { n,chapter in
            #"{"passage":\#(n+1),"sentences":[1],"chapter":\#(chapter),"actor":"风机","metricOrScope":"功耗","evidenceKind":"实测"}"#
        }
        return "{\"cards\":["+rows.joined(separator:",")+"]}"
    }
    private func chapter(_ number:Int,_ title:String,_ rows:[(text:String,cards:[String])]) -> String {
        let paragraphs = rows.map { row in
            let ids = row.cards.map { "\""+$0+"\"" }.joined(separator:",")
            return #"{"analysisKind":"无","observations":[{"text":"\#(row.text)","cardIDs":[\#(ids)]}]}"#
        }
        return "{\"chapter\":\(number),\"title\":\"\(title)\",\"paragraphs\":["+paragraphs.joined(separator:",")+"]}"
    }
    private func verdicts(_ ids:[String], _ cards:[String], open:Set<String> = [], irrelevant:Set<String> = [], unsupported:Set<String> = [], reason:String = "已核对") -> String {
        let rows = ids.map { id in
            let states = cards.map { card in
                let bad = open.contains(id+" "+card)
                let state = bad ? "unclosed" : (irrelevant.contains(id+" "+card) ? "irrelevant" : "addressed")
                return #"{"cardID":"\#(card)","status":"\#(state)","reason":"\#(bad ? reason : "已限定")"}"#
            }
            return #"{"id":"\#(id)","observationsSupported":\#(!unsupported.contains(id)),"reason":"原句记录","counterStatus":[\#(states.joined(separator:","))]}"#
        }
        return "{\"reviews\":["+rows.joined(separator:",")+"]}"
    }
    private func engine(_ paragraphs:[String]) throws -> P {
        let corpus = try ResearchCorpus([.init(title:"运行记录",paragraphs:paragraphs)])
        return P(question:"能耗",corpus:corpus,limit:40,chapterLimit:2,tracking:true,policy:.atomic)
    }
    private let oneCounter = #"{"counters":[{"passage":2,"sentences":[1],"relation":"contradicts","summary":"只在单机成立"}]}"#

    @Test func aFailedRecheckKeepsTheOpenObjection() async throws {
        let p = try engine(["风机功耗下降。","并机效果未知。"])
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read: return facts([1,2])
            case .challenge: return oneCounter
            case .write: return req.prompt.contains("只写第1章")
                ? chapter(1,"功耗下降已经确认",[("风机功耗下降。",["F1"])])
                : chapter(2,"并机效果未知",[("并机效果未知。",["F2"])])
            case .review: return verdicts(["C1.1","C2.1"],["X1"],open:["C1.1 X1"])
            case .revise: return #"{"edits":[{"id":"C1.1","analysisKind":"观点","observations":[{"text":"风机功耗下降。","cardIDs":["F1"]}],"analysis":"范围限于单机。"}]}"#
            case .recheck: return #"{"reviews":[]}"#
            default: throw ResearchFailure("不应进入签发")
            }
        })
        let items = try #require(report.versions?.current?.items)
        #expect(items.first { $0.id == "C1.1" }?.confidence == .contested)
        #expect(report.unresolved.contains("C1.1 存在未决反证"))
        #expect(report.versions?.current?.status == .partial)
    }

    @Test func aFailedRecheckAfterANumericRepairStaysUnsigned() async throws {
        let p = try engine(["风机功耗下降。","并机效果未知。"])
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read: return facts([1,2])
            case .challenge: return #"{"counters":[]}"#
            case .write: return req.prompt.contains("只写第1章")
                ? chapter(1,"功耗记录",[("风机功耗下降 38%。",["F1"])])
                : chapter(2,"并机效果未知",[("并机效果未知。",["F2"])])
            case .review: return verdicts(["C1.1","C2.1"],[])
            case .revise: return #"{"edits":[{"id":"C1.1","analysisKind":"观点","observations":[{"text":"风机功耗下降。","cardIDs":["F1"]}],"analysis":"幅度未知。"}]}"#
            case .recheck: return #"{"reviews":[]}"#
            default: throw ResearchFailure("不应进入签发")
            }
        })
        #expect(report.versions?.current?.status == .partial)
        #expect(report.versions?.directPending == ["C1.1"])
        #expect(report.versions?.current?.items.first { $0.id == "C1.1" }?.confidence == nil)
    }

    @Test func anUnsignedReportDropsThePreReviewHeading() async throws {
        let p = try engine(["风机功耗下降。","并机效果未知。"])
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read: return facts([1,2])
            case .challenge: return oneCounter
            case .write: return req.prompt.contains("只写第1章")
                ? chapter(1,"功耗下降已经确认",[("风机功耗下降。",["F1"])])
                : chapter(2,"并机效果未知",[("并机效果未知。",["F2"])])
            case .review: return verdicts(["C1.1","C2.1"],["X1"],open:["C1.1 X1"])
            case .revise: return #"{"edits":[]}"#
            default: throw ResearchFailure("不应进入签发")
            }
        })
        #expect(!report.markdown.contains("功耗下降已经确认"))
    }

    @Test func oneUnrepairableParagraphKeepsTheOthers() async throws {
        let p = try engine(["风机功耗下降。","低载功耗下降。","并机效果未知。"])
        // Long actor names force chapter 1 into two writing packets.
        let actor = String(repeating:"风机",count:4600)
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read:
                let rows = [1,1,2].enumerated().map { n,number in
                    #"{"passage":\#(n+1),"sentences":[1],"chapter":\#(number),"actor":"\#(n < 2 ? actor : "风机")","metricOrScope":"功耗","evidenceKind":"实测"}"#
                }
                return "{\"cards\":["+rows.joined(separator:",")+"]}"
            case .challenge: return #"{"counters":[]}"#
            case .write:
                if req.prompt.contains("只修复第2段") { return chapter(1,"单机功耗",[("错引。",["F3"])]) }
                if req.prompt.contains("只写第2章") { return chapter(2,"并机效果未知",[("并机效果未知。",["F3"])]) }
                return req.context.contains("[F1]")
                    ? chapter(1,"单机功耗",[("风机功耗下降。",["F1"]),("错引。",["F3"])])
                    : chapter(1,"单机功耗",[("低载功耗下降。",["F2"])])
            case .review: return verdicts(["C1.1","C1.3","C2.1"].filter { req.context.contains($0+"【") },[])
            case .summary:
                #expect(!req.context.contains("C1.2"))
                return #"{"titles":["单机记录","并机未知"],"summary":[{"kind":"观点","text":"单机功耗下降。","claims":["C1.1"]}],"insights":[{"title":"范围","kind":"观点","text":"单机功耗下降。","claims":["C1.1"]}]}"#
            case .crossCheck:
                return #"{"checks":[{"id":"H1","pass":true,"reason":"忠于正文"},{"id":"H2","pass":true,"reason":"忠于正文"},{"id":"S1","pass":true,"reason":"忠于正文"},{"id":"I1","pass":true,"reason":"忠于正文"}]}"#
            default: throw ResearchFailure("缺段时不应进入这一步")
            }
        })
        // The missing paragraph counts against the total and is listed, not signed.
        #expect(report.versions?.current?.tally == .init(signed:3,total:4))
        #expect(report.markdown.contains("（C1.2 段落修复未通过，没有正文）"))
        #expect(report.versions?.signingComplete == false)
        #expect(report.versions?.current?.items.map(\.id).filter { $0.hasPrefix("C") } == ["C1.1","C1.3","C2.1"])
        #expect(report.unresolved.contains { $0.hasPrefix("C1.2") })
        #expect(report.versions?.current?.status == .partial)
    }

    @Test func aSplitRepairMayStillUseEveryCardItWasShown() async throws {
        let p = try engine(["单机功耗下降。","低载功耗下降。","并机效果未知。"])
        let long = String(repeating:"负载条件不同。",count:1500)
        var edits = 0
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read: return facts([1,1,2])
            case .challenge: return #"{"counters":[{"passage":3,"sentences":[1],"relation":"contradicts","summary":"甲"},{"passage":3,"sentences":[1],"relation":"contradicts","summary":"乙"}]}"#
            case .write: return req.prompt.contains("只写第1章")
                ? chapter(1,"功耗记录",[("单机与低载功耗下降。",["F1","F2"])])
                : chapter(2,"并机效果未知",[("并机效果未知。",["F3"])])
            case .review:
                let ids = ["C1.1","C2.1"].filter { req.context.contains($0+"【") }
                let cards = ["X1","X2"].filter { req.context.contains("["+$0+"]") }
                return verdicts(ids,cards,open:["C1.1 X1","C1.1 X2"],reason:long)
            case .revise:
                edits += 1
                if edits == 2 { #expect(req.context.contains("先限定单机")) }
                let row = edits == 1
                    ? #"{"id":"C1.1","analysisKind":"观点","observations":[{"text":"单机功耗下降。","cardIDs":["F1"]}],"analysis":"先限定单机。"}"#
                    : #"{"id":"C1.1","analysisKind":"观点","observations":[{"text":"单机功耗下降。","cardIDs":["F1"]},{"text":"低载功耗下降。","cardIDs":["F2"]}],"analysis":"两种条件分开看。"}"#
                return "{\"edits\":["+row+"]}"
            case .recheck:
                let cards = ["X1","X2"].filter { req.context.contains("["+$0+"]") }
                return verdicts(["C1.1"],cards,open:["C1.1 X1","C1.1 X2"])
            default: throw ResearchFailure("不应进入签发")
            }
        })
        // Two split batches, then the one extra round for the open contradiction.
        #expect(edits == 3)
        #expect(report.versions?.current?.items.first { $0.id == "C1.1" }?.evidence == [1,2])
    }

    @Test func aSplitRepairKeepsTheParagraphsPremise() async throws {
        let p = try engine(["单机功耗下降。","低载功耗下降。","并机效果未知。"])
        let long = String(repeating:"负载条件不同。",count:1500)
        var edits = 0
        let report = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read: return facts([1,1,2])
            case .challenge: return #"{"counters":[{"passage":3,"sentences":[1],"relation":"contradicts","summary":"甲"},{"passage":3,"sentences":[1],"relation":"contradicts","summary":"乙"}]}"#
            case .write: return req.prompt.contains("只写第1章")
                ? #"{"chapter":1,"title":"功耗记录","paragraphs":[{"analysisKind":"无","observations":[{"text":"单机功耗下降。","cardIDs":["F1"]}]},{"analysisKind":"观点","observations":[{"text":"低载功耗下降。","cardIDs":["F2"]}],"analysis":"依赖单机结果。","dependsOn":[1]}]}"#
                : chapter(2,"并机效果未知",[("并机效果未知。",["F3"])])
            case .review:
                let ids = ["C1.1","C1.2","C2.1"].filter { req.context.contains($0+"【") }
                let cards = ["X1","X2"].filter { req.context.contains("["+$0+"]") }
                return verdicts(ids,cards,open:["C1.2 X1","C1.2 X2"],reason:long)
            case .revise:
                edits += 1
                let row = edits == 1
                    ? #"{"id":"C1.2","analysisKind":"无","observations":[{"text":"低载功耗下降。","cardIDs":["F2"]}]}"#
                    : #"{"id":"C1.2","analysisKind":"观点","observations":[{"text":"低载功耗下降。","cardIDs":["F2"]}],"analysis":"仅在单机条件下成立。"}"#
                return "{\"edits\":["+row+"]}"
            case .recheck:
                let ids = ["C1.2"].filter { req.context.contains($0+"【") }
                let cards = ["X1","X2"].filter { req.context.contains("["+$0+"]") }
                return verdicts(ids,cards,open:["C1.2 X1","C1.2 X2"])
            // Two of three passed, so the lead is attempted; an unusable one signs nothing.
            case .summary: throw ResearchFailure(invalidResponse:"导读缺项")
            default: throw ResearchFailure("不应进入签发")
            }
        })
        // Two split batches, then the one extra round for the open contradiction.
        #expect(edits == 3)
        #expect(report.versions?.current?.sections.flatMap(\.items).first { $0.id == "C1.2" }?.dependencies == ["C1.1"])
    }

    @Test func theFullBodyIsSavedWhenTheIntroCallFails() async throws {
        let p = try engine((1...13).map { "样本\($0)在风场内测得节能。"+String(repeating:"背景资料",count:500) })
        var reads = 0
        await #expect(throws:Offline.self) {
            _ = try await p.runTeam(team,send:{ _,req in
                switch req.stage {
                case .read:
                    reads += 1
                    let ids = req.context.matches(of:/\[E(\d+)\] 资料/).compactMap { Int($0.1) }
                    let rows = ids.map { #"{"passage":\#($0),"sentences":[1],"chapter":\#(min(reads,2)),"actor":"风场","metricOrScope":"功率","evidenceKind":"实测"}"# }
                    return "{\"cards\":["+rows.joined(separator:",")+"]}"
                case .challenge: return #"{"counters":[]}"#
                case .write:
                    let first = req.prompt.contains("只写第1章")
                    return chapter(first ? 1 : 2,"节能记录",[("风场内测得节能。",[first ? "F1" : "F13"])])
                case .summary: throw Offline()
                default: throw ResearchFailure("意外调用")
                }
            })
        }
        #expect(p.savedDraft?.sections.flatMap(\.items).map(\.id) == ["C1.1","C2.1"])
    }

    @Test func aRevisedClaimRechecksCountersItHadCleared() async throws {
        let p = try engine(["单机节能。","集群节能。","跨场未知。","高载无效。"])
        var recheck = ""
        await #expect(throws:Stop.self) {
            _ = try await p.runTeam(team,send:{ _,req in
            switch req.stage {
            case .read: return facts([1,1,2])
            case .challenge:
                let rows = (1...4).map { #"{"passage":4,"sentences":[1],"relation":"bounds","summary":"约束\#($0)"}"# }
                return "{\"counters\":["+rows.joined(separator:",")+"]}"
            case .write: return req.prompt.contains("只写第1章")
                ? chapter(1,"节能记录",[("单机节能。",["F1"]),("集群节能。",["F2"])])
                : chapter(2,"跨场未知",[("跨场未知。",["F3"])])
            case .consistency:
                return "{\"routes\":["+(1...4).map { #"{"cardID":"X\#($0)","claims":["\#($0 == 4 ? "C2.1" : "C1.1")"]}"# }.joined(separator:",")+"]}"
            case .review:
                let ids = ["C1.1","C1.2","C2.1"].filter { req.context.contains($0+"【") }
                let cards = (1...4).map { "X\($0)" }.filter { req.context.contains("["+$0+"]") }
                return verdicts(ids,cards,irrelevant:["C1.1 X4"],unsupported:["C1.1"])
            case .revise: return #"{"edits":[{"id":"C1.1","analysisKind":"观点","observations":[{"text":"单机节能。","cardIDs":["F1"]}],"analysis":"高载下同样有效。"}]}"#
            case .recheck:
                recheck += req.context
                return verdicts(["C1.1"],(1...4).map { "X\($0)" }.filter { req.context.contains("["+$0+"]") })
            case .summary: throw Stop()
            default: throw ResearchFailure("意外调用")
            }
            })
        }
        #expect(recheck.contains("[X4]"))
    }

    @Test func aRewrittenClaimGetsCountersItWasNeverShown() async throws {
        let p = try engine(["单机节能。","集群节能。","低载节能。","跨场未知。","高载无效。"])
        var routed = 0
        var recheck = ""
        await #expect(throws:Stop.self) {
            _ = try await p.runTeam(team,send:{ _,req in
                switch req.stage {
                case .read: return facts([1,1,1,2])
                case .challenge:
                    let rows = (1...4).map { #"{"passage":5,"sentences":[1],"relation":"bounds","summary":"约束\#($0)"}"# }
                    return "{\"counters\":["+rows.joined(separator:",")+"]}"
                case .write: return req.prompt.contains("只写第1章")
                    ? chapter(1,"节能记录",[("单机节能。",["F1"]),("集群节能。",["F2"]),("低载节能。",["F3"])])
                    : chapter(2,"跨场未知",[("跨场未知。",["F4"])])
                case .consistency:
                    routed += 1
                    // X4 only becomes relevant to C1.1 once it has been rewritten.
                    let rows = (1...4).map { n in
                        let claims = n < 4 ? #""C1.1""# : (req.context.contains("高载下同样有效") ? #""C1.1","C2.1""# : #""C2.1""#)
                        return #"{"cardID":"X\#(n)","claims":[\#(claims)]}"#
                    }
                    return "{\"routes\":["+rows.joined(separator:",")+"]}"
                case .review:
                    let ids = ["C1.1","C1.2","C1.3","C2.1"].filter { req.context.contains($0+"【") }
                    let cards = (1...4).map { "X\($0)" }.filter { req.context.contains("["+$0+"]") }
                    if ids.contains("C1.1") { #expect(!cards.contains("X4")) }
                    return verdicts(ids,cards,unsupported:["C1.1"])
                case .revise: return #"{"edits":[{"id":"C1.1","analysisKind":"观点","observations":[{"text":"单机节能。","cardIDs":["F1"]}],"analysis":"高载下同样有效。"}]}"#
                case .recheck:
                    recheck += req.context
                    return verdicts(["C1.1"],(1...4).map { "X\($0)" }.filter { req.context.contains("["+$0+"]") })
                case .summary: throw Stop()
                default: throw ResearchFailure("意外调用")
                }
            })
        }
        #expect(routed == 2)
        #expect(recheck.contains("[X4]"))
    }
}
