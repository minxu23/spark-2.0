import Foundation

extension ResearchPipeline {
    struct Certification: Decodable {
        let status: String
        let reason: String
        let chapters: [Int]
        var targets: [String]? = nil

        func located(in version:Journal.Version, visible:String, lead:String, unique:Bool = false) -> Bool {
            guard status == "revise" else { return targets?.isEmpty != false }
            let numbers = chapters.isEmpty ? [0] : chapters
            guard let targets, targets.count == numbers.count, Set(numbers).count == numbers.count else { return false }
            let headings = lead.components(separatedBy:"\n").filter { $0.hasPrefix("# ") || $0.hasPrefix("### ") }
            for (number,quote) in zip(numbers,targets) {
                let fields: [String]
                if number == 0 {
                    fields = headings + version.lead.map(\.text)
                } else if let chapter = version.sections.first(where:{ $0.number == number }) {
                    fields = [chapter.title] + chapter.items.map(\.text)
                } else { return false }
                if unique && number != 0 && fields.filter({ $0.contains(quote) }).count != 1 { return false }
                guard !quote.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, quote.count <= 120,
                      visible.contains(quote), fields.contains(where:{ $0 == quote || (quote.count >= 4 && $0.contains(quote)) }) else { return false }
            }
            return true
        }
    }

    func certify(_ version:Journal.Version, sources:Sources, challenge:String, exclusions:[String],
                 ask:@escaping Ask, progress:@escaping Progress) async throws -> Certification {
        for item in version.lead {
            if let reason = ResearchCalculation.probabilityIssue(item.text, evidence:item.evidence.compactMap { sources.originals[$0]?.text }) {
                return Certification(status:"revise", reason:item.id+" "+reason, chapters:[])
            }
        }
        let chapters = version.sections.map(\.number)
        let lead = version.markdown.components(separatedBy:"## 全文")[0]
        let scope = "本期章节 \(chapters)。暂不交付 "+exclusions.joined(separator:"、")
        let body = version.sections.map(\.proof).joined(separator:"\n")
        let checks = """
        你是独立终审。正文判断已经逐项核查，复核报告标题、章节标题、摘要、洞见的每个结论能否从正文推出。逐项检查修订后标题是否仍成立、论证链是否完整。通用部件的局部性能不能直接推出研究对象的整体效果，缺少直接对照须明示。逐句对照全文中相似的成本、效率、必要条件及因果断言。警惕修改引入新的排他性或无证限定，也核查导读是否重新引入它们。核对主问题覆盖、最强反例、数字、术语、方向、因果强度、前后矛盾。合理限定证据不足可以成立，无须强求肯定答案。留意归因与现象、情景与概率、作者观点与实测。没有引文原句时不可断言原文未提及。只因实质错误退回，避免要求增加题外内容。
        如果暂不交付清单非空，只在剩余内容可独立回答重要子问题、未靠删掉关键反证成立、没有依赖未决问题时通过，标题和摘要须严格限定本期范围。若存在动摇全文的关键反证或没有独立答案则 hold。
        只审将交付的文字。内部核查线索、撤下内容和原文都不交付，不能要求改写它们。若线索揭示问题，必须指出受影响的在稿原句。关键遗漏导致无法独立作答且没有可改原句时用 hold。revise 时 targets 按 chapters 顺序每章给一处本章标题或正文中的连续原句（4 至120字），仅改导读则填一处总标题、摘要或洞见原句。pass 或 hold 时 targets 为空数组。
        只返回 JSON {"status":"pass","reason":"核查依据或需更正的具体问题","chapters":[],"targets":[]}。status 为 pass、revise 或 hold。只有正文或章名有实质错误时 chapters 填出错的原章号整数，仅摘要、洞见或总标题需修改时 chapters 为空。
        """
        func inspect(_ text:String, _ detail:String) async throws -> Certification {
            try await request(.crossCheck,checks,text,ask,progress,detail:detail) { raw in
                let result = try proseAnswer(Certification.self,raw)
                guard ["pass","revise","hold"].contains(result.status), !result.reason.isEmpty,
                      Set(result.chapters).isSubset(of:chapters),result.status != "pass" || result.chapters.isEmpty else {
                    throw ResearchFailure("按给定章节和复核结果填写。")
                }
                guard result.located(in:version,visible:text,lead:lead,unique:policy == .directed) else {
                    throw ResearchFailure("退修须唯一定位到待交付的原句或标题，短引有歧义时请加长。只在内部线索中出现的内容不能作为改稿对象，请按本轮实际交付稿重审。")
                }
                return result
            }
        }
        let provenance = policy == .directed ? relationships(version.sections.flatMap(\.items)) : ""
        let base = scope+provenance+"\n内部核查线索（不交付，不可退修）\n"+challenge+"\n以下才是本期交付内容\n待核摘要和洞见\n"+lead+"\n已逐项复核正文\n"
        let used = Set(version.lead.flatMap(\.dependencies))
        let focus = version.sections.flatMap(\.items).filter { used.contains($0.id) }
        var full = base+body
        if full.count > 23500 {
            for part in version.sections {
                for batch in try packets(part.items,sources:sources,space:11000) {
                    let page = base+part.title+"\n本次只核对以下正文片段与导读有无冲突，其他章另核。\n"+batch.map(\.proof).joined(separator:"\n")
                    let result = try await inspect(page,"分批核验")
                    if result.status != "pass" { return result }
                }
            }
            full = base+"各章分批核过，以下为目录及导读引用的全部判断\n"+version.sections.map(\.title).joined(separator:"\n")+"\n"+focus.map(\.proof).joined(separator:"\n")
        }
        let refs = try sources.fit(required:[],extra:focus.flatMap(\.evidence)+version.items.flatMap(\.evidence),room:23800-full.count)
        return try await inspect(full+"\n交付内容结束。下列原文仅供查证\n"+sources.text(refs),"整稿一致性与独立性")
    }

