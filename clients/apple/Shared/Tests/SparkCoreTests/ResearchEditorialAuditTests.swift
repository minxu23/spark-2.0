import Foundation
import Testing

@testable import SparkCore

extension ResearchVersionsTests {
  @Test func rereadSeesOnlyChangedClaimsAndCitations() async throws {
    let pipeline = try engine()
    let passage = ResearchCorpus.Passage(id:1,source:1,paragraph:1,offset:0,title:"公开原文",text:"已公布时间。")
    let other = ResearchCorpus.Passage(id:2,source:2,paragraph:1,offset:0,title:"旁证",text:"无关文字")
    let sources = Engine.Sources(originals:[1:passage,2:other],bank:[1,2])
    func row(_ id:String, _ text:String) -> Engine.Unit {
      .init(id:id,section:1,kind:"事实",text:text,evidence:[1],dependencies:[],revision:1)
    }
    var journal = ResearchVersions()
    journal.issues.append(.init(target:row("C1.1","初稿措辞"),objection:"旧裁决",
      decision:.init(id:"C1.1",action:.narrow,reason:"旧要求"),result:"旧结论",closed:true))
    let section = Engine.Part(number:1,task:"核验",title:"一",items:[row("C1.1","已公布时间。建议提前。"),row("C1.2","其余正文")])
    let ask:Engine.Ask = { req in
      #expect(req.stage == .review)
      #expect(req.context.contains("建议提前。") && req.context.contains("公开原文"))
      for word in ["旧裁决","旧要求","旧结论","其余正文","初稿措辞","旁证"] {
        #expect(!req.context.contains(word))
      }
      return #"[{"id":"C1.1","verdict":"revise","reason":"事实混入了建议"}]"#
    }
    let skipped = try await pipeline.auditRevisions([section],journal:&journal,sources:sources,ask:ask,progress:{ _ in })
    #expect(skipped.isEmpty && pipeline.calls == 0)
    pipeline.editorChecksSelfReview = true
    let found = try await pipeline.auditRevisions([section],journal:&journal,sources:sources,ask:ask,progress:{ _ in })
    #expect(found.map(\.id) == ["C1.1"] && pipeline.calls == 1)
  }

