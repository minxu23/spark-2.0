import Foundation

extension ResearchPipeline {
    private struct ClauseKey: Hashable, Sendable {
        let claim:String
        let part:Int
    }
    private struct ClauseVerdict:Decodable, Sendable {
        let claim:String
        let part:Int
        let verdict, reason:String
        let evidence:Int
        let basis:String
        var key:ClauseKey { ClauseKey(claim:claim,part:part) }
    }
    private func clauses(_ item:Unit) -> [String] {
        item.text.split(whereSeparator:{ "。；！？\n".contains($0) }).map(String.init)
            .filter { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    }

    /// Group only within a normal evidence packet. Never drop a citation to make room.
    func propositionGroups(_ items:[Unit], sources:Sources) throws -> [[Unit]] {
        guard Set(items.map(\.id)).count == items.count else { throw ResearchFailure("核查编号重复。") }
        var groups = [[Unit]](), current = [Unit]()
        var size = 0, count = 0
        for item in items {
            let n = clauses(item).count
            guard n > 0, !item.evidence.isEmpty, item.evidence.allSatisfy({ sources.originals[$0] != nil }) else {
                throw ResearchFailure("命题或引文缺失，无法继续核查。")
            }
            let cost = item.proof.count + sources.text(item.evidence).count + n*24 + 160
            if !current.isEmpty && (current.count == 4 || size+cost > 12000 || count+n > 14) {
                groups.append(current)
                current = []
                size = 0
                count = 0
            }
            current.append(item)
            size += cost
            count += n
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    func verifyGroup(_ group:[Unit], sources:Sources, ask:@escaping Ask, progress:@escaping Progress) async throws -> [Finding] {
        let byID = Dictionary(uniqueKeysWithValues:group.map { ($0.id,$0) })
        let order = group.flatMap { item in
            clauses(item).indices.map { ClauseKey(claim:item.id,part:$0+1) }
        }
        var verified = [ClauseKey:ClauseVerdict]()
        for attempt in 0..<2 {
            let pending = Set(order.filter { verified[$0] == nil })
            if pending.isEmpty { break }
            var seen = Set<Int>()
            var references = [Int]()
            let blocks:[String] = group.compactMap { unit in
                let list = clauses(unit).enumerated().compactMap { index,phrase -> String? in
                    let key = ClauseKey(claim:unit.id,part:index+1)
                    return pending.contains(key) ? "\(index+1) \(phrase)" : nil
                }
                if list.isEmpty { return nil }
                for id in unit.evidence where seen.insert(id).inserted { references.append(id) }
                let allowed = unit.evidence.map { "[E\($0)]" }.joined()
                return "\(unit.id) \(unit.kind) 只可引用 \(allowed)\n"+list.joined(separator:"\n")
            }
            let scope = group.filter { u in pending.contains { $0.claim == u.id } }.map(\.id).joined(separator:"、")
            let task = """
            对每项判断逐分句独立核查。严格限定本条列出的引文，不能借用其他条的依据。核对归属、数字、分母、因果、基线、实测条件与未披露。区分事实、建议和假设，不要求合理建议已经实施。多项主张需全部成立，移除主要依据后若结论翻转应交代依赖。
            原编号 claim 与原分句序号 part 配对返回，序号可不连续。pass 时 evidence 为本条关键证据编号，basis 为其中一处至少四字且不超过120字的连续原文短引；revise 时可填 0 和空短引。每项 reason 给出具体依据或修订要求。
            仅返回 JSON 数组 [{"claim":"C1.1","part":1,"verdict":"pass","reason":"理由","evidence":1,"basis":"原文短引"}]。每对编号恰好一项，verdict 限 pass 或 revise。
            """
            // All entries may be invalid. Distinguish this request from the
            // first one even when its context is identical in the checkpoint.
            let retry = attempt == 0 ? "" : "\n补核。上次有漏项、重复或引文未能定位。逐项重新比对本条原文，保留原分句序号。"
            let context = blocks.joined(separator:"\n\n") + "\n原文（按各条限定编号使用）\n" + sources.text(references)
            let rows = try await request(.review,task + retry,context,ask,progress,
                detail:(attempt == 0 ? "分批核查 " : "补核漏项 ")+scope) { raw in
                try parsed([ClauseVerdict].self,raw)
            }
            guard rows.allSatisfy({ pending.contains($0.key) }) else { continue }
            let groups = Dictionary(grouping:rows,by:\.key)
            for key in pending {
                guard let matches = groups[key], matches.count == 1, let row = matches.first,
                      !row.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      let unit = byID[key.claim] else { continue }
                if row.verdict == "pass" {
                    guard unit.evidence.contains(row.evidence),
                          (4...120).contains(row.basis.trimmingCharacters(in:.whitespacesAndNewlines).count),
                          row.basis.count <= 120, sources.originals[row.evidence]?.text.contains(row.basis) == true
                    else { continue }
                } else if row.verdict != "revise" { continue }
                verified[key] = row
            }
        }
        guard verified.count == order.count else {
            throw ResearchFailure("补核后仍有遗漏、重复或错引。未通过本批审查。")
        }
        return group.compactMap { item in
            let reasons = order.filter { $0.claim == item.id }.compactMap { key in
                verified[key].flatMap { $0.verdict == "revise" ? $0.reason : nil }
            }
            return reasons.isEmpty ? nil : Finding(id:item.id,verdict:"revise",reason:reasons.joined(separator:"；"))
        }
    }
}
