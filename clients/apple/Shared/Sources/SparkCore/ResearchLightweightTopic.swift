import Foundation

extension ResearchPipeline {
    private struct TopicCardsReply: Decodable {
        struct Card: Decodable {
            let kind: String
            let statement: String
            let falsification: String
            let cardIDs: [String]
        }
        let title: String
        let summary: String
        let cards: [Card]
    }

    /// Lightweight topic bootstrapping (2–3 model calls):
    /// Produces 5–10 trackable judgment cards with explicit falsification conditions
    /// and sentence-level anchors (`E<p>#S<s>`), ready to serve as a Today monitoring baseline.
    public static func buildTopicCards(
        question: String,
        corpus: ResearchCorpus,
        maxCards: Int = 8,
        ask: @escaping Ask,
        progress: @escaping Progress = { _ in }
    ) async throws -> Report {
        let passages = corpus.batches.flatMap { $0 }
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !passages.isEmpty else {
            throw ResearchFailure("请填写研究问题并提供至少一段有效材料。")
        }
        let bounded = max(3, min(10, maxCards))
        let engine = ResearchPipeline(question: question, corpus: corpus, limit: 12, chapterLimit: 2, tracking: true, policy: .atomic)
        engine.traceStart(passages)
        let bank = SentenceBank(passages)
        let sources = Sources(originals: engine.tracePassages, bank: passages.map(\.id))

        // Call 1: Extract atomic fact cards with integer sentence coordinates
        struct FactBatch: Decodable {
            struct Row: Decodable {
                let passage: Int
                let sentences: [Int]
                let chapter: Int
                let actor: String
                let metricOrScope: String
                let evidenceKind: String
            }
            let cards: [Row]
        }
        let formatted = String(bank.formatted(passages, includeAssessment: true).prefix(21000))
        let rawFacts: [FactBatch.Row] = try await engine.request(
            .read,
            """
            提取支撑判断卡的原子证据卡，只需填写 passage 与 sentences 整数编号，禁止抄写原文句子。
            chapter 固定填 1。evidenceKind 仅限：实测、一手陈述、二手转述、模拟推演。
            返回 JSON {"cards":[{"passage":1,"sentences":[1],"chapter":1,"actor":"主体","metricOrScope":"指标或范围","evidenceKind":"一手陈述"}]}。
            """,
            formatted, ask, progress,
            detail: "快速提取证据卡",
            jsonSchema: AtomicSchemas.factCards
        ) { raw in
            let reply = try engine.proseAnswer(FactBatch.self, raw)
            let valid = reply.cards.filter {
                bank.resolve(passage: $0.passage, sentences: $0.sentences) != nil
                    && ["实测", "一手陈述", "二手转述", "模拟推演"].contains($0.evidenceKind)
            }
            guard !valid.isEmpty else { throw ResearchFailure("未找到有效的句子编号。") }
            return valid
        }
        let factCards = rawFacts.enumerated().map { idx, row in
            AtomicFactCard(
                id: "F\(idx + 1)",
                passage: row.passage,
                sentences: Set(row.sentences).sorted(),
                chapter: 1,
                actor: row.actor,
                metricOrScope: row.metricOrScope,
                evidenceKind: row.evidenceKind
            )
        }
        let cardMap = Dictionary(uniqueKeysWithValues: factCards.map { ($0.id, $0) })

        // Call 2: Synthesize 5–10 trackable judgment cards with falsification conditions
        let cardListing = factCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
        let reply: TopicCardsReply = try await engine.request(
            .write,
            """
            基于以下原子证据卡，围绕「\(question)」提炼最多 \(bounded) 条可长期跟踪的核心判断卡。
            每条必须写明 statement（精炼判断）、falsification（什么新证据会削弱或推翻该判断）和 cardIDs（引用的 F 编号）。
            kind 仅限：事实、观点、假设。返回 JSON 对象。
            """,
            String(cardListing.prefix(21000)),
            ask, progress,
            detail: "生成可跟踪判断卡",
            jsonSchema: AtomicSchemas.topicCards
        ) { raw in
            let parsed = try engine.proseAnswer(TopicCardsReply.self, raw)
            guard !parsed.cards.isEmpty,
                  parsed.cards.contains(where: { $0.cardIDs.contains(where: { cardMap[$0] != nil }) }) else {
                throw ResearchFailure("判断卡必须引用有效的证据卡编号。")
            }
            return parsed
        }

        var items = [Unit]()
        for card in reply.cards.prefix(bounded) {
            let bound = card.cardIDs.compactMap { cardMap[$0] }
            guard !bound.isEmpty else { continue }
            let refs = Set(bound.map(\.passage)).sorted()
            let anchors = Array(Set(bound.flatMap(\.anchors))).sorted {
                $0.passage == $1.passage ? $0.sentence < $1.sentence : $0.passage < $1.passage
            }
            let hasDirect = bound.contains { $0.evidenceKind == "实测" || $0.evidenceKind == "一手陈述" }
            let kind = ["事实", "观点", "假设"].contains(card.kind) ? card.kind : "观点"
            let grade: ResearchVersions.ConfidenceGrade = (kind == "事实" && hasDirect) ? .verified : .conditional
            let text = "\(card.statement.trimmingCharacters(in: .whitespacesAndNewlines))（证伪条件：\(card.falsification.trimmingCharacters(in: .whitespacesAndNewlines))）"
            items.append(Unit(
                id: "C1.\(items.count + 1)",
                section: 1,
                kind: kind,
                text: text,
                evidence: refs,
                dependencies: [],
                revision: 1,
                observations: [card.statement],
                analysis: "证伪条件：" + card.falsification,
                anchors: anchors,
                counterAnchors: nil,
                confidence: grade
            ))
        }
        guard !items.isEmpty else { throw ResearchFailure("未能生成可跟踪判断卡。") }

        let part = Part(number: 1, task: question, title: reply.title, items: items)
        let front = Front(
            title: reply.title,
            summary: [.init(title: nil, kind: "观点", text: reply.summary, claims: items.map(\.id))],
            insights: [.init(title: "证伪与跟踪边界", kind: "假设", text: "以上判断卡将在新资料入库时按来源关系与定量指标自动比对。", claims: [items[0].id])]
        )
        let version = assemble([part], front: front, status: .published, pending: [], previous: nil)
        var journal = Journal()
        journal.sourceKeys = corpus.sources.map { ResearchArchive.fingerprint($0.title, $0.paragraphs) }
        journal.versions = [version]
        journal.scannedClaims = items.map(\.id)
        journal.log.append("轻量立项：\(engine.calls) 次调用生成 \(items.count) 条可跟踪判断卡")

        let cited = Set(items.flatMap(\.evidence))
        let usedSources = Set(cited.compactMap { sources.originals[$0]?.source })
        var markdown = version.markdown + "\n\n## 引用索引\n"
        for n in usedSources.sorted() {
            let ids = cited.sorted().filter { sources.originals[$0]?.source == n }
            markdown += "\n资料\(n)　" + corpus.sources[n - 1].title + "　" + ids.map { "[E\($0)]" }.joined() + "\n"
        }
        let claims = items.map { row in
            ResearchArchive.Claim(id: row.id, chapter: part.title, paragraph: row.line, pending: false)
        }
        let notes = "# 轻量判断卡底稿\n\n" + factCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
        return Report(markdown: markdown, citedSources: usedSources, unresolved: [], claims: claims, notebook: notes, versions: journal)
    }
}
