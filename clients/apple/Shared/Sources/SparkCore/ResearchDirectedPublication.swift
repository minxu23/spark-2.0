import Foundation

extension ResearchPipeline {
    static func carryObjections(_ rows:[Resolution], current:[Unit], changed:Set<String>) throws -> ([Resolution],[Dispute]) {
        let available = Set(current.map(\.id))
        var keep = [Resolution](), revisit = [Dispute]()
        for row in rows {
            if available.contains(row.claim), changed.isDisjoint(with:rulingClaims(row)) {
                keep.append(row)
            } else {
                revisit.append(try Dispute(reopening:row))
            }
        }
        return (keep,revisit)
    }

    /// Include indirect blockers in the reader's list. A passing sentence
    /// cannot be counted as settled while its premise is still disputed.
    static func pendingBody(_ version:Journal.Version, reasons:[String], stale:Set<String>) -> [String] {
        let listed = Set(reasons.compactMap { $0.split(whereSeparator:\.isWhitespace).first.map(String.init) })
        return reasons + version.sections.flatMap(\.items).compactMap { item in
            guard stale.contains(item.id), !listed.contains(item.id) else { return nil }
            let parents = item.dependencies.filter(stale.contains)
            return parents.isEmpty ? item.id+" 本版缺少可沿用的完整复核。"
                : item.id+" 前提 "+parents.joined(separator:"、")+" 尚未核定，结论随之暂缓。"
        }
    }

    static func ready(_ version:Journal.Version, sources:Sources, ledger:ProofLedger,
                      resolutions:[Resolution], challenges:[BlindObjection]) -> Bool {
        var proof = ledger
        guard proof.invalidated(version,sources:sources).isEmpty, !version.lead.isEmpty else { return false }
        let items = version.sections.flatMap(\.items)
        let ids = Set(items.map(\.id))
        guard !items.isEmpty, version.lead.allSatisfy({ item in
            !item.dependencies.isEmpty && Set(item.dependencies).isSubset(of:ids)
                && Set(item.evidence) == Set(items.filter { item.dependencies.contains($0.id) }.flatMap(\.evidence))
        }), resolutions.count == challenges.count else { return false }
        var remaining = challenges
        for row in resolutions {
            guard [.addressed,.duplicate,.incomparable].contains(row.outcome), ids.contains(row.claim),
                  let i = remaining.firstIndex(where:{ $0.evidence == row.evidence && $0.basis == row.basis && $0.issue == row.issue })
            else { return false }
            remaining.remove(at:i)
        }
        return remaining.isEmpty
    }

