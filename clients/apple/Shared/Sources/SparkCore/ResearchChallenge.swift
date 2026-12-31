import Foundation

extension ResearchPipeline {
    public enum ReviewPolicy: String, Codable, Sendable, CaseIterable {
        case baseline, counter, propositions, combined, groupedPropositions, groupedCombined, evidenceSets, evidenceSetsWithCounter, directed, convergent, atomic
        var usesSets: Bool { self == .directed || self == .convergent || self == .atomic || self == .evidenceSets || self == .evidenceSetsWithCounter }
        var challenges: Bool { self == .directed || self == .convergent || self == .atomic || self == .evidenceSetsWithCounter || self == .counter || self == .combined || self == .groupedCombined }
        var atomicChecks: Bool { usesSets || self == .propositions || self == .combined || self == .groupedPropositions || self == .groupedCombined }
    }

    struct Objection: Codable, Sendable {
        let evidence: Int
        let issue: String
        let chapter: Int
        var basis: String? = nil
    }
    public struct Resolution: Codable, Sendable, Equatable {
        public enum Outcome: String, Codable, Sendable { case addressed, incomparable, duplicate, revise, pending }
        public let evidence: Int
        public let claim: String
        public let outcome: Outcome
        public let reason: String
        public let basis: String
        public var chapter: Int? = nil
        public var issue: String? = nil
        // Evidence sent with this ruling. Older journals predate supplemental lookup.
        public var supplements: [Int]? = nil
    }
    /// Register before the first review. A draft or interruption must not make
    /// unexamined objections disappear, or inherit a verdict on different prose.
    func registerObjections(_ objections:[Objection]) {
        guard !objections.isEmpty else { return }
        recordResolutions(objections.map {
            Resolution(evidence:$0.evidence,claim:"",outcome:.pending,
                       reason:"本版尚待逐项复核。",basis:$0.basis ?? "",
                       chapter:$0.chapter,issue:$0.issue)
        })
    }

    /// The critic receives no author notes, triage labels, or draft answers. Include
    /// rejected windows; omissions at the reading step would otherwise be invisible.
    func objections(outline:String, chapters:Set<Int>, ask:@escaping Ask, progress:@escaping Progress) async throws -> [Objection] {
        guard policy.challenges else { return [] }
        if policy == .evidenceSetsWithCounter {
            guard let blindObjections else { throw ResearchFailure("尚未完成独立反证核查。") }
            return try await assignBlind(blindObjections,outline:outline,chapters:chapters,ask:ask,progress:progress)
        }
        var found = [Objection]()
        for (i,batch) in corpus.batches.enumerated() {
            let ids = Set(batch.map(\.id))
            let original = batch.map { p in
                var plain = p
                plain.assessment = nil
                return plain.citation
            }.joined(separator:"\n")
            let items: [Objection] = try await request(.challenge,"""
            逐段质疑提纲。仅保留足以改变核心判断、适用范围或竞争解释的重要异议，关联到具体章节，归属不明填 0 交主编分派。未发现则返回 []。
            只返回 JSON 数组 [{"evidence":1,"chapter":1,"issue":"待验证的具体推断与相反证据"}]。同一段可以对应多个章，每章每段最多一次，编号仅限本批，每项最多160字。
            """,outline+"\n"+original,ask,progress,detail:"反证复读 \(i+1)") { raw in
                let items = try proseAnswer([Objection].self,raw)
                guard Set(items.map { "\($0.chapter)-\($0.evidence)" }).count == items.count,
                      items.allSatisfy({ ids.contains($0.evidence) && ($0.chapter == 0 || chapters.contains($0.chapter))
                          && (1...160).contains($0.issue.trimmingCharacters(in:.whitespacesAndNewlines).count) })
                else { throw ResearchFailure("异议必须对应本批原文和已有章节。") }
                return items
            }
            for objection in items {
                if objection.chapter > 0 { found.append(objection); continue }
                let evidence = objection.evidence
                guard let original = batch.first(where:{ $0.id == evidence }) else { throw ResearchFailure("缺少异议原段。") }
                let chapter:Int = try await request(.adjudicate,"请为异议选择最受影响的一章，只返回章号整数。",
                        outline+"\n"+objection.issue+"\n"+original.citation,ask,progress,detail:"异议分派") { raw in
                    guard let value = Int(raw), chapters.contains(value) else { throw ResearchFailure("应选用已有章号。") }
                    return value
                }
                found.append(.init(evidence:evidence,issue:objection.issue,chapter:chapter))
            }
        }
        return found
    }

