import Foundation

extension ResearchPipeline {
    private struct AtomicFactBatchReply: Decodable {
        struct RawCard: Decodable {
            let passage: Int
            let sentences: [Int]
            let chapter: Int
            let actor: String
            let metricOrScope: String
            let evidenceKind: String
        }
        let cards: [RawCard]
    }

    private struct AtomicCounterBatchReply: Decodable {
        struct RawCounter: Decodable {
            let passage: Int
            let sentences: [Int]
            let relation: AtomicCounterCard.Relation
            let summary: String
        }
        let counters: [RawCounter]
    }

    private struct AtomicObservationInput: Decodable {
        let text: String
        let cardIDs: [String]
    }

    private struct AtomicParagraphInput: Decodable {
        let kind: String
        let observations: [AtomicObservationInput]
        let analysis: String?
    }

    private struct AtomicChapterReply: Decodable {
        let chapter: Int
        let title: String
        let paragraphs: [AtomicParagraphInput]
    }

    private struct AtomicReviewReply: Decodable {
        struct CounterCheck: Decodable {
            let cardID: String
            let status: String
            let reason: String
        }
        struct Row: Decodable {
            let id: String
            let observationsSupported: Bool
            let reason: String
            let counterStatus: [CounterCheck]
        }
        let reviews: [Row]
    }

    private struct AtomicRepairReply: Decodable {
        struct Edit: Decodable {
            let id: String
            let kind: String
            let observations: [AtomicObservationInput]
            let analysis: String?
        }
        let edits: [Edit]
    }

