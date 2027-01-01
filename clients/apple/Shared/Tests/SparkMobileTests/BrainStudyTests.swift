import Foundation
import SparkCore
import SwiftUI
import Testing
@testable import SparkMobile

@MainActor struct BrainStudyTests {
    @Test func explicitDraftResumesTheStepButCarriesNoGrants() throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let session = MobileSession(store:MemoryStore(),library:LocalLibrary(root))
        let episodes = try #require(session.episodes)
        var draft = ResearchDialogue()
        #expect(throws:ResearchFailure.self) { try episodes.saveStudyFrame(draft) }
        draft.question = "交付"
        draft.clarify = true
        draft.advance()
        draft.draft = "返工怎么计时"
        let saved = try episodes.saveStudyFrame(draft)
        #expect(try episodes.saveStudyFrame(draft).id == saved.id)
        #expect(try episodes.studyFrames().map(\.dialogue) == [draft])
        draft.advance()
        _ = try episodes.saveStudyFrame(draft)
        #expect(try episodes.studyFrames().count == 2)
    }

    @Test func restrictedMaterialCannotCrowdOutOrReappearAfterWithdrawal() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let library = LocalLibrary(root)
        let session = MobileSession(store:MemoryStore(),library:library,askModel:{ _ in
            Issue.record("查证操作发送了网络请求")
            throw URLError(.notConnectedToInternet)
        })
        let episodes = try #require(session.episodes)
        for n in 0..<16 {
            let id = "t\(n)"
            var entry = LocalLibrary.Entry(id:id,title:"同名实验",rev:1,created:1,updated:1,category:n == 1 ? "随手记" : "剪藏")
            if n >= 2 { entry.origin = "another-space" }
            try await library.seedStudy(entry,body:String(repeating:"待查数值。",count:n+1))
        }
        let samples = try await episodes.researchSamples("待查数值")
        #expect(samples.map(\.id) == ["t0"])
        let row = try #require(samples.first)
        #expect(await episodes.readableSample(row))
        let claim = ResearchArchive.Claim(id:"C1",chapter:"",paragraph:"【事实】待查数值 [E1]",pending:false)
        let corpus = try ResearchCorpus([.init(title:row.title,paragraphs:row.paragraphs)])
        let graph = try ResearchEvidence(corpus:corpus,sources:[row.source],claims:[claim])
        var saved = ResearchArchive(question:"核查",markdown:"报告",claims:[claim],baseline:[],
            inputs:.init(ids:[row.id],references:[],chapters:1,separate:false,parent:nil,tracking:true),evidence:graph)
        saved.excerpts = [.init(title:row.title,revision:row.revision,paragraphs:row.paragraphs)]
        try saved.save(in:root.appending(path:"Brain/Archives"))
        #expect(try await episodes.researchHistory().count == 1)
        #expect(try await episodes.sameTopic(saved.id,question:"核查").id == saved.id)
        await #expect(throws:ResearchFailure.self) { try await episodes.sameTopic(saved.id,question:"其他问题") }
        #expect(saved.excerpt(evidence:1)?.contains("待查数值") == true)
        let line = saved.readingLine("【事实】待查数值 [E1][E1][E2]")
        #expect(line.prose == "【事实】待查数值")
        #expect(line.references.map(\.id) == [1,2])
        #expect(line.references.first?.title == row.title)
        #expect(line.references.last?.title == nil)
        try await library.setArchived(row.id,true)
        #expect(await !episodes.readableReport(saved))
        await #expect(throws:ResearchFailure.self) { try await episodes.sameTopic(saved.id,question:"核查") }
        #expect(try await episodes.researchHistory().isEmpty)
        #expect(await !episodes.readableSample(row))
    }
}
private extension LocalLibrary {
    func seedStudy(_ entry: Entry, body:String) throws {
        _ = try all()
        try create(entry,body:body,files:[])
    }
}

