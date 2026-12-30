import Foundation

extension ResearchVersions {
  public struct ConditionReview: Codable, Sendable {
    public struct Correction: Codable, Sendable {
      public let index: Int
      public let objection: String
      public let replacement: String
    }
    public let id: String
    public let accepted: [Int]
    public let corrections: [Correction]
    public var proposed: Resolution?

    /// The reviewer can narrow an instruction, never silently omit an obligation.
    func applying(to order: Resolution) throws -> Resolution {
      var conditions = order.requirements ?? []
      let positions = accepted + corrections.map(\.index)
      guard order.id == id, !conditions.isEmpty,
        positions.sorted() == Array(1...conditions.count)
      else { throw ResearchFailure("每项验收条件必须且只能确认或纠正一次，编号从 1 开始。") }
      if corrections.isEmpty { return order }
      for fix in corrections {
        let updated = fix.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fix.objection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !updated.isEmpty, conditions[fix.index - 1] != updated
        else { throw ResearchFailure("纠正条件须给出反例或依据和不同的新条件。") }
        conditions[fix.index - 1] = updated
      }
      guard conditions.count == Set(conditions).count else { throw ResearchFailure("替代条件与其他要求重复。") }
      // An objection to retention or removal must go back to the writer and both verifiers.
      let action: Resolution.Action =
        [.investigate, .deferClaim].contains(order.action) ? order.action : .narrow
      return Resolution(
        id: id, action: action, reason: "执行独立核查后的条件。原异议仅作为问题线索。", requirements: conditions)
    }
  }

  public struct ParallelIssue: Codable, Sendable {
    public let origin: String
    public let id: String
    public let reason: String
    public var verdict: String?
    public var verification: String?
  }
}

extension ResearchPipeline {
  func reviewConditions(
    _ orders: [Journal.Resolution], issues: String, ids: [Int], sources: Sources,
    journal: inout Journal, ask: @escaping Ask, progress: @escaping Progress
  ) async throws -> [Journal.Resolution] {
    let tasks = orders.filter { $0.requirements != nil }
    guard !tasks.isEmpty else { return orders }
    let idsToCheck = tasks.map(\.id)
    guard Set(idsToCheck).count == tasks.count else { throw ResearchFailure("退修条件编号重复。") }
    let lines = tasks.map(\.brief).joined(separator: "\n")
    let base = issues + "\n待反驳的修订要求\n" + lines + "\n可核对原文\n"
    let cited = Set(issues.matches(of: /\[E([1-9][0-9]*)\]/).compactMap { Int($0.1) })
    let needed = ids.filter { cited.contains($0) }
    let visible = try sources.fit(required: needed, extra: ids, room: 23700 - base.count)
    let checks = try await request(
      .consistency,
      """
      独立质证退修条件。你的职责是找出会使原判断失真或引入新错误的指令。不要假定原异议、裁决或原判断正确。先对每个条件想一个符合原文却能推翻该要求的反例，检查是否把可能解释写成唯一解释，把充分条件改成必要条件，假设多种机制不能共存，添加了无依据的成本、时间、样本、精度或因果主张，或要求删除关键反证。区分可选的实验设计与必须成立的事实。明确限定的实验建议和合理的取舍无需改动。
      逐编号审核全部条件。仅在有具体反例、逻辑冲突或证据越界时纠正。replacement 给出最小、可直接执行且保留原检验目的的新要求，不替作者新增事实。其余条件用 accepted 确认。每项自己的序号从1开始，accepted 与 corrections.index 互斥且共同覆盖全部序号。
      仅输出 JSON 数组，每个编号一次，完整覆盖 \(idsToCheck.joined(separator:"、"))。格式 [{"id":"判断编号","accepted":[1],"corrections":[{"index":2,"objection":"反例或冲突","replacement":"替代条件"}]}]。无问题时 corrections 为空数组。
      """, base + sources.text(visible), ask, progress, detail: "独立质证退修条件"
    ) { raw in
      let answers = try proseAnswer([Journal.ConditionReview].self, raw)
      let byID = Dictionary(grouping:answers,by:\.id)
      guard Set(byID.keys).isSubset(of:idsToCheck) else { throw ResearchFailure("未知裁决编号。") }
      var valid = [(Journal.ConditionReview, Journal.Resolution)]()
      for order in tasks {
        guard let rows = byID[order.id], rows.count == 1,
              var recorded = rows.first, let resolution = try? recorded.applying(to:order) else { continue }
        recorded.proposed = order
        valid.append((recorded,resolution))
      }
      guard !valid.isEmpty else {
        throw ResearchFailure("每个编号的验收条件从 1 开始，须全部、逐条且不重复地确认或纠正。")
      }
      return valid
    }
    var updates = Dictionary(uniqueKeysWithValues: checks.map { ($0.0.id, $0.1) })
    journal.conditionReviews = (journal.conditionReviews ?? []) + checks.map { $0.0 }
    for (record, _) in checks {
      for change in record.corrections {
        journal.log.append(
          "\(record.id) 条件 \(change.index) 改判 · " + change.objection + "\n改为 " + change.replacement)
      }
    }
    // Only a strictly smaller unresolved subset can recur. Keep each completed
    // counterargument immutable, and still require every condition on the rest.
    let missing = tasks.filter { updates[$0.id] == nil }
    if !missing.isEmpty {
      let scope = missing.map { order in
        let count = order.requirements?.count ?? 0
        return "\(order.id) 共 \(count) 条，只核对本项序号 1 到 \(count)。"
      }.joined(separator:"\n")
      let rest = try await reviewConditions(missing,issues:issues+"\n补核范围\n"+scope,ids:ids,
                                             sources:sources,journal:&journal,ask:ask,progress:progress)
      for order in rest { updates[order.id] = order }
    }
    return orders.map { updates[$0.id] ?? $0 }
  }

