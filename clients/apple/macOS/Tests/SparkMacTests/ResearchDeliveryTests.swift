import Foundation
import Testing
@testable import SparkCore

@MainActor struct ResearchDeliveryTests {
    typealias Pipeline = ResearchPipeline

    private func run(blocked: Bool = false) async throws -> Pipeline.Report {
        let p = Pipeline(question:"验收",corpus:try .init([.init(title:"日志",paragraphs:["设备已齐，等待许可。","周五许可生效。"])]),limit:40)
        let team = Pipeline.Team(research:"r",author:"w",critic:"c",editor:"e")
        return try await p.runTeam(team,send:{ name,step in
            try Self.answer(name,step,blocked:blocked)
        })
    }

    static func answer(_ name:String,_ step:Pipeline.Request,blocked:Bool = false) throws -> String {
        if step.prompt.contains("持续研究主题") {
            switch step.stage {
            case .adjudicate:
                #expect(name == "e")
                return #"[{"title":"到货","task":"核到货","evidence":[1]},{"title":"验收","task":"核许可","evidence":[2]}]"#
            case .write:
                return step.context.contains("本章：到货") ?
                  #"{"title":"设备已到齐","rows":[{"kind":"事实","text":"设备已齐，等待许可。","evidence":[1]}]}"# :
                  #"{"title":"周五许可生效","rows":[{"kind":"事实","text":"周五取得许可。","evidence":[2]}]}"#
            case .summary:
                let ids = step.context.contains("C2.1") ? "C2.1" : "C1.1"
                return #"{"title":"设备到齐仍需许可","summary":[{"kind":"观点","text":"验收仍需许可。","claims":["\#(ids)"]}],"insights":[{"title":"到货未解除限制","kind":"观点","text":"核准生效日。","claims":["C1.1"]}]}"#
            case .review: return #"[{"id":"C1.1","verdict":"pass","reason":"一致"},{"id":"C2.1","verdict":"pass","reason":"一致"}]"#
            case .crossCheck: return #"{"status":"pass","reason":"核对通过","chapters":[]}"#
            default: break
            }
        }
        switch step.stage {
        case .read,.challenge: return #"["复算记录 E1 E2"]"#
        case .plan: return #"[{"title":"到货","task":"到货","evidence":[1]},{"title":"验收","task":"核对许可","evidence":[2]}]"#
        case .write:
            return step.context.contains("本章：到货") ? #"[{"kind":"事实","text":"设备已齐，等待许可。","evidence":[1]}]"# : #"[{"kind":"事实","text":"周五许可生效。","evidence":[2]}]"#
        case .review: return #"[{"id":1,"verdict":"pass","reason":"日志支持"}]"#
        case .adjudicate:
            #expect(name == "e")
            if step.prompt.contains("全书终编") {
                return #"{"subject":"交付条件","summary":[{"kind":"观点","text":"核实许可再交付","evidence":[1]}],"insights":[{"title":"提前到货仍要等许可","argument":{"kind":"观点","text":"货已齐，签字时间才影响这次交付。","evidence":[1,2]}}]}"#
            }
            if step.prompt.contains("底稿改写") {
                return #"[{"chapter":1,"title":"到货后还缺许可","paragraphs":[{"kind":"事实","text":"设备已经到齐。","evidence":[1]}]},{"chapter":2,"title":"许可周五生效","paragraphs":[{"kind":"事实","text":"周五取得许可。","evidence":[2]}]}]"#
            }
            return #"{"action":"publish","reason":"已核对","titles":["设备已齐","许可待周五生效"],"chapters":[]}"#
        case .crossCheck:
            #expect(name == "c")
            if blocked && step.context.contains("待核摘要和洞见") { return #"{"status":"revise","reason":"权限不足"}"# }
            return #"{"status":"pass","reason":"核对通过"}"#
        default: throw ResearchFailure("意外阶段")
        }
    }

    @Test func deliveryIsSeparateAndArchiveRoundTrips() async throws {
        let report = try await run()
        #expect(report.unresolved.isEmpty)
        #expect(report.markdown.hasPrefix("# 交付条件"))
        #expect(report.markdown.contains("设备已经到齐。"))
        #expect(!report.markdown.contains("模型记录"))
        let notes = try #require(report.notebook)
        #expect(notes.contains("设备已齐，等待许可。"))
        #expect(notes.contains("读者版终审通过"))
        #expect(notes.contains("模型记录"))
        #expect(report.claims.map(\.id) == ["S1","I1","C1.1","C2.1"])
        let archive = ResearchArchive(question:"验收",markdown:report.markdown,claims:report.claims,baseline:[],notebook:notes)
        let data = try JSONEncoder().encode(archive)
        #expect(try JSONDecoder().decode(ResearchArchive.self,from:data).notebook == notes)
        var object = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        object.removeValue(forKey:"notebook")
        let old = try JSONSerialization.data(withJSONObject:object)
        #expect(try JSONDecoder().decode(ResearchArchive.self,from:old).notebook == nil)
    }
    @Test func cannotPublishWhenEditedLeadFails() async throws {
        let r = try await run(blocked:true)
        #expect(!r.unresolved.isEmpty)
        #expect(r.markdown.contains("暂缓交付"))
        #expect(!r.markdown.contains("货已齐，签字时间才影响这次交付。"))
    }
    @Test func titleAndEvidenceValidation() throws {
        #expect(throws:ResearchFailure.self) { try Pipeline.checkHeadings(["可交付","可交付。"]) }
        #expect(throws:ResearchFailure.self) { try Pipeline.checkHeadings(["值得重视的条件"]) }
        let rows = try JSONDecoder().decode([Pipeline.Statement].self,from:Data(#"[{"kind":"假设","text":"模拟提前三天","evidence":[4]}]"#.utf8))
        #expect(throws:ResearchFailure.self) { try Pipeline.checkParagraphs(rows,allowed:[1,2]) }
    }
}

extension ResearchDeliveryTests {
    @Test func unresolvedInstructionSurvivesPrematurePublish() async throws {
        let engine = Pipeline(question:"验收",corpus:try .init([.init(title:"日志",paragraphs:["设备已齐，等待许可。","周五许可生效。"])]),limit:40,tracking:true)
        var checks = 0
        let report = try await engine.runTeam(.init(research:"r",author:"w",critic:"c",editor:"e"),send:{ model,step in
            switch step.stage {
            case .review:
                return #"[{"id":"C1.1","verdict":"pass","reason":"到货记录有效"},{"id":"C2.1","verdict":"revise","reason":"许可日期存疑"}]"#
            case .adjudicate where step.prompt.contains("裁决每条异议"):
                return #"[{"id":"C2.1","action":"reject","reason":"主编认为日期无误，直接发表"}]"#
            case .recheck:
                checks += 1
                #expect(step.context.contains("周五许可生效"))
                return #"[{"id":"C2.1","verdict":"revise","reason":"仍待核验"}]"#
            case .crossCheck:
                #expect(!step.context.contains("C2.1"))
                return #"{"status":"hold","reason":"剩余章节无法独立成立","chapters":[]}"#
            default: return try Self.answer(model,step)
            }
        })
        #expect(checks == 1)
        #expect(report.versions?.current?.status == .draft)
        #expect(report.versions?.issues.first?.closed == false)
        #expect(!report.unresolved.isEmpty)
        #expect(report.notebook?.contains("仍待核验") == true)
    }
}
