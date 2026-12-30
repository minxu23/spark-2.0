import Foundation
import Testing
@testable import SparkCore
@testable import SparkMac

@MainActor struct ResearchEditorTests {
    typealias Pipeline = ResearchPipeline
    private func engine() throws -> Pipeline {
        Pipeline(question:"并网是否提前", corpus:try ResearchCorpus([.init(title:"日志",paragraphs:["五月送电。","四月冷却就绪。"])]), limit:40)
    }
    private func fixture(_ step:Pipeline.Request) -> String {
        switch step.stage {
        case .plan: return #"[{"title":"并网","task":"判断","evidence":[1]}]"#
        case .read: return "[2]"
        case .review: return #"[{"id":1,"verdict":"pass","reason":"符合记录"}]"#
        case .adjudicate: return #"{"action":"publish","reason":"结论充分","chapters":[],"titles":["核实送电日期后再判断并网是否提前"]}"#
        case .crossCheck: return #"{"status":"pass","reason":"证据充分"}"#
        case .summary: return #"[{"kind":"事实","text":"五月送电。","evidence":[1]}]"#
        case .insights: return #"[{"kind":"观点","text":"核对交付日期。","evidence":[1]}]"#
        case .revise: return #"[{"kind":"事实","text":"冷却早于送电。","evidence":[1,2]}]"#
        default: return #"[{"kind":"事实","text":"并网待核。","evidence":[1]}]"#
        }
    }
    @Test func editorReopensChapterAndRechecks() async throws {
        var stages = [Pipeline.Stage]()
        let report = try await engine().runEdited { step in
            stages.append(step.stage)
            if step.stage == .adjudicate { #expect(!step.context.contains("未通过项目")) }
            if step.stage == .adjudicate && !stages.contains(.revise) {
                return #"{"action":"revise","reason":"补查冷却","chapters":[1]}"#
            }
            return fixture(step)
        }
        #expect(stages == [.plan,.write,.review,.adjudicate,.read,.revise,.review,.adjudicate,.crossCheck,.insights,.summary,.crossCheck])
        #expect(report.unresolved.isEmpty)
        #expect(report.markdown.contains("### 1. 核实送电日期后再判断并网是否提前"))
        #expect(report.markdown.contains("冷却早于送电"))
        #expect(report.claims.first?.citations == [1,2])
    }
    @Test func rejectedTitlesStayOutOfReport() async throws {
        let report = try await engine().runEdited { step in
            if step.stage == .crossCheck {
                #expect(step.context.contains("核实送电日期后再判断并网是否提前"))
                return #"{"status":"revise","reason":"标题缺依据"}"#
            }
            return fixture(step)
        }
        #expect(!report.unresolved.isEmpty)
        #expect(!report.markdown.contains("### 1. 核实送电日期后再判断并网是否提前"))
    }
    @Test func cannotOverruleUnresolvedClaim() async throws {
        let report = try await engine().runEdited { step in
            if step.stage == .read { return #"["C1.1 缺原记录"]"# }
            if step.stage == .revise { return #"[{"id":"C1.1","replacement":{"kind":"观点","text":"仍待核查","evidence":[1]}}]"# }
            if step.stage == .review || step.stage == .recheck { return #"[{"id":1,"verdict":"revise","reason":"缺原记录"}]"# }
            #expect(step.stage != .insights)
            return fixture(step)
        }
        #expect(!report.unresolved.isEmpty && report.claims.allSatisfy(\.needsReview))
    }
    @Test func noSilentMissingReviewsOrFakeCitations() async throws {
        for stage in [Pipeline.Stage.review,.write] {
            do {
                _ = try await engine().runEdited { step in
                    if step.stage == stage { return stage == .review ? "[]" : #"[{"kind":"事实","text":"假","evidence":[99]}]"# }
                    return fixture(step)
                }
                Issue.record("校验未生效")
            } catch is ResearchFailure {}
        }
    }
    @Test func editorCanRestructureAndRecertifyMultipleChapters() async throws {
        var passes = 0, revisions = 0
        let report = try await engine().runEdited { step in
            switch step.stage {
            case .plan:
                return #"[{"title":"并网","task":"核查","evidence":[1]},{"title":"冷却","task":"核查","evidence":[2]}]"#
            case .adjudicate:
                passes += 1
                if passes == 2 { return #"{"action":"publish","reason":"已核实","chapters":[],"titles":["供电要等到五月","冷却在送电前已就绪"]}"# }
                if passes == 1 { return #"{"action":"revise","reason":"章节重复","chapters":[1,2]}"# }
            case .revise:
                revisions += 1
                if revisions == 1 {
                    return #"[{"number":1,"rows":[{"kind":"事实","text":"并网待核。","evidence":[1]}]},{"number":2,"rows":[{"kind":"事实","text":"并网待核。","evidence":[1]}]}]"#
                }
                #expect(step.prompt.contains("重组稿与原稿完全相同"))
                return #"[{"number":1,"rows":[{"kind":"事实","text":"五月供电","evidence":[1]}]},{"number":2,"rows":[{"kind":"事实","text":"四月就绪","evidence":[2]}]}]"#
            case .recheck:
                return #"[{"id":1,"verdict":"pass","reason":"日志"},{"id":2,"verdict":"pass","reason":"日志"}]"#
            default: break
            }
            return fixture(step)
        }
        #expect(passes == 2)
        #expect(revisions == 2)
        #expect(report.unresolved.isEmpty)
        #expect(report.claims.map(\.id) == ["C1.1","C2.1"])
        #expect(report.markdown.contains("结构复审 C2.1"))
    }
    @Test func noChapterCharacterLimit() async throws {
        let long = String(repeating:"验收结果",count:1200)
        let report = try await engine().runEdited { step in
            if step.stage == .write { return "[{\"kind\":\"观点\",\"text\":\"\(long)\",\"evidence\":[1]}]" }
            return fixture(step)
        }
        #expect(report.markdown.contains(long))
    }
    private var roles: Pipeline.Team {
        .init(research:"R",author:"W",critic:"C",editor:"E",reserve:"B")
    }
    private func response(_ step:Pipeline.Request) -> String {
        switch step.stage {
        case .read: return #"["作者底稿 E1"]"#
        case .challenge:
            #expect(!step.context.contains("作者底稿 E1"))
            return #"["独立底稿 E1"]"#
        case .review: #expect(step.context.contains("独立底稿 E1"))
        case .write: #expect(step.context.contains("作者底稿 E1"))
        default: break
        }
        return fixture(step)
    }
    @Test func fallbackSurvivesProcessRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let first = try engine()
        var models:[String] = []
        do {
            _ = try await first.runTeam(roles,directory:dir,send:{ name,req in
                models.append(name)
                if name == "R" { throw Pipeline.Unavailable(429) }
                if req.stage == .challenge { throw CancellationError() }
                return response(req)
            })
            Issue.record("应暂停")
        } catch is CancellationError {}
        #expect(models == ["R","B","C"])
        let second = try engine()
        models = []
        let report = try await second.runTeam(roles,directory:dir,send:{ name,req in
            models.append(name)
            return response(req)
        })
        #expect(models == ["C","B","W","C","E","C","W","W","C"])
        #expect(second.calls == models.count + first.calls)
        #expect(report.markdown.contains("HTTP 429"))
        #expect(report.unresolved.isEmpty)
        let third = try engine()
        do {
            _ = try await third.runTeam(roles,directory:dir,identity:"另一个资料库",send:{ _,req in
                #expect(req.stage == .read)
                throw CancellationError()
            })
        } catch is CancellationError {}
        #expect(third.calls == 1)
        try second.discardCheckpoint()
        try third.discardCheckpoint()
        #expect(try FileManager.default.contentsOfDirectory(atPath:dir.path).isEmpty)
    }
    @Test func permissionFailureNeverSwitchesAndRetriesRespectLimit() async throws {
        for code in [403,401,429,503] {
            let instance = try engine()
            if code == 429 { instance.setLimit(1) }
            var models:[String] = []
            do {
                _ = try await instance.runTeam(roles,send:{ name,_ in
                    models.append(name)
                    throw Pipeline.Unavailable(code)
                })
                Issue.record("不应成功")
            } catch {}
            #expect(models == (code == 503 ? ["R","B"] : ["R"]))
            #expect(instance.calls == models.count)
        }
    }
    @Test func reserveCannotWriteAndReview() async throws {
        let instance = try engine()
        var models:[String] = []
        do {
            _ = try await instance.runTeam(roles,send:{ name,step in
                models.append(name)
                if name == "W" || step.stage == .review { throw Pipeline.Unavailable(429) }
                return response(step)
            })
            Issue.record("备用模型不能审自己的稿")
        } catch is Pipeline.Unavailable {}
        #expect(models == ["R","C","R","W","B","C"])
    }

    @Test func editorReadsMiddleAndKeptDisputesRemainBlocking() async throws {
        let long = String(repeating:"待删重复背景",count:1020)
        var readMiddle = false
        let report = try await engine().runTeam(roles,send:{ _,step in
            switch step.stage {
            case .write: return """
                [{"kind":"观点","text":"\(long)","evidence":[1]},{"kind":"观点","text":"中段关键争议","evidence":[1]},{"kind":"观点","text":"\(long)","evidence":[2]}]
                """
            case .review: return #"[{"id":1,"verdict":"pass","reason":"背景"},{"id":2,"verdict":"revise","reason":"核对条件"},{"id":3,"verdict":"pass","reason":"重复"}]"#
            case .adjudicate:
                if step.prompt.contains("选段") {
                    readMiddle = step.context.contains("中段关键争议")
                    return #"[{"chapter":1,"keep":[2],"reason":"保留必要争议"}]"#
                }
                #expect(step.context.contains("C1.1 · revise"))
                return #"{"action":"hold","reason":"等待证据","chapters":[]}"#
            default: return response(step)
            }
        })
        #expect(readMiddle)
        #expect(!report.unresolved.isEmpty)
        #expect(report.claims.count == 1)
        #expect(report.claims.first?.text.contains("中段关键争议") == true)
    }

    @Test func readerEditionRejectsCopiedTitlesAndUnknownSources() async throws {
        let item = try JSONDecoder().decode(Pipeline.Edition.self,from:Data(#"{"headings":[{"title":"核实日期再报价","condition":"同一批次"}],"summary":[{"kind":"事实","text":"五月送电","evidence":[1]}],"insights":[{"kind":"观点","text":"核实日期，再报价。","evidence":[1]}]}"#.utf8))
        #expect(throws:ResearchFailure.self) { try item.validate(count:1,originals:[],allowed:[1]) }
        let other = try JSONDecoder().decode(Pipeline.Edition.self,from:Data(#"{"headings":[{"title":"核实日期再报价","condition":"同一批次"}],"summary":[{"kind":"事实","text":"五月送电","evidence":[1]}],"insights":[{"kind":"观点","text":"只有条件不变才可比较","evidence":[8]}]}"#.utf8))
        #expect(throws:ResearchFailure.self) { try other.validate(count:1,originals:[],allowed:[1]) }
    }

    @Test func editorCannotPublishOutstandingDisputeAfterTwoRepairs() async throws {
        var revisions = 0
        let report = try await engine().runTeam(roles,send:{ _,step in
            switch step.stage {
            case .read where step.prompt.contains("争议项"):
                return #"["C1.1 E1 仍须查证"]"#
            case .review, .recheck:
                return #"[{"id":1,"verdict":"revise","reason":"缺记录"}]"#
            case .revise:
                revisions += 1
                return #"[{"id":"C1.1","replacement":{"kind":"假设","text":"是否提前仍待核查","evidence":[1]}}]"#
            case .adjudicate:
                return #"{"action":"publish","reason":"建议发布","chapters":[],"titles":["按记录核实送电日"]}"#
            default: return response(step)
            }
        })
        #expect(!report.unresolved.isEmpty)
        #expect(report.markdown.contains("暂缓交付"))
        #expect(revisions > 0)
    }

    @Test func longEditionUsesWholeClaimsFromBothDrafts() {
        let summary = ["甲[E1]","乙[E2]"]
        let ideas = ["丙[E3]","丁[E4]"]
        #expect(Pipeline.editionCandidates(summary,ideas,capacity:12) == "甲[E1]\n丙[E3]")
        #expect(Pipeline.editionCandidates(summary,ideas,capacity:24) == (summary+ideas).joined(separator:"\n"))
    }
}

extension ResearchEditorTests {
    @Test func everyRequestedClaimReceivesExactlyOneDecision() throws {
        let queue = ["C2.3","C2.4","C2.5"]
        try ResearchVersions.checkTargets(["C2.4","C2.3","C2.5"],expected:queue)
        for invalid in [["C2.3"],["C2.3","C2.3","C2.5"],["C2.3","C2.4","C2.5","C2.6"]] {
            #expect(throws:ResearchFailure.self) { try ResearchVersions.checkTargets(invalid,expected:queue) }
        }
    }
}

extension ResearchEditorTests {
    @Test func repeatedJSONMustAgree() throws {
        let p = try engine()
        #expect(try p.parsed([Int].self,"[1,2]\n```json\n[1, 2]\n```") == [1,2])
        #expect(throws:ResearchFailure.self) { try p.parsed([Int].self,"[1,2]\n```json\n[2,1]\n```") }
    }
}

extension ResearchEditorTests {
    @Test func proofMustMatchEveryCitedSource() {
        let sources = [4:"试验耗时三天",8:"样品已送达"]
        let proof = Pipeline.Checking.Proof(evidence:4,quote:"耗时三天")
        func verified(_ extra: Pipeline.Checking.Proof?) -> Bool {
            Pipeline.Checking(proof:[proof]+(extra.map { [$0] } ?? []), id:1,verdict:"pass",reason:"核实").verified(against:sources)
        }
        #expect(!verified(nil))
        #expect(!verified(.init(evidence:8,quote:"耗时三天")))
        #expect(!verified(.init(evidence:8,quote:"已完成检测")))
        #expect(verified(.init(evidence:8,quote:"样品已送达")))
    }
}