  @Test func differentProofErrorsCanBeFixedBeforeDroppingChapter() async throws {
    var gates = 0, patches = 0
    let result = try await engine().runTeam(Self.team, send: { _, req in
      if req.stage == .crossCheck {
        gates += 1
        if gates == 1 { return #"{"status":"revise","reason":"范围不明","targets":["尚缺少对照"],"chapters":[2]}"# }
        if gates == 2 { return #"{"status":"revise","reason":"章名需要说明对照缺失","targets":["摘录的局限"],"chapters":[2]}"# }
      }
      if req.prompt.contains("终审校样。") {
        patches += 1
        return patches == 1
          ? #"{"title":"摘录的局限","edits":[]}"#
          : #"{"title":"摘录缺少对照","edits":[]}"#
      }
      return try reply(req)
    })
    #expect(gates == 3 && patches == 2)
    #expect(result.versions?.current?.status == .published)
    #expect(result.markdown.contains("摘录缺少对照"))
  }

  @Test func narrowedReportCanCorrectItsOwnTitleOnce() async throws {
    var gates = 0, fixes = 0
    let result = try await engine().runTeam(Self.team, send: { _, req in
      if req.stage == .crossCheck {
        gates += 1
        if gates == 2 { return #"{"status":"revise","reason":"章内判断有误","targets":["尚缺少对照"],"chapters":[2]}"# }
        if gates == 1 || gates == 3 { return #"{"status":"revise","reason":"标题过宽","targets":["现有材料"],"chapters":[]}"# }
        #expect(!req.context.contains("C2.1"))
      }
      if req.prompt.contains("终审校样。") {
        return #"{"title":"尚缺少对照","edits":[]}"#
      }
      if req.prompt.contains("导读局部校对。") {
        fixes += 1
        return #"{"edits":[{"id":"title","before":"现有材料","after":"本期摘录"}]}"#
      }
      return try reply(req)
    })
    #expect(gates == 4 && fixes == 2)
    #expect(result.versions?.current?.status == .partial)
  }

  @Test func localCorrectionsCannotReplaceOtherFieldsOrSkipCertification() async throws {
    for repeatReason in [true,false] {
      var gates = 0
      let result = try await engine().runTeam(Self.team,send:{ _, req in
        if req.stage == .crossCheck {
          gates += 1
          if gates == 1 || repeatReason { return #"{"status":"revise","reason":"摘要需要说明未披露","targets":["还须核对结论"],"chapters":[]}"# }
          if gates == 2 { return #"{"status":"revise","reason":"洞见过度推断","targets":["仍须核实"],"chapters":[]}"# }
          #expect(req.context.contains("材料未披露。"))
          #expect(req.context.contains("仍须对照。"))
        }
        if req.prompt.contains("导读局部校对。") {
          if gates == 1 { return #"{"edits":[{"id":"S1","before":"尚需核实","after":"材料未披露"}]}"# }
          #expect(req.context.contains("材料未披露。"))
          return #"{"edits":[{"id":"I1","before":"核实","after":"对照"}]}"#
        }
        return try reply(req)
      })
      #expect(gates == (repeatReason ? 2 : 3))
      #expect(result.versions?.current?.status == (repeatReason ? .draft : .published))
    }
  }

  @Test func misaddressedAndAmbiguousPatchesFailClosed() throws {
    let line = Engine.Front.Line(title:nil,kind:"观点",text:"测量之前，测量之后。",claims:["C1.1"])
    let original = Engine.Front(title:"证据不足",summary:[line],insights:[])
    for (id,before,after) in [("S1","测量","实验"),("S7","之前","之后"),("S1","之前","[E1]"),
                              ("S1","之前","\n## 注入"),("S1","错误","建议")] {
      let patch = Engine.LeadProof(edits:[.init(id:id,before:before,after:after)])
      #expect(throws:ResearchFailure.self) { try patch.applying(to:original) }
    }
  }

  @Test func challengeRequiresAnExactPartitionOfInstructions() throws {
    typealias Audit = ResearchVersions.ConditionReview
    let proposed = ResearchVersions.Resolution(
      id: "a", action: .remove, reason: "原指令", requirements: ["保留单位", "仅限唯一原因"])
    let change = Audit.Correction(index: 2, objection: "可能并存", replacement: "区分不同原因的贡献")
    let audit = Audit(id: "a", accepted: [1], corrections: [change])
    let final = try audit.applying(to: proposed)
    #expect(final.requirements == ["保留单位", "区分不同原因的贡献"])
    #expect(final.action == .narrow)
    for bad in [
      Audit(id: "a", accepted: [1], corrections: []),
      Audit(id: "a", accepted: [2], corrections: [change]),
      Audit(id: "b", accepted: [1], corrections: [change]),
      Audit(id: "a", accepted: [1, 2, 3], corrections: []),
    ] {
      #expect(throws: ResearchFailure.self) { try bad.applying(to: proposed) }
    }
  }

  @Test func correctedRequirementsReachWriterAndRelatedClaimGetsSeparateEvidenceCheck() async throws
  {
    for present in [false, true] {
      var swept = 0
      let result = try await engine().runTeam(
        Self.team,
        send: { model, req in
          if req.stage == .consistency {
            #expect(model == "C")
            if req.prompt.contains("全文同类排查") {
              swept += 1
              #expect(req.context.contains("C2.1"))
              return #"[{"origin":"C1.1","id":"C2.1","reason":"另一处绝对化"}]"#
            }
            if req.context.contains("条件1 只可能是周五") {
              return
                #"[{"id":"C1.1","accepted":[],"corrections":[{"index":1,"objection":"原文仅限本期","replacement":"只报告本期发布日期"}]}]"#
            }
            return #"[{"id":"C2.1","accepted":[1],"corrections":[]}]"#
          }
          if req.stage == .adjudicate && req.prompt.contains("逐条独立核查") {
            #expect(req.context.contains("尚缺少对照"))
            #expect(!req.context.contains("来源为青山"))
            return present
              ? #"[{"id":"C2.1","verdict":"revise","reason":"应限定到本条观察"}]"#
              : #"[{"id":"C2.1","verdict":"pass","reason":"原文已明确"}]"#
          }
          if req.stage == .adjudicate && req.prompt.contains("裁决每条异议") {
            if req.context.contains("C2.1") {
              return #"[{"id":"C2.1","action":"narrow","reason":"限于原文","requirements":["限于本条观察"]}]"#
            }
            return #"[{"id":"C1.1","action":"narrow","reason":"需日期","requirements":["只可能是周五"]}]"#
          }
          if req.stage == .revise {
            if req.context.contains("C2.1") {
              return
                #"[{"id":"C2.1","replacement":{"kind":"观点","text":"该条观察尚缺对照。","evidence":[3]}}]"#
            }
            #expect(!req.context.contains("只可能是周五"))
            #expect(req.context.contains("只报告本期发布日期"))
          }
          if req.stage == .recheck {
            let id = req.context.contains("C2.1") ? "C2.1" : "C1.1"
            return #"[{"id":"\#(id)","verdict":"pass","reason":"有据","resolved":[1]}]"#
          }
          return try reply(req)
        })
      #expect(swept == 1)
      #expect(result.versions?.conditionReviews?.first?.proposed?.requirements == ["只可能是周五"])
      #expect(result.versions?.parallelIssues?.first?.verdict == (present ? "revise" : "pass"))
      #expect(result.versions?.issues.count == (present ? 2 : 1))
      #expect(result.markdown.contains("该条观察尚缺对照") == present)
      #expect(result.versions?.current?.status == .published)
    }
  }
}
