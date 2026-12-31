import Foundation
import Testing

@testable import SparkMac

struct ResearchInvestigationTests {
  typealias R = ResearchRetrieval
  func makeIndex() async throws -> ResearchIndex {
    let s = ResearchRetrievalTests()
    var item = s.article(
      "log", "运行日志", String(repeating: "turbine power baseline 40 units. ", count: 10))
    item.sections += [
      String(repeating: "turbine control data 100. ", count: 14),
      String(repeating: "turbine shutdown time. ", count: 15),
    ]
    return try await ResearchIndex.build([
      item, s.article("independent", "独立复现", "falsification during storms"),
    ])
  }
  @Test func completePairSequenceAndBoundedSplit() async throws {
    #expect(R.directedPairs("[12,1],[3,2]") == [[12,1],[3,2]])
    #expect(R.directedPairs("[12,1],[3,") == nil)
    #expect(R.directedPairs("[[3,2]]\n[[1,2]]") == nil)
    #expect(R.directedPairs("推荐第1，2篇") == nil)
    let choices = try await R.nominate(["甲","乙","丙","丁"],start:1,topics:2,prompt:"选材",focus:"",ask:{ _,c in
      if c.contains("甲") && c.contains("丁") { return "格式不符" }
      return c.contains("甲") ? #"{"picks":[[1,1],[4,2]]}"# : "[3,2],[2,1]"
    })
    #expect(choices == [[1,1],[3,2]])
  }