    static func quoteSpans(_ text:String) -> [String] {
        var spans = [String](), current = ""
        for c in text {
            current.append(c)
            if current.count >= 100 || ("。？！\n".contains(c) && current.count >= 24) {
                spans.append(current); current = ""
            }
        }
        if !current.isEmpty { spans.append(current) }
        return spans
    }

    /// Locators address the same verbatim spans as a later objection ruling.
    /// Do not normalize punctuation or match a locator against a different source.
    struct QuoteMenu {
        let guide: String
        let entries: [String:(Int,String)]
        func resolve(_ ref:String, in passage:ResearchCorpus.Passage) -> String? {
            let basis:String
            if let (source, text) = entries[ref] {
                guard source == passage.id else { return nil }
                basis = text
            } else {
                // Literal quotes still work, including persisted responses.
                guard ref.wholeMatch(of:/E[0-9]+\.[0-9]+/) == nil else { return nil }
                basis = ref
            }
            guard basis.count <= 120, basis.trimmingCharacters(in:.whitespacesAndNewlines).count >= 4,
                  passage.text.contains(basis) else { return nil }
            return basis
        }
    }

    static func quoteMenu(_ passages:[ResearchCorpus.Passage], previewLength:Int = 20) -> QuoteMenu {
        var entries = [String:(Int,String)]()
        var menu = [String]()
        for passage in passages {
            for (offset, text) in quoteSpans(passage.text).enumerated() {
                let quote = text.trimmingCharacters(in:.whitespacesAndNewlines)
                guard quote.count >= 4 else { continue }
                let key = "E\(passage.id).\(offset+1)"
                entries[key] = (passage.id, quote)
                menu.append(key + " " + quote.prefix(previewLength))
            }
        }
        return QuoteMenu(guide:"\n原文定位表（每片开头）\n" + menu.joined(separator:"\n"),entries:entries)
    }

