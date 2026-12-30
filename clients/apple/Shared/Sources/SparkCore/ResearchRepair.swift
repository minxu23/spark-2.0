import Foundation

extension ResearchPipeline {
  /// Only retry invalid model output. Transport, checkpoint, budget and cancellation
  /// failures must still reach the caller. A damaged packet is split at most once.
  func repair(
    _ targets: [String], job: String, ids: [Int], sources: Sources, ask: @escaping Ask,
    progress: @escaping Progress
  ) async throws -> [String: Statement] {
    struct Change: Decodable {
      let id: String
      let replacement: Statement
    }
    guard !targets.isEmpty else { return [:] }
    do {
      return try await request(
        .revise,
        """
        集中修订。只改指定编号，每项返回一个完整判断。原异议仅用于理解问题，若独立质证后要求已更新，按最终条件逐项修正。补证、限定或删去越界分句，保留关键反证。若证据不足，改为有据的边界和可检验假设。不得仅换措辞或标签，不引入新断言。replacement.text 只写最终正文，不含引文编号、方括号、审稿说明。引文只填 replacement.evidence 整数数组，编号取自可见原文。只输出 JSON 数组 [{"id":"C1.1","replacement":{"kind":"观点","text":"完整段落","evidence":[1]}}]。kind 只用事实、观点、假设。恰好覆盖 \(targets.joined(separator:"、"))。
        """, job + "\n原文\n" + sources.text(ids), ask, progress, detail: "集中修订"
      ) { raw in
        let list = try parsed([Change].self, raw)
        try Journal.checkTargets(list.map(\.id), expected: targets)
        try Self.checkParagraphs(list.map(\.replacement), allowed: Set(ids))
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.replacement) })
      }
    } catch let failure as ResearchFailure where failure.invalidResponse {
      guard targets.count > 1 else { return [:] }
      var fixed = [String: Statement]()
      for id in targets {
        fixed[id] = try await repair(
          [id], job: job, ids: ids, sources: sources, ask: ask, progress: progress)[id]
      }
      return fixed
    }
  }
}
