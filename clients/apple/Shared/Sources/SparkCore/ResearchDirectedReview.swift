import Foundation

extension ResearchPipeline {
    struct ClauseSupportRow: Decodable {
        let clause: Int
        let basis: String?
        let evidence: [Int]
    }
    struct CheckRow: Decodable {
        let id, status, reason: String
        let support: [[Int]]?
        var basis: [String]? = nil
        var clauseSupport: [ClauseSupportRow]? = nil
        var resolved:[Int]? = nil
        var overruled:Bool? = nil
        var delta:Contrast? = nil

        /// A reviewer's overall pass cannot override its own clause-level finding.
        func factVerdict(for item:Unit) throws -> CheckRow {
            guard status == "pass", item.kind == "事实" else { return self }
            guard id == item.id, let basis, basis.count == ResearchPipeline.clauses(item).count,
                  !basis.isEmpty, basis.allSatisfy({ ["原文","推断","缺证"].contains($0) }) else {
                throw ResearchFailure("\(item.id) 的事实核查须逐句标明原文、推断或缺证。")
            }
            let disputed = basis.indices.filter { basis[$0] != "原文" }
            guard !disputed.isEmpty else { return self }
            let parts = disputed.map { "第\($0+1)句为"+basis[$0] }.joined(separator:"、")
            return CheckRow(id:id,status:"revise",reason:parts+"。事实仅保留原文直接支持的内容，明确归因，另行论证推断。"+reason,support:nil)
        }
    }

    /// A malformed support array in one row must not trigger another
    /// model request for every valid sibling. Count malformed duplicates.
    private struct ReviewFragment:Decodable {
        let id:String?
        let row:CheckRow?
        private enum Key:CodingKey { case id }
        init(from decoder:Decoder) throws {
            let fields = try decoder.container(keyedBy:Key.self)
            id = try? fields.decode(String.self,forKey:.id)
            row = try? CheckRow(from:decoder)
        }
    }

    /// One ledger per run. Checkpoint replay reconstructs it through the same validators.
    struct ProofLedger {
        var accepted = [String:String]()
        var proofs = [String:[ResearchTrace.Support]]()
        var reasons = [String:String]()
        var reused = 0
        var checked = 0
        var unverified = Set<String>()

        func key(_ item:Unit, sources:Sources) -> String {
            var fields = [ResearchTrace.Support.key(item)] + item.dependencies
            for id in item.evidence {
                if let p = sources.originals[id] {
                    fields += [String(p.source), String(p.paragraph),String(p.offset),p.title,p.text]
                }
            }
            return ResearchArchive.fingerprint("typed-review-2",fields)
        }
        mutating func invalidated(_ version:Journal.Version, sources:Sources) -> Set<String> {
            let body = version.sections.flatMap(\.items)
            let keys = Set(body.map(\.id))
            let stale = body.filter { item in
                accepted[item.id] != key(item,sources:sources) ||
                !Set(item.dependencies).isSubset(of:keys) ||
                ResearchTrace.checkedSupport(proofs[item.id] ?? [],for:item,digest:{ n in
                    sources.originals[n].map { ResearchArchive.fingerprint("passage",[$0.text]) }
                }) == nil
            }
            let ids = version.affected(by:Set(stale.map(\.id)))
            for id in ids { accepted[id] = nil; proofs[id] = nil; reasons[id] = nil }
            return ids.intersection(keys)
        }
    }

