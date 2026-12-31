import Foundation

extension ResearchPipeline {
    /// The editor can withhold a peripheral example, never an open
    /// counterexample, a premise for retained text or a missing review.
    static func releaseScope(_ version:Journal.Version, disputed:Set<String>, protected:Set<String>,
                             decisions:[Resolution], ledger:ProofLedger) -> [Part]? {
        let rows = version.sections.flatMap(\.items)
        let ids = Set(rows.map(\.id))
        let cut = version.affected(by:disputed)
        guard !disputed.isEmpty, disputed.isSubset(of:ids), cut.isSubset(of:ids),
              cut.count * 4 <= rows.count, cut.isDisjoint(with:protected),
              cut.isDisjoint(with:ledger.unverified),
              decisions.allSatisfy({ row in
                  [.addressed,.incomparable,.duplicate].contains(row.outcome) &&
                  cut.isDisjoint(with:rulingClaims(row))
              }) else { return nil }
        var kept = version.sections
        for i in kept.indices {
            kept[i].items.removeAll { cut.contains($0.id) }
            guard kept[i].items.count >= 3 else { return nil }
        }
        return kept
    }

    func reducedEdition(_ candidate:Journal.Version, problems:[String:String], protected:Set<String>,
                        sources:Sources, decisions:[Resolution], objections:[BlindObjection],
                        ledger:ProofLedger, journal:inout Journal, ask:@escaping Ask, progress:@escaping Progress)
        async throws -> ([Part],Front)? {
        guard let kept = Self.releaseScope(candidate,disputed:Set(problems.keys),protected:protected,
                                           decisions:decisions,ledger:ledger) else { return nil }
        let ids = Set(kept.flatMap(\.items).map(\.id))
        let omitted = candidate.sections.flatMap(\.items).filter { !ids.contains($0.id) }
        let lines = omitted.map { $0.proof+" 理由 "+(problems[$0.id] ?? "依赖拟撤下的段落") }
        let present = kept.flatMap(\.items).map(\.proof).joined(separator:"\n")
        let context = "拟保留\n"+present+"\n拟撤下\n"+lines.joined(separator:"\n")+"\n原文\n"+sources.text(Set(omitted.flatMap(\.evidence)).sorted())
        guard context.count < 23000 else { return nil }
        struct Decision:Decodable { let action,reason:String; let claims:[String] }
        let approval:Decision = try await request(.adjudicate,"""
        \(direction) 独立评估撤下范围。仅在全部拟撤段均为非必要的次要案例、撤下后仍完整回答核心问题，且不会隐去反例、冲突、限制或改变结论时才可 omit。
        其余情况一律 hold。仅输出 JSON {"action":"omit","claims":["C1.2"],"reason":"具体依据"}。omit 必须逐一列出全部拟撤编号，hold 的 claims 为空。
        """,context,ask,progress,detail:"审核次要案例的撤下范围") { raw in
            let result = try proseAnswer(Decision.self,raw)
            guard ["omit","hold"].contains(result.action), !result.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            else { throw ResearchFailure("主编没有给出明确取舍。") }
            if result.action == "omit" { try Journal.checkTargets(result.claims,expected:omitted.map(\.id)) }
            return result
        }
        journal.log.append("主编审核撤下范围 "+approval.action+" "+approval.reason)
        guard approval.action == "omit" else { return nil }
        let (edited,lead) = try await directedEdition(kept,feedback:"仅根据保留的论据重建，重新界定结论范围。",ask:ask,progress:progress)
        let proposed = Self.assemble(edited,front:lead,status:.draft,pending:[],previous:candidate)
        guard Self.ready(proposed,sources:sources,ledger:ledger,resolutions:decisions,challenges:objections) else { return nil }
        let briefing = decisions.map { $0.claim+" E\($0.evidence) "+String($0.reason.prefix(65)) }.joined(separator:"\n")
        let check = try await certify(proposed,sources:sources,challenge:direction+"\n核实主问题覆盖、反证与撤下后结论的强度。\n"+briefing,
                                      exclusions:lines,ask:ask,progress:progress)
        journal.log.append("限定范围终审 \(check.status) "+check.reason)
        guard check.status == "pass" else { return nil }
        journal.omissions = omitted.map { .init(claim:$0.id,reason:approval.reason,revision:$0.revision) }
        for item in omitted {
            let action = Journal.Resolution(id:item.id,action:.remove,reason:approval.reason)
            journal.issues.append(.init(target:item,objection:problems[item.id] ?? "前提撤下",decision:action,
                                        result:check.reason,closed:true))
        }
        return (edited,lead)
    }
}