extension BrainStudyTests {
    @Test func studyIsLibraryOwnedAndRechecksWithdrawalBeforeResuming() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let library = LocalLibrary(root)
        let world = World()
        let session = MobileSession(store:MemoryStore(),library:library,keys:Keys(),askModel:world.model)
        let episodes = try #require(session.episodes)
        let choice = ModelChoice(provider:.openRouter,model:"maker/test")
        #expect(episodes.assistant.save(choice,key:"synthetic") == nil)
        try await library.seedStudy(.init(id:"source",title:"记录",rev:1,created:1,updated:1,category:"剪藏"),body:"实验记录只发生于周五，缺少长期对照。")
        var plan = ResearchDialogue()
        plan.question = "实验记录"
        plan.advance()
        let samples = try await episodes.researchSamples(plan.question)
        #expect(samples.count == 1)
        if !episodes.studyModelAvailable {
            #expect(throws:ResearchFailure.self) { try episodes.startStudy(plan,samples:samples,model:choice,limit:16) }
            #expect(world.asked.isEmpty)
            return
        }
        world.answers { prompt in
            if prompt.contains("逐段质疑提纲") { return "[]" }
            if prompt.contains("研究主编。先选定") { return #"[{"title":"实验日期","task":"核对时间","evidence":[1]}]"# }
            if prompt.contains("分章撰写人员") { return #"{"title":"记录仅覆盖周五","rows":[{"kind":"事实","text":"实验记录只发生于周五。","evidence":[1]}]}"# }
            if prompt.contains("生成摘要人员") {
                return #"{"title":"记录不足以验证长期效果","summary":[{"kind":"事实","text":"记录仅有周五。","claims":["C1.1"]}],"insights":[{"title":"需要更长期对照","kind":"观点","text":"应补充其他日期。","claims":["C1.1"]}]}"#
            }
            if prompt.contains("核验原文和推论人员") { throw URLError(.timedOut) }
            return #"["周五的记录 E1"]"#
        }
        _ = try episodes.startStudy(plan,samples:samples,model:choice,limit:16)
        #expect(throws:ResearchFailure.self) { try episodes.startStudy(plan,samples:samples,model:choice,limit:16) }
        let run = try #require(episodes.study)
        await run.wait()
        #expect(run.stream?.draft?.status == .draft)
        #expect(run.archiveID == nil && !run.running && run.failure != nil)
        #expect(try await episodes.researchHistory().isEmpty)
        #expect(await run.readable(in:episodes))
        let requestCount = world.asked.count
        let restored = try await episodes.previewStudy(plan,samples:samples,model:choice,limit:16,grouped:false)
        let second = try await episodes.previewStudy(plan,samples:samples,model:choice,limit:16,grouped:false)
        #expect(restored === run && second === restored)
        #expect(restored.stream?.draft?.markdown == run.stream?.draft?.markdown)
        #expect(world.asked.count == requestCount && !restored.running)
        try await library.setArchived("source",true)
        #expect(await !restored.readable(in:episodes))
        try episodes.resumeStudy(restored,limit:24)
        await restored.wait()
        #expect(world.asked.count == requestCount && restored.stream == nil)
    }

    @Test func topicPageExposesAtomicConfidenceGradeAndCounterAnchors() throws {
        let versionJSON = """
        {
          "versions": [
            {
              "status": "正式报告",
              "markdown": "report",
              "lead": [],
              "pending": [],
              "sections": [
                {
                  "number": 1,
                  "task": "能效",
                  "title": "冷链实测",
                  "items": [
                    {
                      "id": "C1.1", "section": 1, "kind": "事实", "text": "冷链稳态能效提升 18%。",
                      "evidence": [1], "dependencies": [], "revision": 1,
                      "observations": ["冷链稳态能效提升 18%。"], "analysis": "稳态实验室结果",
                      "anchors": [{"passage": 1, "sentence": 1}],
                      "confidence": "已核实"
                    },
                    {
                      "id": "C1.2", "section": 1, "kind": "观点", "text": "该方案在夏季中转也能维持 18% 节能。",
                      "evidence": [1], "dependencies": ["C1.1"], "revision": 1,
                      "observations": ["中转装卸损耗率为 6.5%。"], "analysis": "受中转断链限制",
                      "anchors": [{"passage": 1, "sentence": 1}],
                      "counterAnchors": [{"passage": 2, "sentence": 1}],
                      "confidence": "存在未决反证"
                    }
                  ]
                }
              ]
            }
          ],
          "issues": [],
          "log": [],
          "sourceKeys": []
        }
        """
        let versions = try JSONDecoder().decode(ResearchVersions.self, from: Data(versionJSON.utf8))
        let corpus = try ResearchCorpus([
            .init(title: "实验室报告", paragraphs: ["冷链稳态能效提升 18%。"]),
            .init(title: "中转记录", paragraphs: ["夏季中转装卸断链损耗率为 6.5%。"])
        ])
        let claims = [
            ResearchArchive.Claim(id: "C1.1", chapter: "冷链实测", paragraph: "【事实】冷链稳态能效提升 18%。 [E1]", pending: false),
            ResearchArchive.Claim(id: "C1.2", chapter: "冷链实测", paragraph: "【观点】该方案在夏季中转也能维持 18% 节能。 [E1]（存在未决反证：[E2]）", pending: false)
        ]
        let sources: [ResearchEvidence.Source] = [
            .init(id: "lab", carrier: nil, paragraphs: ["冷链稳态能效提升 18%。"]),
            .init(id: "field", carrier: nil, paragraphs: ["夏季中转装卸断链损耗率为 6.5%。"])
        ]
        let graph = try ResearchEvidence(corpus: corpus, sources: sources, claims: claims)
        let archive = ResearchArchive(
            question: "冷链能效", markdown: "report", claims: claims, baseline: [],
            inputs: .init(ids: ["lab", "field"], references: [], chapters: 1, separate: false, parent: nil, tracking: true),
            versions: versions, evidence: graph
        )
        let page = try #require(BrainTopicPage(viewing: archive.id, confirmed: archive.id, readable: [archive]))
        #expect(page.entries.count == 2)
        #expect(page.entries[0].confidence == .verified)
        #expect(page.entries[0].counterAnchors == nil)
        #expect(page.entries[1].confidence == .contested)
        #expect(page.entries[1].counterAnchors == [.init(passage: 2, sentence: 1)])
        let view = TopicEvidenceView(page, visit: { _ in }, source: { _ in EmptyView() }, reading: { _ in EmptyView() })
        _ = view.body
    }
}
