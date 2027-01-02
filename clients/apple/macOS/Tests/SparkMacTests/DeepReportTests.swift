import Foundation
import SparkCore
import Testing
@testable import SparkMac

@MainActor struct DeepReportTests {
    private typealias Pipeline = ResearchPipeline
    private func corpus() throws -> ResearchCorpus {
        try ResearchCorpus([.init(title:"机房", paragraphs:["投运时间有争议。","五月十四日验收。"])])
    }
    private func fixture(_ input: Pipeline.Request) -> String {
        switch input.stage {
        case .plan: return #"["工期","反例"]"#
        case .read: return #"[{"id":2,"quote":"五月十四日验收。","chapters":[1,2]}]"#
        case .write: return "初稿 [E1]"
        case .challenge: return "核对适用范围"
        case .review: return #"{"status":"revise","reason":"需要限定本项目"}"#
        case .revise: return "只限本项目 [E1]"
        case .consistency, .adjudicate, .recheck, .crossCheck: return #"{"status":"pass","reason":"仅限本项目"}"#
        case .insights: return "洞见 [E1]"
        case .summary: return "摘要 [E1]"
        }
    }

    @Test func crossChapterReviewFindsBuriedContradiction() async throws {
        for accepted in [true, false] {
            let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32)
            var repairs = 0
            let report = try await engine.run { request in
                switch request.stage {
                case .write:
                    return request.context.contains("当前章节 2") ? "不限制 [E1]\n实际为零 [E1]" : "节省三天 [E1]"
                case .review: return #"{"status":"pass","reason":"初审通过"}"#
                case .consistency where request.context.contains("仅审查本章《反例》"):
                    #expect(request.context.contains("节省三天"))
                    #expect(request.context.contains("实际为零"))
                    return #"{"status":"revise","reason":"末段矛盾"}"#
                case .revise:
                    repairs += 1
                    return "仅限归档 [E1]"
                case .recheck where !accepted:
                    #expect(!request.context.contains("末段矛盾"))
                    return #"{"status":"unresolved","reason":"不足"}"#
                case .summary, .insights:
                    #expect(accepted)
                    #expect(request.context.contains("仅限归档") == accepted)
                default: break
                }
                return fixture(request)
            }
            #expect(repairs == 1)
            #expect(!report.markdown.contains("实际为零"))
            if !accepted { #expect(report.markdown.contains("仅列出已核验章节的首段。\n\n节省三天")) }
            #expect(report.unresolved.isEmpty == accepted)
        }
    }

    @Test func coversNinthDocumentAndOverlappingPassages() throws {
        var inputs = (1...8).map { ResearchCorpus.Source(title: "第\($0)篇", paragraphs: ["记录\($0)"]) }
        let long = String(repeating:"甲",count:2398) + "联锁限制最终投产。" + String(repeating:"乙",count:18000)
        inputs += [.init(title:"第九篇",paragraphs:[long]),.init(title:"转载",paragraphs:[long]),
                   .init(title:"空",paragraphs:[])]
        let data = try ResearchCorpus(inputs)
        #expect(data.batches.count > 1)
        #expect(data.duplicates == [10:9])
        #expect(data.empty == [11])
        let passages = data.batches.flatMap { $0 }.filter { $0.source == 9 }
        #expect(passages.contains { $0.text.contains("联锁限制最终投产。") })
        #expect(passages.last.map { $0.offset+$0.text.count } == long.count)
    }

