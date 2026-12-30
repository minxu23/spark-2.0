import Foundation
import Testing

@testable import SparkCore

extension ResearchVersionsTests {
  @Test func normalizeOnlyDeclaredFootnotes() throws {
    let p = try engine()
    func check(_ body: String) throws -> String {
      let row = try p.parsed(
        Engine.Statement.self, #"{"kind":"事实","text":"\#(body)","evidence":[1,2]}"#)
      try Engine.checkParagraphs([row], allowed: [1, 2, 3])
      return row.text
    }
    #expect(try check("青山发布[E1][E2]。") == "青山发布。")
    #expect(try check("青山发布。 [E2]") == "青山发布。")
    #expect(throws: ResearchFailure.self) { try check("青山发布[E3]。") }
    #expect(throws: ResearchFailure.self) { try check("见[E2]而非[E1]。") }
  }

  @Test func malformedRowCannotSinkValidSiblings() async throws {
    let result = try await engine().runTeam(
      Self.team,
      send: { _, req in
        switch req.stage {
        case .write where req.context.contains("本章：事件"):
          return
            #"{"title":"青山节目讨论迭代","rows":[{"kind":"事实","text":"周五发布。","evidence":[1]},{"kind":"事实","text":"节目谈及迭代。","evidence":[1]}]}"#
        case .review:
          return
            #"[{"id":"C1.1","verdict":"revise","reason":"缺日期"},{"id":"C1.2","verdict":"pass","reason":"成立"},{"id":"C2.1","verdict":"pass","reason":"有据"}]"#
        case .revise: return "[]"
        case .crossCheck:
          #expect(req.context.contains("C1.2"))
          #expect(!req.context.contains("C1.1"))
        default: break
        }
        return try reply(req)
      })
    #expect(result.versions?.current?.status == .partial)
    #expect(result.versions?.current?.sections.count == 2)
    #expect(result.versions?.issues.first?.closed == false)
    #expect(result.markdown.contains("节目谈及迭代。"))
    #expect(!result.markdown.contains("周五发布。"))
  }

  @Test func partialAcknowledgementTriggersTargetedSecondRepair() async throws {
    var rounds = 0
    let report = try await engine().runTeam(
      Self.team,
      send: { _, req in
        switch req.stage {
        case .adjudicate where req.prompt.contains("裁决每条异议"):
          return
            #"[{"id":"C1.1","action":"narrow","reason":"核日期和归属","requirements":["补齐日期","标注来源"]}]"#
        case .consistency where req.prompt.contains("独立质证退修条件"):
          return #"[{"id":"C1.1","accepted":[1,2],"corrections":[]}]"#
        case .consistency: return "[]"
        case .revise:
          rounds += 1
          if rounds == 2 {
            #expect(req.context.contains("未逐项确认"))
            return
              #"[{"id":"C1.1","replacement":{"kind":"事实","text":"据青山，节目发布于周五[E2]。","evidence":[1,2]}}]"#
          }
        case .recheck:
          let ids = rounds == 1 ? "[1]" : "[1,2]"
          return #"[{"id":"C1.1","verdict":"pass","reason":"已核查","resolved":\#(ids)}]"#
        default: break
        }
        return try reply(req)
      })
    #expect(rounds == 2)
    #expect(report.versions?.current?.status == .published)
    #expect(report.markdown.contains("据青山，节目发布于周五。"))
  }

  @Test func splitOnlyInvalidOutputAndPropagateCancellation() async throws {
    let p = try engine()
    let sources = Engine.Sources(originals: [:], bank: [])
    let results = try await p.repair(
      ["A", "B"], job: "修复", ids: [1], sources: sources,
      ask: { req in
        if req.prompt.contains("恰好覆盖 B。") {
          return #"[{"id":"B","replacement":{"kind":"事实","text":"有效。","evidence":[1]}}]"#
        }
        return "malformed"
      }, progress: { _ in })
    #expect(Set(results.keys) == ["B"])
    await #expect(throws: CancellationError.self) {
      try await p.repair(
        ["C"], job: "修复", ids: [1], sources: sources, ask: { _ in throw CancellationError() },
        progress: { _ in })
    }
  }
}