  // Checks every surviving, previously unflagged claim exactly once per source
  // packet. The analogy locates a candidate. Only its own citations can convict it.
  func sweep(
    _ parts: [Part], journal: inout Journal, sources: Sources, ask: @escaping Ask,
    progress: @escaping Progress
  ) async throws -> [Finding] {
    let examples = journal.issues.filter {
      $0.decision.requirements != nil && ![.retain, .reject].contains($0.decision.action)
    }
    let excluded = Set(journal.issues.map(\.target.id))
    let body = parts.flatMap(\.items)
    let targets = body.filter { !excluded.contains($0.id) }
    guard !examples.isEmpty, !targets.isEmpty else { return [] }
    var matches = [Journal.ParallelIssue]()
    for offset in stride(from: 0, to: examples.count, by: 8) {
      let group = Array(examples[offset..<min(offset + 8, examples.count)])
      let origins = Set(group.map(\.target.id))
      let rules = group.map { example -> String in
        let id = example.target.id
        let after = body.first { $0.id == id }?.text ?? "已隔离"
        return id + " 原判断 " + String(example.target.text.prefix(260)) + "\n问题 "
          + String(example.objection.prefix(220)) + "\n修后 " + String(after.prefix(260))
      }.joined(separator: "\n")
      for page in try packets(targets, sources: sources, space: 12000, includeEvidence: false) {
        let candidates = Set(page.map(\.id))
        let input =
          "已经处理的错误样本\n" + rules + "\n需要逐项检查的其他判断\n" + page.map(\.proof).joined(separator: "\n")
        let found = try await request(
          .consistency,
          """
          全文同类排查。归纳每条修订针对的推理错误，逐段扫描其他判断。相同论证缺陷即使换了章节、数字或术语也要识别。成本、速度、容易程度和通用性等修饰词也属于可证伪主张。检验是否在其他段落作出了同类无据限定、把并存因素当成互斥原因、把单例扩展成普遍结论。只标记有具体可疑分句的段落，同词或同主题不代表同错。仅定位，原文由下一步另行核验。
          返回 JSON 数组 [{"origin":"已修判断编号","id":"其他判断编号","reason":"引用可疑分句，指出共同缺陷与需核查的证据"}]。同一判断可以受多种不同错误影响，每个 origin 和 id 的组合只列一次，没有则 []。
          origin 只允许用 \(group.map(\.target.id).joined(separator:"、"))。id 只允许用 \(page.map(\.id).joined(separator:"、"))。不得调换两列，不要将已修订的判断列为新目标。
          """, input, ask, progress, detail: "全文同类排查"
        ) { raw in
          let list = try proseAnswer([Journal.ParallelIssue].self, raw)
          guard Set(list.map { [$0.origin,$0.id] }).count == list.count,
            list.allSatisfy({
              origins.contains($0.origin) && candidates.contains($0.id) && !$0.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            })
          else { throw ResearchFailure("同类排查须使用原问题与本批其他判断的真实编号，对应理由不得为空。") }
          return list
        }
        matches += found
      }
    }
    let selected = Set(matches.map(\.id))
    var checked = [String: Finding]()
    for packet in try packets(
      targets.filter { selected.contains($0.id) }, sources: sources, space: 8500)
    {
      let keys = Set(packet.map(\.id))
      let clues = matches.filter { keys.contains($0.id) }.map {
        $0.id + " " + String($0.reason.prefix(270))
      }
      let verdicts = try await editorialCheck(
        packet, sources: sources,
        brief: "以下仅为同类风险线索。逐条核查各自证据，不自动套用其他段落的结论。若本段已明确限定且有据则通过。\n" + clues.joined(separator: "\n"),
        requirements: [:], rule: "", ask: ask, progress: progress)
      for item in verdicts { checked[item.id] = item }
    }
    for i in matches.indices {
      let row = matches[i]
      guard let check = checked[row.id] else { throw ResearchFailure("同类问题尚未复核。") }
      matches[i].verdict = check.verdict
      matches[i].verification = check.reason
      journal.log.append(
        "同类核查 \(row.origin) → \(row.id) · " + row.reason + "\n" + check.verdict + " " + check.reason
      )
    }
    journal.parallelIssues = matches
    journal.scannedClaims = targets.map(\.id)
    return targets.compactMap { checked[$0.id] }.filter { $0.verdict == "revise" }
  }
}