  @Test func stableTopicPreviewsSurviveDifferentModelVocabulary() async throws {
    let factory = ResearchRetrievalTests()
    let index = try await ResearchIndex.build((1...9).map { n in
      factory.article("record\(n)", "turbine report \(n)", "Turbine sample number \(n)。shutdown under load。control during storms。")
    })
    func firstList(_ keyword:String) async throws -> [String] {
      actor Capture {
        var rows = [String]()
        func accept(_ text:String) {
          if rows.isEmpty { rows = text.components(separatedBy:"\n").filter { $0.contains("《") } }
        }
      }
      let listing = Capture()
      _ = try await R.investigate("turbine",index:index,coordinator:{ prompt,context in
        if prompt.contains("三个问题") {
          return #"[{"question":"实验条件","terms":["\#(keyword)"]},{"question":"何时成立","terms":["\#(keyword)"]}]"#
        }
        await listing.accept(context)
        return "[[1,1]]"
      },critic:{ prompt,_ in
        if prompt.contains("独立提出") { return #"[{"question":"怎样复现","terms":["sample"]}]"# }
        return "[[1,2]]"
      },questionRoutes:true,sectionRoutes:true,directed:true)
      return await listing.rows
    }
    let before = try await firstList("control"), after = try await firstList("shutdown")
    #expect(!before.isEmpty && before == after)
  }

  @Test func directedSearchFreezesTheQuestionAndRejectsForeignIDs() async throws {
    let index = try await makeIndex()
    let study = try await R.investigate("面向风场的turbine",index:index,coordinator:{ prompt,context in
      if prompt.contains("三个问题") {
        #expect(context == "面向风场的turbine")
        #expect(prompt.contains("「turbine」服务于「风场」"))
        return #"[{"question":"何时停机","terms":["shutdown"]},{"question":"如何对照","terms":["turbine"]}]"#
      }
      return "[[1,1],[1,2],[999,1],[1,123]]"
    },critic:{ prompt,context in
      if prompt.contains("独立提出") {
        #expect(!context.contains("运行日志"))
        return #"[{"question":"是否失效","terms":["falsification"]}]"#
      }
      return "[[1,2]]"
    },questionRoutes:true,sectionRoutes:true,directed:true)
    #expect(Set(study.records.map { $0.hit.article.id }).count == study.records.count)
    #expect(!study.records.isEmpty)
    #expect(study.records.allSatisfy { $0.windows.first == $0.hit.passage && $0.assessment.origin == .unverified })
    #expect(study.rounds.last?.missing == [1,2])
  }

  @Test func windowsIncludeDistinctPositionsInTheOriginal() async throws {
    let index = try await makeIndex()
    let hit = try #require(try await index.search("turbine", rerank: 0).first)
    let pieces = try R.windows(
      hit, query: "turbine", questions: [.init(question: "why", terms: ["control", "shutdown"])])
    #expect(Set(pieces.map(\.section)) == [1, 2, 3])
    for p in pieces {
      #expect(hit.article.sections[p.section - 1].dropFirst(p.offset).hasPrefix(p.text))
    }
  }

  @Test @MainActor func criticCannotSeeSelectionsAndCanFindOffTopicVocabulary() async throws {
    let index = try await makeIndex()
    var previews = [[String]]()
    let run = try await R.investigate(
      "turbine", index: index,
      coordinator: { prompt, context in
        if prompt.contains("分解成") {
          return #"[{"question":"实际发电效率是否提升","terms":["turbine"]}]"#
        }
        if prompt.contains("主题检索") {
          #expect(context.contains("片段2"))
          let part =
            context.components(separatedBy: "turbine power baseline").first?.components(
              separatedBy: "片段"
            ).last?.prefix(1) ?? "0"
          return
            #"{"picks":[{"id":1,"part":\#(part),"topic":1,"origin":"原始实验","quotes":["turbine power","baseline","40 units"],"sourceKey":"Lab A","direction":"支持","reason":"实测运行记录"}],"next":[]}"#
        }
        #expect(context.contains("falsification"))
        return
          #"{"picks":[{"id":1,"part":1,"topic":1,"origin":"作者陈述","direction":"边界","reason":"风暴期间失效","sourceKey":"Lab B"}],"next":[{"question":"何时","terms":["storm"]}]}"#
      },
      critic: { _, context in
        #expect(context == "Q1 实际发电效率是否提升")
        return #"[{"question":"是否失效","terms":["falsification"]}]"#
      }, previewSelection:{ plan, candidates in
        #expect(plan.map(\.question) == ["实际发电效率是否提升"])
        previews.append(candidates.map(\.hit.article.id))
      })
    #expect(previews == [[],["log"],["log","independent"]])
    #expect(run.rounds.count == 2)
    #expect(run.rounds.last?.missing == [])
    #expect(run.records.map(\.hit.article.id) == ["log", "independent"])
    #expect(run.records[0].hit.passage == run.records[0].windows[0])
    #expect(run.selection.decisions.first?.type == "原始实验 · 支持")
    #expect(run.selection.suggestions.count == 2)
  }

  @Test func opinionsAndRepeatedTermsCannotCloseTheEvidenceGap() async throws {
    let run = try await R.investigate(
      "turbine", index: makeIndex(),
      coordinator: { prompt, _ in
        if prompt.contains("分解成") {
          return #"[{"question":"效率","terms":["turbine"]}]"#
        }
        return
          #"{"picks":[{"id":1,"part":1,"topic":1,"origin":"观点","direction":"边界","reason":"评论"}],"next":[{"question":"重复","terms":["Turbine"]}]}"#
      }, critic: { _, _ in #"[{"question":"复查","terms":["falsification"]}]"# })
    #expect(run.stop == "没有新增检索方向")
    #expect(run.rounds.last?.missing == [1])
    #expect(run.summary.contains("Q1"))
  }

  @Test func repeatedDocumentKeepsOneRankedLeadAndAllItsWindows() async throws {
    let run = try await R.investigate(
      "turbine", index: makeIndex(),
      coordinator: { prompt, _ in
        if prompt.contains("分解成") { return #"[{"question":"效率","terms":["turbine"]}]"# }
        guard prompt.contains("主题检索") else { return #"{"picks":[],"next":[]}"# }
        return #"{"picks":[{"id":1,"part":2,"topic":1,"origin":"观点","direction":"边界","reason":"重点"},{"id":1,"part":1,"topic":1,"origin":"作者陈述","direction":"支持","reason":"补充"}],"next":[]}"#
      }, critic: { _, _ in #"[{"question":"复查","terms":["falsification"]}]"# })
    #expect(run.records.count == 1)
    let record = try #require(run.records.first)
    #expect(record.windows.count == 3)
    #expect(record.hit.passage == record.windows.first)
    #expect(record.assessment.part == 2)
    #expect(record.assessment.origin == .opinion)
    #expect(run.rounds.first?.nominated == ["log"])
    #expect(run.rounds.first?.added == 1)
    #expect(run.rounds.first?.missing == [1])
  }

  @Test func extraPickCannotHideAnInvalidPartOrAmbiguousAssessment() async throws {
    for part in [1, 4] {
      do {
        _ = try await R.investigate(
          "turbine", index: makeIndex(),
          coordinator: { prompt, _ in
            if prompt.contains("分解成") { return #"[{"question":"效率","terms":["turbine"]}]"# }
            return #"{"picks":[{"id":1,"part":1,"topic":1,"origin":"观点","direction":"支持","reason":"有效"},{"id":1,"part":\#(part),"topic":1,"origin":"作者陈述","direction":"反证","reason":"冲突或越界"}],"next":[]}"#
          }, critic: { _, _ in #"[{"question":"复查","terms":["falsification"]}]"# })
        Issue.record("重复条目的冲突或无效编号被忽略")
      } catch is LibraryWriter.Failure {}
    }
  }

  @Test func rejectInventedPassageNumber() async throws {
    do {
      _ = try await R.investigate(
        "turbine", index: makeIndex(),
        coordinator: { prompt, _ in
          if prompt.contains("分解成") { return #"[{"question":"变化","terms":["turbine"]}]"# }
          return
            #"{"picks":[{"id":1,"part":4,"topic":1,"origin":"原始实验","direction":"支持","reason":"不存在"}],"next":[]}"#
        }, critic: { _, _ in #"[{"question":"失败","terms":["falsification"]}]"# })
      Issue.record("不存在的片段被采用")
    } catch is LibraryWriter.Failure {}
  }
}

extension ResearchInvestigationTests {
  @Test func unsupportedExperimentsAndCounterexamplesAreDowngraded() {
    let text = "We predict acceleration in several simulated scenarios."
    let p = ResearchIndex.Passage(section: 1, offset: 0, endSection: 1, text: text)
    var a = R.Appraisal(
      id: 1, part: 1, topic: 1, origin: .experiment, direction: .negative,
      reason: "推算结果", quotes: ["We predict", "不存在的比较基线", "several simulated scenarios"])
    #expect(a.grounded(in: p).origin == .unverified)
    #expect(a.grounded(in: p).direction == .boundary)
    a.quotes = ["We predict", "We predict", "We predict"]
    #expect(a.grounded(in: p).origin == .unverified)
  }

  @Test func translationDoesNotCloseGapAsIndependentSource() async throws {
    let index = try await makeIndex()
    let hit = try #require(try await index.search("turbine", rerank: 0).first)
    let second = try #require(try await index.search("falsification", rerank: 0).first)
    let a = R.Appraisal(
      id: 1, part: 1, topic: 1, origin: .experiment, direction: .positive, reason: "结果",
      sourceKey: "Team A 2025")
    let b = R.Appraisal(
      id: 2, part: 1, topic: 1, origin: .statement, direction: .boundary, reason: "译文",
      sourceKey: "team-A-2025")
    let rows = [
      R.Record(hit: hit, windows: [hit.passage], assessment: a, round: 1),
      R.Record(hit: second, windows: [second.passage], assessment: b, round: 2),
    ]
    #expect(R.missing(rows, count: 1) == [1])
  }
}

extension ResearchInvestigationTests {
  @Test func crossRoundFilterRetainsVerbatimLeadsWithoutOldJudgments() async throws {
    let s = ResearchRetrievalTests()
    let docs = (1...12).map { i in
      s.article(
        "log-\(i)", "turbine \(i)", "turbine \(i) power loss and baseline over a long observation")
    }
    let run = try await R.investigate(
      "turbine", index: ResearchIndex.build(docs),
      coordinator: { prompt, context in
        if prompt.contains("分解成") { return #"[{"question":"运行","terms":["turbine"]}]"# }
        if prompt.contains("跨轮复核") {
          #expect(!context.contains("初判依据"))
          return "[4,2]"
        }
        let picks = (1...10).map { n in
          #"{"id":\#(n),"part":1,"topic":1,"origin":"观点","direction":"支持","reason":"初判依据"}"#
        }
        return "{\"picks\":[" + picks.joined(separator: ",") + "],\"next\":[]}"
      }, critic: { _, _ in #"[{"question":"失败","terms":["turbine"]}]"# })
    #expect(run.records.map(\.assessment.id) == [4, 2])
    #expect(run.rounds.first?.added == 2)
    #expect(run.alternatives.count == 10)
  }
}

extension ResearchInvestigationTests {
  @Test func overlongFollowupTermDoesNotInvalidateVerifiedSelections() async throws {
    let huge = String(repeating: "z", count: 80)
    let run = try await R.investigate(
      "turbine", index: makeIndex(),
      coordinator: { prompt, _ in
        if prompt.contains("分解成") {
          return #"[{"question":"运行","terms":["turbine","\#(huge)"]}]"#
        }
        if prompt.contains("主题检索") {
          return
            #"{"picks":[{"id":1,"part":1,"topic":1,"origin":"观点","direction":"支持","reason":"有效"}],"next":[{"question":"调查","terms":["\#(huge)","wind"]}]}"#
        }
        return #"{"picks":[],"next":[]}"#
      }, critic: { _, _ in #"[{"question":"失败","terms":["falsification"]}]"# })
    #expect(run.records.count == 1)
    #expect(run.plan.first?.terms == ["turbine"])
    #expect(run.rounds.last?.questions.first?.terms == ["wind"])
  }
}