    /// Convergent mode accepts clause-keyed objects or 2D arrays, prunes unused
    /// citations deterministically, and avoids rejecting transitional prose.
    static func normalizedConvergentSupport(row: CheckRow, item: Unit, sources: Sources) -> (support: [[Int]], basis: [String]?, used: [Int], pruned: [Int])? {
        let allowed = Set(item.evidence)
        let clauseList = clauses(item)
        guard !clauseList.isEmpty, row.status == "pass" else { return nil }
        var groups: [[Int]]
        var basis = row.basis
        if let keyed = row.clauseSupport, !keyed.isEmpty {
            let valid = keyed.filter { (1...clauseList.count).contains($0.clause) }
            guard !valid.isEmpty else { return nil }
            let byClause = Dictionary(valid.map { ($0.clause, $0) }, uniquingKeysWith: { first, _ in first })
            var built = [[Int]]()
            var builtBasis = [String]()
            let hasAnyBasis = valid.contains { $0.basis != nil }
            for idx in 1...clauseList.count {
                let text = clauseList[idx - 1]
                if let entry = byClause[idx] {
                    let clean = Set(entry.evidence).intersection(allowed).filter { sources.originals[$0] != nil }.sorted()
                    if clean.isEmpty && text.contains(where: \.isNumber) { return nil }
                    built.append(clean)
                    if hasAnyBasis { builtBasis.append(entry.basis ?? "原文") }
                } else {
                    if text.contains(where: \.isNumber) { return nil }
                    built.append([])
                    if hasAnyBasis { builtBasis.append("原文") }
                }
            }
            let allUsed = Set(built.flatMap { $0 }).sorted()
            guard !allUsed.isEmpty else { return nil }
            // Inherit nearest supporting citation only for non-numeric transitional clauses.
            var last = allUsed[0]
            for i in built.indices {
                if built[i].isEmpty { built[i] = [last] }
                else { last = built[i][0] }
            }
            groups = built
            if hasAnyBasis && builtBasis.count == clauseList.count { basis = builtBasis }
        } else if let raw = row.support, raw.count == clauseList.count {
            var cleaned = [[Int]]()
            for g in raw {
                let unique = Set(g).intersection(allowed).filter { sources.originals[$0] != nil }.sorted()
                guard !unique.isEmpty else { return nil }
                cleaned.append(unique)
            }
            guard !cleaned.isEmpty else { return nil }
            groups = cleaned
        } else {
            return nil
        }
        let used = Set(groups.flatMap { $0 }).sorted()
        guard !used.isEmpty, Set(used).isSubset(of: allowed) else { return nil }
        let pruned = item.evidence.filter { !used.contains($0) }
        return (groups, basis, used, pruned)
    }

    static func convergentProof(row: CheckRow, item: Unit, sources: Sources) -> (unit: Unit, row: CheckRow, proofs: [ResearchTrace.Support], note: String?)? {
        guard row.id == item.id, !row.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              row.status == "pass",
              let normalized = normalizedConvergentSupport(row: row, item: item, sources: sources) else { return nil }
        var effective = item
        var notes = [String]()
        if !normalized.pruned.isEmpty {
            effective = Unit(id: item.id, section: item.section, kind: item.kind, text: item.text,
                             evidence: normalized.used, dependencies: item.dependencies, revision: item.revision)
            notes.append("\(item.id) 自动移除未用引文 \(normalized.pruned.map { "E\($0)" }.joined(separator: "、"))")
        }
        var effectiveBasis = normalized.basis
        if effective.kind == "事实", let basis = normalized.basis, basis.count == clauses(effective).count {
            let allowedLabels = Set(["原文", "推断"])
            if basis.contains("缺证") || !basis.allSatisfy({ allowedLabels.contains($0) }) {
                return nil
            }
            if basis.contains("推断") {
                guard basis.contains("原文"),
                      ResearchCalculation.probabilityIssue(effective.text, evidence: effective.evidence.compactMap { sources.originals[$0]?.text }) == nil
                else { return nil }
                effective = Unit(id: effective.id, section: effective.section, kind: "观点", text: effective.text,
                                 evidence: effective.evidence, dependencies: effective.dependencies, revision: effective.revision + 1)
                effectiveBasis = nil
                notes.append("\(item.id) 含合理推论，自动由事实收窄为观点")
            }
        }
        let updatedRow = CheckRow(id: effective.id, status: "pass", reason: row.reason,
                                  support: normalized.support, basis: effectiveBasis,
                                  clauseSupport: nil, resolved: row.resolved,
                                  overruled: row.overruled, delta: row.delta)
        guard let proofs = try? directedProof(updatedRow, effective, sources: sources) else { return nil }
        return (effective, updatedRow, proofs, notes.isEmpty ? nil : notes.joined(separator: "；"))
    }

    static func directedProof(_ row:CheckRow, _ item:Unit, sources:Sources) throws -> [ResearchTrace.Support] {
        guard row.id == item.id, !row.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              ["pass","revise"].contains(row.status) else { throw ResearchFailure("逐项填写状态和具体依据。") }
        guard row.status == "pass" else { return [] }
        guard try row.factVerdict(for:item).status == "pass" else {
            throw ResearchFailure("推断或缺证分句不可按事实签发。")
        }
        func digest(_ id:Int) -> String? {
            sources.originals[id].map { ResearchArchive.fingerprint("passage",[$0.text]) }
        }
        guard let groups = row.support, Set(groups.flatMap { $0 }) == Set(item.evidence),
              groups.count == clauses(item).count else {
            throw ResearchFailure("\(item.id) 需要\(clauses(item).count)组分句依据，联合覆盖且只用 \(item.evidence)；多余引文须退修。")
        }
        let result = groups.enumerated().map { n,ids in
            ResearchTrace.Support(claim:item.id,signature:ResearchTrace.Support.key(item),part:n+1,
                alternatives:[ids],spans:Dictionary(uniqueKeysWithValues:Set(ids).map { ($0,digest($0) ?? "") }))
        }
        guard let checked = ResearchTrace.checkedSupport(result,for:item,digest:digest) else {
            throw ResearchFailure("\(item.id) 每句需要非空、不重复、本段已有且可定位的 E 号。")
        }
        return checked
    }