extension ResearchPipeline {
  /// Keep the earlier orders and verdicts out of this review. When the author
  /// also verified its own revisions, check the delivered words against their
  /// actual citations once more, without the conditioning of that exchange.
  func auditRevisions(_ parts: [Part], journal: inout Journal, sources: Sources,
                      ask: @escaping Ask, progress: @escaping Progress) async throws -> [Finding] {
    guard editorChecksSelfReview else { return [] }
    let revised = parts.flatMap(\.items).filter { row in
      journal.issues.contains { issue in
        issue.closed && issue.target.id == row.id && issue.target.line != row.line
      }
    }
    var objections = [Finding]()
    for batch in try packets(revised, sources:sources, space:18500) {
      let ids = batch.map(\.id)
      let context = batch.map(\.proof).joined(separator:"\n") + "\n仅供逐条核对的引文\n"
        + sources.text(Set(batch.flatMap(\.evidence)).sorted())
      let results = try await request(.review,"""
      脱离编辑记录核对成稿。每条只能使用该编号实际标注的引文，核查全部句子，尤其是前提和结尾。检查事实是否混入研究者建议，计划和假设是否预设某物确已具备，摘录没有披露能否推出实际没有测量。检查基线、归属与因果方向。允许标识清楚的推演和方案，不要求推演已经发生。仅对具体实质越界判 revise，并写明相应文字与证据的差距。
      只返回 JSON 数组 [{"id":"C1.1","verdict":"pass","reason":"具体依据或异议"}]，逐条覆盖 \(ids.joined(separator:"、"))。
      """,context,ask,progress,detail:"独立复读修订稿") { raw in
        let list = try proseAnswer([Finding].self,raw)
        try Journal.checkTargets(list.map(\.id),expected:ids)
        guard list.allSatisfy({ ["pass","revise"].contains($0.verdict)
          && !$0.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) else {
          throw ResearchFailure("为每条判断给出核对结论与理由。")
        }
        return list
      }
      journal.log += results.map { "独立复读 "+$0.id+" "+$0.verdict+" "+$0.reason }
      objections += results.filter { $0.verdict == "revise" }
    }
    return objections
  }
}