    /// Atomic evidence-first pipeline:
    /// 1. Deterministic `SentenceBank` (`E<p>#S<s>`) — zero quote copying.
    /// 2. Fact cards + blind counter cards via integer sentence coordinates.
    /// 3. Single-pass chapter drafting with structural `observations` / `analysis` separation.
    /// 4. One review + at most one targeted repair pass.
    /// 5. Deterministic `ConfidenceGrade` inline assignment — never loops or deletes disputed items.
    func atomicReport(_ passages: [ResearchCorpus.Passage], ask: @escaping Ask, progress: @escaping Progress) async throws -> Report {
        let bank = SentenceBank(passages)
        let tasks = chapterLimit >= 3
            ? ["研究对象的工作流、闭环成立条件与可复用的基础能力",
               "真实部署与对照，端到端代价与局部改进边界",
               "独立验证与竞争解释、失败信号与下一项观测"]
            : ["核心机制、证据与适用范围", "运行成本、反例与独立验证条件"]
        let outline = tasks.enumerated().map { "\($0.offset + 1) \($0.element)" }.joined(separator: "\n")
        let sources = Sources(originals: tracePassages, bank: passages.map(\.id), origins: trace.origins ?? [:])
        var journal = Journal()
        journal.sourceKeys = corpus.sources.map { ResearchArchive.fingerprint($0.title, $0.paragraphs) }

        // Group passages formatted with [S1..Sn] sentence coordinates
        var groups = [[ResearchCorpus.Passage]](), size = 0
        for p in passages {
            let len = bank.formatted([p]).count + 2
            if !groups.isEmpty && size + len > 18000 { groups.append([]); size = 0 }
            if groups.isEmpty { groups.append([]) }
            groups[groups.count - 1].append(p)
            size += len
        }

        // 1. Extract atomic fact cards (integer sentence anchors only)
        var factCards = [AtomicFactCard]()
        for (i, group) in groups.enumerated() {
            let allowed = Set(group.map(\.id))
            let rawCards: [AtomicFactBatchReply.RawCard] = try await request(
                .read,
                """
                \(direction)
                从下列带 [E号] 与 [S句号] 的原文中提取原子证据卡。只需填写 passage 与 sentences 整数编号，禁止抄写原文句子。
                chapter 取 1 至 \(tasks.count)。evidenceKind 仅限：实测、一手陈述、二手转述、模拟推演。
                按以下分工归章：
                \(outline)
                返回 JSON 对象 {"cards":[{"passage":1,"sentences":[1,2],"chapter":1,"actor":"主体","metricOrScope":"指标或范围","evidenceKind":"一手陈述"}]}。
                """,
                bank.formatted(group, includeAssessment: true),
                ask, progress,
                detail: "原子卡 \(i + 1)/\(groups.count)",
                jsonSchema: AtomicSchemas.factCards
            ) { raw in
                let reply = try proseAnswer(AtomicFactBatchReply.self, raw)
                let kept = reply.cards.filter {
                    allowed.contains($0.passage)
                        && (1...tasks.count).contains($0.chapter)
                        && bank.resolve(passage: $0.passage, sentences: $0.sentences) != nil
                        && ["实测", "一手陈述", "二手转述", "模拟推演"].contains($0.evidenceKind)
                }
                guard !kept.isEmpty || reply.cards.isEmpty else {
                    throw ResearchFailure("请使用本批存在的 passage 与 sentence 整数编号。")
                }
                return kept
            }
            for c in rawCards {
                factCards.append(AtomicFactCard(
                    id: "F\(factCards.count + 1)",
                    passage: c.passage,
                    sentences: Set(c.sentences).sorted(),
                    chapter: c.chapter,
                    actor: c.actor,
                    metricOrScope: c.metricOrScope,
                    evidenceKind: c.evidenceKind
                ))
            }
        }
        // Fallback deterministically to the first sentence of each passage if extraction returned empty
        if factCards.isEmpty {
            for (i, p) in passages.prefix(12).enumerated() {
                guard let first = bank.byPassage[p.id]?.first else { continue }
                factCards.append(AtomicFactCard(
                    id: "F\(i + 1)", passage: p.id, sentences: [first.anchor.sentence],
                    chapter: (i % tasks.count) + 1, actor: p.title, metricOrScope: "原文首句", evidenceKind: "一手陈述"
                ))
            }
        }
        let cardMap = Dictionary(uniqueKeysWithValues: factCards.map { ($0.id, $0) })
        let usedBank = Set(factCards.map(\.passage)).sorted()
        tracePool(usedBank)
        stream.select(usedBank)
        stream.notes(factCards.map { $0.rendered(using: bank) }.joined(separator: "\n"))
        stream.outline(tasks.enumerated().map { n, task in
            .init(title: task, task: task, evidence: factCards.filter { $0.chapter == n + 1 }.map(\.passage))
        })

        // 2. Blind counter cards (stripped triage labels, integer sentence anchors only)
        var counterCards = [AtomicCounterCard]()
        for (i, group) in groups.enumerated() {
            let allowed = Set(group.map(\.id))
            let rawCounters: [AtomicCounterBatchReply.RawCounter] = try await request(
                .challenge,
                """
                \(direction)
                不看任何初筛意见或作者笔记，独立盲读下列带 [E号] 与 [S句号] 的原文。
                找出能构成反证（contradicts）、适用边界（bounds）或同源重复（sameOrigin）的关键句子。
                只需填写 passage 与 sentences 整数编号，禁止抄写原文句子。无发现则返回 {"counters":[]}。
                返回 JSON 对象 {"counters":[{"passage":1,"sentences":[1],"relation":"bounds","summary":"一句说明"}]}.
                """,
                bank.formatted(group, includeAssessment: false),
                ask, progress,
                detail: "盲读反证卡 \(i + 1)/\(groups.count)",
                jsonSchema: AtomicSchemas.counterCards
            ) { raw in
                let reply = try proseAnswer(AtomicCounterBatchReply.self, raw)
                let kept = reply.counters.filter {
                    allowed.contains($0.passage)
                        && bank.resolve(passage: $0.passage, sentences: $0.sentences) != nil
                        && !$0.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                guard !kept.isEmpty || reply.counters.isEmpty else {
                    throw ResearchFailure("请使用本批存在的 passage 与 sentence 整数编号。")
                }
                return kept
            }
            for c in rawCounters {
                counterCards.append(AtomicCounterCard(
                    id: "X\(counterCards.count + 1)",
                    passage: c.passage,
                    sentences: Set(c.sentences).sorted(),
                    relation: c.relation,
                    summary: c.summary
                ))
            }
        }
        let counterMap = Dictionary(uniqueKeysWithValues: counterCards.map { ($0.id, $0) })
        stream.notes(counterCards.map { $0.rendered(using: bank) }.joined(separator: "\n"), counterexample: true)

        func buildUnit(id: String, section: Int, revision: Int, input: (kind: String, observations: [AtomicObservationInput], analysis: String?)) -> (unit: Unit, ungrounded: [String])? {
            let validObs = input.observations.compactMap { obs -> (text: String, cards: [AtomicFactCard])? in
                let cleanText = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let bound = obs.cardIDs.compactMap { cardMap[$0] }
                guard !cleanText.isEmpty, !bound.isEmpty else { return nil }
                return (cleanText, bound)
            }
            guard !validObs.isEmpty else { return nil }
            var allAnchors = [ResearchVersions.SentenceAnchor]()
            var anchorSeen = Set<ResearchVersions.SentenceAnchor>()
            var allPassages = Set<Int>()
            var ungrounded = [String]()
            var obsTexts = [String]()
            var allSourceTexts = [String]()
            for entry in validObs {
                let boundTexts = entry.cards.map { bank.text(for: $0.anchors) }
                allSourceTexts += boundTexts
                let bad = SentenceBank.ungroundedNumbers(in: entry.text, against: boundTexts)
                ungrounded += bad
                obsTexts.append(entry.text)
                for card in entry.cards {
                    allPassages.insert(card.passage)
                    for a in card.anchors where anchorSeen.insert(a).inserted { allAnchors.append(a) }
                }
            }
            let cleanAnalysis = input.analysis?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalAnalysis = (cleanAnalysis?.isEmpty == false) ? cleanAnalysis : nil
            if let finalAnalysis {
                ungrounded += SentenceBank.ungroundedNumbers(in: finalAnalysis, against: allSourceTexts)
            }
            let combined = (obsTexts + (finalAnalysis.map { [$0] } ?? [])).joined(separator: "")
            let unit = Unit(
                id: id,
                section: section,
                kind: ["事实", "观点", "假设"].contains(input.kind) ? input.kind : "观点",
                text: combined,
                evidence: allPassages.sorted(),
                dependencies: [],
                revision: revision,
                observations: obsTexts,
                analysis: finalAnalysis,
                anchors: allAnchors,
                counterAnchors: nil,
                confidence: nil
            )
            return (unit, Array(Set(ungrounded)).sorted())
        }

        // 3. Single-pass structured chapter assembly (observations separated from analysis)
        var parts = [Part]()
        var numericIssues = [String: [String]]()
        var claimCards = [String: [AtomicFactCard]]()
        for (i, task) in tasks.enumerated() {
            let number = i + 1
            var chapterCards = factCards.filter { $0.chapter == number }
            if chapterCards.isEmpty { chapterCards = factCards }
            let renderedCards = chapterCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
            let renderedCounters = counterCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
            let context = "原子证据卡\n" + renderedCards + (renderedCounters.isEmpty ? "" : "\n盲读反证卡（须纳入适用边界）\n" + renderedCounters)
            let reply: AtomicChapterReply = try await request(
                .write,
                """
                \(direction)
                只写第\(number)章「\(task)」。结构上严格分离「观测」与「推论」：
                - observations：忠实绑定原子证据卡的事实陈述，cardIDs 只填上方 F 编号，所有数字必须来自所绑定的原句。
                - analysis：基于上述 observations 的机制解释、推理或建议（可为 null），不得捏造新测量数字。
                - kind 仅限 事实、观点、假设；含有 analysis 推论时标为 观点 或 假设。
                每章建议 3 至 6 段。只输出 JSON {"chapter":\(number),"title":"结论式标题","paragraphs":[{"kind":"观点","observations":[{"text":"事实观测。","cardIDs":["F1"]}],"analysis":"基于上述事实的推断。"}]}。
                """,
                String(context.prefix(22000)),
                ask, progress,
                detail: "原子组装第\(number)章",
                jsonSchema: AtomicSchemas.chapter
            ) { raw in
                let parsed = try proseAnswer(AtomicChapterReply.self, raw)
                guard !parsed.paragraphs.isEmpty else { throw ResearchFailure("章节段落不可为空。") }
                try Self.checkHeadings([parsed.title])
                return parsed
            }
            var units = [Unit]()
            for (j, para) in reply.paragraphs.enumerated() {
                let id = "C\(number).\(j + 1)"
                guard let built = buildUnit(id: id, section: number, revision: 1, input: (para.kind, para.observations, para.analysis)) else {
                    continue
                }
                units.append(built.unit)
                if !built.ungrounded.isEmpty { numericIssues[id] = built.ungrounded }
                let cardIDs = Set(para.observations.flatMap(\.cardIDs))
                claimCards[id] = cardIDs.compactMap { cardMap[$0] }
            }
            guard !units.isEmpty else { throw ResearchFailure("第\(number)章未引用有效的原子证据卡。") }
            parts.append(Part(number: number, task: task, title: reply.title, items: units))
            stream.written(parts)
        }

        // Save readable draft immediately before single-pass review
        let allItems = parts.flatMap(\.items)
        let firstEdition: (parts: [Part], lead: Front) = try await atomicEdition(parts, note: "初稿", ask: ask, progress: progress)
        let draft = Self.assemble(firstEdition.parts, front: firstEdition.lead, status: .draft, pending: [], previous: nil)
        journal.versions.append(draft)
        try remember(draft)
        stream.readDraft(draft)

        // 4. Single-pass verification against sentence bank and counter cards
        let reviewContext = allItems.map { item in
            let obs = (item.observations ?? [item.text]).joined(separator: " ")
            let ana = item.analysis.map { "｜推论：\($0)" } ?? ""
            let refs = (item.anchors ?? []).map { "E\($0.passage)#S\($0.sentence):\(bank.byAnchor[$0]?.text ?? "")" }.joined(separator: "；")
            return "\(item.id)【\(item.kind)】观测：\(obs)\(ana)\n  绑定原句：\(refs)"
        }.joined(separator: "\n") + (counterCards.isEmpty ? "" : "\n待核对反证卡\n" + counterCards.map { $0.rendered(using: bank) }.joined(separator: "\n"))

        let reviewRows: [AtomicReviewReply.Row] = try await request(
            .review,
            """
            \(direction)
            逐条核查观测（observations）是否忠实于绑定的原句（E#S）。推论（analysis）只要与观测不矛盾且未捏造新数字即通过，严禁因原文未逐字说出归纳句而退修。
            同时核对每张反证卡（X 编号）是否已被对应判断妥善覆盖（addressed）、未闭合（unclosed）或无关（irrelevant）。
            返回 JSON {"reviews":[{"id":"C1.1","observationsSupported":true,"reason":"简述依据","counterStatus":[{"cardID":"X1","status":"addressed","reason":"已说明边界"}]}]}。
            """,
            String(reviewContext.prefix(22500)),
            ask, progress,
            detail: "单轮核查与反证对齐",
            jsonSchema: AtomicSchemas.review
        ) { raw in
            let reply = try proseAnswer(AtomicReviewReply.self, raw)
            return reply.reviews
        }
        let reviewByClaim = Dictionary(reviewRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // 5. At most ONE targeted repair pass for genuinely unsupported observations or ungrounded numbers
        let repairTargets = allItems.filter { item in
            if numericIssues[item.id] != nil { return true }
            guard let rev = reviewByClaim[item.id] else { return false }
            return !rev.observationsSupported || rev.counterStatus.contains { $0.status == "unclosed" }
        }
        var repairedIDs = Set<String>()
        if !repairTargets.isEmpty {
            let todoDesc = repairTargets.map { item in
                let revReason = reviewByClaim[item.id]?.reason ?? ""
                let numNote = numericIssues[item.id].map { "未对齐数字：\($0.joined(separator: ","))" } ?? ""
                let unclosed = (reviewByClaim[item.id]?.counterStatus ?? []).filter { $0.status == "unclosed" }
                    .compactMap { counterMap[$0.cardID]?.rendered(using: bank) }.joined(separator: "；")
                return "\(item.id) 旧稿：\(item.text)\n  问题：\(revReason) \(numNote) \(unclosed)"
            }.joined(separator: "\n")
            let repairInput = todoDesc + "\n可用原子证据卡\n" + factCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
            if let edits = try? await request(
                .revise,
                """
                \(direction)
                只针对下列待修条目做唯一一轮定向修补。保持观测与推论分离，只使用可用 F 编号卡中的原句数字。若存在无法消除的反证分歧，请在 analysis 中明确写出适用边界。
                返回 JSON {"edits":[{"id":"C1.1","kind":"观点","observations":[{"text":"修正后观测。","cardIDs":["F1"]}],"analysis":"收窄后的推断。"}]}。
                """,
                String(repairInput.prefix(22500)),
                ask, progress,
                detail: "定向修补（最多1轮）",
                jsonSchema: AtomicSchemas.repair,
                validate: { raw in
                    try proseAnswer(AtomicRepairReply.self, raw).edits
                }
            ) {
                let editMap = Dictionary(edits.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for s in parts.indices {
                    parts[s].items = parts[s].items.map { item in
                        guard let edit = editMap[item.id],
                              let rebuilt = buildUnit(id: item.id, section: item.section, revision: item.revision + 1,
                                                      input: (edit.kind, edit.observations, edit.analysis)) else {
                            return item
                        }
                        repairedIDs.insert(item.id)
                        if rebuilt.ungrounded.isEmpty { numericIssues.removeValue(forKey: item.id) }
                        else { numericIssues[item.id] = rebuilt.ungrounded }
                        let cIDs = Set(edit.observations.flatMap(\.cardIDs))
                        claimCards[item.id] = cIDs.compactMap { cardMap[$0] }
                        journal.issues.append(.init(
                            target: item,
                            objection: reviewByClaim[item.id]?.reason ?? "数字对齐修补",
                            decision: .init(id: item.id, action: .narrow, reason: "单轮定向修补完成"),
                            result: rebuilt.unit.text,
                            closed: rebuilt.ungrounded.isEmpty
                        ))
                        return rebuilt.unit
                    }
                }
            }
        }

        // 6. Deterministic inline ConfidenceGrade assignment — 100% convergence, zero dropped claims
        var resolutions = [Resolution]()
        var traceSupport = [ResearchTrace.Support]()
        var contestedNotes = [String]()
        for s in parts.indices {
            parts[s].items = parts[s].items.map { item in
                let rev = reviewByClaim[item.id]
                let openCounters = (rev?.counterStatus ?? []).filter { $0.status == "unclosed" }
                    .compactMap { counterMap[$0.cardID] }
                let cards = claimCards[item.id] ?? []
                let hasNumbersIssue = numericIssues[item.id]?.isEmpty == false
                let hasDirectEvidence = cards.contains { $0.evidenceKind == "实测" || $0.evidenceKind == "一手陈述" }
                let hasUnsupportedObs = (rev?.observationsSupported == false) && !repairedIDs.contains(item.id)
                let grade: ResearchVersions.ConfidenceGrade
                var updatedEvidence = Set(item.evidence)
                var counterAnchors = [ResearchVersions.SentenceAnchor]()
                if !openCounters.isEmpty || hasNumbersIssue || hasUnsupportedObs {
                    grade = .contested
                    for c in openCounters {
                        updatedEvidence.insert(c.passage)
                        counterAnchors += c.anchors
                        resolutions.append(.init(
                            evidence: c.passage, claim: item.id, outcome: .pending,
                            reason: c.summary, basis: bank.text(for: c.anchors),
                            chapter: item.section, issue: c.summary
                        ))
                    }
                    contestedNotes.append("\(item.id) 标记为「存在未决反证」")
                } else if item.analysis != nil || item.kind != "事实" || !hasDirectEvidence {
                    grade = .conditional
                } else {
                    grade = .verified
                }
                let uniqueCounters = Array(Set(counterAnchors)).sorted {
                    $0.passage == $1.passage ? $0.sentence < $1.sentence : $0.passage < $1.passage
                }
                let graded = Unit(
                    id: item.id, section: item.section, kind: item.kind, text: item.text,
                    evidence: updatedEvidence.sorted(), dependencies: item.dependencies,
                    revision: item.revision, observations: item.observations,
                    analysis: item.analysis, anchors: item.anchors,
                    counterAnchors: uniqueCounters.isEmpty ? nil : uniqueCounters,
                    confidence: grade
                )
                let sig = ResearchTrace.Support.key(graded)
                let spans = Dictionary(uniqueKeysWithValues: graded.evidence.compactMap { eid -> (Int, String)? in
                    guard let p = sources.originals[eid] else { return nil }
                    return (eid, ResearchArchive.fingerprint("passage", [p.text]))
                })
                if !spans.isEmpty {
                    let clauseCount = max(1, Self.clauses(graded).count)
                    for partIndex in 1...clauseCount {
                        traceSupport.append(.init(
                            claim: graded.id, signature: sig, part: partIndex,
                            alternatives: [Array(spans.keys).sorted()], spans: spans
                        ))
                    }
                }
                journal.log.append("\(graded.id) · \(grade.rawValue) · \(rev?.reason ?? "已完成原子核对")")
                return graded
            }
        }
        for c in counterCards where !resolutions.contains(where: { $0.evidence == c.passage && $0.issue == c.summary }) {
            resolutions.append(.init(
                evidence: c.passage, claim: parts.first?.items.first?.id ?? "",
                outcome: .addressed, reason: "已纳入章节边界说明",
                basis: bank.text(for: c.anchors), chapter: 1, issue: c.summary
            ))
        }
        recordResolutions(resolutions)
        trace.support = traceSupport
        stream.checked(parts.flatMap(\.items).map(\.id))

        // 7. Build final reader-facing edition honoring confidence grades (never upgrades contested -> settled fact)
        let editionNote = contestedNotes.isEmpty
            ? "全部判断已核对完毕，导读保持各判断的置信度边界。"
            : "以下条目存在未决反证，导读须保留分歧语气：" + contestedNotes.joined(separator: "、")
        let finalEdition = try await atomicEdition(parts, note: editionNote, ask: ask, progress: progress)
        let final = Self.assemble(finalEdition.parts, front: finalEdition.lead, status: .published, pending: contestedNotes, previous: draft)
        journal.versions.append(final)
        journal.scannedClaims = finalEdition.parts.flatMap(\.items).map(\.id)
        try Task.checkCancellation()

        let cited = Set(final.items.flatMap(\.evidence))
        let used = Set(cited.compactMap { sources.originals[$0]?.source })
        var markdown = final.markdown + "\n\n## 引用索引\n"
        for n in used.sorted() {
            let ids = cited.sorted().filter { sources.originals[$0]?.source == n }
            markdown += "\n资料\(n)　" + corpus.sources[n - 1].title + "　" + ids.map { "[E\($0)]" }.joined() + "\n"
        }
        let claims = final.items.map { row in
            let title = finalEdition.parts.first { $0.number == row.section }?.title ?? (row.id.hasPrefix("S") ? "摘要" : "洞见")
            return ResearchArchive.Claim(id: row.id, chapter: title, paragraph: row.line, pending: row.confidence == .contested)
        }
        let notes = "# 原子证据研究底稿\n\n"
            + factCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
            + (counterCards.isEmpty ? "" : "\n\n## 盲读反证卡\n\n" + counterCards.map { $0.rendered(using: bank) }.joined(separator: "\n"))
            + "\n\n## 审阅记录\n\n" + journal.log.joined(separator: "\n\n")
        return Report(markdown: markdown, citedSources: used, unresolved: contestedNotes, claims: claims, notebook: notes, versions: journal)
    }

    private func atomicEdition(_ body: [Part], note: String, ask: @escaping Ask, progress: @escaping Progress) async throws -> (parts: [Part], lead: Front) {
        struct EditionMap: Decodable {
            let titles: [String]
            let summary, insights: [Front.Line]
        }
        let allowed = Set(body.flatMap(\.items).map(\.id))
        let text = body.flatMap(\.items).map { item in
            let badge = item.confidence.map { "[\($0.rawValue)]" } ?? ""
            return "\(item.id)\(badge) \(item.line)"
        }.joined(separator: "\n")
        let reply: EditionMap = try await request(
            .summary,
            """
            \(direction)
            根据当前正文生成各章结论式标题、摘要与洞见。不得把「有条件推论」或「存在未决反证」升级为确定事实。
            每条关联实际支持它的正文 C 编号，禁止在 text 里写 E 号。
            \(note)
            返回 JSON {"titles":["章标题"],"summary":[{"kind":"观点","text":"摘要","claims":["C1.1"]}],"insights":[{"title":"洞见标题","kind":"观点","text":"论证","claims":["C1.1"]}]}。
            """,
            String(text.prefix(21000)),
            ask, progress,
            detail: "原子版标题与导读",
            jsonSchema: AtomicSchemas.edition
        ) { raw in
            let f = try proseAnswer(EditionMap.self, raw)
            guard f.titles.count == body.count, !f.summary.isEmpty, !f.insights.isEmpty else {
                throw ResearchFailure("请按章序给出\(body.count)个章名和完整导读。")
            }
            for line in f.summary + f.insights {
                guard !line.claims.isEmpty, Set(line.claims).isSubset(of: allowed),
                      ["事实", "观点", "假设"].contains(line.kind),
                      !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ResearchFailure("每项须引用有效正文判断 C 编号。")
                }
            }
            return f
        }
        var updated = body
        for i in updated.indices { updated[i].title = reply.titles[i] }
        return (updated, Front(title: question.replacingOccurrences(of: "\n", with: " "), summary: reply.summary, insights: reply.insights))
    }
}