    var typedRules: String {
        """
        事实核实原文归属、数字分母、比较基线、时间和范围，二手报道只支持有归因的陈述。E号是片段，资料号是文档，同一资料多段不等于多来源。不同文档、同一实验的转述及共享样本不能自动算作独立复现。来源关系未明时不得宣称独立。
        观点或建议核实事实前提、推理桥梁、替代解释和适用范围。假设核实提出它的依据、能区分结果的观测和推翻条件。
        观点不要求原文已提出同一建议，假设不要求原文已证明，但不能借标签掩盖无根据的事实。区分工作流局部和端到端，检验能力和观测结果。尤其检查段落首句与收尾的范围，单个样本不能支撑行业性、不可压缩、首要或唯一的结论。
        """
    }

    /// Completion is per claim. Request only missing or malformed rows again.
    func examine(_ batch:[Unit], sources:Sources, pass:Int, orders:EditorialDesk.Orders = [:], body:[Unit] = [], repair:Bool = false,
                 ask:@escaping Ask, progress:@escaping Progress) async throws -> [CheckRow] {
        guard !batch.isEmpty else { return [] }
        // Empty or contradictory model output is a missing verdict, never a
        // pass. Only a later review of a corrected claim can clear this state.
        func unverified(_ item:Unit) -> CheckRow {
            CheckRow(id:item.id,status:"unverified",
                     reason:"审阅未返回完整逐句依据。请分清事实与推论，保留有依据的核心判断，移除多余引文并逐句复核。",support:nil)
        }
        // Old citations and disputed originals are context, never automatic support.
        let ids = Set(batch.flatMap { $0.evidence + (orders[$0.id]?.requiredEvidence ?? []) }).sorted()
        guard ids.allSatisfy({ sources.originals[$0] != nil }) else { return batch.map(unverified) }
        let lines = batch.map { item in
            let clauses = Self.clauses(item).enumerated().map { "句\($0.offset+1) "+$0.element }.joined(separator:" ")
            var notes = orders[item.id].map { "\n核查要求 "+$0.instructions } ?? ""
            notes += Self.originGuide(item.evidence,sources:sources)
            if let order = orders[item.id], order.target.text != item.text {
                notes += "\n退修前的判断（只作对比）"+order.target.text
                if Self.needsContrast(order.target,item) {
                    notes += "\n与原句高度相似，通过须填 delta 对象，before 为原句争议短引、after 为本次修正短引，各连续至少两字。"
                }
            }
            if !item.dependencies.isEmpty {
                let premise = body.filter { item.dependencies.contains($0.id) }.map(\.line).joined(separator:"\n")
                notes += "\n另核对当前前提能否支持这一步推理（只审本条，前提另审）\n"+premise
            }
            return "\(item.id)【\(item.kind)】引文\(item.evidence) "+clauses+notes
        }.joined(separator:"\n")
        let manifest = batch.map { item in
            let count = Self.clauses(item).count
            let basis = item.kind == "事实" ? "，pass 时 basis 共 \(count) 项" : ""
            let checks = orders[item.id]?.reviewerConditions ?? []
            let receipt = checks.count > 1 ? "。通过需逐项确认并填 resolved 数组，条件编号 \(checks)。异议另裁。" : ""
            let comparison = (orders[item.id]?.requiredEvidence ?? []).filter { !item.evidence.contains($0) }
            let limit = comparison.isEmpty ? "" : "。仅供对照 \(comparison)，禁止填入本条 support"
            return "\(item.id) 需 \(count) 组，全部 E 号 \(item.evidence)"+basis+receipt+limit
        }.joined(separator:"\n")
        let context = "原文\n"+sources.reviewText(ids)+"\n本次仅核查以下判断\n"+lines+"\n逐项返回\n"+manifest
        func splitBatch(retrying:Bool) async throws -> [CheckRow] {
            let mid = batch.count/2
            var result = [CheckRow]()
            for part in [Array(batch.prefix(mid)),Array(batch.dropFirst(mid))] {
                result += try await examine(part,sources:sources,pass:pass,orders:orders,body:body,repair:retrying,ask:ask,progress:progress)
            }
            return result
        }
        if context.count > 23500 {
            if batch.count == 1 { return batch.map(unverified) }
            return try await splitBatch(retrying:repair)
        }
        let targets = batch.map(\.id)
        let hearing = batch.contains { orders[$0.id]?.challenge != nil }
        let rule = hearing ? "独立裁决作者异议。仅当原判断成立且退修要求越界，才可判 pass，并明确填写 overruled 为 true，给出驳回理由和逐句依据，否则 revise。" : ""
        let rows:[CheckRow]
        do {
            let basisRule = policy == .convergent
                ? "【事实】若判 pass，可按句编号返回 clauseSupport 数组 [{\"clause\":1,\"basis\":\"原文\",\"evidence\":[1]}]，或填 basis 与 support；多余未用引文由系统自动裁剪。"
                : "【事实】若判 pass，另填 basis 数组，逐句独立选择「原文」「推断」「缺证」。"
            rows = try await request(hearing ? .adjudicate : (pass == 0 ? .review : .recheck),"""
            \(direction) 独立审阅每条判断及标出的每个分句。\(typedRules) \(rule)
            对有上一轮意见的判断，须核实实际改稿已消除问题。逐条核对条件，比较原句与改后句的范围、因果强度、数字、归属，理由指明具体实质变化。仅换措辞不得通过。旧引文和异议依据用于检查边界，support 只能引用本版该判断自己的原文。引文不足、张冠李戴、条件遗漏、无关引文或实质逻辑跳跃须 revise，指出可执行修改。措辞偏好不退。
            \(basisRule)原文指直接陈述或忠实转述，含归因、条件和范围。合理的推断仍是推断。任一句含推断或缺证都应 revise，不能因整体可信而放行。观点和假设按各自标准核查，无需 basis。
            理由凝练为一至两句（约40字），不复述整段。只输出 JSON 数组，每个待审 C 编号一项，id 不带句号后缀。pass 的 support 是按句顺序的二维整数数组，一句对应一组共同依据，组内用本条引文的 E 整数号，不重复，各组并集等于本条全部引用。两句可用相同证据。退修也必须返回一项，例如 {"id":"\(targets[0])","status":"revise","reason":"缺少直接依据","support":[]}。不可返回空数组。
            [{"id":"\(targets[0])","status":"pass","reason":"两句均有原文直接依据","basis":["原文","原文"],"support":[[2,4],[2]]}]。status 仅 pass 或 revise。例子里的数字不能照抄。即使全部通过也必须逐项回答。没有多余引文的前提下逐句核对，两句同用原段 8 则写 [[8],[8]]。每条的组数和范围以文末为准。
            \(repair ? "上次有未通过格式复核的条目。只复核本批，缺少依据、存在多余引文、仅部分语句成立或混合事实与推断时，直接列为 revise 并解释，不能省略。" : "")
            """,context,ask,progress,detail:"分型 "+targets.joined(separator:" ")) { raw in
                let values = try directedRows(ReviewFragment.self,raw,expected:batch.count)
                var valid = [CheckRow]()
                for item in batch {
                    let matching = values.filter { $0.id == item.id }
                    guard matching.count == 1, let row = matching.first?.row else { continue }
                    do {
                        if policy == .convergent {
                            if row.status == "pass", let narrowed = Self.convergentProof(row: row, item: item, sources: sources) {
                                valid.append(narrowed.row)
                                continue
                            }
                            if row.status == "pass" {
                                valid.append(.init(id: item.id, status: "revise", reason: "事实缺直接依据或引文不匹配，请收窄表述。"+row.reason, support: nil))
                                continue
                            }
                        }
                        let verdict = try row.factVerdict(for:item)
                        _ = try Self.directedProof(verdict,item,sources:sources)
                        if verdict.status == "pass", let order = orders[item.id] {
                            guard order.accepts(verdict.resolved), order.challenge == nil || verdict.overruled == true else {
                                throw ResearchFailure("须明确核完全部退修条件，驳回退修须提供独立裁决。")
                            }
                        }
                        if verdict.status == "pass", policy == .directed, let old = orders[item.id]?.target,
                           Self.needsContrast(old,item), verdict.delta?.validates(old,item) != true {
                            valid.append(.init(id:item.id,status:"revise",reason:"与旧句实质改动未获核实。只保留有原文依据的具体命题，明确修改争议推断。",support:nil))
                        } else {
                            valid.append(verdict)
                        }
                    } catch { if batch.count == 1 { throw error } }
                }
                guard !valid.isEmpty else { throw ResearchFailure("请按判断编号逐句核对，编号为 "+targets.joined(separator:"、")) }
                return valid
            }
        } catch let error as ResearchFailure where error.invalidResponse {
            // The request already had a format retry. Bound fan-out during
            // an outage to two halves instead of splitting down to every row.
            if batch.count > 1 && !repair { return try await splitBatch(retrying:true) }
            return batch.map(unverified)
        }
        let rest = batch.filter { item in !rows.contains(where: { $0.id == item.id }) }
        if rest.isEmpty { return rows }
        if repair { return rows + rest.map(unverified) }
        return rows + (try await examine(rest,sources:sources,pass:pass,orders:orders,body:body,repair:true,ask:ask,progress:progress))
    }

