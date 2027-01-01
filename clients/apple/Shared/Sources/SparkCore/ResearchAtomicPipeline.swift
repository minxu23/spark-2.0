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
        let dependsOn: [Int]?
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
        let groups = try Self.packets(passages, room: 18000) { bank.formatted([$0]) }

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
                guard kept.count == reply.cards.count else {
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
        guard !factCards.isEmpty else { throw ResearchFailure("没有提取出可定位的证据，无法据此写作。") }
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
                guard kept.count == reply.counters.count else {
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

        registerObjections(counterCards.map {
            Objection(evidence: $0.passage, issue: $0.summary, chapter: 0, basis: bank.text(for: $0.anchors))
        })
        func buildUnit(id: String, section: Int, revision: Int, allowed: Set<String>, dependencies: [String], input: (kind: String, observations: [AtomicObservationInput], analysis: String?)) -> (unit: Unit, ungrounded: [String], proof: [[Int]])? {
            let validObs = input.observations.compactMap { obs -> (text: String, cards: [AtomicFactCard])? in
                let cleanText = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let bound = obs.cardIDs.compactMap { cardMap[$0] }
                guard !cleanText.isEmpty, !bound.isEmpty, bound.count == obs.cardIDs.count,
                      Set(obs.cardIDs).isSubset(of: allowed), !cleanText.contains("[E") else { return nil }
                return (cleanText, bound)
            }
            guard !validObs.isEmpty, validObs.count == input.observations.count,
                  ["事实","观点","假设"].contains(input.kind) else { return nil }
            var proof = [[Int]]()
            func appendProof(_ text: String, _ sources: [Int]) {
                let count = text.split(whereSeparator: { "。；！？\n".contains($0) })
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
                proof += Array(repeating: sources, count: count)
            }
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
                if SentenceBank.reversesDirection(entry.text, against: boundTexts) { ungrounded.append("方向相反") }
                obsTexts.append(entry.text)
                appendProof(entry.text, Set(entry.cards.map(\.passage)).sorted())
                for card in entry.cards {
                    allPassages.insert(card.passage)
                    for a in card.anchors where anchorSeen.insert(a).inserted { allAnchors.append(a) }
                }
            }
            let cleanAnalysis = input.analysis?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalAnalysis = (cleanAnalysis?.isEmpty == false) ? cleanAnalysis : nil
            if let finalAnalysis {
                guard input.kind != "事实", !finalAnalysis.contains("[E") else { return nil }
                appendProof(finalAnalysis, allPassages.sorted())
                ungrounded += SentenceBank.ungroundedNumbers(in: finalAnalysis, against: allSourceTexts)
            }
            let combined = (obsTexts + (finalAnalysis.map { [$0] } ?? [])).map { fragment in
                fragment.last.map { "。；！？".contains($0) } == true ? fragment : fragment + "。"
            }.joined()
            let unit = Unit(
                id: id,
                section: section,
                kind: input.kind,
                text: combined,
                evidence: allPassages.sorted(),
                dependencies: dependencies,
                revision: revision,
                observations: obsTexts,
                analysis: finalAnalysis,
                anchors: allAnchors,
                counterAnchors: nil,
                confidence: nil
            )
            guard !proof.isEmpty, Self.clauses(unit).count == proof.count else { return nil }
            return (unit, Array(Set(ungrounded)).sorted(), proof)
        }

        // 3. Single-pass structured chapter assembly (observations separated from analysis)
        var parts = [Part]()
        var numericIssues = [String: [String]]()
        var bindings = [String:[[Int]]]()
        var claimCards = [String: [AtomicFactCard]]()
        for (i, task) in tasks.enumerated() {
            let number = i + 1
            var chapterCards = factCards.filter { $0.chapter == number }
            if chapterCards.isEmpty { chapterCards = factCards }
            let completePackets = try Self.packets(chapterCards, room: 17000) { $0.rendered(using: bank) }
            for packet in completePackets {
                let allowed = Set(packet.map(\.id))
                let renderedCards = packet.map { $0.rendered(using: bank) }.joined(separator: "\n")
                let renderedCounters = counterCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
                let context = "原子证据卡\n" + renderedCards + (renderedCounters.isEmpty || renderedCounters.count > 4300 ? "" : "\n盲读反证卡（须纳入适用边界）\n" + renderedCounters)
                let reply: (title:String, units:[Unit]) = try await request(
                    .write,
                    """
                    \(direction)
                    只写第\(number)章「\(task)」。结构上严格分离「观测」与「推论」：
                    - observations：忠实绑定原子证据卡的事实陈述，cardIDs 只填上方 F 编号，所有数字必须来自所绑定的原句。
                    - analysis：基于上述 observations 的机制解释、推理或建议（可为 null），不得捏造新测量数字。
                    - kind 仅限 事实、观点、假设；含有 analysis 推论时标为 观点 或 假设。
                    dependsOn 仅填本批中不可缺少的前提段序号，从 1 开始。独立事实不填前提。每章建议 3 至 6 段。只输出 JSON {"chapter":\(number),"title":"结论式标题","paragraphs":[{"kind":"观点","observations":[{"text":"事实观测。","cardIDs":["F1"]}],"analysis":"基于上述事实的推断。","dependsOn":[]}]}。
                    """,
                    context,
                    ask, progress,
                    detail: "原子组装第\(number)章",
                    jsonSchema: AtomicSchemas.chapter
                ) { raw in
                    let parsed = try proseAnswer(AtomicChapterReply.self, raw)
                    guard parsed.chapter == number, !parsed.paragraphs.isEmpty else { throw ResearchFailure("章节段落不可为空。") }
                    try Self.checkHeadings([parsed.title])
                    var newBindings = [String:[[Int]]](), newIssues = [String:[String]]()
                    var newCards = [String:[AtomicFactCard]]()
                    let offset = parts.last?.number == number ? parts.last?.items.count ?? 0 : 0
                    var units = [Unit]()
                    for (j, para) in parsed.paragraphs.enumerated() {
                        let id = "C\(number).\(offset + j + 1)"
                        let parents = para.kind == "事实" ? [] : (para.dependsOn ?? [])
                        guard parents.allSatisfy({ $0 > 0 && $0 <= j }),
                              let built = buildUnit(id: id, section: number, revision: 1, allowed: allowed,
                                    dependencies: Set(parents).sorted().map { "C\(number).\(offset + $0)" },
                                    input: (para.kind, para.observations, para.analysis)) else {
                            throw ResearchFailure("判断含无效依据或依赖，禁止静默删段。")
                        }
                        newBindings[id] = built.proof
                        units.append(built.unit)
                        if !built.ungrounded.isEmpty { newIssues[id] = built.ungrounded }
                        let cardIDs = Set(para.observations.flatMap(\.cardIDs))
                        newCards[id] = cardIDs.sorted().compactMap { cardMap[$0] }
                    }
                    guard !units.isEmpty else { throw ResearchFailure("第\(number)章未引用有效的原子证据卡。") }
                    bindings.merge(newBindings) { _, new in new }
                    claimCards.merge(newCards) { _, new in new }
                    numericIssues.merge(newIssues) { _, new in new }
                    return (parsed.title, units)
                }
                let units = reply.units
                if parts.last?.number == number { parts[parts.count - 1].items += units }
                else { parts.append(Part(number: number, task: task, title: reply.title, items: units)) }
            }
            stream.written(parts)
        }

        // Save readable draft immediately before single-pass review
        let allItems = parts.flatMap(\.items)
        let draft = Self.assemble(parts, front: Front(title: question, summary: [], insights: []), status: .draft, pending: [], previous: nil)
        journal.versions.append(draft)
        try remember(draft)
        stream.readDraft(draft)

        // Every packet carries the original bindings. Review packets may split by
        // claims and counters, never by substring. Missing verdicts are not approvals.
        typealias Verdict = AtomicReviewReply.Row
        func render(_ item: Unit) -> String {
            let links = bindings[item.id] ?? []
            let rows = zip(Self.clauses(item), links).map { text, ids in
                text + " ← " + ids.map { "E\($0)" }.joined(separator: ",")
            }
            let quotes = (item.anchors ?? []).map {
                "E\($0.passage)#S\($0.sentence) " + (bank.byAnchor[$0]?.text ?? "")
            }
            return (["\(item.id)【\(item.kind)】\(item.text)"] + rows + quotes).joined(separator: "\n")
        }

        func inspect(_ batch: [Unit], stage: Stage, previous: [String:String] = [:]) async throws -> [Verdict] {
            let body = batch.map { item in
                render(item) + (previous[item.id].map { "\n原异议与旧判断：" + $0 } ?? "")
            }.joined(separator: "\n")
            let packets = try Self.packets(counterCards, room: 22000 - body.count) { $0.rendered(using: bank) }
            var replies = [String:[Verdict]]()
            for packet in packets.isEmpty ? [[]] : packets {
                let counters = packet.map { $0.rendered(using: bank) }.joined(separator: "\n")
                let expected = Set(packet.map(\.id))
                let values: [Verdict] = try await request(stage, """
                    \(direction)
                    逐条核对每一句与绑定原文。主体、指标、单位、方向、条件、对照均须一致。区分实测和归因，标明推论的前提。
                    若提供旧判断和退修理由，须验证新表述已解决原问题。每个 C 编号恰好一项。对每项逐一核对本批全部 X 卡。
                    addressed 表示已明确处理，unclosed 表示未解决，irrelevant 仅适用于不涉及该判断且有具体理由的反证。
                    返回 {"reviews":[{"id":"C1.1","observationsSupported":true,"reason":"具体理由","counterStatus":[{"cardID":"X1","status":"addressed","reason":"理由"}]}]}。
                    """, body + "\n反证\n" + counters, ask, progress, detail: "逐项核对 " + batch.map(\.id).joined(separator: "、"),
                    jsonSchema: AtomicSchemas.review) { raw in
                    let reply = try proseAnswer(AtomicReviewReply.self, raw)
                    try Journal.checkTargets(reply.reviews.map(\.id), expected: batch.map(\.id))
                    for row in reply.reviews {
                        try Journal.checkTargets(row.counterStatus.map(\.cardID), expected: Array(expected))
                        guard !row.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              row.counterStatus.allSatisfy({
                                  ["addressed","unclosed","irrelevant"].contains($0.status)
                                      && !$0.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              }) else { throw ResearchFailure("缺少判断或反证的具体核查依据。") }
                    }
                    return reply.reviews
                }
                for row in values { replies[row.id,default:[]].append(row) }
            }
            return batch.compactMap { item in
                guard let checks = replies[item.id], !checks.isEmpty else { return nil }
                return Verdict(id: item.id, observationsSupported: checks.allSatisfy(\.observationsSupported),
                               reason: checks.map(\.reason).joined(separator:"，"), counterStatus: checks.flatMap(\.counterStatus))
            }
        }

        var decisions = [String: Verdict]()
        func reviewBatches(_ items: [Unit], stage: Stage, old: [String:String] = [:]) async throws {
            for group in try Self.packets(items, room: 12500, render: { render($0) + (old[$0.id] ?? "") }) {
                do {
                    let rows = try await inspect(group, stage: stage, previous: old)
                    for row in rows { decisions[row.id] = row }
                    stream.checked(rows.map(\.id))
                } catch let failure as ResearchFailure where failure.invalidResponse {
                    journal.log.append("审阅返回不完整，保留待核：" + group.map(\.id).joined(separator: "、"))
                }
            }
        }
        func needsRepair(_ item: Unit) -> Bool {
            guard let review = decisions[item.id] else { return true }
            return !review.observationsSupported || numericIssues[item.id] != nil ||
                review.counterStatus.contains { $0.status == "unclosed" }
        }
        var prior = [String:String]()
        do {
            try await reviewBatches(allItems, stage: .review)
            let targets = allItems.filter { decisions[$0.id] != nil && needsRepair($0) }
            func issue(_ item: Unit) -> String {
                let checks = decisions[item.id]?.counterStatus ?? []
                let notes = checks.filter { $0.status == "unclosed" }.compactMap { counterMap[$0.cardID]?.rendered(using: bank) }
                let numeric = numericIssues[item.id]?.joined(separator:",") ?? ""
                return ([item.id + " " + item.text, decisions[item.id]?.reason ?? "", numeric] + notes).joined(separator:"\n")
            }
            for batch in try Self.packets(targets, room: 19000, render: { item in
                issue(item) + (claimCards[item.id] ?? []).map { $0.rendered(using: bank) }.joined(separator:"\n")
            }) {
                let repairInput = batch.map { item in
                    issue(item) + "\n可用依据\n" + (claimCards[item.id] ?? []).map { $0.rendered(using: bank) }.joined(separator:"\n")
                }.joined(separator:"\n")
                let repairs: [AtomicRepairReply.Edit]
                do {
                    repairs = try await request(.revise, """
                        \(direction)
                        仅修订所列目标。保留证据与分析分离，只能引用该条列出的 F 号。无法解决时不返回该项。
                        {"edits":[{"id":"C1.1","kind":"观点","observations":[{"text":"修正后观测。","cardIDs":["F1"]}],"analysis":"收窄后的推断。"}]}
                        """, repairInput, ask, progress, detail: "一次定向修订", jsonSchema: AtomicSchemas.repair) { raw in
                        let values = try proseAnswer(AtomicRepairReply.self, raw).edits
                        let ids = Set(values.map(\.id))
                        guard ids.count == values.count, ids.isSubset(of: batch.map(\.id)) else {
                            throw ResearchFailure("退修发生重复或越界。")
                        }
                        return values
                    }
                } catch let failure as ResearchFailure where failure.invalidResponse { continue }
                for edit in repairs {
                    guard let index = parts.firstIndex(where: { $0.items.contains { $0.id == edit.id } }),
                          let position = parts[index].items.firstIndex(where: { $0.id == edit.id }) else { continue }
                    let item = parts[index].items[position]
                    let allowed = Set((claimCards[item.id] ?? []).map(\.id))
                    guard let rebuilt = buildUnit(id: item.id, section: item.section, revision: item.revision + 1,
                                                 allowed: allowed, dependencies: edit.kind == "事实" ? [] : item.dependencies,
                                                 input: (edit.kind, edit.observations, edit.analysis)),
                          rebuilt.ungrounded.isEmpty, Self.substance(rebuilt.unit.text) != Self.substance(item.text) else { continue }
                    prior[item.id] = issue(item)
                    decisions[item.id] = nil
                    numericIssues[item.id] = nil
                    bindings[item.id] = rebuilt.proof
                    claimCards[item.id] = Set(edit.observations.flatMap(\.cardIDs)).sorted().compactMap { cardMap[$0] }
                    parts[index].items[position] = rebuilt.unit
                }
            }
            let changed = draft.affected(by: Set(prior.keys))
            let recheck = parts.flatMap(\.items).filter { changed.contains($0.id) }
            for item in recheck { decisions[item.id] = nil }
            try await reviewBatches(recheck, stage: .recheck, old: prior)
        } catch is EndOfPreview { throw EndOfPreview() }
          catch is CancellationError { throw CancellationError() }
          catch let failure as ResearchFailure where failure.invalidResponse {
            journal.log.append("核查中止，未签发。" + (failure.invalidResponse ? "结构异常。" : "需要续研。"))
        }
        try Task.checkCancellation()
        var resolutions = [Resolution]()
        var proofs = [ResearchTrace.Support]()
        var direct = Set<String>()
        var contestedNotes = [String]()
        for s in parts.indices {
            for i in parts[s].items.indices {
                let item = parts[s].items[i]
                let verdict = decisions[item.id]
                let cards = claimCards[item.id] ?? []
                let isDirect = !cards.isEmpty && cards.allSatisfy { ["实测","一手陈述"].contains($0.evidenceKind) }
                let open = (verdict?.counterStatus ?? []).filter { $0.status == "unclosed" }
                let counters = (verdict?.counterStatus ?? []).filter { $0.status != "irrelevant" }.compactMap { counterMap[$0.cardID] }
                let unsupported = verdict?.observationsSupported != true || numericIssues[item.id] != nil ||
                    (item.kind == "事实" && (!isDirect || ResearchArchive.Claim(id: item.id, chapter: "", paragraph: item.line, pending: false).needsReview))
                if unsupported || !open.isEmpty { direct.insert(item.id) }
                let anchors = counters.flatMap(\.anchors)
                let grade: ResearchVersions.ConfidenceGrade? = !open.isEmpty ? .contested :
                    (unsupported ? nil : (item.kind == "事实" ? .verified : .conditional))
                let graded = Unit(id: item.id, section: item.section, kind: item.kind, text: item.text,
                    evidence: item.evidence, dependencies: item.dependencies, revision: item.revision,
                    observations: item.observations, analysis: item.analysis, anchors: item.anchors,
                    counterAnchors: anchors.isEmpty ? nil : anchors, confidence: grade)
                parts[s].items[i] = graded
                for decision in verdict?.counterStatus ?? [] {
                    guard let card = counterMap[decision.cardID] else { continue }
                    let outcome: Resolution.Outcome = decision.status == "unclosed" ? .pending :
                        (decision.status == "irrelevant" ? .incomparable : .addressed)
                    resolutions.append(.init(evidence: card.passage, claim: item.id, outcome: outcome, reason: decision.reason,
                        basis: bank.text(for: card.anchors), chapter: item.section, issue: card.summary))
                }
                if prior[item.id] != nil, let target = allItems.first(where: { $0.id == item.id }) {
                    journal.issues.append(.init(target: target, objection: "核对观测、数值和反证边界",
                        decision: .init(id: item.id, action: .narrow, reason: direct.contains(item.id) ? "修订未通过复核" : "修订已逐项复核"),
                        result: item.text, closed: !direct.contains(item.id)))
                }
                journal.log.append(item.id + " · " + (verdict?.reason ?? "未收到完整核查"))
                guard !unsupported, let groups = bindings[item.id] else { continue }
                for (n, group) in groups.enumerated() {
                    let spans = Dictionary(uniqueKeysWithValues: group.compactMap { id -> (Int,String)? in
                        guard let p = sources.originals[id] else { return nil }
                        return (id, ResearchArchive.fingerprint("passage", [p.text]))
                    })
                    proofs.append(.init(claim: item.id, signature: ResearchTrace.Support.key(graded),
                        part: n+1, alternatives: [group], spans: spans))
                }
            }
        }
        if decisions.count != allItems.count {
            for card in counterCards {
                resolutions.append(.init(evidence: card.passage, claim: "", outcome: .pending,
                    reason: "尚有判断未完成反证核查", basis: bank.text(for: card.anchors), issue: card.summary))
            }
        }
        recordResolutions(resolutions)
        let pending = draft.affected(by: direct).intersection(allItems.map(\.id))
        trace.support = proofs.filter { !pending.contains($0.claim) }
        journal.directPending = direct.sorted()
        journal.scannedClaims = decisions.keys.sorted()
        contestedNotes = pending.sorted().map { id in
            if !direct.contains(id) { return id + " 受待核前提影响" }
            if numericIssues[id] != nil { return id + " 数值或方向未获原文支持" }
            if decisions[id]?.counterStatus.contains(where: { $0.status == "unclosed" }) == true { return id + " 存在未决反证" }
            return id + " 原文或审阅依据不足"
        }
        if decisions.count == allItems.count { stream.reviewComplete() }
        stream.revised(parts, journal: journal)
        var finalParts = parts
        var lead = Front(title: question, summary: [], insights: [])
        var signed = false
        if contestedNotes.isEmpty {
            do {
                let edition = try await atomicEdition(parts, note: "保持证据边界，逐项关联正文。", ask: ask, progress: progress)
                let candidate = Self.assemble(edition.parts, front: edition.lead, status: .partial, pending: [], previous: draft)
                stream.signing(journal)
                signed = try await signAtomic(candidate, front: edition.lead, ask: ask, progress: progress)
                if signed { finalParts = edition.parts; lead = edition.lead }
            } catch let failure as ResearchFailure where failure.invalidResponse {
                journal.log.append("导读或终审结果缺项。")
            }
            if !signed { contestedNotes.append("标题或导读未通过交叉审阅，保留正文。") }
        }
        try Task.checkCancellation()
        let final = Self.assemble(finalParts, front: lead, status: signed ? .published : .partial,
                                  pending: contestedNotes, previous: draft)
        journal.signingComplete = signed
        journal.versions.append(final)

        let cited = Set(final.items.flatMap(\.evidence)).union(final.items.flatMap { ($0.counterAnchors ?? []).map(\.passage) })
        let used = Set(cited.compactMap { sources.originals[$0]?.source })
        var markdown = final.markdown + "\n\n## 引用索引\n"
        for n in used.sorted() {
            let ids = cited.sorted().filter { sources.originals[$0]?.source == n }
            markdown += "\n资料\(n)　" + corpus.sources[n - 1].title + "　" + ids.map { "[E\($0)]" }.joined() + "\n"
        }
        let claims = final.items.map { row in
            let title = final.sections.first { $0.number == row.section }?.title ?? (row.id.hasPrefix("S") ? "摘要" : "洞见")
            return ResearchArchive.Claim(id: row.id, chapter: title, paragraph: row.line, pending: pending.contains(row.id) || (row.section == 0 && !signed))
        }
        let notes = "# 原子证据研究底稿\n\n"
            + factCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
            + (counterCards.isEmpty ? "" : "\n\n## 盲读反证卡\n\n" + counterCards.map { $0.rendered(using: bank) }.joined(separator: "\n"))
            + "\n\n## 审阅记录\n\n" + journal.log.joined(separator: "\n\n")
        return Report(markdown: markdown, citedSources: used, unresolved: contestedNotes, claims: claims, notebook: notes, versions: journal)
    }

    /// Verify final editorial claims. Include headings, which are not
    /// body claims themselves, and supply the exact premise set for every lead.
    private func signAtomic(_ edition: Journal.Version, front: Front, ask: @escaping Ask, progress: @escaping Progress) async throws -> Bool {
        struct Result: Decodable {
            struct Check: Decodable { let id: String; let pass: Bool; let reason: String }
            let checks: [Check]
        }
        let items = edition.sections.flatMap(\.items)
        typealias Target = (id:String, text:String, parents:[Unit])
        var targets = [Target]()
        for section in edition.sections {
            targets.append(("H\(section.number)",section.title,section.items))
        }
        let lines = front.summary + front.insights
        guard !edition.lead.isEmpty, lines.count == edition.lead.count else { return false }
        for (row,line) in zip(edition.lead,lines) {
            targets.append((row.id,(line.title ?? "") + " " + row.line,items.filter { row.dependencies.contains($0.id) }))
        }
        guard targets.allSatisfy({ !$0.parents.isEmpty }) else { return false }
        func label(_ target: Target) -> String {
            target.id + " " + target.text + " ← " + target.parents.map(\.id).joined(separator:",")
        }
        func material(_ batch: [Target]) -> String {
            var seen = Set<String>()
            let parents = batch.flatMap(\.parents).filter { seen.insert($0.id).inserted }
            return (batch.map(label) + parents.map(\.proof)).joined(separator:"\n")
        }
        let batches = material(targets).count <= 22000 ? [targets] :
            try Self.packets(targets, room:22000) { material([$0]) }
        for batch in batches {
            let context = material(batch)
            let accepted: Bool = try await request(.crossCheck, """
                核对每项 H 章名、S 摘要、I 洞见及标题是否忠于列出的正文前提，检查跨章矛盾、数值、方向、适用范围和推论升级。
                每个目标恰好返回一次，发现任一问题请拒签并说明理由。只输出 {"checks":[{"id":"H1","pass":true,"reason":"具体理由"}]}。
                """, context, ask, progress, detail:"整稿签发核验", jsonSchema: AtomicSchemas.sign) { raw in
                let result = try proseAnswer(Result.self, raw)
                try Journal.checkTargets(result.checks.map(\.id), expected: batch.map(\.id))
                return result.checks.allSatisfy { $0.pass && !$0.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            if !accepted { return false }
        }
        return true

    }


    /// Keep the ordinary one-call path. Long reports are divided along whole
    /// claims, then each lead is checked against its own cited premises.
    private func atomicEdition(_ body: [Part], note: String, ask: @escaping Ask, progress: @escaping Progress) async throws -> (parts: [Part], lead: Front) {
        let packets = try Self.packets(body.flatMap(\.items), room: 20000) { $0.proof + " [有条件推论]" }
        if packets.count == 1 { return try await atomicEditionPacket(body,note:note,ask:ask,progress:progress) }
        var summary = [Front.Line](), insights = [Front.Line]()
        var parts = body, seen = Set<Int>()
        for packet in packets {
            let local = body.compactMap { section -> Part? in
                let rows = packet.filter { $0.section == section.number }
                return rows.isEmpty ? nil : Part(number:section.number,task:section.task,title:section.title,items:rows)
            }
            let result = try await atomicEditionPacket(local,note:note,ask:ask,progress:progress)
            for section in result.parts where seen.insert(section.number).inserted {
                if let i = parts.firstIndex(where: { $0.number == section.number }) { parts[i].title = section.title }
            }
            summary += result.lead.summary
            insights += result.lead.insights
        }
        return (parts,Front(title:question,summary:summary,insights:insights))
    }

    private func atomicEditionPacket(_ body: [Part], note: String, ask: @escaping Ask, progress: @escaping Progress) async throws -> (parts: [Part], lead: Front) {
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
            text,
            ask, progress,
            detail: "原子版标题与导读",
            jsonSchema: AtomicSchemas.edition
        ) { raw in
            let f = try proseAnswer(EditionMap.self, raw)
            guard f.titles.count == body.count, !f.summary.isEmpty, !f.insights.isEmpty else {
                throw ResearchFailure("请按章序给出\(body.count)个章名和完整导读。")
            }
            try Self.checkHeadings(f.titles + f.insights.map { $0.title ?? "" })
            for (section,title) in zip(body,f.titles) {
                guard !SentenceBank.reversesDirection(title, against: section.items.map(\.text)),
                      SentenceBank.ungroundedNumbers(in: title, against: section.items.map(\.text)).isEmpty else {
                    throw ResearchFailure("章名含正文没有的数字。")
                }
            }
            for line in f.summary + f.insights {
                let parents = body.flatMap(\.items).filter { line.claims.contains($0.id) }
                let statement = (line.title ?? "") + "\n" + line.text
                guard !statement.contains("[E"), SentenceBank.ungroundedNumbers(in: statement, against: parents.map(\.text)).isEmpty,
                      !SentenceBank.reversesDirection(statement, against: parents.map(\.text)),
                      line.kind != "事实" || parents.allSatisfy({ $0.confidence == .verified }) else {
                    throw ResearchFailure("导读含正文无依据的数字、引文或升级判断。")
                }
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
