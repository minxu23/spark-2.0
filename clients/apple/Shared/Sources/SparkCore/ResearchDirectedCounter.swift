import Foundation

extension ResearchPipeline {
    /// A disputed locator must not cause the other objections to disappear.
    /// Preserve distinct locations as a contiguous excerpt of the same original.
    /// If the locator cannot be verified, require the editor to examine that
    /// entire window. The model's purported quote is never substituted for it.
    static func disputedSpan(_ proposed:String, in original:ResearchCorpus.Passage, menu:QuoteMenu) -> (String,Bool) {
        if let single = menu.resolve(proposed,in:original) { return (single,true) }
        let references = proposed.components(separatedBy:CharacterSet(charactersIn:",，、")).map {
            $0.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        let parts = quoteSpans(original.text)
        let indices = references.compactMap { label -> Int? in
            guard let (source,_) = menu.entries[label], source == original.id,
                  let value = label.split(separator:".").last.flatMap({ Int($0) }), parts.indices.contains(value-1) else { return nil }
            return value-1
        }
        if indices.count == references.count, let first = indices.min(), let last = indices.max() {
            return (parts[first...last].joined(),true)
        }
        return (original.text,false)
    }

    /// Partition using exactly the critic's rendered material, including the
    /// locator table. Strip triage before measuring and preserve every window.
    static func dissentContext(_ group:[ResearchCorpus.Passage]) -> (String,QuoteMenu) {
        let originals = group.map { value in
            var row = value
            row.assessment = nil
            return row.citation
        }.joined(separator:"\n")
        let menu = quoteMenu(group,previewLength:10)
        return (originals+menu.guide,menu)
    }

    static func dissentPackets(_ passages:[ResearchCorpus.Passage]) -> [[ResearchCorpus.Passage]] {
        var result = [[ResearchCorpus.Passage]](), batch = [ResearchCorpus.Passage]()
        var size = 0
        for passage in passages {
            let extra = dissentContext([passage]).0.count + 1
            if !batch.isEmpty && size+extra > 22800 { result.append(batch); batch = []; size = 0 }
            batch.append(passage)
            size += extra
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }

    func directedDissent(_ group:[ResearchCorpus.Passage], index:Int, ask:@escaping Ask,
                         progress:@escaping Progress) async throws -> [BlindObjection] {
        let (context,menu) = Self.dissentContext(group)
        if context.count > 23200 && group.count > 1 {
            let half = group.count/2
            let first = try await directedDissent(Array(group.prefix(half)),index:index,ask:ask,progress:progress)
            return first + (try await directedDissent(Array(group.dropFirst(half)),index:index,ask:ask,progress:progress))
        }
        return try await request(.challenge,"""
        \(direction) 不看作者答案，独立审读每一原段。提出有可能实质改变主要结论的反例、竞争解释、验证障碍、同源或口径错误，按改变结论的程度排序。合并同类问题，通常提出一到两条实质反证，若还有独立且关键的反证仍须逐一列出，不列泛泛风险。issue 用约40字说明质疑和边界，给出具体依据。
        只返回 JSON 数组 [{"evidence":23,"basis":"E23.2","issue":"待核推断与反例"}]。evidence 取本批原段的 E 号整数，basis 用定位表中该原段最能支持异议的一处片号。无实质异议返回 []。
        """,context,ask,progress,detail:"独立反证登记 \(index+1)") { raw in
            let values = try proseAnswer([BlindObjection].self,raw)
            var seen = Set<String>(), result = [BlindObjection]()
            for value in values {
                guard let p = group.first(where:{ $0.id == value.evidence }),
                      !value.issue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                    throw ResearchFailure("只用本批已有的原段整数号，提供具体异议。")
                }
                let (basis,verified) = Self.disputedSpan(value.basis,in:p,menu:menu)
                let issue = (verified ? "" : "定位未通过，按完整原段重新查证。")+value.issue
                if seen.insert("\(p.id)\n"+basis+"\n"+issue).inserted {
                    result.append(.init(evidence:p.id,basis:basis,issue:issue))
                }
            }
            return result
        }
    }

    struct ChallengeRow: Decodable {
        let number: Int
        let claim: String?
        let reason: String
        let outcome:Resolution.Outcome
    }

    static func rulingClaims(_ row:Resolution) -> Set<String> {
        var ids = Set(row.reason.matches(of:/C[0-9]+\.[0-9]+/).map { String($0.0) })
        ids.insert(row.claim)
        return ids
    }

    struct Dispute {
        let objection:BlindObjection
        let prior:Resolution?
        var supplements:[Int] = []
        var rebuttal:String?
        init(_ objection:BlindObjection) {
            self.objection = objection
            prior = nil
        }
        init(reopening row:Resolution) throws {
            guard let issue = row.issue, !issue.isEmpty else { throw ResearchFailure("复裁缺少原始异议。") }
            objection = .init(evidence:row.evidence,basis:row.basis,issue:issue)
            prior = row
            supplements = row.supplements ?? []
        }
        mutating func include(_ extra:[Int]) {
            var seen = Set(supplements)
            supplements += extra.filter { seen.insert($0).inserted }
        }
    }

    /// First assignment sees the whole manuscript. A follow-up evaluates
    /// the same issue on the same claim with the current chain of premises.
    static func disputeContext(_ batch:[Dispute], body:[Unit], sources:Sources) throws -> String {
        let allowed = Dictionary(uniqueKeysWithValues:body.map { ($0.id,$0) })
        var required = Set<String>()
        let first = batch.allSatisfy { $0.prior == nil }
        let tasks = try batch.enumerated().map { n,ticket -> String in
            let row = ticket.objection
            guard !row.basis.isEmpty, sources.originals[row.evidence]?.text.contains(row.basis) == true else {
                throw ResearchFailure("无法定位反证。")
            }
            var text = "\(n+1) E\(row.evidence) 原文短引「\(row.basis)」\n异议 "+row.issue
            if !first {
                guard let old = ticket.prior, allowed[old.claim] != nil else {
                    throw ResearchFailure("复裁对象已不存在，须重新确定异议归属。")
                }
                required.formUnion(rulingClaims(old).filter { allowed[$0] != nil })
                text += "\n固定判断 \(old.claim) · 上轮 \(old.outcome.rawValue) · "+old.reason
                guard ticket.supplements.allSatisfy({ sources.originals[$0] != nil }) else {
                    throw ResearchFailure("复裁缺少此前提供的补证，须核对原段。")
                }
                text += ticket.supplements.isEmpty ? "\n本条无补证。" : "\n对应补证 \(ticket.supplements)，需核实是否足以解决异议。"
                if let appeal = ticket.rebuttal { text += "\n作者异议（待核）"+appeal }
            }
            return text
        }.joined(separator:"\n")
        var queue = Array(required)
        while let id = queue.popLast() {
            guard let item = allowed[id] else { throw ResearchFailure("复裁缺少前提判断。") }
            for parent in item.dependencies where required.insert(parent).inserted { queue.append(parent) }
        }
        let article = body.filter { first || required.contains($0.id) }.map(\.proof).joined(separator:"\n")
        let refs = Set(batch.flatMap { [$0.objection.evidence] + $0.supplements }).sorted()
        return "待审正文\n"+article+"\n待裁异议\n"+tasks+originGuide(refs,sources:sources)+"\n原段\n"+sources.reviewText(refs)
    }

    /// Validate by ticket number, never by array position or E number.
    /// Two independent issues can cite the same evidence.
    static func matchVerdicts(_ rows:[ChallengeRow], jobs:[Dispute], allowed:[String:Unit]) throws -> [Resolution?] {
        let grouped = Dictionary(grouping:rows,by:\.number)
        guard grouped.keys.allSatisfy({ $0 > 0 && $0 <= jobs.count }) else {
            throw ResearchFailure("返回了本批以外的异议序号。")
        }
        let matches:[Resolution?] = jobs.enumerated().map { i,ticket in
            guard let values = grouped[i+1], values.count == 1, let answer = values.first,
                  let id = answer.claim ?? ticket.prior?.claim, let item = allowed[id],
                  !answer.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  ticket.prior == nil || ticket.prior?.claim == id else { return nil }
            let entry = ticket.objection
            return Resolution(evidence:entry.evidence,claim:item.id,outcome:answer.outcome,reason:answer.reason,
                              basis:entry.basis,chapter:item.section,issue:entry.issue,
                              supplements:ticket.supplements.isEmpty ? nil : ticket.supplements)
        }
        guard matches.contains(where:{ $0 != nil }) else {
            throw ResearchFailure("必须逐项答复，复裁只可针对指定的原判断，不能更换对象。")
        }
        return matches
    }

    func weigh(_ challenges:[Dispute], body:[Unit], sources:Sources,
               ask:@escaping Ask, progress:@escaping Progress) async throws -> [Resolution] {
        guard !challenges.isEmpty else { return [] }
        let allowed = Dictionary(uniqueKeysWithValues:body.map { ($0.id,$0) })
        let first = challenges[0].prior == nil
        let instruction = first
            ? "就每条异议定位最受影响的正文 C 判断。与核心机制或可核验性有关的重要遗漏也须退修。"
            : "逐条核对固定判断是否符合上轮要求。判断编号由系统绑定，答复只填异议序号、裁决和理由，省略 claim。对已处理的疑点，只有本版或前提出现实质冲突才退修，说明哪句仍与原段冲突。不借复裁更换对象或扩大范围。只用本条原段与对应补证，不得借用同批其他判断的补证。若上下文不足选 pending。"
        let example = first
            ? #"{"number":1,"claim":"C1.1","outcome":"addressed","reason":"具体依据"}"#
            : #"{"number":1,"outcome":"addressed","reason":"指出本次已满足的条件"}"#
        let label = first ? "对照全文裁决" : "复裁原判断"
        var results = [Resolution]()
        var cursor = 0
        while cursor < challenges.count {
            try Task.checkCancellation()
            var end = min(cursor+10,challenges.count)
            var batch = Array(challenges[cursor..<end])
            var context = try Self.disputeContext(batch,body:body,sources:sources)
            while context.count > 22600 && end > cursor+1 {
                end -= 1
                batch.removeLast()
                context = try Self.disputeContext(batch,body:body,sources:sources)
            }
            guard context.count <= 23500 else { throw ResearchFailure("异议与依据超过单次复核容量，不能裁去原文。") }
            let start = cursor
            cursor = end
            let jobs = batch
            var answers:[Resolution?]
            do {
                answers = try await request(.adjudicate,"""
                \(direction) \(instruction) 逐项比较研究对象、时间、基线、条件、因果与实际措辞。先核实原句确实作出被质疑的断言。异议仅是其他话题、不同样本或文中已经明示的局限，用 incomparable 或 addressed，不要求每条判断讨论全部资料。仅在该错误实质影响结论时退修。\(typedRules)
                outcome 仅限 addressed（原判断明确处理了该边界）、incomparable（解释为何条件不适用或未提出该主张）、duplicate（有同源依据）、revise（须改，给具体改法）、pending（无法判定）。
                只输出 JSON 数组 [\(example)]。理由约40字。number 是本批的异议序号，从1到\(batch.count)，不是 E 号，不重不漏。理由精简，已说明的边界直接点明，避免复述大段前文。
                """,context,ask,progress,detail:"\(label) \(start+1)–\(end)/\(challenges.count)") { raw in
                    let rows = try directedRows(ChallengeRow.self,raw,expected:jobs.count)
                    return try Self.matchVerdicts(rows,jobs:jobs,allowed:allowed)
                }
            } catch let failure as ResearchFailure where failure.invalidResponse && batch.count > 1 {
                let mid = batch.count/2
                for half in [Array(batch.prefix(mid)),Array(batch.dropFirst(mid))] {
                    results += try await weigh(half,body:body,sources:sources,ask:ask,progress:progress)
                }
                continue
            }
            let missing = answers.indices.filter { answers[$0] == nil }
            if !missing.isEmpty {
                // At least one ticket was accepted, so this always shrinks.
                let retry = try await weigh(missing.map { jobs[$0] },body:body,sources:sources,ask:ask,progress:progress)
                guard retry.count == missing.count else { throw ResearchFailure("补查异议数量不符。") }
                for (index,value) in zip(missing,retry) { answers[index] = value }
            }
            results += answers.compactMap { $0 }
        }
        return results
    }

    struct DirectedEdits {
        var parts:[Part]
        var challenges = [String:String]()
        var failures = [String:String]()
    }

    private struct DirectedPatch:Decodable {
        struct Appeal:Decodable { let reason:String, evidence:Int, quote:String }
        let id:String
        let change:Statement?
        let challenge:Appeal?
        enum Keys:CodingKey { case id, change, challenge }
        init(from decoder:Decoder) throws {
            let box = try decoder.container(keyedBy:Keys.self)
            id = (try? box.decode(String.self,forKey:.id)) ?? ""
            change = box.contains(.challenge) ? nil : try? box.decode(Statement.self,forKey:.change)
            challenge = box.contains(.change) ? nil : try? box.decode(Appeal.self,forKey:.challenge)
        }

        @MainActor func valid(for order:EditorialOrder, sources:Sources) -> Bool {
            if let change {
                return (try? ResearchPipeline.checkParagraphs([change],allowed:Set(order.evidence))) != nil
            }
            guard let appeal = challenge, order.target.evidence.contains(appeal.evidence),
                  !appeal.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  appeal.quote.trimmingCharacters(in:.whitespacesAndNewlines).count >= 4,
                  sources.originals[appeal.evidence]?.text.contains(appeal.quote) == true else { return false }
            return true
        }
    }

    /// One malformed row cannot discard its siblings. Only the missing rows
    /// get a second job, and only the editor can grant an author's appeal.
    func correctDirected(_ body:[Part], orders:EditorialDesk.Orders, sources:Sources,
                         ask:@escaping Ask, progress:@escaping Progress) async throws -> DirectedEdits {
        let todo = body.flatMap(\.items).filter { orders[$0.id] != nil }
        try Journal.checkTargets(todo.map(\.id),expected:Array(orders.keys))
        var result = DirectedEdits(parts:body)
        var edited = [String:Unit]()
        func attempt(_ batch:[Unit], repair:Bool) async throws {
            try Task.checkCancellation()
            let keys = batch.map(\.id)
            let context = try Self.editContext(batch,orders:orders,sources:sources)
            guard context.count <= Self.editRoom else {
                for id in keys { result.failures[id] = "必要原文超出退修容量，未删减原文，暂缓本条。" }
                return
            }
            let changes:[DirectedPatch]
            do {
                changes = try await request(.revise,"""
                \(direction) 仅修改下列判断，逐项落实要求，保持原研究目的、技术细节和连贯性。先定位有问题的分句，再重建一个可核验主张，用一至两句。若事实与推论混杂，事实仅保留有归因的原始观测。越出证据范围的推断直接撤掉，确有检验价值的判断可以改成假设并写出可能推翻它的观测。禁止照抄旧句、只改语气或空泛认错。尽量使用足以支持它的最小引文组，忌堆叠弱引文。\(typedRules)
                直接替换正文，不写编辑过程和编号。错误的数字、因果或归属须纠正，缺证据就指出具体缺口和检验方法，不能靠改标签过关。每项只能引用该项可用的 E 号，不得借用同批其他判断的引文。查证时先对照原文与异议，保留成立的边界，不能为了退修补写未经证实的主张。
                每个编号一条，id 必须依次为 \(keys.joined(separator:"、"))，只输出 JSON 数组 [{"id":"C1.1","change":{"kind":"观点","text":"修改后的完整段落","evidence":[1]}}]。
                仅当原判断成立而要求越界，可保留原句并申请一次独立裁决，用 {"id":"C1.1","challenge":{"reason":"越界原因","evidence":1,"quote":"原判断所引原文中的连续短引，至少四字"}} 替代该条，不能同时改稿。
                """,context,ask,progress,detail:keys.joined(separator:" ")) { raw in
                    let values = try directedRows(DirectedPatch.self,raw,expected:batch.count)
                    let grouped = Dictionary(grouping:values,by:\.id)
                    let valid = keys.compactMap { id -> DirectedPatch? in
                        guard let order = orders[id], let rows = grouped[id], rows.count == 1,
                              let patch = rows.first, patch.valid(for:order,sources:sources) else { return nil }
                        return patch
                    }
                    guard !valid.isEmpty else { throw ResearchFailure("逐条给出唯一修改或有原文的异议，核对各条可用引文。") }
                    return valid
                }
            } catch let error as ResearchFailure where error.invalidResponse {
                try Task.checkCancellation()
                for id in keys { result.failures[id] = "退修未返回可验证的修改或原文异议。" }
                return
            }
            for patch in changes {
                guard let item = orders[patch.id]?.target else { throw ResearchFailure("退修编号失配。") }
                if let appeal = patch.challenge {
                    result.challenges[patch.id] = "E\(appeal.evidence)「\(appeal.quote)」"+appeal.reason
                } else if let row = patch.change {
                    edited[item.id] = Unit(id:item.id,section:item.section,kind:row.kind,text:row.text,
                        evidence:Set(row.evidence).sorted(),dependencies:item.dependencies,revision:item.revision+1)
                }
            }
            let missing = batch.filter { edited[$0.id] == nil && result.challenges[$0.id] == nil }
            if !repair && !missing.isEmpty { try await attempt(missing,repair:true) }
            else { for item in missing { result.failures[item.id] = "补交后仍无可验证的修改。" } }
        }
        for batch in try Self.editPackets(todo,orders:orders,sources:sources) {
            try await attempt(batch,repair:false)
        }
        for n in result.parts.indices { result.parts[n].items = body[n].items.map { edited[$0.id] ?? $0 } }
        stream.propose(todo.compactMap { edited[$0.id] },reasons:orders.mapValues(\.instructions))
        return result
    }
}
