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
        let evidence:Int?
        let basis:String?
        struct Witness: Decodable, Hashable {
            let group:Int
            let source, basis:String
            // A second, conflicting representation must not be silently discarded.
            let evidence:Int?

            init(group:Int, source:String, basis:String, evidence:Int?) {
                self.group = group
                self.source = source
                self.basis = basis
                self.evidence = evidence
            }

            // Some providers group several locators for one source into a
            // list. Accept no prose or mixed references in that representation.
            private enum Field:String, CodingKey { case group, source, basis, evidence }
            init(from decoder:Decoder) throws {
                let c = try decoder.container(keyedBy:Field.self)
                group = try c.decode(Int.self,forKey:.group)
                source = try c.decode(String.self,forKey:.source)
                evidence = try c.decodeIfPresent(Int.self,forKey:.evidence)
                if let text = try? c.decode(String.self,forKey:.basis) {
                    basis = text
                } else {
                    let refs = try c.decode([String].self,forKey:.basis)
                    guard !refs.isEmpty, refs.allSatisfy({ $0.wholeMatch(of:/E[0-9]+\.[0-9]+/) != nil }) else {
                        throw ResearchFailure("每条依据须列出相同原段的有效片号。")
                    }
                    basis = refs.joined(separator:",")
                }
            }

            func expanded(using menu:QuoteMenu, sources:Sources) -> [Witness] {
                guard basis.wholeMatch(of:/E[0-9]+\.[0-9]+(?:, *E[0-9]+\.[0-9]+)*/) != nil else { return [self] }
                // Preserve group membership. An invalid locator must invalidate
                // the entire set, never just disappear from a joint proof.
                return basis.split(separator:",").map { token in
                    let ref = token.trimmingCharacters(in:.whitespaces)
                    let text = number.flatMap { sources.originals[$0] }.flatMap { menu.resolve(ref,in:$0) }
                    return Witness(group:group,source:source,basis:text ?? "",evidence:evidence)
                }
            }

            var number:Int? {
                guard source.hasPrefix("E"), let n = Int(source.dropFirst()), n > 0,
                      source == "E\(n)", evidence == nil else { return nil }
                return n
            }
        }
        let witnesses:[Witness]?
        func alternatives(allowed:Set<Int>, sources:Sources) -> [[Int]]? {
            guard evidence == nil, basis == nil, let witnesses, !witnesses.isEmpty else { return nil }
            let groups = Dictionary(grouping:witnesses,by:\.group)
            guard groups.keys.sorted() == Array(1...groups.count) else { return nil }
            var seen = [Set<Int>]()
            var quotes = [Set<Int>:Set<String>]()
            for key in groups.keys.sorted() {
                guard let group = groups[key] else { return nil }
                // Two distinct quotes from the same passage are one source, even if
                // the author needs both the baseline and the result.
                let ids = Set(group.compactMap(\.number))
                guard !ids.isEmpty, Set(group).count == group.count,
                      ids.isSubset(of:allowed),
                      !seen.contains(where:{ $0.isStrictSubset(of:ids) || ids.isStrictSubset(of:$0) }),
                      group.allSatisfy({ w in
                          guard let n = w.number else { return false }
                          return w.basis.count <= 120 && w.basis.trimmingCharacters(in:.whitespacesAndNewlines).count >= 4 &&
                              sources.originals[n]?.text.contains(w.basis) == true
                      }) else { return nil }
                // Different quotes can have identical passage membership. Collapse
                // them for removal tests only after verifying every original quote.
                let keys = Set(group.map { $0.source+":"+$0.basis })
                guard !keys.isSubset(of:quotes[ids] ?? []) else { return nil }
                if quotes[ids] == nil { seen.append(ids) }
                quotes[ids,default:[]].formUnion(keys)
            }
            return seen.map { $0.sorted() }
        }
        /// Headers include application labels and possibly model triage. An exact
        /// match only in that region is a concrete editorial objection, not a
        /// verified quote. Do not strip the label and accept the remainder.
        func reliesOnHeader(visible:Set<Int>,sources:Sources,usesSets:Bool) -> Bool {
            if !usesSets {
                guard let evidence, let basis, visible.contains(evidence), let p = sources.originals[evidence],
                      basis.count <= 120, basis.trimmingCharacters(in:.whitespacesAndNewlines).count >= 4 else { return false }
                return !p.text.contains(basis) && p.citation.contains(basis)
            }
            guard evidence == nil, basis == nil, let witnesses, !witnesses.isEmpty else { return false }
            var header = false
            for w in witnesses {
                guard let id = w.number, visible.contains(id), let passage = sources.originals[id],
                      w.basis.count <= 120, w.basis.trimmingCharacters(in:.whitespacesAndNewlines).count >= 4,
                      passage.citation.contains(w.basis) else { return false }
                if !passage.text.contains(w.basis) { header = true }
            }
            return header
        }
        var key:ClauseKey { ClauseKey(claim:claim,part:part) }
    }
    nonisolated static func clauses(_ item:Unit) -> [String] {
        item.text.split(whereSeparator:{ "。；！？\n".contains($0) }).map(String.init)
            .filter { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    }

    /// Group only within a normal evidence packet. Never drop a citation to make room.
    func propositionGroups(_ items:[Unit], sources:Sources) throws -> [[Unit]] {
        guard Set(items.map(\.id)).count == items.count else { throw ResearchFailure("核查编号重复。") }
        var groups = [[Unit]](), current = [Unit]()
        var size = 0, count = 0
        for item in items {
            let n = Self.clauses(item).count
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
            Self.clauses(item).indices.map { ClauseKey(claim:item.id,part:$0+1) }
        }
        var verified = [ClauseKey:ClauseVerdict]()
        for attempt in 0..<2 {
            let pending = Set(order.filter { verified[$0] == nil })
            if pending.isEmpty { break }
            var seen = Set<Int>()
            var references = [Int]()
            let blocks:[String] = group.compactMap { unit in
                let list = Self.clauses(unit).enumerated().compactMap { index,phrase -> String? in
                    let key = ClauseKey(claim:unit.id,part:index+1)
                    return pending.contains(key) ? "\(index+1) \(phrase)" : nil
                }
                if list.isEmpty { return nil }
                for id in unit.evidence where seen.insert(id).inserted { references.append(id) }
                let allowed = unit.evidence.map { "[E\($0)]" }.joined()
                return "\(unit.id) \(unit.kind) 只可引用 \(allowed)\n"+list.joined(separator:"\n")
            }
            let scope = group.filter { u in pending.contains { $0.claim == u.id } }.map(\.id).joined(separator:"、")
            let review = """
            对每项判断逐分句独立核查。严格限定本条列出的引文，不能借用其他条的依据。核对归属、数字、分母、因果、基线、实测条件与未披露。区分事实、建议和假设，不要求合理建议已经实施。多项主张需全部成立，移除主要依据后若结论翻转应交代依赖。
            原编号 claim 与原分句序号 part 配对返回，序号可不连续。
            """
            let task = review + """
            pass 时 evidence 为本条关键证据编号，basis 为其中一处至少四字且不超过120字的连续原文短引；revise 时可填 0 和空短引。每项 reason 给出具体依据或修订要求。
            """
            // All entries may be invalid. Distinguish this request from the
            // first one even when its context is identical in the checkpoint.
            let retry = attempt == 0 ? "" : "\n补核。上次有漏项、重复或引文未能定位。逐项重新比对本条原文，保留原分句序号。"
            var context = blocks.joined(separator:"\n\n") + "\n原文（按各条限定编号使用）\n" + sources.text(references)
            var prompt = task+"\n"+#"仅返回 JSON 数组 [{"claim":"C1.1","part":1,"verdict":"pass","reason":"理由","evidence":1,"basis":"原文短引"}]。每对编号恰好一项，verdict 限 pass 或 revise。"#
            var checklist = ""
            var exampleID:Int?
            if policy.usesSets, let first = order.first(where:pending.contains),
               let n = byID[first.claim]?.evidence.first {
                // Use an in-scope example. A constant E1 used to leak into single E2 repairs.
                prompt = review + """

                只返回含 checks 列表的 JSON 对象。checks 每对编号恰好一项，不能为空。reason 写清依据或修订要求。当期未观察到不等于未来不可能，可能性预测不能当作实测结论。支持不足用 revise，也要返回该条核查，只有该条的 witnesses 留空。
                pass 时在 witnesses 列出每条依据。各自给出 group、source 与 basis（该原段中 4 至 120 字连续原句）。同一分句的 group 从 1 连续编号，同一组各条合起来刚好支持该句，不同组分别能独立支持该句。逐一移除关键出处复查，有替代组也要列出，不能借用其他判断的编号，不能把同源转述说成独立。source 必须照抄允许的原段标签（含字母 E），不能按顺序给短引编号。同一原段的多处原句必须重复使用同一 source。每条引文单独列出。
                格式示例，需独立判断并替换示例文字：
                {"checks":[{"claim":"\(first.claim)","part":\(first.part),"verdict":"pass","reason":"核查理由","witnesses":[{"group":1,"source":"E\(n)","basis":"连续原句"}]}]}
                """
                let list = group.compactMap { unit -> String? in
                    let parts = order.filter { $0.claim == unit.id && pending.contains($0) }.map { String($0.part) }
                    guard !parts.isEmpty else { return nil }
                    return "claim=\(unit.id) part=\(parts.joined(separator:",")) 可用 source=\(unit.evidence.map { "E\($0)" }.joined(separator:","))"
                }
                exampleID = n
                checklist = "\n本轮须返回 \(pending.count) 项，保留原编号。只返回完整 JSON 对象，checks 必须逐项填写，理由中的引号用「」。\n"+list.joined(separator:"\n")
                context += checklist
            }
            let menu = Self.quoteMenu(policy.usesSets ? references.compactMap { sources.originals[$0] } : [])
            let example = exampleID.flatMap { n in menu.entries.keys.filter { menu.entries[$0]?.0 == n }.min() }
            let useMenu = example != nil && context.count + menu.guide.count <= 24000
            let caution = useMenu ? "\n补核仍只返回片号。证据不足用 revise，不可勉强选择。" :
                "\n短引只能来自该段正文，不能连同资料名、原段号或标题一起引用。保留所有未通过项，证据不足给出 revise。"
            let format = useMenu ? """

            basis 字段只能填原文定位表中属于 source 的片号字符串，禁止抄写原句。系统会逐字回填。每个 basis 填一个片号；需要多片时逐条列出多个 witness，保持各自的 group 和 source 不变。证据不足用 revise。reason 一句写明理由，建议不超过 50 字，禁用半角双引号。
            """ : ""
            let accepted = try await request(.review,prompt + retry,context,ask,progress,
                detail:(attempt == 0 ? "分批核查 " : "补核漏项 ")+scope,formatHint:format,
                quoteGuide:useMenu ? (example ?? "",menu.guide,checklist) : nil,finalReviewHint:attempt == 1 ? caution : nil) { raw -> [ClauseKey:ClauseVerdict] in
                struct Packet: Decodable { let checks: [ClauseVerdict] }
                let replies = policy.usesSets ? try proseAnswer(Packet.self,raw).checks : try proseAnswer([ClauseVerdict].self,raw)
                let rows = replies.map { row -> ClauseVerdict in
                    guard useMenu, let witnesses = row.witnesses else { return row }
                    let literal = witnesses.flatMap { $0.expanded(using:menu,sources:sources) }
                    return .init(claim:row.claim,part:row.part,verdict:row.verdict,reason:row.reason,
                                 evidence:row.evidence,basis:row.basis,witnesses:literal)
                }
                guard rows.allSatisfy({ pending.contains($0.key) }) else {
                    throw ResearchFailure("不能核查清单以外的编号。")
                }
                if policy.usesSets && rows.isEmpty {
                    throw ResearchFailure("本批有 \(pending.count) 个待核分句，不能返回空列表。")
                }
                var found = [ClauseKey:ClauseVerdict]()
                let groups = Dictionary(grouping:rows,by:\.key)
                for key in pending {
                    guard let matches = groups[key], matches.count == 1, let row = matches.first,
                          !row.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                          let unit = byID[key.claim] else { continue }
                    if row.verdict == "pass" {
                        if attempt == 1 && row.reliesOnHeader(visible:Set(references),sources:sources,usesSets:policy.usesSets) {
                            found[key] = ClauseVerdict(claim:key.claim,part:key.part,verdict:"revise",
                                reason:"第\(key.part)句的短引混入标题、定位标签或选材初判。原段正文能否独立支持该句须重新核实，不能据标签认定事实。",
                                evidence:nil,basis:nil,witnesses:[])
                            continue
                        }
                        if policy.usesSets {
                            guard let sets = row.alternatives(allowed:Set(references),sources:sources) else { continue }
                            let missing = Set(sets.joined()).subtracting(unit.evidence)
                            if !missing.isEmpty {
                                // Give a transcription error one targeted retry. A complete reply
                                // still relying on a verified but uncited neighbour needs a new
                                // editorial decision, never a pass or an automatic citation.
                                guard attempt == 1 else { continue }
                                let ids = missing.sorted().map { "E\($0)" }.joined(separator:"、")
                                found[key] = ClauseVerdict(claim:key.claim,part:key.part,verdict:"revise",
                                    reason:"第\(key.part)句补核仍使用本条未引用的 \(ids)。请核对现有引文是否足够，按原文补证、收窄或驳回不当要求，重新验收。",
                                    evidence:nil,basis:nil,witnesses:[])
                                continue
                            }
                        } else {
                            guard let id = row.evidence, let quote = row.basis, unit.evidence.contains(id),
                                  (4...120).contains(quote.trimmingCharacters(in:.whitespacesAndNewlines).count),
                                  quote.count <= 120, sources.originals[id]?.text.contains(quote) == true else { continue }
                        }
                    } else {
                        guard row.verdict == "revise" else { continue }
                        if policy.usesSets {
                            guard row.witnesses?.isEmpty == true, row.evidence == nil, row.basis == nil else { continue }
                        } else if row.evidence == nil || row.basis == nil { continue }
                    }
                    found[key] = row
                }
                // Persist partial first-pass work, but never cache a failed final repair.
                // Otherwise resuming would keep replaying the same invalid proof forever.
                if attempt == 1 && found.count != pending.count {
                    let keys = order.filter { pending.contains($0) && found[$0] == nil }
                    let missing = keys.map { "\($0.claim) 第\($0.part)句" }.joined(separator:"、")
                    throw ResearchFailure("补核仍有遗漏、重复或错引（\(missing)）。原有判断未通过，可从断点继续。")
                }
                return found
            }
            verified.merge(accepted) { kept,_ in kept }
        }
        guard verified.count == order.count else {
            throw ResearchFailure("补核后仍有遗漏、重复或错引。未通过本批审查。")
        }
        if policy.usesSets {
            var support = (trace.support ?? []).filter { byID[$0.claim] == nil }
            for key in order {
                guard let unit = byID[key.claim], let row = verified[key], row.verdict == "pass",
                      let sets = row.alternatives(allowed:Set(unit.evidence),sources:sources) else { continue }
                var spans = [Int:String]()
                for id in Set(sets.joined()) {
                    if let p = sources.originals[id] { spans[id] = ResearchTrace.Window(p).digest }
                }
                support.append(.init(claim:key.claim,signature:ResearchTrace.Support.key(unit),
                                     part:key.part,alternatives:sets,spans:spans))
            }
            trace.support = support
        }
        return group.compactMap { item in
            let reasons = order.filter { $0.claim == item.id }.compactMap { key in
                verified[key].flatMap { $0.verdict == "revise" ? $0.reason : nil }
            }
            return reasons.isEmpty ? nil : Finding(id:item.id,verdict:"revise",reason:reasons.joined(separator:"；"))
        }
    }
}
