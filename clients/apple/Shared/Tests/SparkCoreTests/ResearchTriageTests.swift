import Testing
@testable import SparkCore

struct ResearchTriageTests {
    @Test func triageIsSeparatedFromQuotations() throws {
        let input = String(repeating:"A",count:3200)
        let corpus = try ResearchCorpus([.init(title:"a",paragraphs:[input,"original"],assessments:[1:"转述"])])
        let fragments = corpus.batches.flatMap { $0 }
        #expect(fragments.count == 3)
        #expect(fragments[0].citation.contains("非原文"))
        #expect(fragments[0].citation.contains("转述"))
        #expect(!fragments[0].text.contains("转述"))
        #expect(fragments[1].assessment == nil)
        #expect(fragments[2].citation == "[E3] 资料1《a》第2段：original")
    }
    @Test func sameSourceDoesNotBecomeIndependentWhenRelabelled() throws {
        let corpus = try ResearchCorpus([.init(title:"a",paragraphs:["original"],assessments:[1:"作者陈述"]),
                                         .init(title:"b",paragraphs:["original"],assessments:[1:"原始实验"])])
        #expect(corpus.duplicates == [2:1])
        #expect(corpus.batches.flatMap { $0 }.count == 1)
    }
}

extension ResearchTriageTests {
    @Test func scenarioSharesDoNotEstablishEventProbability() {
        let evidence = ["69% 的情景中该指数超过阈值。"]
        #expect(ResearchCalculation.probabilityIssue("有69%的概率越过阈值。",evidence:evidence) != nil)
        #expect(ResearchCalculation.probabilityIssue("概率约为 69％。",evidence:["in 69 percent of the cases we examine."]) != nil)
        #expect(ResearchCalculation.probabilityIssue("所考察的情景中有69%通过。",evidence:evidence) == nil)
        #expect(ResearchCalculation.probabilityIssue("这不代表69%的概率。",evidence:evidence) == nil)
        #expect(ResearchCalculation.probabilityIssue("概率为9%。",evidence:evidence) == nil)
        #expect(ResearchCalculation.probabilityIssue("概率为69%。",evidence:evidence+["另有独立研究给出69%的概率。"]) == nil)
    }
}

extension ResearchVersionsTests {
    @Test func editorCanOverruleUniformSelfApprovalAndCheckTheRepair() async throws {
        let team = Engine.Team(research:"local",author:"local",critic:"local",editor:"editor")
        var rounds = 0, rereads = 0
        let report = try await engine().runTeam(team,send:{ model,req in
            if req.stage == .review {
                if req.prompt.contains("脱离编辑记录核对成稿") {
                    rereads += 1
                    #expect(!req.context.contains("C2.1"))
                    #expect(!req.context.contains("补引后有依据"))
                    #expect(req.context.contains("来源为青山"))
                    return #"[{"id":"C1.1","verdict":"pass","reason":"实际引用给出了日期"}]"#
                }
                return #"[{"id":"C1.1","verdict":"pass","reason":"自评通过"},{"id":"C2.1","verdict":"pass","reason":"自评通过"}]"#
            }
            if req.stage == .adjudicate && req.prompt.contains("逐条独立核查") {
                #expect(model == "editor")
                #expect(!req.context.contains("自评通过"))
                rounds += 1
                if rounds == 1 {
                    #expect(!req.context.contains("来源为青山"))
                    return #"[{"id":"C1.1","verdict":"revise","reason":"单引 E1 没有日期"},{"id":"C2.1","verdict":"pass","reason":"有据"}]"#
                }
                #expect(req.context.contains("来源为青山"))
                return #"[{"id":"C1.1","verdict":"pass","reason":"补引后有依据"}]"#
            }
            return try reply(req)
        })
        #expect(rounds == 2)
        #expect(rereads == 1)
        #expect(report.versions?.current?.status == .published)
        #expect(report.versions?.issues.first?.closed == true)
        #expect(report.versions?.issues.first?.objection.contains("主编复核") == true)
        #expect(report.versions?.current?.sections.first?.items.first?.evidence == [1,2])
    }
}

extension ResearchTriageTests {
    @MainActor @Test func laterChapterGetsUnseenEvidenceWithoutLosingAssignedText() throws {
        let corpus = try ResearchCorpus([.init(title:"例",paragraphs:["甲","乙","丙","丁"])])
        let originals = Dictionary(uniqueKeysWithValues:corpus.batches.flatMap { $0 }.map { ($0.id,$0) })
        let sources = ResearchPipeline.Sources(originals:originals,bank:[1,2,3,4])
        let room = sources.text([1,2,3]).count + 1
        let a = try sources.writingEvidence(priority:[2],shown:[],room:room)
        let b = try sources.writingEvidence(priority:[3],shown:Set(a),room:room)
        #expect(a == [2,1,3])
        #expect(b == [3,4,1])
        #expect(Set(a+b).count == 4)
    }
}
