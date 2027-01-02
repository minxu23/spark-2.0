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

    struct AtomicObservationInput: Codable {
        let text: String
        let cardIDs: [String]
    }

    struct AtomicParagraphInput: Codable {
        // Legacy replies can label the whole paragraph as a fact. Never
        // promote their analysis to a verified observation.
        let kind: String?
        let analysisKind: String?
        let observations: [AtomicObservationInput]
        let analysis: String?
        let dependsOn: [Int]?

        private enum Kind: String { case fact = "事实", opinion = "观点", hypothesis = "假设" }
        var classification: String? {
            let hasAnalysis = analysis?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false
            if let analysisKind {
                guard kind == nil else { return nil }
                if analysisKind == "无" { return hasAnalysis ? nil : "事实" }
                guard hasAnalysis, ["观点","假设"].contains(analysisKind) else { return nil }
                return analysisKind
            }
            guard let kind, let legacy = Kind(rawValue:kind) else { return nil }
            return hasAnalysis && legacy == .fact ? Kind.opinion.rawValue : legacy.rawValue
        }
    }

    private struct AtomicChapterReply: Decodable {
        let chapter: Int
        let title: String
        let paragraphs: [AtomicParagraphInput]
        var malformed = [Int:String]()
        var originalRows = [Int:String]()
        var recoveredCards = [Int:Set<String>]()

        func citedCards(_ index:Int) -> Set<String> {
            recoveredCards[index] ?? Set(paragraphs[index].observations.flatMap(\.cardIDs))
        }

        mutating func retainOriginal(_ raw:String) throws {
            guard !malformed.isEmpty else { return }
            let payload = ResearchEnvelope.unique(raw) ?? raw
            guard let object = try JSONSerialization.jsonObject(with:Data(payload.utf8)) as? [String:Any],
                  let rows = object["paragraphs"] as? [Any], rows.count == paragraphs.count else {
                throw ResearchFailure("无法还原错误段落的编号。")
            }
            for i in malformed.keys {
                let bytes = try JSONSerialization.data(withJSONObject:rows[i],options:[.sortedKeys,.fragmentsAllowed])
                originalRows[i] = String(decoding:bytes,as:UTF8.self)
                // Free text and unknown fields must never grant access to another row's cards.
                let row = rows[i] as? [String:Any]
                let observations = row?["observations"] as? [Any] ?? []
                recoveredCards[i] = Set(observations.flatMap { item -> [String] in
                    let ids = (item as? [String:Any])?["cardIDs"] as? [Any] ?? []
                    return ids.compactMap { $0 as? String }
                })
            }
        }
        enum Keys: String, CodingKey { case chapter, title, paragraphs }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy:Keys.self)
            chapter = try container.decode(Int.self,forKey:.chapter)
            title = try container.decode(String.self,forKey:.title)
            var rows = try container.nestedUnkeyedContainer(forKey:.paragraphs)
            var result = [AtomicParagraphInput]()
            while !rows.isAtEnd {
                let decoder = try rows.superDecoder()
                // Reserve the exact position so one malformed row cannot
                // discard other rows or renumber downstream dependencies.
                do { result.append(try AtomicParagraphInput(from:decoder)) }
                catch let error as DecodingError {
                    let keys: [CodingKey]
                    switch error {
                    case .keyNotFound(let key,let c): keys = c.codingPath + [key]
                    case .typeMismatch(_,let c),.valueNotFound(_,let c),.dataCorrupted(let c): keys = c.codingPath
                    @unknown default: keys = decoder.codingPath
                    }
                    malformed[result.count] = keys.map(\.stringValue).joined(separator:".")+" 字段缺失或类型错误"
                    result.append(.init(kind:nil,analysisKind:nil,observations:[],analysis:nil,dependsOn:nil))
                }
            }
            paragraphs = result
        }
    }

    private struct AtomicReviewReply: Decodable {
        struct CounterCheck: Decodable {
            let cardID: String
            let status: String
            let reason: String
            /// The reviewer's own call for this claim and card. The card's
            /// label was given once, before any claim was written.
            var relation: String? = nil

            /// A missing or unknown call keeps the card's label.
            func isLimit(_ card: AtomicCounterCard?) -> Bool {
                status == "unclosed" && (card?.relation == .bounds
                    || card?.relation == .contradicts && relation == "bounds")
            }
        }
        /// One observation (O1…) or the analysis (A).
        struct PartCheck: Decodable {
            let part: String
            let supported: Bool
            let reason: String
            /// "wording": the sources support it, but it is badly said. Only
            /// other failures may remove a sentence; no answer counts as one.
            var problem: String? = nil
        }
        struct Row: Decodable {
            let id: String
            var observationsSupported: Bool
            var parts: [PartCheck]?
            let reason: String
            var counterStatus: [CounterCheck]
            // Cards that do not concern this claim share one reason, which
            // keeps the reply short. They are expanded right after decoding.
            var irrelevant: [String]?
            var irrelevantReason: String?

            func expanded() -> Row {
                var row = self
                row.counterStatus += (irrelevant ?? []).map {
                    .init(cardID:$0,status:"irrelevant",reason:irrelevantReason ?? "")
                }
                row.irrelevant = nil
                return row
            }
        }
        var reviews: [Row]
    }

    private struct AtomicRepairReply: Decodable {
        struct Edit: Decodable {
            let id: String
            let paragraph: AtomicParagraphInput
            enum Keys: String, CodingKey { case id }
            init(from decoder: Decoder) throws {
                id = try decoder.container(keyedBy: Keys.self).decode(String.self,forKey:.id)
                paragraph = try .init(from:decoder)
            }
        }
        let edits: [Edit]
    }

    /// Atomic evidence-first pipeline:
    /// 1. Deterministic `SentenceBank` (`E<p>#S<s>`) — zero quote copying.
    /// 2. Fact cards + blind counter cards via integer sentence coordinates.
    /// 3. Single-pass chapter drafting with structural `observations` / `analysis` separation.
    /// 5. Deterministic `ConfidenceGrade` inline assignment — never loops or deletes disputed items.
    private static func hasAnalysis(_ para: AtomicParagraphInput) -> Bool {
        para.analysis?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false
    }

    /// An observation that names no speaker: the paragraph opens on "that
    /// article", or a quotation is introduced by its topic alone.
    /// `sources` are the sentences each observation cites.
    static func wordingFaults(_ observations: [String], sources: [[String]] = []) -> [(index: Int, reason: String)] {
        observations.enumerated().compactMap { index, text in
            let cited = index < sources.count ? sources[index] : []
            if text.range(of: "越来越|日益|不断|逐渐|逐步|越发", options: .regularExpression) == nil,
               cited.contains(where: { sentence in
                   sentence.matches(of: /越来越(?:长|短|快|慢)的(\p{Han}{4})/).contains { text.contains($0.1) }
               }) {
                return (index, "原句写的是“越来越”的趋势，不得写成已经如此的现状。")
            }
            if index == 0, text.range(of: "^\\s*该(文|材料|报告|演讲|访谈|帖)", options: .regularExpression) != nil {
                return (index, "段首指代没有先行词，须写明资料或说话方。")
            }
            if text.range(of: "审阅资料|反证原文|绑定原句", options: .regularExpression) != nil {
                return (index, "审阅用语读者看不懂，须写明资料或说话方。")
            }
            if text.range(of: "(有关|关于)[^，。；：]{0,20}的原话(是|为)", options: .regularExpression) != nil {
                return (index, "引述没有写明说话方。")
            }
            return nil
        }
    }

    /// A card's actor names its source by title, not by the packet's number,
    /// so that report text does not inherit "资料8". Report text itself is
    /// never rewritten by the program.
    static func actorName(_ actor: String, titles: [String]) -> String {
        actor.replacing(/资料\s*([0-9]+)(\s*《)?/) { match in
            if match.2 != nil { return "《" }
            guard let n = Int(match.1), titles.indices.contains(n - 1) else { return String(match.0) }
            let short = titles[n - 1].prefix { !"。！？!?；;，,：:｜|\n《》".contains($0) }.prefix(24)
            return short.isEmpty ? String(match.0) : "《\(short)》"
        }
    }

    private static func partNames(_ para: AtomicParagraphInput) -> [String] {
        para.observations.indices.map { "O\($0 + 1)" } + (hasAnalysis(para) ? ["A"] : [])
    }

    /// Keep what passed, take the rewrite only where the review failed. With no
    /// failed part, an open counter lets the rewrite stand as a whole.
    static func splice(_ old: AtomicParagraphInput?, _ new: AtomicParagraphInput,
                               failed: [String], counterOpen: Bool) -> AtomicParagraphInput {
        guard let old, !failed.isEmpty else { return new }
        func isFailed(_ i: Int) -> Bool { failed.contains("O\(i + 1)") }
        let passed = old.observations.enumerated().filter { !isFailed($0.offset) }.map(\.element)
        let slots = old.observations.count - passed.count
        // Rewrites are what is not a passed sentence, whatever order they came
        // in. A paraphrase of a passed one is recognised by its cards.
        // So is a piece of one: a rewrite that splits a passed entry into
        // sentences must not append them after it.
        // Sentence by sentence, against all passed entries together: a rewrite
        // that joins two of them is still nothing new. Only whole sentences
        // count, and an entry with anything new is kept as it was written.
        func sentences(_ text: String) -> [String] {
            text.split { "。！？".contains($0) }.map { substance(String($0)) }.filter { !$0.isEmpty }
        }
        let kept = Set(passed.flatMap { sentences($0.text) })
        var candidates = new.observations.filter { entry in
            !sentences(entry.text).allSatisfy(kept.contains)
        }
        let unmatched = passed.filter { keep in !new.observations.contains { substance($0.text) == substance(keep.text) } }
        for keep in unmatched where candidates.count > slots {
            if let i = candidates.firstIndex(where: { Set($0.cardIDs) == Set(keep.cardIDs) }) { candidates.remove(at: i) }
        }
        var observations = [AtomicObservationInput]()
        for (i, entry) in old.observations.enumerated() {
            if !isFailed(i) { observations.append(entry) }
            else if !candidates.isEmpty { observations.append(candidates.removeFirst()) }
            // No rewrite came for it. It is reviewed again, so only the
            // removal step can take it out, and says so when it does.
            else if !(passed + observations).contains(where: { substance($0.text).contains(substance(entry.text)) })
                        && !new.observations.contains(where: { substance($0.text).contains(substance(entry.text)) }) {
                observations.append(entry)
            }
        }
        if slots > 0 || counterOpen { observations += candidates }
        let keepAnalysis = !failed.contains("A") && !counterOpen
        return AtomicParagraphInput(kind: keepAnalysis ? old.kind : new.kind,
                                    analysisKind: keepAnalysis ? old.analysisKind : new.analysisKind,
                                    observations: observations,
                                    analysis: keepAnalysis ? old.analysis : new.analysis, dependsOn: new.dependsOn)
    }

    /// 4. Review by part, two targeted repairs, then removal of still
    ///    unsupported observations.
    func atomicReport(_ passages: [ResearchCorpus.Passage], ask: @escaping Ask, progress: @escaping Progress) async throws -> Report {
        if let followUp {
            // The archive uses the same source order as the frozen corpus, even
            // when this run never needed a follow-up search.
            try validateScope(sourceIdentities)
            effectiveSourceIDs = sourceIdentities
            trace.origins = Self.originMap(corpus,ids:sourceIdentities,works:followUp.works,prior:prior)
        }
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
        let shared = OriginGroups(corpus.sources)
        let sourceOf = Dictionary(passages.map { ($0.id, $0.source) }, uniquingKeysWith: { a, _ in a })

        // Group passages formatted with [S1..Sn] sentence coordinates
        let groups = try Self.packets(passages, room: 19500) { bank.formatted([$0],includeAssessment:true) }

        // 1. Extract atomic fact cards (integer sentence anchors only)
        var factCards = [AtomicFactCard]()
        var cardMap = [String:AtomicFactCard]()
        func readFacts(_ i: Int) async throws {
            let group = groups[i]
            let allowed = Set(group.map(\.id))
            let rawCards: [AtomicFactBatchReply.RawCard] = try await request(
                .read,
                """
                \(direction)
                从下列带 [E号] 与 [S句号] 的原文中提取原子证据卡。只需填写 passage 与 sentences 整数编号，禁止抄写原文句子。
                chapter 取 1 至 \(tasks.count)。evidenceKind 仅限：实测、一手陈述、二手转述、模拟推演。
                优先关键对照、可重复结果、否定证据与边界，合并同义重复。每批通常 8 至 12 张，有额外关键证据可增加。每张只选最直接的句子。actor 和 metricOrScope 用简短名词，不写摘要。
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
            let start = factCards.count
            for c in rawCards {
                factCards.append(AtomicFactCard(
                    id: "F\(factCards.count + 1)",
                    passage: c.passage,
                    sentences: Set(c.sentences).sorted(),
                    chapter: c.chapter,
                    actor: Self.actorName(c.actor, titles: corpus.sources.map(\.title)),
                    metricOrScope: c.metricOrScope,
                    evidenceKind: c.evidenceKind
                ))
            }
            for card in factCards.dropFirst(start) { cardMap[card.id] = card }
            let retained = Set(factCards.map(\.passage)).sorted()
            tracePool(retained)
            stream.select(retained)
            stream.notes(factCards.map { $0.rendered(using:bank) }.joined(separator:"\n"))
            stream.outline(tasks.enumerated().map { n,task in
                .init(title:task,task:task,evidence:factCards.filter { $0.chapter == n+1 }.map(\.passage))
            })
        }

        // 2. Blind counter cards (stripped triage labels, integer sentence anchors only)
        var counterCards = [AtomicCounterCard]()
        func readCounters(_ i: Int) async throws -> [AtomicCounterBatchReply.RawCounter] {
            let group = groups[i]
            let allowed = Set(group.map(\.id))
            return try await request(
                .challenge,
                """
                \(direction)
                不看任何初筛意见或作者笔记，独立盲读下列带 [E号] 与 [S句号] 的原文。
                找出能构成反证（contradicts）、适用边界（bounds）或同源重复（sameOrigin）的关键句子。
                针对会改变结论的发现，每项只取必要原句，合并同义项。summary 用一句短语概括适用边界。无发现则返回 {"counters":[]}。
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
        }
        func keep(_ rawCounters: [AtomicCounterBatchReply.RawCounter]) {
            for c in rawCounters {
                counterCards.append(AtomicCounterCard(
                    id: "X\(counterCards.count + 1)",
                    passage: c.passage,
                    sentences: Set(c.sentences).sorted(),
                    relation: c.relation,
                    summary: c.summary
                ))
            }
            stream.notes(counterCards.map { $0.rendered(using:bank) }.joined(separator:"\n"),counterexample:true)
            registerObjections(counterCards.map {
                Objection(evidence:$0.passage,issue:$0.summary,chapter:0,basis:bank.text(for:$0.anchors))
            })
        }
        func buildUnit(id: String, section: Int, revision: Int, allowed: Set<String>, dependencies: [String], input: (kind: String, observations: [AtomicObservationInput], analysis: String?)) -> (unit: Unit, ungrounded: [String], proof: [[ResearchVersions.SentenceAnchor]])? {
            let validObs = input.observations.compactMap { obs -> (text: String, cards: [AtomicFactCard])? in
                let cleanText = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let bound = obs.cardIDs.compactMap { cardMap[$0] }
                guard !cleanText.isEmpty, !bound.isEmpty, bound.count == obs.cardIDs.count,
                      Set(obs.cardIDs).isSubset(of: allowed), !cleanText.contains("[E") else { return nil }
                return (cleanText, bound)
            }
            guard !validObs.isEmpty, validObs.count == input.observations.count,
                  ["事实","观点","假设"].contains(input.kind) else { return nil }
            var proof = [[ResearchVersions.SentenceAnchor]]()
            func appendProof(_ text: String, _ sources: [ResearchVersions.SentenceAnchor]) {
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
                appendProof(entry.text, entry.cards.flatMap(\.anchors))
                for card in entry.cards {
                    allPassages.insert(card.passage)
                    for a in card.anchors where anchorSeen.insert(a).inserted { allAnchors.append(a) }
                }
            }
            let cleanAnalysis = input.analysis?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalAnalysis = (cleanAnalysis?.isEmpty == false) ? cleanAnalysis : nil
            if let finalAnalysis {
                guard input.kind != "事实", !finalAnalysis.contains("[E") else { return nil }
                appendProof(finalAnalysis, allAnchors)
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

        var parts = [Part]()
        var numericIssues = [String:[String]]()
        var bindings = [String:[[ResearchVersions.SentenceAnchor]]]()
        var claimCards = [String:[AtomicFactCard]]()
        // A paragraph that cannot be repaired is left out. Its number is never
        // reused, and the gap keeps the report unsigned.
        var paragraphCounts = [Int:Int]()
        var omitted = Set<String>()

        // Only local structural defects are retried here. Numerical and
        // semantic objections stay visible to the independent reviewer.
        func defect(_ para: AtomicParagraphInput, allowed: Set<String>, number: Int) -> String? {
            if para.kind == nil && para.analysisKind == nil { return "缺少有效的段落结构或 analysisKind，请重建本段观测和推论。" }
            guard let kind = para.classification else { return "analysisKind 与 analysis 不符。无推论填无并置 null，有推论只选观点或假设。" }
            if kind != "事实", !(para.dependsOn ?? []).allSatisfy({ (1..<number).contains($0) }) {
                return "dependsOn 只能指向本批此前的必要前提，无依赖用空数组。"
            }
            guard !para.observations.isEmpty else { return "observations 缺失。" }
            func substantive(_ text:String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }
            if let analysis = para.analysis, !analysis.isEmpty && !substantive(analysis) {
                return "analysis 需要有效的推论或 null。"
            }
            for (j,entry) in para.observations.enumerated() {
                let field = "observations[\(j)]"
                if !substantive(entry.text) || entry.text.contains("[E") {
                    return field + ".text 须有观测原文且不写引文编号。"
                }
                if entry.cardIDs.isEmpty || !Set(entry.cardIDs).isSubset(of:allowed) {
                    return field + ".cardIDs 只允许本批已提供的 F 或 X 编号。"
                }
                // Pooled sources would hide a reversed direction or lend numbers.
                let borrowed = entry.cardIDs.filter { $0.hasPrefix("X") }.count
                if borrowed > 0 && borrowed < entry.cardIDs.count { return field + " 不能混引 F 和 X，分开写成两条观测。" }
                if borrowed > 0 && kind == "事实" { return field + " 引用 X 号的段落须另有观点或假设分析。" }
            }
            if para.analysis?.contains("[E") == true { return "analysis 不得内嵌引文编号。" }
            return nil
        }

        // Card bindings per observation; the assembled unit keeps only text.
        var paragraphs = [String:AtomicParagraphInput]()

        func citable(_ card: AtomicCounterCard) {
            cardMap[card.id] = AtomicFactCard(id:card.id,passage:card.passage,sentences:card.sentences,chapter:0,
                actor:"反证原句",metricOrScope:card.summary,evidenceKind:"未分类")
        }

        func write(_ number: Int, cards: [AtomicFactCard]) async throws -> [String] {
            var notes = [String]()
            let task = tasks[number-1]
            let packets = try Self.writingPackets(cards,counters:counterCards,bank:bank)
            for group in packets {
                for card in group.counters { citable(card) }
                let factIDs = Set(group.facts.map(\.id))
                let allowed = factIDs.union(group.counters.map(\.id))
                let facts = group.facts.map { $0.rendered(using:bank) }.joined(separator:"\n")
                let counters = group.counters.map { $0.rendered(using:bank) }.joined(separator:"\n")
                let context = "原子证据卡\n" + facts + (counters.isEmpty ? "" : "\n独立反证，写出适用边界。要用其中的事实，须单列观测并引用其 X 号\n" + counters)
                    + shared.guide(group.facts.map(\.passage) + group.counters.map(\.passage), source: sourceOf)
                let offset = paragraphCounts[number] ?? 0
                let assignment = offset == 0 ? "形成相互衔接的判断" : "补充新的对照与边界，勿重复本章已写结论"
                let instructions = """
                \(direction)
                只写第\(number)章「\(task)」，\(assignment)。依据本批一手记录和独立资料做对照，交代具体条件、实际观测和局限。每段围绕一个问题。
                observations 中每条只写原文直接支持的观测，注明实际主体和范围，引述写明说话方、倍数写明衡量什么，段首不用“该文”一类无所指的指代，不写“资料8”“审阅资料”“反证原文”这类编号或审阅用语（写作者名或《资料标题》），原句写的是趋势或打算（越来越、正在、有望、将）就照写趋势或打算，cardIDs 只能填可见的 F 号或 X 号，二手观点须归属原作者。任何数字和方向均须与所引原句一致。引用 X 号的段落须另有观点或假设分析。
                分析单独写在 analysis，只做推断，不得引入本段观测里没有的名称、数字或发现。推论的 analysisKind 仅填观点或假设。没有分析才填无且 analysis 为 null。dependsOn 只列本批必要前提段号，从 1 开始，通常为空。
                结论式标题，建议每批 3 至 5 段。仅输出 {"chapter":\(number),"title":"结论式标题","paragraphs":[{"observations":[{"text":"事实观测。","cardIDs":["F1"]}],"analysis":"有边界的推论。","analysisKind":"观点","dependsOn":[]}]}。
                """
                let reply = try await request(.write,instructions,context,ask,progress,
                    detail:"原子组装第\(number)章", counterIDs:group.counters.map(\.id),jsonSchema:AtomicSchemas.chapter) { raw in
                    var parsed = try proseAnswer(AtomicChapterReply.self,raw)
                    try parsed.retainOriginal(raw)
                    guard parsed.chapter == number, !parsed.paragraphs.isEmpty else { throw ResearchFailure("章号有误或缺少段落。") }
                    try Self.checkHeadings([parsed.title])
                    return parsed
                }
                paragraphCounts[number] = offset + reply.paragraphs.count
                var units = [Unit]()
                for (j,initial) in reply.paragraphs.enumerated() {
                    let id = "C\(number).\(offset+j+1)"
                    do {
                    var para = initial
                    if let reason = reply.malformed[j] ?? defect(initial,allowed:allowed,number:j+1) {
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
                        let fallback = try encoder.encode(initial)
                        let old = reply.originalRows[j] ?? String(decoding:fallback,as:UTF8.self)
                        let originalIDs = reply.citedCards(j).intersection(allowed)
                        let neighbours = Set(reply.paragraphs.indices.filter { $0 != j }.flatMap { reply.citedCards($0) })
                        let scoped = originalIDs.isEmpty ? (factIDs.count == 1 ? factIDs : factIDs.subtracting(neighbours)) : originalIDs
                        guard !scoped.isEmpty else { throw ResearchFailure(invalidResponse:id+" 缺少本段可独立使用的原句。") }
                        let repairCards = scoped.sorted().compactMap { cardMap[$0]?.rendered(using:bank) }
                        let repairContext = "待修段\n"+old+"\n仅可使用以下事实卡\n"+repairCards.joined(separator:"\n")
                        let fix = "只修复第\(j+1)段，paragraphs 只返回此一段。保留原段号语义。错误字段：" + reason
                        let repair = try await request(.write,instructions+"\n"+fix,
                            repairContext,ask,progress,detail:"修复段落 "+id,jsonSchema:AtomicSchemas.chapter) { raw in
                            let change = try proseAnswer(AtomicChapterReply.self,raw)
                            guard change.chapter == number, change.paragraphs.count == 1,
                                  let replacement = change.paragraphs.first else { throw ResearchFailure(fix) }
                            if let problem = defect(replacement,allowed:scoped,number:j+1) {
                                throw ResearchFailure(id+" "+problem)
                            }
                            return replacement
                        }
                        para = repair
                        notes.append(id+" 已定向重写，仍须复核。"+reason)
                    }
                    guard let kind = para.classification else { throw ResearchFailure(invalidResponse:id+" 推论类型未确定。") }
                    let parents = kind == "事实" ? [] : (para.dependsOn ?? [])
                    guard let built = buildUnit(id:id,section:number,revision:1,allowed:allowed,
                        dependencies:Set(parents).sorted().map { "C\(number).\(offset+$0)" },
                        input:(kind,para.observations,para.analysis)) else {
                        throw ResearchFailure(invalidResponse:id+" 观测分句无法与原句逐项对齐。")
                    }
                    bindings[id] = built.proof
                    paragraphs[id] = para
                    units.append(built.unit)
                    if !built.ungrounded.isEmpty { numericIssues[id] = built.ungrounded }
                    let cardIDs = Set(para.observations.flatMap(\.cardIDs))
                    claimCards[id] = cardIDs.sorted().compactMap { cardMap[$0] }
                    } catch let error where (error as? ResearchFailure)?.invalidResponse == true || error is OutputTruncated {
                        // Network, budget and cancellation errors still stop the run.
                        omitted.insert(id)
                        notes.append(id+" 段落修复未通过，本段未写入。"+error.localizedDescription)
                    }
                }
                guard !units.isEmpty else { continue }
                if let i = parts.firstIndex(where:{ $0.number == number }) { parts[i].items += units }
                else { parts.append(Part(number:number,task:task,title:reply.title,items:units)) }
            }
            parts.sort { $0.number < $1.number }
            stream.written(parts)
            return notes
        }

        // Interleave on one local model. No concurrent mutation of the journal.
        // The first blind read sees no draft. Later blind reads use the same
        // original-only input after the draft checkpoint, before any verdict.
        var early = [Int:Set<String>]()
        for i in groups.indices {
            try await readFacts(i)
            if i == 0 { keep(try await readCounters(i)) }
            guard i+1 < groups.count else { continue }
            for number in 1...tasks.count where early[number] == nil {
                let ready = factCards.filter { $0.chapter == number }
                guard ready.count >= 6, Set(ready.map(\.passage)).count >= 4 else { continue }
                journal.log += try await write(number,cards:ready)
                early[number] = Set(ready.map(\.id))
                break
            }
        }
        guard !factCards.isEmpty else { throw ResearchFailure("没有提取出可定位的证据，无法据此写作。") }
        let remaining = (1...tasks.count).compactMap { number -> (number:Int, cards:[AtomicFactCard])? in
            let assigned = factCards.filter { $0.chapter == number }
            let batch = (assigned.isEmpty ? factCards : assigned).filter { early[number]?.contains($0.id) != true }
            return batch.isEmpty ? nil : (number,batch)
        }
        // Chapters number their own paragraphs, so they may be written together.
        let chapterNotes: [[String]] = try await independent(remaining.map(\.number), update:{ _ in }) { number in
            try await write(number,cards:remaining.first { $0.number == number }!.cards)
        }
        journal.log += chapterNotes.joined()

        let allItems = parts.flatMap(\.items)
        guard !allItems.isEmpty else { throw ResearchFailure("各段修复均未通过，没有可写入的正文。") }
        stream.bodyComplete()
        var front = Self.draftFront(parts,question:question)
        // Save the whole body before the intro call, which may time out.
        var draft = Self.assemble(parts, front:front, status:.draft,pending:[],previous:nil)
        journal.versions.append(draft)
        try remember(draft)
        if groups.count > 1 {
            do {
                let edition = try await atomicEdition(parts,note:"未审初稿。摘要直接回答研究主题，洞见解释条件与反例。只写观点或假设，勿视为已核实。",limits:[:],ask:ask,progress:progress)
                front = edition.lead
                parts = edition.parts
                draft = Self.assemble(parts, front:front, status:.draft,pending:[],previous:nil)
                journal.versions[journal.versions.count-1] = draft
                try remember(draft)
            } catch let failure as ResearchFailure where failure.invalidResponse {
                journal.log.append("初稿导读未过校验，保留正文摘录。")
            }
        }
        stream.readDraft(draft)
        if !front.summary.isEmpty && !front.insights.isEmpty { stream.completeDraft() }
        // In order, each read is kept at once, so a later failure loses nothing shown.
        if overlapBatches {
            let later: [[AtomicCounterBatchReply.RawCounter]] = try await independent(Array(groups.indices.dropFirst()), update:{ _ in }) {
                try await readCounters($0)
            }
            for found in later { keep(found) }
        } else {
            for i in groups.indices.dropFirst() { keep(try await readCounters(i)) }
        }
        let counterMap = Dictionary(uniqueKeysWithValues:counterCards.map { ($0.id,$0) })
        var routes = try await routeCounters(counterCards,to:allItems,bank:bank,ask:ask,progress:progress)


        // Every packet carries the original bindings. Review packets may split by
        // claims and counters, never by substring. Missing verdicts are not approvals.
        typealias Verdict = AtomicReviewReply.Row
        func render(_ item: Unit) -> String {
            let links = bindings[item.id] ?? []
            let rows = zip(Self.clauses(item), links).map { text, ids in
                text + " ← " + ids.map { "E\($0.passage)#S\($0.sentence)" }.joined(separator: ",")
            }
            var titled = Set<Int>()
            let quotes = (item.anchors ?? []).map {
                // One title per passage keeps long claims within their packet.
                let title = titled.insert($0.passage).inserted ? sources.originals[$0.passage].map { "（《\($0.title)》）" } : nil
                return "E\($0.passage)#S\($0.sentence)" + (title ?? " ") + (bank.byAnchor[$0]?.text ?? "")
            }
            let against = counterCards.filter { routes[$0.id]?.contains(item.id) == true }.map(\.passage)
            // Each observation appears once more, with the cards it cites.
            let named = paragraphs[item.id].map { para in
                ["分项"] + para.observations.enumerated().map { entry in
                    let cited = entry.element.cardIDs.compactMap { cardMap[$0] }.flatMap(\.anchors)
                    return "O\(entry.offset + 1) " + entry.element.text.trimmingCharacters(in: CharacterSet(charactersIn: "。；！？ \n")) + " ← " + cited.map { "E\($0.passage)#S\($0.sentence)" }.joined(separator: ",")
                } + (Self.hasAnalysis(para) ? ["A " + (para.analysis ?? "")] : [])
            }
            let premises = item.dependencies.compactMap { id in
                parts.flatMap(\.items).first { $0.id == id }.map { "前提 " + id + " " + $0.text }
            }
            return (["\(item.id)【\(item.kind)】\(item.text)"] + (named ?? rows) + quotes + premises).joined(separator: "\n")
                + shared.guide(item.evidence + against, source: sourceOf)
        }

        var formerReasons = [String:[String:String]]()
        typealias Job = (batch: [Unit], packet: [AtomicCounterCard])
        func counterText(_ card: AtomicCounterCard, _ batch: [Unit]) -> String {
            let priorNotes = batch.compactMap { item in
                formerReasons[item.id]?[card.id].map { item.id+" 原异议 "+$0 }
            }
            return ([card.rendered(using:bank)]+priorNotes).joined(separator:"\n")
        }
        func jobs(_ batch: [Unit], previous: [String:String]) throws -> [Job] {
            let body = batch.map { render($0) + (previous[$0.id].map { "\n原异议与旧判断：" + $0 } ?? "") }.joined(separator: "\n")
            let targets = Set(batch.map(\.id))
            let relevant = counterCards.filter { !targets.isDisjoint(with:routes[$0.id] ?? []) }
            let groups = try Self.packets(relevant,room:22500-body.count,render: { counterText($0, batch) })
            let packets = Self.verdictBatches(groups,width:max(1,44/batch.count))
            return (packets.isEmpty ? [[]] : packets).map { (batch, $0) }
        }
        func inspect(_ job: Job, stage: Stage, previous: [String:String]) async throws -> [Verdict] {
            let (batch, packet) = job
            let body = batch.map { item in
                render(item) + (previous[item.id].map { "\n原异议与旧判断：" + $0 } ?? "")
            }.joined(separator: "\n")
                let counters = packet.map { counterText($0, batch) }.joined(separator: "\n")
                let expected = Set(packet.map(\.id))
                let values: [Verdict] = try await request(stage, """
                    \(direction)
                    逐条核对每一句与绑定原文。主体、指标、单位、方向、条件、对照均须一致。区分实测和归因，标明推论的前提。原句前的资料标题只用于核对主体归属。
                    parts 每项填 problem：通过填 none；原文没有这个内容，或数值、方向与原句相反或对不上，填 unsupported；主要内容有原文支持，只是说话方、主体归属、基准名或出处写错写宽，多加了原句没有的限定条件，衡量对象没写清，或与本段另一项重复，填 wording。原句写的是趋势、变化或打算（越来越、正在、逐渐、有望、将）而句子写成已经如此的，判不通过并填 wording。
                    “分项”里的每一项（观测 O1… 与推论 A）都在 parts 里给一次结论，通读全段后一次列全所有问题；parts 里不通过的写明原因，通过项的 reason 留空；每条 review 自身的 reason 必填。
                    引述和观点须能从本句或同段前文看出说话方，看不出的判不通过。数值与倍数须看得出衡量的是什么，看不出的判不通过。
                    若提供旧判断和退修理由，须验证新表述已解决原问题。每个 C 编号恰好一项。对每项逐一核对本批全部 X 卡，共 \(packet.count) 张。逐个给出简明具体理由，不添加清单以外编号。若本批无反证，counterStatus 为空数组。
                    与该判断无关的卡不要写进 counterStatus，只把编号列入 irrelevant，并在 irrelevantReason 写一句共同理由；没有则给空数组和空字符串。每张卡在两处合计恰好出现一次。
                    标为 contradicts 的卡若 unclosed，须就这一对判断和卡填 relation：contradicts 表示卡中原句与本判断不能同时成立（同一主体、指标和条件下结论相反或否定它）；bounds 表示原句只限定适用范围、前提或提示风险，本判断在它写明的范围内仍可成立。拿不准填 contradicts。reason 须说明依据。其他情况 relation 照卡上的标注填。
                    addressed 表示已明确处理，unclosed 表示未解决，irrelevant 仅适用于不涉及该判断且有具体理由的反证。
                    返回 {"reviews":[{"id":"C1.1","observationsSupported":true,"reason":"具体理由","parts":[{"part":"O1","supported":true,"problem":"none","reason":""}],"counterStatus":[{"cardID":"X1","status":"addressed","relation":"contradicts","reason":"理由"}],"irrelevant":["X2"],"irrelevantReason":"指标不同"}]}。
                    """, body + "\n反证\n" + counters, ask, progress, detail: "逐项核对 " + batch.map(\.id).joined(separator: "、"),
                    counterIDs:packet.map(\.id),jsonSchema: AtomicSchemas.review) { raw in
                    var reply = try proseAnswer(AtomicReviewReply.self, raw)
                    reply.reviews = reply.reviews.map { $0.expanded() }
                    try Journal.checkTargets(reply.reviews.map(\.id), expected: batch.map(\.id))
                    for row in reply.reviews {
                        try Journal.checkTargets(row.counterStatus.map(\.cardID), expected: Array(expected))
                        guard !row.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              row.counterStatus.allSatisfy({
                                  ["addressed","unclosed","irrelevant"].contains($0.status)
                                      && !$0.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              }) else { throw ResearchFailure("缺少判断或反证的具体核查依据。") }
                        // Checked here so a short list is asked again, never cached.
                        let names = paragraphs[row.id].map(Self.partNames) ?? []
                        if let parts = row.parts, !names.isEmpty, Set(parts.map(\.part)) != Set(names), parts.allSatisfy(\.supported) {
                            throw ResearchFailure(row.id + " 的 parts 须逐一覆盖：" + names.joined(separator: "、"))
                        }
                    }
                    return reply.reviews
                }
            return values
        }
        // Parts only the wording check failed. They are repaired or stay
        // pending, and are never removed as unsupported.
        var wordingOnly = [String:Set<String>]()
        func merge(_ batch: [Unit], _ replies: [String:[Verdict]]) -> [Verdict] {
            return batch.compactMap { item in
                guard let checks = replies[item.id], !checks.isEmpty else { return nil }
                // A split review passes a part only when every reply does. A
                // reply that skips parts leaves only the whole-claim verdict.
                let names = paragraphs[item.id].map(Self.partNames) ?? []
                let complete = checks.allSatisfy { Set($0.parts?.map(\.part) ?? []) == Set(names) }
                var listed = checks.flatMap { $0.parts ?? [] }
                // Wording faults a reviewer has let through before.
                let observations = paragraphs[item.id]?.observations ?? []
                let faults = Self.wordingFaults(observations.map(\.text), sources: observations.map { entry in
                    entry.cardIDs.compactMap { cardMap[$0] }.map { bank.text(for: $0.anchors) }
                })
                let unsupported = Set(listed.filter { !$0.supported && $0.problem != "wording" }.map(\.part))
                listed += faults.map { .init(part: "O\($0.index + 1)", supported: false, reason: $0.reason) }
                wordingOnly[item.id] = Set(listed.filter { !$0.supported }.map(\.part)).subtracting(unsupported)
                // A list that skips a part passes nothing: unless it names what
                // failed, the claim counts as not reviewed.
                if !complete && checks.contains(where: { $0.parts != nil }) && listed.allSatisfy(\.supported) { return nil }
                let flaggedNames = names.filter { name in listed.contains { $0.part == name && !$0.supported } }
                let shown = complete ? names : flaggedNames
                let parts: [AtomicReviewReply.PartCheck]? = shown.isEmpty ? nil : shown.map { name in
                    let all = listed.filter { $0.part == name }
                    return .init(part: name, supported: all.allSatisfy(\.supported),
                                 reason: all.filter { !$0.supported }.map(\.reason).joined(separator:"，"))
                }
                let flagged = listed.contains { !$0.supported }
                return Verdict(id: item.id, observationsSupported: !flagged && checks.allSatisfy(\.observationsSupported),
                               parts: parts, reason: checks.map(\.reason).joined(separator:"，"), counterStatus: checks.flatMap(\.counterStatus))
            }
        }

        var decisions = [String: Verdict]()
        // Open objections of a verdict that was set aside for a recheck. They
        // never count as a verdict, but a failed recheck must not lose them.
        var carried = [String:[AtomicReviewReply.CounterCheck]]()
        func setAside(_ id: String) {
            let open = (decisions[id]?.counterStatus ?? []).filter { $0.status == "unclosed" }
            if !open.isEmpty { carried[id] = open }
            decisions[id] = nil
        }
        func reviewBatches(_ items: [Unit], stage: Stage, old: [String:String] = [:], retry: Bool = true) async throws {
            // One long claim gets a larger packet of its own, not an aborted run.
            let longest = items.map { render($0).count + (old[$0.id] ?? "").count + 2 }.max() ?? 0
            let packets = try Self.packets(items,room:min(max(12000,longest),20000),render:{ render($0) + (old[$0.id] ?? "") })
            let width = counterCards.isEmpty ? 10 : 3
            let batches = Self.verdictBatches(packets,width:width)
            // Batches judge different claims, so they may run together when
            // the run allows it. Answers are applied in batch order.
            // Every counter packet is its own call, so one batch with many
            // cards does not hold the others up.
            let planned = try batches.map { try jobs($0, previous: old) }
            let answers: [[Verdict]?] = try await independent(planned.flatMap { $0 }, update:{ _ in }) { job in
                do {
                    return try await inspect(job, stage: stage, previous: old)
                } catch let error where (error as? ResearchFailure)?.invalidResponse == true || error is OutputTruncated {
                    return nil
                }
            }
            var next = 0
            for (batch, list) in zip(batches, planned) {
                let own = answers[next..<next + list.count]
                next += list.count
                guard !own.contains(where: { $0 == nil }) else {
                    journal.log.append("审阅返回不完整，保留待核：" + batch.map(\.id).joined(separator: "、"))
                    continue
                }
                var replies = [String:[Verdict]]()
                for row in own.compactMap({ $0 }).joined() { replies[row.id,default:[]].append(row) }
                let rows = merge(batch, replies)
                for row in rows {
                    decisions[row.id] = row
                    let open = row.counterStatus.filter { $0.status == "unclosed" }
                    carried[row.id] = open.isEmpty ? nil : open
                }
                stream.checked(rows.map(\.id))
            }
            let unanswered = items.filter { decisions[$0.id] == nil }
            if retry && !unanswered.isEmpty { try await reviewBatches(unanswered, stage: stage, old: old, retry: false) }
        }
        func needsRepair(_ item: Unit) -> Bool {
            guard let review = decisions[item.id] else { return true }
            let weakFact = item.kind == "事实" && ((claimCards[item.id] ?? []).contains {
                !["实测","一手陈述"].contains($0.evidenceKind)
            } || ResearchArchive.Claim(id:item.id,chapter:"",paragraph:item.line,pending:false).needsReview)
            return weakFact || !review.observationsSupported || numericIssues[item.id] != nil ||
                review.counterStatus.contains { $0.status == "unclosed" }
        }
        var prior = [String:String]()
        var aborted = false
        var removed = [String:Int]()
        var removedNote = [String:String]()
        do {
            try await reviewBatches(allItems, stage: .review)
            // An objection routed to a neighbour may have changed this claim.
            // Retain those exact pairs when edits regroup the reviewed rows.
            // Every counter the first review showed a claim, irrelevant ones
            // included: a rewrite can change which of them apply.
            var shown = [String:[String]]()
            for (id,verdict) in decisions {
                shown[id] = verdict.counterStatus.map(\.cardID)
                for relation in verdict.counterStatus where relation.status != "irrelevant" {
                    routes[relation.cardID,default:[]].insert(id)
                    formerReasons[id,default:[:]][relation.cardID] = relation.reason
                }
            }
            // The reviewer's failed parts, plus observations the number check refuses.
            func numericFailures(_ para: AtomicParagraphInput) -> [String] {
                para.observations.enumerated().filter { _, entry in
                    let texts = entry.cardIDs.compactMap { cardMap[$0] }.map { bank.text(for: $0.anchors) }
                    return !SentenceBank.ungroundedNumbers(in: entry.text, against: texts).isEmpty
                        || SentenceBank.reversesDirection(entry.text, against: texts)
                }.map { "O\($0.offset + 1)" }
            }
            func failed(_ id: String) -> [String] {
                var names = decisions[id]?.parts?.filter { !$0.supported }.map(\.part) ?? []
                guard numericIssues[id] != nil, let para = paragraphs[id] else { return names }
                let bad = numericFailures(para)
                for name in bad.isEmpty ? (Self.hasAnalysis(para) ? ["A"] : []) : bad where !names.contains(name) {
                    names.append(name)
                }
                return names
            }
            func openCounters(_ id: String) -> Bool {
                (decisions[id]?.counterStatus ?? []).contains { $0.status == "unclosed" }
            }
            func issue(_ item: Unit) -> String {
                let numeric = numericIssues[item.id]?.joined(separator:",") ?? ""
                let scope = item.kind == "事实" ? "核对是否混入二手转述或推论。二手材料必须明确归属并将分析标为观点或假设。" : ""
                let wrong = (decisions[item.id]?.parts ?? []).filter { !$0.supported }.map { "未过：" + $0.part + " " + $0.reason }
                let keep = wrong.isEmpty ? "" : "未列为未过的观测原样保留，只改未过项。"
                return ([item.id + " " + item.text, decisions[item.id]?.reason ?? "", numeric, scope] + wrong + [keep, removedNote[item.id] ?? ""]).joined(separator:"\n")
            }
            // An early batch may restate the claim as a fact. Later batches
            // must not inherit that and drop the paragraph's premises.
            let premises = Dictionary(uniqueKeysWithValues: parts.flatMap(\.items).map { ($0.id, $0.dependencies) })
            func revisionRound(_ targets: [Unit]) async throws {
            var edited = Set<String>()
            // Split repairs of one claim are all spliced onto what this round
            // reviewed, so a later batch cannot undo a passed sentence.
            let reviewed = paragraphs
            let wrongParts = Dictionary(targets.map { ($0.id, failed($0.id)) }, uniquingKeysWith: { a, _ in a })
            let contested = Set(targets.map(\.id).filter(openCounters))
            struct RevisionInput {
                let id, text: String
                let counters: [String]
            }
            var inputs = [RevisionInput]()
            for item in targets {
                let base = issue(item) + "\n可用依据\n" + (claimCards[item.id] ?? []).map {
                    $0.rendered(using:bank)
                }.joined(separator:"\n")
                let open = (decisions[item.id]?.counterStatus ?? []).filter { $0.status == "unclosed" }
                func detail(_ row: AtomicReviewReply.CounterCheck) -> String {
                    row.reason + "\n" + (counterMap[row.cardID]?.rendered(using:bank) ?? "")
                }
                let groups = try Self.packets(open,room:20000-base.count,render:detail)
                for group in groups.isEmpty ? [[]] : groups {
                    inputs.append(.init(id:item.id,text:([base]+group.map(detail)).joined(separator:"\n"),
                                        counters:group.map(\.cardID)))
                }
            }
            // Every batch of a split repair was shown these cards.
            for card in counterCards { citable(card) }
            let offered = inputs.reduce(into:claimCards.mapValues { Set($0.map(\.id)) }) { all, input in
                all[input.id,default:[]].formUnion(input.counters)
            }
            var plans = [[RevisionInput]]()
            for group in try Self.packets(inputs,room:20500,render: { $0.text }) {
                // Never issue two simultaneous drafts for the same target.
                if Set(group.map(\.id)).count == group.count { plans.append(group) }
                else { plans += group.map { [$0] } }
            }
            // Plans for different claims do not see each other's edits, so a
            // run of them may be sent together. Edits apply in plan order.
            var waiting = plans[...]
            while !waiting.isEmpty {
                var wave = [[RevisionInput]](), claimed = Set<String>()
                while let next = waiting.first, claimed.isDisjoint(with:next.map(\.id)) {
                    claimed.formUnion(next.map(\.id))
                    wave.append(waiting.removeFirst())
                }
                let inputs = wave.map { batch in
                    (batch:batch, text:batch.map { input in
                        let latest = parts.flatMap(\.items).first { $0.id == input.id }
                        guard prior[input.id] != nil, let latest else { return input.text }
                        return input.text + "\n延续上批修改，保留此前已处理的限制\n" + latest.proof
                    }.joined(separator:"\n"))
                }
                for plan in inputs where plan.text.count > 23000 {
                    journal.log.append("续批退修材料超长，保留上批修改：" + plan.batch.map(\.id).joined(separator: "、"))
                }
                let ready = inputs.filter { $0.text.count <= 23000 }
                let replies: [[AtomicRepairReply.Edit]] = try await independent(Array(ready.indices), update:{ _ in }) { [ready] n in
                    let batch = ready[n].batch, repairInput = ready[n].text
                    do {
                    return try await self.request(.revise, """
                        \(self.direction)
                        仅修订所列目标。引述写明说话方、倍数写明衡量什么，段首不用无所指的指代，不写“资料8”“审阅资料”“反证原文”这类编号或审阅用语（写作者名或《资料标题》），趋势不写成现状。已删去的句子及其内容不得再写进推论。只能引用该条列出的 F 号或 X 号，用到反证里的事实须单列观测。analysis 只做推断，不引入观测里没有的名称、数字或发现。仅写观测时 analysisKind 填无，analysis 为 null。含推论时填观点或假设。无法解决时不返回该项。
                        {"edits":[{"id":"C1.1","analysisKind":"观点","observations":[{"text":"修正后观测。","cardIDs":["F1"]}],"analysis":"收窄后的推断。"}]}
                        """, repairInput, ask, progress, detail: "定向修订", counterIDs:batch.flatMap(\.counters),jsonSchema: AtomicSchemas.repair) { raw in
                        let values = try self.proseAnswer(AtomicRepairReply.self, raw).edits
                        let ids = Set(values.map(\.id))
                        guard ids.count == values.count, ids.isSubset(of: batch.map(\.id)) else {
                            throw ResearchFailure("退修发生重复或越界。")
                        }
                        return values
                    }
                    } catch let failure as ResearchFailure where failure.invalidResponse { return [] }
                }
                for edit in replies.joined() {
                    guard let index = parts.firstIndex(where: { $0.items.contains { $0.id == edit.id } }),
                          let position = parts[index].items.firstIndex(where: { $0.id == edit.id }) else { continue }
                    let item = parts[index].items[position]
                    // Sentences that passed come through unchanged.
                    let correction = Self.splice(reviewed[item.id], edit.paragraph, failed: wrongParts[item.id] ?? [],
                                                 counterOpen: contested.contains(item.id))
                    let allowed = offered[item.id] ?? []
                    let rejected = item.id + " 退修未采纳，保留原判断。"
                    if let issue = defect(correction,allowed:allowed,number:1) {
                        journal.log.append(rejected + issue)
                        continue
                    }
                    guard let kind = correction.classification,
                          let rebuilt = buildUnit(id: item.id, section: item.section, revision: item.revision + 1,
                                                 allowed: allowed, dependencies: kind == "事实" ? [] : premises[item.id] ?? [],
                                                 input: (kind, correction.observations, correction.analysis)) else {
                        journal.log.append(rejected + "修订后的分句与原文依据无法对应。")
                        continue
                    }
                    guard rebuilt.ungrounded.isEmpty else {
                        journal.log.append(rejected + "原句未核实数值或方向（" + rebuilt.ungrounded.joined(separator:"、") + "）。")
                        continue
                    }
                    guard Self.substance(rebuilt.unit.text) != Self.substance(item.text) else {
                        journal.log.append(rejected + "内容没有实质变化。")
                        continue
                    }
                    if !edited.contains(item.id) { prior[item.id] = issue(item) }
                    edited.insert(item.id)
                    paragraphs[item.id] = correction
                    setAside(item.id)
                    numericIssues[item.id] = nil
                    bindings[item.id] = rebuilt.proof
                    claimCards[item.id] = Set(correction.observations.flatMap(\.cardIDs)).sorted().compactMap { cardMap[$0] }
                    parts[index].items[position] = rebuilt.unit
                }
            }
            guard !edited.isEmpty else { return }
            try await recheckChanged(edited)
            }
            func recheckChanged(_ edited: Set<String>) async throws {
            for id in edited {
                for card in shown[id] ?? [] { routes[card,default:[]].insert(id) }
            }
            // A rewrite can make a counter relevant that was never routed to this
            // claim. Route again against the whole current body, so a card is not
            // forced onto a rewritten claim, and keep only the rewritten ones.
            if !edited.isEmpty {
                let fresh = try await routeCounters(counterCards,to:parts.flatMap(\.items),bank:bank,ask:ask,progress:progress)
                for (card,claims) in fresh { routes[card,default:[]].formUnion(claims.intersection(edited)) }
            }
            let changed = draft.affected(by: edited)
            let recheck = parts.flatMap(\.items).filter { changed.contains($0.id) }
            var previous = prior.filter { changed.contains($0.key) }
            for item in recheck {
                if previous[item.id] == nil { previous[item.id] = issue(item) }
                setAside(item.id)
            }
            try await reviewBatches(recheck, stage: .recheck, old: previous)
            }
            try await revisionRound(parts.flatMap(\.items).filter { decisions[$0.id] != nil && needsRepair($0) })
            // One more repair for what is still unsupported or contradicted.
            // Open applicability limits alone are printed, not rewritten again.
            try await revisionRound(parts.flatMap(\.items).filter { item in
                guard let verdict = decisions[item.id] else { return false }
                return !verdict.observationsSupported || numericIssues[item.id] != nil || verdict.counterStatus.contains {
                    $0.status == "unclosed" && !$0.isLimit(counterMap[$0.cardID])
                }
            })
            // Observations still unsupported come out. The analysis never does,
            // a paragraph never empties, and what is left is reviewed whole.
            var trimmed = Set<String>()
            for s in parts.indices {
                for i in parts[s].items.indices {
                    let item = parts[s].items[i]
                    let numeric = Set(paragraphs[item.id].map(numericFailures) ?? [])
                    let wrong = failed(item.id).filter { numeric.contains($0) || !(wordingOnly[item.id]?.contains($0) ?? false) }
                    guard !wrong.isEmpty, !wrong.contains("A"), let para = paragraphs[item.id] else { continue }
                    let kept = para.observations.enumerated().filter { !wrong.contains("O\($0.offset + 1)") }.map(\.element)
                    let dropped = para.observations.enumerated().filter { wrong.contains("O\($0.offset + 1)") }.map(\.element.text)
                    guard !kept.isEmpty, !dropped.isEmpty else { continue }
                    let shorter = AtomicParagraphInput(kind: para.kind, analysisKind: para.analysisKind, observations: kept,
                                                       analysis: para.analysis, dependsOn: para.dependsOn)
                    let allowed = Set(kept.flatMap(\.cardIDs))
                    guard defect(shorter, allowed: allowed, number: 100) == nil, let kind = shorter.classification,
                          let rebuilt = buildUnit(id: item.id, section: item.section, revision: item.revision + 1,
                                                 allowed: allowed, dependencies: item.dependencies,
                                                 input: (kind, kept, shorter.analysis)),
                          rebuilt.ungrounded.isEmpty else { continue }
                    journal.log.append(item.id + " 删去退修后仍无原文支持的句子：" + dropped.joined(separator: " "))
                    removed[item.id] = dropped.count
                    trimmed.insert(item.id)
                    // Sentence numbers moved, so the old objections are not repeated.
                    let note = "推论 A 不得再依赖删去的内容：用到其中任何现象、名称、例子或判断，而保留的观测里没有，A 判不通过。删去的句子："
                        + String(dropped.joined(separator: " ").prefix(1200))
                    removedNote[item.id] = note
                    prior[item.id] = item.id + " 此前删去无原文支持的句子，请整段重审。" + note
                    setAside(item.id)
                    numericIssues[item.id] = nil
                    paragraphs[item.id] = shorter
                    bindings[item.id] = rebuilt.proof
                    claimCards[item.id] = allowed.sorted().compactMap { cardMap[$0] }
                    parts[s].items[i] = rebuilt.unit
                }
            }
            if !trimmed.isEmpty { try await recheckChanged(trimmed) }
            // One last repair, reviewed like any other, for what no removal
            // can settle: an analysis left leaning on a cut sentence, wording
            // faults, and a shared origin the text does not mention.
            try await revisionRound(parts.flatMap(\.items).filter { item in
                guard let verdict = decisions[item.id] else { return false }
                let bad = failed(item.id)
                if bad.contains("A") && (trimmed.contains(item.id) || !trimmed.isDisjoint(with: item.dependencies)) { return true }
                if !bad.isEmpty { return Set(bad).isSubset(of: wordingOnly[item.id] ?? []) }
                let blocking = verdict.counterStatus.filter { $0.status == "unclosed" && !$0.isLimit(counterMap[$0.cardID]) }
                return !blocking.isEmpty && blocking.allSatisfy { counterMap[$0.cardID]?.relation == .sameOrigin }
            })
        } catch is EndOfPreview { throw EndOfPreview() }
          catch is CancellationError { throw CancellationError() }
          catch let failure as ResearchFailure where failure.invalidResponse {
            aborted = true
            journal.log.append("核查中止，未签发。" + (failure.invalidResponse ? "结构异常。" : "需要续研。"))
        }
        try Task.checkCancellation()
        var resolutions = [Resolution]()
        var proofs = [ResearchTrace.Support]()
        var direct = Set<String>()
        var contestedNotes = [String]()
        // An unmet applicability limit is printed beside its claim and does not
        // block signing. Contradictions and same-origin notes still do.
        var limits = [String:[AtomicCounterCard]]()
        func isLimit(_ check: AtomicReviewReply.CounterCheck) -> Bool {
            check.isLimit(counterMap[check.cardID])
        }
        for s in parts.indices {
            for i in parts[s].items.indices {
                let item = parts[s].items[i]
                let verdict = decisions[item.id]
                let cards = claimCards[item.id] ?? []
                let isDirect = !cards.isEmpty && cards.allSatisfy { ["实测","一手陈述"].contains($0.evidenceKind) }
                let checks = verdict?.counterStatus ?? carried[item.id] ?? []
                let open = checks.filter { $0.status == "unclosed" && !isLimit($0) }
                var unmet = checks.filter(isLimit).compactMap { counterMap[$0.cardID] }
                // A conclusion inherits what its premises did not say.
                for premise in item.dependencies {
                    for card in limits[premise] ?? [] where !unmet.contains(where: { $0.id == card.id }) { unmet.append(card) }
                }
                if !unmet.isEmpty { limits[item.id] = unmet }
                let counters = checks.filter { $0.status != "irrelevant" }.compactMap { counterMap[$0.cardID] }
                let unsupported = verdict?.observationsSupported != true || numericIssues[item.id] != nil ||
                    (item.kind == "事实" && (!isDirect || ResearchArchive.Claim(id: item.id, chapter: "", paragraph: item.line, pending: false).needsReview))
                if unsupported || !open.isEmpty { direct.insert(item.id) }
                let anchors = counters.flatMap(\.anchors)
                let grade: ResearchVersions.ConfidenceGrade? = !open.isEmpty ? .contested :
                    (unsupported ? nil : (item.kind == "事实" && unmet.isEmpty ? .verified : .conditional))
                let graded = Unit(id: item.id, section: item.section, kind: item.kind, text: item.text,
                    evidence: item.evidence, dependencies: item.dependencies, revision: item.revision,
                    observations: item.observations, analysis: item.analysis, anchors: item.anchors,
                    counterAnchors: anchors.isEmpty ? nil : anchors, confidence: grade)
                parts[s].items[i] = graded
                for decision in checks {
                    guard let card = counterMap[decision.cardID] else { continue }
                    let listed = isLimit(decision) && !unsupported && open.isEmpty
                    let outcome: Resolution.Outcome = decision.status == "unclosed" && !listed ? .pending :
                        (decision.status == "irrelevant" ? .incomparable : .addressed)
                    resolutions.append(.init(evidence: card.passage, claim: item.id, outcome: outcome,
                        reason: (listed ? "列入局限，正文未写：" : "") + decision.reason,
                        basis: bank.text(for: card.anchors), chapter: item.section, issue: card.summary))
                }
                if prior[item.id] != nil, let target = allItems.first(where: { $0.id == item.id }) {
                    journal.issues.append(.init(target: target, objection: "核对观测、数值和反证边界",
                        decision: .init(id: item.id, action: .narrow, reason: direct.contains(item.id) ? "修订未通过复核" : "修订已逐项复核"),
                        result: item.text, closed: !direct.contains(item.id)))
                }
                journal.log.append(item.id + " · " + (verdict?.reason ?? "未收到完整核查"))
                guard !unsupported, let groups = bindings[item.id] else { continue }
                for (n, anchors) in groups.enumerated() {
                    let group = Set(anchors.map(\.passage)).sorted()
                    let spans = Dictionary(uniqueKeysWithValues: group.compactMap { id -> (Int,String)? in
                        guard let p = sources.originals[id] else { return nil }
                        return (id, ResearchArchive.fingerprint("passage", [p.text]))
                    })
                    proofs.append(.init(claim: item.id, signature: ResearchTrace.Support.key(graded),
                        part: n+1, alternatives: [group], spans: spans, sentenceAnchors: anchors))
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
        let pending = draft.affected(by: direct.union(omitted)).intersection(allItems.map(\.id))
        trace.support = proofs.filter { !pending.contains($0.claim) }
        journal.directPending = direct.sorted()
        journal.scannedClaims = decisions.keys.sorted()
        contestedNotes = pending.sorted().map { id in
            if !direct.contains(id) { return id + " 受待核前提影响" }
            if numericIssues[id] != nil { return id + " 数值或方向未获原文支持" }
            if (decisions[id]?.counterStatus ?? carried[id])?.contains(where: { $0.status == "unclosed" && !isLimit($0) }) == true { return id + " 存在未决反证" }
            let bad = Set((decisions[id]?.parts ?? []).filter { !$0.supported }.map(\.part))
            if !bad.isEmpty && bad.isSubset(of: wordingOnly[id] ?? []) { return id + " 出处或措辞未改好" }
            return id + " 原文或审阅依据不足"
        }
        contestedNotes += omitted.sorted().map { $0 + " 段落修复未通过，正文缺这一段" }
        if decisions.count == allItems.count { stream.reviewComplete() }
        stream.revised(parts, journal: journal)
        var finalParts = parts
        var lead = Front(title: question, summary: [], insights: [])
        // Every judgement passed, or most of them did: then only the passed
        // ones are signed and the rest are printed as assumptions. Below two
        // thirds, with an empty chapter, or after an interrupted review, the
        // whole report stays unsigned.
        let complete = contestedNotes.isEmpty
        let body = parts.compactMap { part -> Part? in
            let rows = part.items.filter { !pending.contains($0.id) }
            return rows.isEmpty ? nil : Part(number:part.number,task:part.task,title:part.title,items:rows)
        }
        let chapters = Set(allItems.map(\.section)).union(omitted.compactMap { Int($0.dropFirst().prefix { $0 != "." }) })
        let mostly = !complete && !aborted && decisions.count == allItems.count
            && Set(body.map(\.number)) == chapters
            && body.flatMap(\.items).count * 3 >= (allItems.count + omitted.count) * 2
        var leadSigned = false
        if complete || mostly {
            do {
                // The source sentences, not the counter reader's summary: nobody checked that.
                let caveats = limits.mapValues { $0.map { bank.text(for:$0.anchors) } }
                var note = "保持证据边界，逐项关联正文。标有局限的判断，摘要和洞见不得越过其局限。"
                // One refusal is answered with one rewrite of titles and lead.
                for attempt in 1...2 where !leadSigned {
                    let edition = try await atomicEdition(body, note: note, limits: caveats, ask: ask, progress: progress)
                    let candidate = Self.assemble(edition.parts, front: edition.lead, status: .partial, pending: [], previous: draft)
                    stream.signing(journal)
                    let refused = try await signAtomic(candidate, front: edition.lead, limits: caveats, again: attempt > 1, ask: ask, progress: progress)
                    if let refused {
                        journal.log.append("终审第\(attempt)次未过：" + refused)
                        note += "\n上次终审未过，须改正：" + String(refused.prefix(1500))
                    } else {
                        leadSigned = true
                        for section in edition.parts {
                            if let s = finalParts.firstIndex(where: { $0.number == section.number }) { finalParts[s].title = section.title }
                        }
                        lead = edition.lead
                    }
                }
            } catch let failure as ResearchFailure where failure.invalidResponse {
                journal.log.append("导读或终审结果缺项。")
            } catch where !complete && !(error is CancellationError) && !(error is EndOfPreview) {
                // Before partial signing this run made no such calls. Running
                // out of budget or network here still delivers the interim report.
                journal.log.append("部分签发的导读未完成：" + error.localizedDescription)
            }
            if !leadSigned { contestedNotes.append("标题或导读未通过交叉审阅，保留正文。") }
        }
        let signed = leadSigned && complete
        var held: [String:String]?
        if leadSigned && !complete {
            held = Dictionary(uniqueKeysWithValues: contestedNotes.compactMap { note -> (String,String)? in
                let words = note.split(separator:" ", maxSplits:1).map(String.init)
                guard words.count == 2, pending.contains(words[0]) else { return nil }
                var reason = words[1]
                // An open contradiction is quoted beside the claim it disputes.
                let open = (decisions[words[0]]?.counterStatus ?? []).filter { $0.status == "unclosed" && !isLimit($0) }
                for card in open.compactMap({ counterMap[$0.cardID] }) {
                    reason += "。反证原文：「\(bank.text(for:card.anchors))」 [E\(card.passage)]"
                }
                return (words[0], reason)
            })
            for s in finalParts.indices {
                for i in finalParts[s].items.indices where pending.contains(finalParts[s].items[i].id)
                    && finalParts[s].items[i].confidence != .contested {
                    finalParts[s].items[i].confidence = nil
                }
            }
        }
        try Task.checkCancellation()
        if !leadSigned {
            for s in finalParts.indices {
                // Headings were written before review, so an unsigned report
                // keeps the neutral assignment instead of their conclusions.
                finalParts[s].title = finalParts[s].task
                for i in finalParts[s].items.indices where finalParts[s].items[i].confidence == .verified {
                    finalParts[s].items[i].confidence = nil
                }
            }
        }
        // One line per note, naming every judgement it applies to.
        var noted = [String:[String]](), order = [AtomicCounterCard]()
        // Where each judgement is printed: its chapter paragraph, or the assumptions.
        var place = [String:String]()
        for (chapter, part) in finalParts.enumerated() {
            for (n, item) in part.items.filter({ held?[$0.id] == nil }).enumerated() {
                place[item.id] = "第\(chapter+1)章第\(n+1)段"
            }
        }
        for part in finalParts {
            for item in part.items {
                for card in limits[item.id] ?? [] {
                    if noted[card.id] == nil { order.append(card) }
                    let opening = item.text.prefix { !"。！？".contains($0) }.prefix(24)
                    noted[card.id, default: []].append((place[item.id] ?? "待核假设") + "（\(item.id)）「\(opening)」")
                }
            }
        }
        var limitLines = order.map { "原文：「\(bank.text(for:$0.anchors))」 [E\($0.passage)]　适用于：" + (noted[$0.id] ?? []).joined(separator:"；") }
        for part in finalParts {
            for item in part.items {
                if let count = removed[item.id] {
                    limitLines.append((place[item.id] ?? "待核假设 " + item.id + " ") + "删去 \(count) 句未获原文支持的表述，原句见研究底稿。")
                }
            }
        }
        let final = Self.assemble(finalParts, front: lead, status: signed ? .published : .partial,
                                  pending: contestedNotes, previous: draft, limits: limitLines, held: held,
                                  unwritten: held == nil ? [] : omitted.sorted().map { $0 + " 段落修复未通过，没有正文" })
        journal.signingComplete = signed
        journal.versions.append(final)

        let cited = Set(final.items.flatMap(\.evidence)).union(final.items.flatMap { ($0.counterAnchors ?? []).map(\.passage) })
        let used = Set(cited.compactMap { sources.originals[$0]?.source })
        var markdown = final.markdown + "\n\n## 引用索引\n"
        for n in used.sorted() {
            let ids = cited.sorted().filter { sources.originals[$0]?.source == n }
            markdown += "\n资料\(n)　" + corpus.sources[n - 1].title + "　" + ids.map { "[E\($0)]" }.joined() + "\n"
        }
        markdown += shared.report(used)
        let claims = final.items.map { row in
            let title = final.sections.first { $0.number == row.section }?.title ?? (row.id.hasPrefix("S") ? "摘要" : "洞见")
            return ResearchArchive.Claim(id: row.id, chapter: title, paragraph: row.line, pending: !leadSigned || pending.contains(row.id))
        }
        let notes = "# 原子证据研究底稿\n\n"
            + factCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
            + (counterCards.isEmpty ? "" : "\n\n## 盲读反证卡\n\n" + counterCards.map { $0.rendered(using: bank) }.joined(separator: "\n"))
            // The report viewer opens a cited passage from this section.
            + "\n\n## 原文依据\n\n" + sources.text(cited.sorted())
            + "\n\n## 审阅记录\n\n" + journal.log.joined(separator: "\n\n")
        return Report(markdown: markdown, citedSources: used, unresolved: contestedNotes, claims: claims, notebook: notes, versions: journal)
    }

    /// Verify final editorial claims. Include headings, which are not
    /// body claims themselves, and supply the exact premise set for every lead.
    private func signAtomic(_ edition: Journal.Version, front: Front, limits: [String:[String]], again: Bool, ask: @escaping Ask, progress: @escaping Progress) async throws -> String? {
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
        guard !edition.lead.isEmpty, lines.count == edition.lead.count else { return "导读缺失。" }
        for (row,line) in zip(edition.lead,lines) {
            targets.append((row.id,(line.title ?? "") + " " + row.line,items.filter { row.dependencies.contains($0.id) }))
        }
        guard targets.allSatisfy({ !$0.parents.isEmpty }) else { return "有章名或导读没有对应正文。" }
        func label(_ target: Target) -> String {
            target.id + " " + target.text + " ← " + target.parents.map(\.id).joined(separator:",")
        }
        func material(_ batch: [Target]) -> String {
            var seen = Set<String>()
            let parents = batch.flatMap(\.parents).filter { seen.insert($0.id).inserted }
            var named = [String:[String]](), order = [String]()
            for parent in parents {
                for limit in limits[parent.id] ?? [] {
                    if named[limit] == nil { order.append(limit) }
                    named[limit, default: []].append(parent.id)
                }
            }
            let stated = order.map { "局限：" + $0 + "（适用于 " + named[$0, default: []].joined(separator:"、") + "）" }
            return (batch.map(label) + parents.map(\.proof) + stated).joined(separator:"\n")
        }
        let longest = targets.map { material([$0]).count + 2 }.max() ?? 0
        guard longest <= 23500 else { return "单章材料超过终审单次上限。" }
        let batches = material(targets).count <= 22000 ? [targets] :
            try Self.packets(targets, room:max(22000,longest)) { material([$0]) }
        var objections = [String]()
        for batch in batches {
            let context = material(batch)
            let refused: [String] = try await request(.crossCheck, """
                核对每项 H 章名、S 摘要、I 洞见及标题是否忠于列出的正文前提，检查跨章矛盾、数值、方向、适用范围和推论升级。
                每个目标恰好返回一次，发现任一问题请拒签并说明理由。\(again ? "这是按上次拒签理由改写后的复核。" : "")只输出 {"checks":[{"id":"H1","pass":true,"reason":"具体理由"}]}。
                """, context, ask, progress, detail:"整稿签发核验", jsonSchema: AtomicSchemas.sign) { raw in
                let result = try proseAnswer(Result.self, raw)
                try Journal.checkTargets(result.checks.map(\.id), expected: batch.map(\.id))
                return result.checks.filter { !$0.pass || $0.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .map { $0.id + " " + $0.reason }
            }
            objections += refused
        }
        return objections.isEmpty ? nil : objections.joined(separator: "；")

    }


    /// Keep the ordinary one-call path. Long reports are divided along whole
    /// claims, then each lead is checked against its own cited premises.
    private func atomicEdition(_ body: [Part], note: String, limits: [String:[String]], ask: @escaping Ask, progress: @escaping Progress) async throws -> (parts: [Part], lead: Front) {
        let packets = try Self.packets(body.flatMap(\.items), room: 18000) { $0.proof + " [有条件推论]" + (limits[$0.id]?.joined() ?? "") }
        if packets.count == 1 { return try await atomicEditionPacket(body,note:note,limits:limits,ask:ask,progress:progress) }
        var summary = [Front.Line](), insights = [Front.Line]()
        var parts = body, seen = Set<Int>()
        for packet in packets {
            let local = body.compactMap { section -> Part? in
                let rows = packet.filter { $0.section == section.number }
                return rows.isEmpty ? nil : Part(number:section.number,task:section.task,title:section.title,items:rows)
            }
            let result = try await atomicEditionPacket(local,note:note,limits:limits,ask:ask,progress:progress)
            for section in result.parts where seen.insert(section.number).inserted {
                if let i = parts.firstIndex(where: { $0.number == section.number }) { parts[i].title = section.title }
            }
            summary += result.lead.summary
            insights += result.lead.insights
        }
        return (parts,Front(title:question,summary:summary,insights:insights))
    }

    private func atomicEditionPacket(_ body: [Part], note: String, limits: [String:[String]], ask: @escaping Ask, progress: @escaping Progress) async throws -> (parts: [Part], lead: Front) {
        struct EditionMap: Decodable {
            let titles: [String]
            let summary, insights: [Front.Line]
        }
        let allowed = Set(body.flatMap(\.items).map(\.id))
        let text = body.flatMap(\.items).map { item in
            let badge = item.confidence.map { "[\($0.rawValue)]" } ?? ""
            return "\(item.id)\(badge) \(item.line)" + (limits[item.id].map { "（局限："+$0.joined()+"）" } ?? "")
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
                // A stated limit may carry its own numbers into the lead.
                let grounds = parents.map(\.text) + parents.flatMap { limits[$0.id] ?? [] }
                guard !statement.contains("[E"), SentenceBank.ungroundedNumbers(in: statement, against: grounds).isEmpty,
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