    func directedReport(_ passages:[ResearchCorpus.Passage], ask:@escaping Ask, progress:@escaping Progress) async throws -> Report {
        try validateScope(sourceIdentities)
        effectiveSourceIDs = sourceIdentities
        expandedCorpus = nil
        var enquiry = Enquiry(works:followUp?.works ?? [:],documents:sourceIdentities)
        trace.origins = Self.originMap(corpus,ids:sourceIdentities,works:enquiry.works,prior:prior)
        trace.followUps = []
        trace.locations = [:]
        var sources = Sources(originals:tracePassages,bank:passages.map(\.id),origins:trace.origins ?? [:])
        var journal = Journal()
        journal.sourceKeys = corpus.sources.map { ResearchArchive.fingerprint($0.title,$0.paragraphs) }
        let body = try await directedDraft(passages,sources:sources,journal:&journal,ask:ask,progress:progress)
        var (parts,lead) = try await directedEdition(body,feedback:"",ask:ask,progress:progress)
        let draft = Self.assemble(parts,front:lead,status:.draft,pending:[],previous:nil)
        journal.versions.append(draft)
        try remember(draft)
        stream.readDraft(draft)

        var objections = [BlindObjection](), decisions = [Resolution]()
        var ledger = ProofLedger()
        var desk = EditorialDesk()
        var pending = ["尚未完成独立复核"]
        var signed = false
        // Keep the reader's edition intact while the internal body changes.
        // No intermediate heading or summary is fed to the critic.
        var working = parts
        var needsEdition = false
        var unresolved = [String:String]()
        var protected = Set(draft.lead.flatMap(\.dependencies))
        protected.formUnion(parts.compactMap { $0.items.first?.id })
        func prepareEdition() async throws {
            guard needsEdition else { return }
            (parts,lead) = try await directedEdition(working,feedback:pending.joined(separator:"\n"),ask:ask,progress:progress)
            working = parts
            protected.formUnion((lead.summary+lead.insights).flatMap(\.claims))
            needsEdition = false
        }
        do {
            for (i,batch) in Self.dissentPackets(passages).enumerated() {
                objections += try await directedDissent(batch,index:i,ask:ask,progress:progress)
            }
            registerObjections(objections.map { Objection(evidence:$0.evidence,issue:$0.issue,chapter:0,basis:$0.basis) })
            stream.notes(objections.map { "E\($0.evidence) "+$0.issue }.joined(separator:"\n"),counterexample:true)

            let maxPasses = policy == .convergent ? (isHomogeneousTeam ? 1 : 2) : 4
            for pass in 0..<maxPasses {
                var review = Journal.Version(status:.draft,markdown:"",sections:working,lead:[],pending:[])
                var items = working.flatMap(\.items)
                var adjusted = [String:Unit]()
                let findings = try await auditBody(review,pass:pass,sources:sources,ledger:&ledger,
                    orders:desk.assigned,deferred:desk.frozen,adjusted:&adjusted,journal:&journal,ask:ask,progress:progress)
                if !adjusted.isEmpty {
                    for s in working.indices {
                        working[s].items = working[s].items.map { adjusted[$0.id] ?? $0 }
                    }
                    review = Journal.Version(status:.draft,markdown:"",sections:working,lead:[],pending:[])
                    items = working.flatMap(\.items)
                    needsEdition = true
                }
                let changed = review.affected(by:Set(desk.assigned.keys))
                let (held,reopen) = try Self.carryObjections(decisions,current:items,changed:changed)
                var check = pass == 0 ? objections.map(Dispute.init) : reopen
                for i in check.indices {
                    if let id = check[i].prior?.claim {
                        check[i].rebuttal = desk.assigned[id]?.challenge
                        check[i].include(enquiry.newest[id] ?? [])
                    }
                }
                journal.log.append("第\(pass+1)轮 · 送裁 \(check.count) · 沿用裁决 \(held.count)")
                decisions = held + (try await weigh(check,body:items,sources:sources,ask:ask,progress:progress))
                if pass < 2, policy == .directed, followUp != nil {
                    let previous = enquiry.found
                    let fresh = try await investigateGaps(items,focus:protected,
                        findings:findings.filter { !ledger.unverified.contains($0.key) },decisions:decisions,
                        sources:&sources,state:&enquiry)
                    let updated = Set(enquiry.found.keys.filter { previous[$0] != enquiry.found[$0] && enquiry.found[$0]?.isEmpty == false })
                    if !fresh.isEmpty {
                        journal.sourceKeys = (expandedCorpus ?? corpus).sources.map { ResearchArchive.fingerprint($0.title,$0.paragraphs) }
                        let extra = try await directedDissent(fresh,index:corpus.batches.count+pass,ask:ask,progress:progress)
                        objections += extra
                        registerObjections(objections.map { Objection(evidence:$0.evidence,issue:$0.issue,chapter:0,basis:$0.basis) })
                        decisions += try await weigh(extra.map(Dispute.init),body:items,sources:sources,ask:ask,progress:progress)
                    }
                    // Reopen unresolved rulings only when new evidence is present.
                    let indices = decisions.indices.filter { decisions[$0].outcome == .pending && updated.contains(decisions[$0].claim) }
                    let reopened = try indices.map { n -> Dispute in
                        var ticket = try Dispute(reopening:decisions[n])
                        ticket.include(enquiry.newest[decisions[n].claim] ?? [])
                        return ticket
                    }
                    let rulings = try await weigh(reopened,body:items,sources:sources,ask:ask,progress:progress)
                    guard rulings.count == indices.count else { throw ResearchFailure("补证复裁缺项。") }
                    for (index,ruling) in zip(indices,rulings) { decisions[index] = ruling }
                    journal.log.append("补证 · 新原段 \(fresh.count) · 补查判断 \(updated.count) · 复裁 \(indices.count)")
                }
                recordResolutions(decisions)
                for r in decisions {
                    journal.log.append("E\(r.evidence) → \(r.claim) · \(r.outcome.rawValue) · \(r.reason)")
                }
                var orders = desk.decide(review,findings:findings,decisions:decisions,ledger:ledger,journal:&journal)
                pending = desk.pending(orders)
                unresolved = desk.deferred.merging(orders) { held,_ in held }.mapValues(\.instructions)
                if pending.isEmpty {
                    try await prepareEdition()
                    let candidate = Self.assemble(parts,front:lead,status:.draft,pending:[],previous:draft)
                    stream.readDraft(candidate)
                    guard Self.ready(candidate,sources:sources,ledger:ledger,resolutions:decisions,challenges:objections) else {
                        pending = ["逐句支持或反证处理不完整"]; break
                    }
                    stream.signing(journal)
                    let mapping = candidate.lead.map { $0.id+" ← "+$0.dependencies.joined(separator:"、")+" · "+$0.text }.joined(separator:"\n")
                    let brief = decisions.map { "\($0.claim) E\($0.evidence) \($0.outcome.rawValue) "+String($0.reason.prefix(66)) }.joined(separator:"\n")
                    let examples = journal.issues.filter { $0.closed && $0.decision.action != .reject }
                        .map { $0.target.id+" "+String($0.objection.prefix(120)) }.joined(separator:"\n")
                    let checkList = "\n逐项核对导读与判断。跨章检查下列问题是否换一种说法再次出现，须按各段证据独立判断，退修逐章给唯一原句。\n"
                    let challenge = direction+checkList+String(examples.suffix(1500))+"\n"+mapping+"\n"+brief
                    let result = try await certify(candidate,sources:sources,challenge:challenge,
                                                   exclusions:[],ask:ask,progress:progress)
                    journal.log.append("整稿终审 \(result.status) · "+result.reason)
                    if result.status == "pass" { signed = true; pending = []; break }
                    pending = [result.reason]
                    if result.status != "revise" || pass == maxPasses - 1 { break }
                    for (chapter,quote) in zip(result.chapters,result.targets ?? []) {
                        guard let part = parts.first(where:{ $0.number == chapter }) else { continue }
                        for row in part.items where row.text.contains(quote) {
                            orders[row.id] = EditorialOrder(target:row,findings:[.revision(result.reason)])
                        }
                    }
                    if orders.isEmpty {
                        // The terminal reviewer located only a title or the lead.
                        // Keep all body proofs and send the new wording to sign-off.
                        let (updated,front) = try await directedEdition(parts,feedback:result.reason,ask:ask,progress:progress)
                        let proposed = Self.assemble(updated,front:front,status:.draft,pending:[],previous:draft)
                        guard proposed.markdown != candidate.markdown else { break }
                        (parts,lead) = (updated,front)
                        working = updated
                        continue
                    }
                }
                pending = desk.pending(orders)
                guard !orders.isEmpty else { break }
                if pass == maxPasses - 1 {
                    for item in items { orders[item.id]?.record("达到退修轮次上限，保持待核。",closed:false,into:&journal) }
                    break
                }
                for id in orders.keys.sorted() {
                    orders[id]?.retrieved = enquiry.newest[id] ?? []
                }
                orders = Self.supplement(orders,sources:sources)
                let proposed = try await correctDirected(working,orders:orders,sources:sources,ask:ask,progress:progress)
                let corrected = desk.accept(proposed.parts,from:review,orders:orders,
                    challenges:proposed.challenges,failures:proposed.failures,journal:&journal)
                pending = desk.pending(desk.assigned)
                stream.revised(corrected,journal:journal)
                guard !desk.assigned.isEmpty else {
                    unresolved = desk.deferred.mapValues(\.instructions)
                    break
                }
                if items != corrected.flatMap(\.items) { needsEdition = true }
                working = corrected
            }
            try await prepareEdition()
            if policy == .directed, !signed, !unresolved.isEmpty {
                let complete = Self.assemble(parts,front:lead,status:.partial,pending:pending,previous:draft)
                if let released = try await reducedEdition(complete,problems:unresolved,protected:protected,
                    sources:sources,decisions:decisions,objections:objections,ledger:ledger,
                    journal:&journal,ask:ask,progress:progress) {
                    (parts,lead) = released
                    signed = true
                    pending = []
                }
            }
        } catch let error as ResearchFailure where error.invalidResponse {
            try Task.checkCancellation()
            if needsEdition {
                // The newer review and its evidence belong to an unpublished
                // working body. Do not attach those approvals to an older draft.
                ledger.accepted.removeAll()
                ledger.proofs.removeAll()
                registerObjections(objections.map { Objection(evidence:$0.evidence,issue:$0.issue,chapter:0,basis:$0.basis) })
                pending.append("当前修订未形成完整版本，回到上次完整稿，须重新核查。")
            }
            pending += [error.localizedDescription]
            journal.log.append("复核中断，保留可读稿并禁止签发。")
        }
        try Task.checkCancellation()
        let finalBody = Journal.Version(status:.draft,markdown:"",sections:parts,lead:[],pending:[])
        var stale = ledger.invalidated(finalBody,sources:sources)
        if !signed {
            stale.formUnion(desk.deferred.keys)
            stale.formUnion(unresolved.keys)
            stale.formUnion(decisions.filter { [.pending,.revise].contains($0.outcome) }.map(\.claim))
            stale = finalBody.affected(by:stale)
            pending = Self.pendingBody(finalBody,reasons:pending,stale:stale)
        }
        let final = Self.assemble(parts,front:lead,status:signed ? .published : .partial,pending:pending,previous:draft)
        journal.versions.append(final)
        journal.scannedClaims = needsEdition ? [] : parts.flatMap(\.items).map(\.id).filter { stream.reviewed.contains($0) }
        journal.signingComplete = signed
        let explicit = Set(desk.deferred.keys).union(unresolved.keys)
            .union(decisions.filter { [.pending,.revise].contains($0.outcome) }.map(\.claim))
        journal.directPending = finalBody.items.filter {
            stale.contains($0.id) && (explicit.contains($0.id) || stale.isDisjoint(with: $0.dependencies))
        }.map(\.id)
        journal.propositions = Self.propositions(final,ledger:ledger,decisions:decisions,stale:stale)
        trace.support = parts.flatMap(\.items).filter { !stale.contains($0.id) }.flatMap { ledger.proofs[$0.id] ?? [] }
        journal.log.append("实核 \(ledger.checked) · 沿用 \(ledger.reused)")
        let cited = Set(final.items.flatMap(\.evidence))
        let used = Set(cited.compactMap { sources.originals[$0]?.source })
        var markdown = final.markdown+"\n\n## 引用索引\n"
        for n in used.sorted() {
            let ids = cited.sorted().filter { sources.originals[$0]?.source == n }
            markdown += "\n资料\(n)　"+(expandedCorpus ?? corpus).sources[n-1].title+"　"+ids.map { "[E\($0)]" }.joined()+"\n"
        }
        let claims = final.items.map { row in
            let title = parts.first { $0.number == row.section }?.title ?? (row.id.hasPrefix("S") ? "摘要":"洞见")
            return ResearchArchive.Claim(id:row.id,chapter:title,paragraph:row.line,pending:!signed)
        }
        let notes = "# 研究底稿\n\n"+draft.markdown+"\n\n## 原文依据\n\n"+sources.text(sources.bank)+"\n\n## 审阅记录\n\n"+journal.log.joined(separator:"\n\n")
        return Report(markdown:markdown,citedSources:used,unresolved:pending,claims:claims,notebook:notes,versions:journal)
    }
}
