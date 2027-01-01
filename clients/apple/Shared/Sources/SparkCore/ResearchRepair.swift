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
      let fixed: [String: Statement] = try await request(
        .revise,
        """
        集中修订。只改指定编号，每项返回一个完整判断。原异议仅用于理解问题，若独立质证后要求已更新，按最终条件逐项修正。补证、限定或删去越界分句，保留关键反证。若证据不足，改为有据的边界和可检验假设。不得仅换措辞或标签，不引入新断言。replacement.text 只写最终正文，不含引文编号、方括号、审稿说明。引文只填 replacement.evidence 整数数组，编号取自可见原文。只输出 JSON 数组 [{"id":"C1.1","replacement":{"kind":"观点","text":"完整段落","evidence":[1]}}]。kind 只用事实、观点、假设。恰好覆盖 \(targets.joined(separator:"、"))。
        """, job + "\n原文\n" + sources.text(ids), ask, progress, detail: "集中修订"
      ) { raw in
        let list = try proseAnswer([Change].self, raw)
        // Preserve validated siblings only after the item identities have been checked.
        // Never pick one of two conflicting edits or map a foreign claim to our packet.
        let byKey = Dictionary(grouping:list,by:\.id)
        guard Set(byKey.keys).isSubset(of:targets), Set(targets).count == targets.count else {
          throw ResearchFailure("退修编号不属于本批或重复。")
        }
        var accepted = [String:Statement]()
        for (key,rows) in byKey where rows.count == 1 {
          let value = rows[0].replacement
          do { try Self.checkParagraphs([value],allowed:Set(ids)) }
          catch is ResearchFailure { continue }
          accepted[key] = value
        }
        guard !accepted.isEmpty else { throw ResearchFailure("修订未提供可核验的正文与引文。") }
        return accepted
      }
      let missing = targets.filter { fixed[$0] == nil }
      if missing.isEmpty { return fixed }
      // A strictly smaller remainder. Never retry an accepted edit or sign a missing one.
      let rest = try await repair(missing,job:job,ids:ids,sources:sources,ask:ask,progress:progress)
      return fixed.merging(rest) { kept,_ in kept }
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
