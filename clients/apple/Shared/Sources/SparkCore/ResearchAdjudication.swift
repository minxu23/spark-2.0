import Foundation

extension ResearchPipeline {
    struct Finding: Codable {
        let id:String
        let verdict:String
        let reason:String
        var resolved:[Int]? = nil

        func enforcing(_ requirements:[String:[String]]) -> Finding {
            guard verdict == "pass", let tasks = requirements[id], !tasks.isEmpty else { return self }
            let ids = resolved ?? []
            guard ids.sorted() == Array(1...tasks.count) else {
                return Finding(id:id,verdict:"revise",reason:"未逐项确认全部验收条件。"+reason)
            }
            return self
        }
    }

    /// A work packet has no implicit off-screen evidence. Preserve every original, including
    /// footnotes and newly supplied metadata, when passing a decision to the verifier.
    func packets(_ rows:[Unit], sources:Sources, space:Int = 14500, includeEvidence:Bool = true) throws -> [[Unit]] {
        var result = [[Unit]](), batch = [Unit]()
        for row in rows {
            let next = batch + [row]
            let ids = Set(next.flatMap(\.evidence))
            if !batch.isEmpty && (next.count > (includeEvidence ? 9 : 60) || next.map(\.proof).joined(separator:"\n").count + (includeEvidence ? sources.text(ids.sorted()).count : 0) > space) {
                result.append(batch)
                batch = []
            }
            batch.append(row)
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }

    func verify(_ rows:[Unit], sources:Sources, extra:String,
                previous:[String:Unit] = [:], requirements:[String:[String]] = [:], ask:@escaping Ask, progress:@escaping Progress) async throws -> [Finding] {
        let rule = requirements.isEmpty ? "" : "每项增加 resolved 整数数组，仅列本编号已逐项核实的条件序号（从1开始），reason 按条件列出改动及直接依据，未全部满足只能 revise。"
        var findings = [Finding]()
        for batch in try packets(rows,sources:sources) {
            let keys = batch.map(\.id)
            let base = batch.map(\.proof).joined(separator:"\n")+"\n"+extra+"\n原文\n"
            let ids = try sources.fit(required:batch.flatMap(\.evidence),extra:sources.related(batch),room:23700-base.count)
            let checks = try await request(previous.isEmpty ? .review : .recheck,"""
            独立审阅下列判断。严格逐条核验依据、语义和关键数值，指出会改变论证的具体错误及验收条件。只认该判断实际列出的引文，邻段可用于找到补证途径。反例须有证据。复核时看原错误是否消失，允许补证、限定范围、删除无据部分、驳回误判。不要把一种修法当成唯一标准；单独判断每个完整句是否有据。不要把合理的推演要求成已发生事实。只有实质错误才判 revise，已解决或原异议不成立判 pass。一个编号的所有问题合在同一个 reason。
            只返回 JSON 数组 [{"id":"C1.1","verdict":"pass","reason":"依据或异议"}]，逐个覆盖 \(keys.joined(separator:"、"))，不审核其他编号。\(rule)
            """,base+sources.text(ids),ask,progress,detail:previous.isEmpty ? "核对判断":"异议验收") { raw in
                let list = try proseAnswer([Finding].self,raw)
                try Journal.checkTargets(list.map(\.id),expected:keys)
                guard list.allSatisfy({ ["pass","revise"].contains($0.verdict) && !$0.reason.isEmpty }) else {
                    throw ResearchFailure("需要 pass 或 revise 和具体核对理由。")
                }
                return list.map { $0.enforcing(requirements) }
            }
            let approvals = Set(checks.filter { $0.verdict == "pass" }.map(\.id))
            let passed = batch.filter { approvals.contains($0.id) }
            var overrides = [String:Finding]()
            if editorChecksSelfReview && !passed.isEmpty {
                let independent = try await editorialCheck(passed,sources:sources,brief:previous.isEmpty ? "" : extra,requirements:requirements,rule:rule,ask:ask,progress:progress)
                for item in independent { overrides[item.id] = item }
            }
            for row in passed {
                let cited = row.evidence.compactMap { sources.originals[$0]?.text }
                if let reason = ResearchCalculation.probabilityIssue(row.text, evidence:cited) {
                    let other = overrides[row.id].flatMap { $0.verdict == "revise" ? $0.reason : nil } ?? ""
                    overrides[row.id] = Finding(id:row.id,verdict:"revise",reason:reason + other)
                }
            }
            if policy.atomicChecks {
                let targets = passed.filter { overrides[$0.id]?.verdict != "revise" }
                for issue in try await checkPropositions(targets,sources:sources,ask:ask,progress:progress) {
                    overrides[issue.id] = issue
                }
            }
            findings += checks.map { overrides[$0.id] ?? $0 }
            if previous.isEmpty { stream.checked(keys) }
        }
        return findings
    }

    /// Hide the first verdict and all uncited passages. A second reader should
    /// not fill a hole with a nearby paragraph the author never actually cited.
    func editorialCheck(_ rows:[Unit], sources:Sources, brief:String, requirements:[String:[String]],rule:String, ask:@escaping Ask,
                                progress:@escaping Progress) async throws -> [Finding] {
        var result = [Finding]()
        for batch in try packets(rows,sources:sources,space:9500) {
            let keys = batch.map(\.id)
            let refs = Set(batch.flatMap(\.evidence)).sorted()
            let input = batch.map(\.proof).joined(separator:"\n") + "\n所引片段\n" + sources.text(refs) + (brief.isEmpty ? "" : "\n仅用于验收，不可作证据\n"+brief)
            let checks = try await request(.adjudicate,"""
            逐条独立核查，只看各条自己引用的片段。分开核对每句的对象、时间、分母、对照基线、来源和因果范围。
            逐项找出原文支持最弱的分句。情景占比不能改写成发生概率，不能把不同研究的倍率拼成同一组敏感性分析。转述要保留归属，单个案例不能坐实普遍规律。
            如有验收条件，逐项对照旧稿，指出具体改动及对应证据。仅改措辞而保留错误、隐去关键反例或未完成任何实质条件均须 revise。分别检查引文支持和原异议的落实。全部实质性分句有依据或明确标明为合理推演时才 pass。只支持一部分也用 revise，说明需删除或限定的具体说法。只输出 JSON 数组 [{"id":"C1.1","verdict":"pass","reason":"依据或需改动的内容"}]，逐个覆盖 \(keys.joined(separator:"、"))。\(rule)
            """,input,ask,progress,detail:"主编独立核查引文") { raw in
                let values = try proseAnswer([Finding].self,raw)
                try Journal.checkTargets(values.map(\.id),expected:keys)
                guard values.allSatisfy({ ["pass","revise"].contains($0.verdict) && !$0.reason.isEmpty }) else {
                    throw ResearchFailure("主编须逐项返回判断和核查依据。")
                }
                return values.map { $0.enforcing(requirements) }
            }
            result += checks.map { Finding(id:$0.id,verdict:$0.verdict,reason:"主编复核 · "+$0.reason) }
        }
        return result
    }

    func resolve(_ findings:[Finding], parts:inout [Part], journal:inout Journal,
                 sources:Sources, ask:@escaping Ask, progress:@escaping Progress) async throws -> Set<Int> {
        let pending = findings.filter { $0.verdict == "revise" }
        let items = parts.flatMap(\.items).filter { row in pending.contains { $0.id == row.id } }
        try Journal.checkTargets(items.map(\.id),expected:pending.map(\.id))
        let lookup = Dictionary(uniqueKeysWithValues:pending.map { ($0.id,$0.reason) })
        var blocked = Set<Int>()
        for batch in try packets(items,sources:sources,space:9500) {
            let keys = batch.map(\.id)
            let issueText = batch.map { $0.proof+"\n异议 "+(lookup[$0.id] ?? "") }.joined(separator:"\n")
            let ids = try sources.fit(required:batch.flatMap(\.evidence),extra:sources.related(batch)+sources.bank,room:18500-issueText.count)
            let evidence = sources.text(ids)
            let proposed = try await request(.adjudicate,"""
            你是研究主编。对照完整原文裁决每条异议。每个编号只有一个决定。retain 表示已有准确引文可以保留；reject 表示有明确原文足以驳回错误异议；narrow 表示纠正、补引或收窄；remove 仅用于删除无关旁支，不得删掉关键反例和主问题；investigate 表示仍需向研究员回查原文；deferClaim 表示证据不足，将争议写成有据的未决判断，说明缺少什么。reason 给出依据和可检验条件，不规定唯一措辞。已找到补证直接 narrow 指明引文。重视现象、归因、预测的区别。针对每一个错误逐项列明必须保留、删去、补证或降级的具体主张和验收条件，避免笼统要求。每条附 requirements 字符串数组，逐个列出互不重复、可独立验收的分句条件，每个条件只含一个必须解决的问题，不做风格偏好要求。
            只输出 JSON 数组 [{"id":"C1.1","action":"narrow","reason":"依据","requirements":["一项具体条件"]}]，逐个覆盖 \(keys.joined(separator:"、"))。
            """,issueText+"\n原文\n"+evidence,ask,progress,detail:"逐项裁决") { raw in
                let list = try proseAnswer([Journal.Resolution].self,raw)
                try Journal.checkTargets(list.map(\.id),expected:keys)
                guard list.allSatisfy({ item in !item.reason.isEmpty && (item.requirements.map { !$0.isEmpty && Set($0).count == $0.count && $0.allSatisfy { !$0.isEmpty } } ?? true) }) else { throw ResearchFailure("裁决必须说明理由。") }
                return list
            }
            let rulings = try await reviewConditions(proposed,issues:issueText,ids:ids,sources:sources,
                                                     journal:&journal,ask:ask,progress:progress)
            let decisions = Dictionary(uniqueKeysWithValues:rulings.map { ($0.id,$0) })
            let tasks = rulings.map(\.brief).joined(separator:"\n")
            let requirements = decisions.compactMapValues(\.requirements)
            let rewrite = rulings.filter { [.narrow,.investigate,.deferClaim].contains($0.action) }.map(\.id)
            var available = try sources.fit(required:batch.flatMap(\.evidence),extra:ids,room:23000-issueText.count-tasks.count)
            var supplements = ""
            if rulings.contains(where:{ $0.action == .investigate }) {
                let extra = try sources.fit(required:batch.flatMap(\.evidence),
                    extra:sources.related(batch)+sources.originals.keys.sorted().filter { !ids.contains($0) }+ids,room:21000-issueText.count)
                let more = try await request(.read,"回查异议，列出足以修正、反驳或补足原判断的真实原文编号。仅返回 JSON 整数数组，没有则 []。",issueText+"\n"+sources.text(extra),ask,progress,detail:"查证争议") { raw in
                    let list = try parsed([Int].self,raw)
                    guard Set(list).isSubset(of:extra) else { throw ResearchFailure("查证编号越界。") }
                    return list
                }
                supplements = "新增依据 "+more.map { "E\($0)" }.joined(separator:"、")
                available = try sources.fit(required:batch.flatMap(\.evidence)+more,extra:ids,room:21000-issueText.count-tasks.count)
            }
            let job = issueText+"\n主编决定\n"+tasks+"\n"+supplements
            let old = Dictionary(uniqueKeysWithValues:batch.map { ($0.id,$0) })
            var next = batch.filter { decisions[$0.id]?.action != .remove }
            var audited = [String:Finding]()
            var todo = rewrite
            var instructions = job
            for pass in 1...2 {
                let edits = try await repair(todo, job:instructions, ids:available, sources:sources, ask:ask, progress:progress)
                var changed = [Unit]()
                for i in next.indices where todo.contains(next[i].id) {
                    let row = next[i]
                    guard let fix = edits[row.id] else {
                        audited[row.id] = Finding(id:row.id,verdict:"revise",reason:"退修格式无效，隔离该项，未采用。")
                        continue
                    }
                    let revised = Unit(id:row.id,section:row.section,kind:fix.kind,text:fix.text,evidence:fix.evidence,
                                       dependencies:row.dependencies,revision:row.revision+1)
                    if revised.line == row.line {
                        audited[row.id] = Finding(id:row.id,verdict:"revise",reason:"原文及证据均未变化。")
                        continue
                    }
                    next[i] = revised
                    changed.append(revised)
                }
                stream.propose(changed, reasons:decisions.mapValues(\.reason))
                if pass == 1 { changed += next.filter { !todo.contains($0.id) } }
                let checks = try await verify(changed,sources:sources,extra:"旧稿、异议及主编决定（只核对上面的当前稿）\n"+instructions,
                                               previous:old,requirements:requirements,ask:ask,progress:progress)
                for check in checks { audited[check.id] = check }
                let failed = next.filter { todo.contains($0.id) && edits[$0.id] != nil && audited[$0.id]?.verdict != "pass" }
                guard pass == 1, !failed.isEmpty else { break }
                todo = failed.map(\.id)
                let feedback = failed.map { $0.proof+" 复核未通过 "+(audited[$0.id]?.reason ?? "") }.joined(separator:"\n")
                journal.log.append("仅对未验收的判断二次退修\n"+feedback)
                instructions += "\n上次改稿仍存在以下问题，逐条改正并同时满足最初要求\n"+feedback
                // A second pass can use previously unseen windows from the authorized corpus.
                let unseen = sources.originals.keys.sorted().filter { !available.contains($0) }
                available = try sources.fit(required:failed.flatMap(\.evidence),
                    extra:sources.related(failed)+unseen+available,room:23200-instructions.count)
            }
            for row in batch {
                guard let decision = decisions[row.id], let index = parts.firstIndex(where:{ $0.number == row.section }) else {
                    throw ResearchFailure("有退修任务未分配。")
                }
                let check = audited[row.id]
                let removed = decision.action == .remove
                let closed = removed || check?.verdict == "pass"
                if removed || !closed {
                    parts[index].items.removeAll { $0.id == row.id }
                    if parts[index].items.isEmpty { blocked.insert(row.section) }
                } else if let fresh = next.first(where:{ $0.id == row.id }),
                          let offset = parts[index].items.firstIndex(where:{ $0.id == row.id }) {
                    parts[index].items[offset] = fresh
                } else { throw ResearchFailure("缺少修订后的判断。") }
                journal.issues.append(.init(target:row,objection:lookup[row.id] ?? "",decision:decision,
                    result:check?.reason ?? "已撤下，整稿复核须检查剩余论证",closed:closed))
            }
            stream.revised(parts, journal:journal)
        }
        return blocked
    }
}

extension ResearchPipeline {
    /// A new contradiction discovered only when reading across chapters gets one proof pass
    /// per affected chapter. The reviewer must see both versions and the supporting originals.
    func correctProof(_ original:Part, objection:String, sources:Sources, journal:inout Journal,
                      ask:@escaping Ask, progress:@escaping Progress) async throws -> Part? {
        struct Patch:Decodable {
            struct Edit:Decodable {
                let id:String
                let replacement:Statement
            }
            let title:String
            let edits:[Edit]
        }
        let brief = "整稿异议\n"+objection+"\n只校订以下一章\n"+original.proof+"\n原文\n"
        let cited = original.items.flatMap(\.evidence)
        guard let ids = try? sources.fit(required:cited,extra:sources.related(original.items),room:23500-brief.count) else {
            journal.log.append("第\(original.number)章无法一次核对全部引文，暂不签发本章。")
            return nil
        }
        let patch: Patch
        do {
        patch = try await request(.revise,"""
        终审校样。根据整稿异议，核实原文，只纠正本章受影响的判断和章名。无误的段落原样保留，不列入 edits。聚焦术语前后一致、适用范围、机制和观测的区别、倍数与增幅；不要新增结论。标题用明确具体的中文结论，不得扩展到证据以外的对象。仅需改标题则 edits 为空。摘要、洞见和总标题另行更新。不要复述审稿意见。
        只输出 JSON {"title":"修正后的本章标题","edits":[{"id":"原判断编号","replacement":{"kind":"事实","text":"完整新段落，不含编号","evidence":[1]}}]}。kind 仅限事实、观点、假设。
        """,brief+sources.text(ids),ask,progress,detail:"终审校样 · 第\(original.number)章") { raw in
            let patch = try proseAnswer(Patch.self,raw)
            try Self.checkHeadings([patch.title])
            let targets = patch.edits.map(\.id)
            guard targets.count == Set(targets).count, Set(targets).isSubset(of:original.items.map(\.id)) else {
                throw ResearchFailure("只能校订本章已有编号，每项一次。")
            }
            if !patch.edits.isEmpty {
                try Self.checkParagraphs(patch.edits.map(\.replacement),allowed:Set(ids))
            }
            return patch
        }
        } catch let failure as ResearchFailure where failure.invalidResponse {
            journal.log.append("第\(original.number)章校样未能解析，暂停本章签发。")
            return nil
        }
        var next = original
        next.title = patch.title
        var changes = [Unit](), old = [String:Unit]()
        for edit in patch.edits {
            guard let index = original.items.firstIndex(where:{ $0.id == edit.id }) else { throw ResearchFailure("未知校样编号。") }
            let before = original.items[index], fix = edit.replacement
            if before.line == fix.line { continue }
            let new = Unit(id:before.id,section:before.section,kind:fix.kind,text:fix.text,evidence:fix.evidence,
                           dependencies:before.dependencies,revision:before.revision+1)
            old[before.id] = before
            next.items[index] = new
            changes.append(new)
        }
        guard !changes.isEmpty || next.title != original.title else { return nil }
        journal.log.append("终审校样　"+original.title+" → "+next.title)
        // A single proof request may also mention the summary, which does not exist yet.
        // Keep its full text for the writer and the next whole-report review only.
        let context = "局部校样。只核对新版段落本身的引文支持和实质错误。原异议由整稿终审验收，摘要、洞见和标题在下一阶段核对，不能因未提供这些内容退回正文。\n新章名\n"+next.title+"\n旧版段落\n"+changes.compactMap { old[$0.id]?.proof }.joined(separator:"\n")
        stream.propose(changes, reasons:Dictionary(uniqueKeysWithValues:changes.map { ($0.id,objection) }))
        let checks = try await verify(changes,sources:sources,extra:context,previous:old,ask:ask,progress:progress)
        for check in checks {
            guard let before = old[check.id] else { throw ResearchFailure("校样复核编号不明。") }
            journal.issues.append(.init(target:before,objection:objection,
               decision:.init(id:check.id,action:.narrow,reason:"终审发现新的跨段问题，按原文复核局部修订。"),
               result:check.reason,closed:check.verdict == "pass"))
        }
        let unresolved = Set(checks.filter { $0.verdict != "pass" }.map(\.id))
        next.items.removeAll { unresolved.contains($0.id) }
        return next.items.isEmpty ? nil : next
    }
}