    /// Re-run against the actual version presented for signing, including any late corrections.
    func resolveObjections(_ objections:[Objection], parts:[Part], sources:Sources,
                           ask:@escaping Ask, progress:@escaping Progress) async throws -> [Resolution] {
        var result = [Resolution]()
        for objection in objections {
            guard let part = parts.first(where: { $0.number == objection.chapter }) else {
                result.append(.init(evidence:objection.evidence,claim:"",outcome:.pending,reason:"原章节已移除，异议待核。",basis:"",chapter:objection.chapter,issue:objection.issue))
                continue
            }
            // Let the model identify a literal span; never ask it to transcribe
            // a quote from a mixed bundle of drafts, objections and originals.
            struct Ruling: Decodable {
                let evidence, span:Int
                let claim, reason:String
                let outcome:Resolution.Outcome
            }
            guard let original = sources.originals[objection.evidence], !original.text.isEmpty else {
                throw ResearchFailure("反证已不可用，请核对来源。")
            }
            let spans = Self.quoteSpans(original.text)
            let menu = spans.enumerated().map { "片号 \($0.offset+1)　"+$0.element }.joined(separator:"\n")
            var plain = original
            plain.assessment = nil
            let base = "待核意见（不是原文）\n"+objection.issue+"\n正文\n"+part.proof+"\n指定反证\n"+plain.citation+"\n"+menu+"\n其他引文\n"
            let ids = try sources.fit(required:[],extra:part.items.flatMap(\.evidence).filter { $0 != objection.evidence },room:23500-base.count)
            let allowed = part.items.map(\.id).joined(separator:"、")
            let format = """

            原段已指定，evidence 固定填 \(objection.evidence)，不要改成片号。另在 span 选该原段下的片号整数（1 到 \(spans.count)）。claim 只可选 \(allowed)。系统自动附上原句，reason 用一两句说明处置及影响，建议 50 至 90 字，不重抄引文。
            """
            let resolution: Resolution = try await request(.adjudicate,"""
            逐项复核反证。核对对象、时间、负载、基线、指标、适用条件。返回单个 JSON 对象
            {"evidence":\(objection.evidence),"span":1,"claim":"C1.1","outcome":"addressed","reason":"具体说明异议怎样影响此判断"}
            span 仅取指定反证原段片号整数，不能选择主编意见或正文。claim 必须是本章受影响判断。outcome 只允许 addressed（正文已处理）、incomparable（条件不适用）、duplicate（有明确同源依据）、revise（遗漏且应修订）、pending（资料不足）。reason 不超过260字，不强求引用。
            """,base+sources.text(ids),ask,progress,detail:"反证裁决 E\(objection.evidence)",formatHint:format) { raw in
                let r = try proseAnswer(Ruling.self,raw)
                guard r.evidence == objection.evidence, (1...spans.count).contains(r.span) else {
                    throw ResearchFailure("指定原段为 E\(objection.evidence)，请将原段编号和片号分开填写。")
                }
                guard part.items.contains(where: { $0.id == r.claim }) else {
                    throw ResearchFailure("须关联本章实际存在的判断。")
                }
                let count = r.reason.trimmingCharacters(in:.whitespacesAndNewlines).count
                guard (1...260).contains(count) else {
                    throw ResearchFailure("裁决理由为 \(count) 字，请用约 80 字说明，不重复原文。")
                }
                return Resolution(evidence:r.evidence,claim:r.claim,outcome:r.outcome,reason:r.reason,basis:spans[r.span-1],
                                  chapter:objection.chapter,issue:objection.issue)
            }
            result.append(resolution)
        }
        return result
    }

    func checkPropositions(_ batch:[Unit], sources:Sources, ask:@escaping Ask, progress:@escaping Progress) async throws -> [Finding] {
        struct Check: Decodable { let claim:String; let part:Int; let verdict:String; let reason:String }
        var results = [Finding]()
        if policy == .groupedPropositions || policy == .groupedCombined || policy.usesSets {
            for group in try propositionGroups(batch, sources:sources) {
                results += try await verifyGroup(group,sources:sources,ask:ask,progress:progress)
            }
            return results
        }
        for unit in batch {
            let clauses = unit.text.split(whereSeparator:{ "。；！？\n".contains($0) }).map(String.init)
            guard !clauses.isEmpty else { continue }
            let lines = clauses.enumerated().map { "\($0.offset+1) \($0.element)" }.joined(separator:"\n")
            let input = unit.id+" "+unit.kind+"\n"+lines+"\n"+sources.text(unit.evidence)
            let checks: [Check] = try await request(.review,"""
            仅用此判断实际引用的原段。逐分句区分事实、建议、假设和归属，核对条件、单位、分母、因果方向、基线与未披露。联合检查多条引文，移除主要来源后若结论翻转应说明依赖。每个分句内的不同主张均须核实。明确标注的建议无需证明已经实施。只返回 JSON 数组 [{"claim":"C1.1","part":1,"verdict":"pass","reason":"核对依据或修订要求"}]，各分句恰好一次，pass 或 revise。
            """,input,ask,progress,detail:"命题复核 "+unit.id) { raw in
                let values = try proseAnswer([Check].self,raw)
                guard values.map(\.part).sorted() == Array(1...clauses.count),
                      values.allSatisfy({ $0.claim == unit.id && ["pass","revise"].contains($0.verdict)
                          && !$0.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty })
                else { throw ResearchFailure("每个分句必须有且仅有一项审查结果。") }
                return values
            }
            let reasons = checks.filter { $0.verdict == "revise" }.map(\.reason)
            if !reasons.isEmpty {
                results.append(.init(id:unit.id,verdict:"revise",reason:reasons.joined(separator:"；")))
            }
        }
        return results
    }
}