    /// Only incrementalPlan may nominate carried sections. Changing policy to evidence
    /// sets, losing a window, or changing a clause requires checking just those rows.
    func rowsToVerify(_ sections:[Part], carried:Set<Int>) -> [Unit] {
        guard policy.usesSets, !carried.isEmpty else {
            return sections.filter { !carried.contains($0.number) }.flatMap(\.items)
        }
        var retained = [ResearchTrace.Support](), pending = [Unit]()
        let windows = Dictionary(grouping:trace.windows,by:\.id)
        let old = Dictionary(grouping:prior?.trace?.support ?? [],by:\.claim)
        for section in sections {
            for item in section.items {
                guard carried.contains(section.number),
                      let proof = ResearchTrace.checkedSupport(old[item.id] ?? [],for:item,digest:{ n in
                          windows[n]?.count == 1 ? windows[n]?.first?.digest : nil
                      }) else {
                    pending.append(item)
                    continue
                }
                retained += proof
            }
        }
        trace.support = retained
        return pending
    }

    static func pendingChapters(_ items:[Unit]) -> [String] {
        let chapters = Dictionary(grouping:items,by:\.section)
        return chapters.keys.sorted().map { number in
            let count = Set((chapters[number] ?? []).map(\.id)).count
            return "第\(number)章有\(count)项判断待核"
        }
    }