    func auditBody(_ version:Journal.Version, pass:Int, sources:Sources, ledger:inout ProofLedger,
                   orders:EditorialDesk.Orders = [:], deferred:Set<String> = [],
                   journal:inout Journal, ask:@escaping Ask,
                   progress:@escaping Progress) async throws -> [String:String] {
        var adjusted = [String:Unit]()
        return try await auditBody(version, pass: pass, sources: sources, ledger: &ledger,
                                   orders: orders, deferred: deferred, adjusted: &adjusted,
                                   journal: &journal, ask: ask, progress: progress)
    }

    func auditBody(_ version:Journal.Version, pass:Int, sources:Sources, ledger:inout ProofLedger,
                   orders:EditorialDesk.Orders = [:], deferred:Set<String> = [],
                   adjusted:inout [String:Unit],
                   journal:inout Journal, ask:@escaping Ask,
                   progress:@escaping Progress) async throws -> [String:String] {
        for (id,order) in orders where order.challenge != nil { ledger.accepted[id] = nil }
        let required = ledger.invalidated(version,sources:sources)
        let body = version.sections.flatMap(\.items)
        let eligible = body.filter { !deferred.contains($0.id) }
        let todo = eligible.filter { required.contains($0.id) }
        ledger.reused += eligible.count-todo.count
        let starting = ledger.checked
        defer {
            let completed = ledger.checked-starting
            journal.log.append("第\(pass+1)轮 · 实核 \(completed) · 沿用 \(eligible.count-todo.count) · 暂缓 \(deferred.count) · 缺回执或依据不全 \(todo.count-completed)")
        }
        var problems = [String:String]()
        let regular = todo.filter { orders[$0.id]?.challenge == nil }
        let appeals = todo.filter { orders[$0.id]?.challenge != nil }
        let jobs = try [regular,appeals].filter { !$0.isEmpty }.flatMap { try packets($0,sources:sources,space:17000) }
        for batch in jobs {
            let rows = try await examine(batch,sources:sources,pass:pass,orders:orders,body:body,ask:ask,progress:progress)
            try Journal.checkTargets(rows.map(\.id),expected:batch.map(\.id))
            for item in batch {
                guard let row = rows.first(where:{ $0.id == item.id }) else { throw ResearchFailure("核查遗漏") }
                if row.status == "unverified" { ledger.unverified.insert(item.id) }
                else { ledger.unverified.remove(item.id) }
                let issue = ResearchCalculation.probabilityIssue(item.text,evidence:item.evidence.compactMap { sources.originals[$0]?.text })
                journal.log.append("\(item.id) v\(item.revision) \(item.kind) · \(row.status) · "+row.reason)
                if row.status == "pass", issue == nil {
                    if policy == .convergent, let narrowed = Self.convergentProof(row: row, item: item, sources: sources) {
                        if let note = narrowed.note { journal.log.append(note) }
                        if narrowed.unit != item { adjusted[item.id] = narrowed.unit }
                        ledger.proofs[item.id] = narrowed.proofs
                        ledger.accepted[item.id] = ledger.key(narrowed.unit, sources: sources)
                        ledger.reasons[item.id] = narrowed.row.reason
                    } else {
                        ledger.proofs[item.id] = try Self.directedProof(row,item,sources:sources)
                        ledger.accepted[item.id] = ledger.key(item,sources:sources)
                        ledger.reasons[item.id] = row.reason
                    }
                } else { problems[item.id] = issue ?? row.reason }
            }
            let completed = rows.filter { $0.status != "unverified" }.map(\.id)
            ledger.checked += completed.count
            stream.checked(completed)
        }
        trace.support = body.flatMap { ledger.proofs[$0.id] ?? [] }
        return problems
    }
}