    @Test func independentReviewAndAssembly() async throws {
        let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32)
        var requests = [Pipeline.Request]()
        let report = try await engine.run { input in
            requests.append(input)
            return fixture(input)
        }
        #expect(requests.filter { $0.stage == .write }.count == 2)
        #expect(requests.filter { $0.stage == .recheck }.count == 2)
        #expect(requests.filter { $0.stage == .challenge }.allSatisfy { !$0.context.contains("初稿") })
        #expect(requests.suffix(3).map(\.stage) == [.insights,.summary,.crossCheck])
        #expect(report.markdown.contains("第2段：五月十四日验收。"))
        #expect(!report.markdown.contains("初稿"))
        #expect(report.citedSources == [1])
        #expect(report.unresolved.isEmpty)
    }

    @Test func forgedQuotesAndReferencesFailClosed() async throws {
        for stage in [Pipeline.Stage.read,.write,.summary] {
            let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32)
            var rejected = 0
            do {
                _ = try await engine.run { input in
                    if input.stage == stage {
                        rejected += 1
                        return stage == .read ? #"[{"id":2,"quote":"伪造日期","chapters":[1]}]"# : "无效 [E999]"
                    }
                    return fixture(input)
                }
                Issue.record("错误引文通过")
            } catch is ResearchFailure {}
            #expect(rejected == 2)
        }
    }

    @Test func unresolvedReviewExcludesClaims() async throws {
        for stage in [Pipeline.Stage.recheck,.crossCheck] {
            let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32)
            let report = try await engine.run { input in
                if input.stage == stage { return #"{"status":"revise","reason":"仍有矛盾"}"# }
                return fixture(input)
            }
            #expect(!report.unresolved.isEmpty)
            #expect(!report.markdown.contains("摘要 [E1]"))
            if stage == .recheck { #expect(!report.markdown.contains("只限本项目 [E1]")) }
        }
    }

    @Test func resumeChargesOnlyNewCallsAndCancellationStops() async throws {
        let engine = Pipeline(question:"验收",corpus:try corpus(),limit:4)
        var calls = [Pipeline.Stage]()
        let ask: Pipeline.Ask = { request in
            calls.append(request.stage)
            return fixture(request)
        }
        do {
            _ = try await engine.run(ask: ask)
            Issue.record("超出预算仍继续")
        } catch is ResearchFailure {}
        #expect(calls.count == 4)
        engine.setLimit(32)
        _ = try await engine.run(ask: ask)
        #expect(calls.filter { $0 == .read }.count == 1)
        #expect(engine.calls == calls.count)
        let other = Pipeline(question:"验收",corpus:try corpus(),limit:32)
        let task = Task { try await other.run { req in
            withUnsafeCurrentTask { $0?.cancel() }
            return fixture(req)
        } }
        do {
            _ = try await task.value
            Issue.record("取消后仍交付报告")
        } catch is CancellationError {}
        #expect(other.calls == 1)
    }

    @Test func deepScopeAllowsManyButRejectsSelectionAndRouteChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("deep-\(UUID())")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let items = (1...12).map { n in
            var a = Article(id:"a\(n)",kind:"信息",source:"测试",title:"机房",summary:"",sections:["内容\(n)"])
            a.documents = [.init(path:"Spark/信息/\(n).md", markdown:a.sections[0])]
            return a
        }
        let defaults = try #require(UserDefaults(suiteName:testSuite("DeepReport.\(UUID())")))
        let ws = Workspace(local: LocalLibrary(location:try LibraryLocation(root), articles:items, skipped:0), defaults:defaults)
        let jobs = try #require(ws.jobs)
        jobs.setProvider(.router,for:.report)
        jobs.setModel("mock",for:.report)
        let ids = items.map(\.id)
        ws.selection = Set(ids)
        let approval = try #require(DeepReportScope.capture(ws, jobs:jobs, question:"验收",ids:ids,separateReviewer:false))
        try approval.validate(ws,jobs:jobs)
        jobs.setProvider(.router,for:.summary)
        jobs.setModel("reserve",for:.summary)
        let backup = try #require(DeepReportScope.capture(ws,jobs:jobs,question:"验收",ids:ids,separateReviewer:false,standbyRole:.summary))
        #expect(backup.allowed)
        try backup.validate(ws,jobs:jobs)
        jobs.setModel("mock",for:.summary)
        #expect(throws: ResearchFailure.self) { try backup.validate(ws,jobs:jobs) }
        let duplicate = try #require(DeepReportScope.capture(ws,jobs:jobs,question:"验收",ids:ids,separateReviewer:false,standbyRole:.summary))
        #expect(!duplicate.allowed)
        ws.selection.remove(ids[0])
        #expect(throws: ResearchFailure.self) { try approval.validate(ws,jobs:jobs) }
        ws.selection = Set(ids)
        jobs.setModel("new",for:.report)
        #expect(throws: ResearchFailure.self) { try approval.validate(ws,jobs:jobs) }
    }

    @Test func adversarialSearchRecoversMissedEvidenceWithoutNewScope() async throws {
        let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32)
        var returned = false
        let report = try await engine.run { input in
            if input.stage == .review && !returned {
                return #"{"status":"revise","reason":"遗漏争议","search":["争议"]}"#
            }
            if input.stage == .revise && !returned && input.context.contains("投运时间有争议。") {
                returned = true
                return "投运时间待核实 [E2]"
            }
            if input.stage == .insights || input.stage == .summary {
                return input.stage == .summary ? "验收有争议 [E1] [E2]" : "核实日期 [E1] [E2]"
            }
            return fixture(input)
        }
        #expect(returned)
        #expect(report.markdown.contains("第1段：投运时间有争议。"))
        #expect(report.markdown.contains("新增原文 1 条"))
    }

    @Test func longTextAndMoreThanEightSourcesReachActualReadCalls() async throws {
        var inputs = (1...8).map { ResearchCorpus.Source(title: "快讯", paragraphs: ["转载第\($0)篇"]) }
        inputs.append(.init(title:"第九篇", paragraphs:[String(repeating:"甲",count:3000)+"五月十四日验收。"+String(repeating:"乙",count:12000)]))
        let engine = Pipeline(question:"验收",corpus:try ResearchCorpus(inputs),limit:32)
        var reads = 0
        let report = try await engine.run { input in
            if input.stage == .read {
                reads += 1
                if input.context.contains("五月十四日验收。") {
                    return #"[{"id":10,"quote":"五月十四日验收。","chapters":[1,2]}]"#
                }
                return "[]"
            }
            return fixture(input)
        }
        #expect(reads > 1)
        #expect(report.citedSources == [9])
    }

    @Test func numericBaselineSurvivesWhenReaderMissesIt() async throws {
        let input = ResearchCorpus.Source(title:"进度", paragraphs:["5 月 17 日送电，5 月 23 日上线。","五月十四日验收。"])
        let engine = Pipeline(question:"验收",corpus:try ResearchCorpus([input]),limit:32)
        var found = false
        _ = try await engine.run { req in
            if req.stage == .write { found = req.context.contains("5 月 17 日送电") }
            return fixture(req)
        }
        #expect(found)
    }

    @Test func checksDeclaredArithmeticAndRejectsInvalidValues() throws {
        try ResearchCalculation.validate("上限 ⟦17 - 14 = 3⟧ 天。⟦0.1 + 0.2 = 0.3⟧")
        for invalid in ["⟦17 - 14 = 6⟧","⟦1 / 0 = 1⟧","⟦2 ^ 8 = 256⟧","⟦1 + 1 = 2","⟦nan + 1 = 1⟧"] {
            #expect(throws: ResearchFailure.self) { try ResearchCalculation.validate(invalid) }
        }
    }

    @Test func failedSynthesisGetsOneBoundedRevision() async throws {
        let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32)
        var passes = 0
        let report = try await engine.run { input in
            if input.stage == .crossCheck {
                passes += 1
                if passes == 1 { return #"{"status":"revise","reason":"加入限定条件"}"# }
            }
            if input.stage == .summary && input.context.contains("加入限定条件") {
                return "仅在模拟下成立 [E1]"
            }
            return fixture(input)
        }
        #expect(passes == 2)
        #expect(report.markdown.contains("仅在模拟下成立"))
    }

    @Test func adjudicatorCanRejectAnUnsupportedObjection() async throws {
        let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32)
        var rulings = 0
        let report = try await engine.run { input in
            if input.stage == .recheck {
                return #"{"status":"unresolved","reason":"理论上限不等于实测"}"#
            }
            if input.stage == .adjudicate {
                rulings += 1
                #expect(input.context.contains("理论上限"))
                #expect(!input.context.contains("初稿"))
            }
            return fixture(input)
        }
        #expect(rulings == 2)
        #expect(report.unresolved.isEmpty)
    }

    @Test func retriesTruncatedOutputOnceWithoutRetryingOtherTransportErrors() async throws {
        let engine = Pipeline(question:"验收", corpus:try corpus(),limit:32)
        var attempts = 0
        _ = try await engine.run { request in
            if request.stage == .write {
                attempts += 1
                if attempts == 1 { throw Pipeline.OutputTruncated() }
                if attempts == 2 { #expect(request.prompt.contains("精简版")) }
            }
            return fixture(request)
        }
        #expect(attempts == 3)
        let offline = Pipeline(question:"验收", corpus:try corpus(),limit:32)
        do {
            _ = try await offline.run { _ in throw URLError(.notConnectedToInternet) }
            Issue.record("离线仍成功")
        } catch is URLError {}
        #expect(offline.calls == 1)
    }

    @Test func structuredParagraphsAreAssembledWithVerifiedReferences() async throws {
        let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32,chapterLimit:2)
        var rejected = false
        let report = try await engine.run { request in
            switch request.stage {
            case .summary: return #"[{"text":"核验日期","evidence":[1]}]"#
            case .write, .revise, .insights:
                if !rejected {
                    rejected = true
                    return #"[{"text":"无出处","evidence":[]}]"#
                }
                return #"[{"text":"验收的日期","evidence":[1]},{"text":"证据边界","evidence":[1]}]"#
            default: return fixture(request)
            }
        }
        #expect(report.markdown.contains("验收的日期 [E1]\n\n证据边界 [E1]"))
        #expect(!report.markdown.contains("无出处"))
    }

    @Test func repeatedInsightsCannotPassAsSummary() async throws {
        let engine = Pipeline(question:"验收",corpus:try corpus(),limit:32)
        var attempts = 0
        let report = try await engine.run { step in
            if step.stage == .summary {
                attempts += 1
                #expect(!step.context.contains("洞见 [E1]"))
                if attempts == 1 { return "洞见 [E1]" }
            }
            return fixture(step)
        }
        #expect(attempts == 2)
        #expect(report.markdown.contains("摘要 [E1]"))
    }

    @Test func cloudTruncationIsDetected() throws {
        let data = Data(#"{"choices":[{"finish_reason":"length","message":{"content":"不完整"}}]}"#.utf8)
        #expect(throws: Pipeline.OutputTruncated.self) { try ModelService.router.parse(data,requireComplete:true) }
        #expect(try ModelService.router.parse(data) == "不完整")
    }
}