    func runTopic(brief:String,bank:[Int],findings:String,challenge:String,originals:[Int:ResearchCorpus.Passage],
                  ask:@escaping Ask,progress:@escaping Progress) async throws -> Report {
        let sources = Sources(originals:originals,bank:bank)
        var journal = Journal()
        journal.sourceKeys = corpus.sources.map { ResearchArchive.fingerprint($0.title,$0.paragraphs) }
        let preparation = "## 研究员底稿\n\n"+findings+"\n\n## 独立反证\n\n"+challenge
        let coverage = Set(bank.compactMap { originals[$0]?.source })
        journal.log.append("精读选中 \(coverage.count) 个来源。")
        var challenges = [Objection]()
        var parts = [Part](), carried = Set<Int>(), shown = Set<Int>()
        if let update = incrementalPlan(keys:journal.sourceKeys) {
            let start = update.originals
            stream.outline(start.map { .init(title:$0.title, task:$0.task, evidence:$0.items.flatMap(\.evidence)) })
            let outline = start.map { "\($0.number) "+$0.title }.joined(separator:"、")
            challenges = try await objections(outline:outline,chapters:Set(start.map(\.number)),ask:ask,progress:progress)
            journal.log.append("沿用上期核验版本，重新核对第 \(update.changed.sorted()) 章。")
            for section in start {
                let targeted = challenges.filter { $0.chapter == section.number }
                if targeted.isEmpty && !update.changed.contains(section.number) {
                    parts.append(section)
                    stream.written(parts)
                    carried.insert(section.number)
                    continue
                }
                let job = Commission(title:section.title,task:section.task+"\n对比上期与新证据，旧稿只作线索。\n"+section.proof,
                                     evidence:targeted.map(\.evidence)+update.added+section.items.flatMap(\.evidence))
                let next = (section.items.map(\.revision).max() ?? 0)+1
                parts.append(try await writeReviewedPart(job,number:section.number,outline:outline,sources:sources,memo:findings,
                                                 revision:next,shown:&shown,objections:targeted,ask:ask,progress:progress))
                stream.written(parts)
            }
        } else {
            let plan = try await request(.adjudicate,"""
            你是研究主编。先选定本期要回答的核心问题和最有力的替代解释，再分给可独立核验的章节。最多 \(chapterLimit) 章，材料足够时分章推进，同一背景不重复。选用能解释研究对象如何运行、何处受限、怎样检验的案例，区分完成单步与端到端收益，避免写成通用设备性能综述。列明各章检验条件与关键证据，统一关键术语和比较基线，分开描述、归因和预测。任务简洁清楚。只返回 JSON 数组 [{"title":"本章研究问题","task":"论证路径与反例","evidence":[1,2]}]。只用实际可见的原文 E 后整数。
            """,brief+"\n"+preparation,ask,progress,detail:"本期论点与取舍") { raw in
                let list = try proseAnswer([Commission].self,raw)
                guard !list.isEmpty,list.count <= chapterLimit, Set(list.map(\.title)).count == list.count,
                      list.allSatisfy({ !$0.title.isEmpty && !$0.task.isEmpty && !$0.evidence.isEmpty && Set($0.evidence).isSubset(of:bank) }) else {
                    throw ResearchFailure("请核实章数、标题、任务与证据编号。")
                }
                return list
            }
            stream.outline(plan.map { .init(title:$0.title, task:$0.task, evidence:$0.evidence) })
            let outline = plan.enumerated().map { "\($0.offset+1) "+$0.element.title+" "+$0.element.task }.joined(separator:"\n")
            journal.log.append("本期任务\n"+outline)
            challenges = try await objections(outline:outline,chapters:Set(1...plan.count),ask:ask,progress:progress)
            if overlapBatches, challenges.isEmpty, plan.count > 1 {
                // Assign unread passages in editorial order before launching any writing requests.
                let windows = try plan.enumerated().map { i, job in
                    try writingWindow(job,number:i+1,outline:outline,sources:sources,memo:preparation,shown:&shown)
                }
                parts = try await independent(windows, update:{ [self] in stream.written($0) }) { [self] window in
                    try await writeWindow(window,sources:sources,revision:1,ask:ask,progress:progress)
                }
            } else {
                for (i,job) in plan.enumerated() {
                    let targeted = challenges.filter { $0.chapter == i+1 }
                    let notices = targeted.map { "E\($0.evidence) "+$0.issue }
                    journal.log += notices
                    parts.append(try await writeReviewedPart(job,number:i+1,outline:outline,sources:sources,
                         memo:preparation,revision:1,shown:&shown,objections:targeted,ask:ask,progress:progress))
                    stream.written(parts)
                }
            }
        }
        if !shown.isEmpty {
            let pending = Set(bank).subtracting(shown)
            journal.log.append("精读选取的 \(Set(bank).count) 段中，\(Set(bank).intersection(shown).count) 段进入本次分章写作。")
            if !pending.isEmpty {
                journal.log.append("本次写作未读到的片段：" + pending.sorted().map { "E\($0)" }.joined(separator:"、"))
            }
        }
        let first = try await front(parts,pending:[],notes:"先写完整初稿。",sources:sources,ask:ask,progress:progress)
        let draft = Self.assemble(parts,front:first,status:.draft,pending:[],previous:nil)
        journal.versions.append(draft)
        registerObjections(challenges)
        try remember(draft)
        stream.readDraft(draft)
        progress("已保存完整初稿，开始独立审阅")
        let checks = try await verify(rowsToVerify(parts,carried:carried),
                                      sources:sources,extra:"独立反证（仅供核查）\n"+challenge,ask:ask,progress:progress)
        journal.log += checks.map { $0.id+" "+$0.verdict+" "+$0.reason }
        var blocked = try await resolve(checks,parts:&parts,journal:&journal,sources:sources,ask:ask,progress:progress)
        // One bounded sweep. Any additional objection follows the same independent
        // condition audit and full evidence checks, with no recursive sweep.
        let siblings = try await sweep(parts,journal:&journal,sources:sources,ask:ask,progress:progress)
        if !siblings.isEmpty {
            let isolated = try await resolve(siblings,parts:&parts,journal:&journal,sources:sources,ask:ask,progress:progress)
            blocked.formUnion(isolated)
        }
        let reopened = try await auditRevisions(parts,journal:&journal,sources:sources,ask:ask,progress:progress)
        if !reopened.isEmpty {
            let isolated = try await resolve(reopened,parts:&parts,journal:&journal,sources:sources,ask:ask,progress:progress)
            blocked.formUnion(isolated)
        }
        func unresolved() -> [String] { journal.issues.filter { !$0.closed }.map { $0.target.id+" "+$0.result } }
        var feedback = ""
        var leadReasons = [[Int]:Set<String>]()
        var patchLead = false
        var candidate = draft
        var lead = first
        var refresh = !journal.issues.isEmpty
        // A failed gate cannot trigger a new full draft or an unbounded repair loop.
        var proofed = Set<Int>()
        var proofReasons = [Int:Set<String>]()
        // The scope hash covers the question, models, exact corpus and parent. A resumed
        // branch can skip an old, narrower proof. Its chapter objections still apply.
        var outstanding = snapshot.answers.keys.sorted().compactMap { key -> Certification? in
            guard let raw = snapshot.answers[key],
                  let check = try? proseAnswer(Certification.self,raw),
                  check.status == "revise", !check.chapters.isEmpty else { return nil }
            return check
        }
        // Each chapter can be corrected twice, then excluded once. Each distinct
        // remaining scope gets at most two distinct local corrections.
        for _ in 0..<(parts.count * 5 + 3) {
            let eligible = parts.filter { !blocked.contains($0.number) }
            let pending = journal.issues.filter { !$0.closed && !blocked.contains($0.target.section) }
            let omitted = parts.filter { blocked.contains($0.number) }.map(\.title)
                + Self.pendingChapters(pending.map(\.target))
            guard !eligible.isEmpty else { break }
            if refresh {
                if patchLead {
                    guard let corrected = try await proofLead(lead,sections:eligible,objection:feedback,
                                                              pending:omitted,ask:ask,progress:progress) else {
                        journal.log.append("未获得可核验的导读更正，保留上轮草稿。")
                        break
                    }
                    lead = corrected
                } else {
                    lead = try await front(eligible,pending:omitted,notes:feedback,sources:sources,ask:ask,progress:progress)
                }
                candidate = Self.assemble(eligible,front:lead,status:.draft,pending:omitted,previous:journal.current)
                journal.versions.append(candidate)
                registerObjections(challenges)
                try remember(candidate)
                stream.readDraft(candidate)
            }
            stream.signing(journal)
            let removed = journal.issues.filter { $0.decision.action == .remove || !$0.closed }.map { $0.target.line }
            let followup = feedback.isEmpty ? "" : "\n上轮整稿异议（仅作核查线索）。对照本轮正文、章名、摘要和洞见，重新核实是否仍有实质错误，原建议可能不成立。\n"+feedback
            var sign = try await certify(candidate,sources:sources,challenge:challenge+followup+(removed.isEmpty ? "" : "\n已撤下，核查是否误删关键反证\n"+removed.joined(separator:"\n")),
                                         exclusions:omitted,ask:ask,progress:progress)
            journal.log.append("整稿复核 "+sign.status+" "+sign.reason)
            outstanding.removeAll { $0.reason == sign.reason && $0.chapters == sign.chapters }
            if sign.status == "pass" {
                // Deal with as-yet uncorrected chapters before replaying later verdicts on
                // already corrected ones. Do not mix unrelated chapters into a local prompt.
                let eligibleIDs = Set(eligible.map(\.number))
                let fresh = eligibleIDs.subtracting(proofed)
                let hasFresh = outstanding.contains { !fresh.isDisjoint(with:$0.chapters) }
                let visible = hasFresh ? fresh : eligibleIDs
                let missed = outstanding.filter { !visible.isDisjoint(with:$0.chapters) }
                if !missed.isEmpty {
                    let targets = Set(missed.flatMap(\.chapters)).intersection(visible)
                    let reasons = missed.map(\.reason).joined(separator:"\n")
                    journal.log.append("断点中另有未处理的终审异议，在签发前重新核对。\n"+reasons)
                    outstanding.removeAll { !visible.isDisjoint(with:$0.chapters) }
                    sign = Certification(status:"revise",reason:reasons,chapters:targets.sorted())
                }
            }
            if sign.status == "pass" && !challenges.isEmpty {
                let results = try await resolveObjections(challenges,parts:eligible,sources:sources,ask:ask,progress:progress)
                recordResolutions(results)
                journal.log += results.map { "E\($0.evidence) → \($0.claim) · \($0.outcome.rawValue) · \($0.reason)" }
                let open = results.filter { [.revise,.pending].contains($0.outcome) }
                if !open.isEmpty {
                    let chapters = Set(open.compactMap(\.chapter))
                    guard !chapters.isEmpty else { break }
                    guard chapters.isSubset(of:Set(eligible.map(\.number))) else { break }
                    let reason = open.map { "E\($0.evidence) \($0.basis) · \($0.reason)" }.joined(separator:"\n")
                    sign = Certification(status:"revise",reason:String(reason.prefix(2200)),chapters:chapters.sorted())
                }
            }
            if sign.status == "pass" {
                let version = Self.assemble(eligible,front:lead,status:omitted.isEmpty ? .published : .partial,
                                            pending:omitted,previous:nil)
                journal.versions.append(version)
                break
            }
            guard sign.status == "revise" else { break }
            patchLead = sign.chapters.isEmpty
            if !patchLead {
                for number in Set(sign.chapters).sorted() {
                    let reason = sign.reason.trimmingCharacters(in:.whitespacesAndNewlines)
                    proofed.insert(number)
                    guard proofReasons[number,default:[]].count < 2,
                          proofReasons[number,default:[]].insert(reason).inserted,
                          let index = parts.firstIndex(where:{ $0.number == number }),
                          let replacement = try await correctProof(parts[index],objection:sign.reason,
                              sources:sources,journal:&journal,ask:ask,progress:progress) else {
                        blocked.insert(number)
                        continue
                    }
                    parts[index] = replacement
                    stream.revised(parts, journal:journal)
                }
            } else {
                let scope = eligible.map(\.number)
                let reason = sign.reason.trimmingCharacters(in:.whitespacesAndNewlines)
                guard leadReasons[scope,default:[]].count < 2,
                      leadReasons[scope,default:[]].insert(reason).inserted else { break }
            }
            feedback = sign.reason + "\n以仍保留的正文为准。将研究对象与用于类比的案例分开，标题也要保留证据的适用对象与边界。"
            refresh = true
        }
        try Task.checkCancellation()
        guard let current = journal.current else { throw ResearchFailure("缺少初稿。") }
        var notebook = "# 研究底稿\n\n"+preparation
        for (i,v) in journal.versions.enumerated() where v.status == .draft {
            notebook += "\n\n## 候选稿 \(i+1)\n\n"+v.markdown
        }
        let proof = Set(journal.versions.flatMap(\.items).flatMap(\.evidence))
        notebook += "\n\n## 原文依据\n\n"+sources.text(proof.sorted())+"\n\n## 审阅记录\n\n"+journal.log.joined(separator:"\n\n")
        for issue in journal.issues {
            notebook += "\n\n"+issue.target.id+" · "+issue.objection+"\n"+issue.decision.brief+"\n"+issue.result
        }
        let failed = current.status == .draft
        let unanswered = (trace.resolutions ?? []).filter { [.revise,.pending].contains($0.outcome) }.map { "E\($0.evidence) "+$0.reason }
        let pending = failed ? ["未通过整稿复核"]+unresolved()+unanswered : current.pending
        var markdown = current.markdown
        let cited = Set(current.items.flatMap(\.evidence))
        let used = Set(cited.compactMap { originals[$0]?.source })
        markdown += "\n\n## 引用索引\n"
        for n in used.sorted() {
            let ids = cited.sorted().filter { originals[$0]?.source == n }
            markdown += "\n资料\(n)　"+corpus.sources[n-1].title+"　"+ids.map { "[E\($0)]" }.joined()+"\n"
        }
        let claims = current.items.map { row in
            let title = current.sections.first { $0.number == row.section }?.title ?? (row.id.hasPrefix("S") ? "摘要":"洞见")
            return ResearchArchive.Claim(id:row.id,chapter:title,paragraph:row.line,pending:failed)
        }
        return Report(markdown:markdown,citedSources:used,unresolved:pending,claims:claims,notebook:notebook,versions:journal)
    }
}
