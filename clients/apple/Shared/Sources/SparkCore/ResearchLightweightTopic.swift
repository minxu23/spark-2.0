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

    /// Never split an E/S locator or allow a response to cite another batch.
    nonisolated static func packets<T>(_ items: [T], room: Int = 21000, render: (T) -> String) throws -> [[T]] {
        var output = [[T]](), batch = [T](), size = 0
        for item in items {
            let count = render(item).count + 2
            guard count <= room else { throw ResearchFailure("单条依据超过完整窗口，未截断或发送。") }
            if size + count > room { output.append(batch); batch = []; size = 0 }
            batch.append(item)
            size += count
        }
        if !batch.isEmpty { output.append(batch) }
        return output
    }

    /// Lightweight topic bootstrapping. Small corpora take two calls.
    /// Produces 5–10 trackable judgment cards with explicit falsification conditions
    /// and sentence-level anchors (`E<p>#S<s>`), ready to serve as a Today monitoring baseline.
    public static func buildTopicCards(
        question: String,
        corpus: ResearchCorpus,
        maxCards: Int = 8,
        ask: @escaping Ask,
        progress: @escaping Progress = { _ in }
    ) async throws -> Report {
        let engine = ResearchPipeline(question: question, corpus: corpus, limit: 12, chapterLimit: 2, tracking: true, policy: .atomic)
        return try await engine.runTopicCards(maxCards: maxCards, ask: ask, progress: progress)
    }

    public func runTopicCards(maxCards: Int = 8, ask: @escaping Ask,
                              progress: @escaping Progress = { _ in }) async throws -> Report {
        guard !running, tracking else { throw ResearchFailure("轻量研究需要独立的跟踪任务。") }
        running = true
        let engine = self
        var complete = false
        defer { running = false; if !complete { stream.stop() } }
        stream.taskKey = stream.taskKey ?? UUID().uuidString
        stream.topicKey = stream.taskKey
        let passages = corpus.batches.flatMap { $0 }
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !passages.isEmpty else {
            throw ResearchFailure("请填写研究问题并提供至少一段有效材料。")
        }
        let bounded = max(5, min(10, maxCards))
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
        stream.select(passages.map(\.id))
        var rawFacts = [FactBatch.Row]()
        for group in try Self.packets(passages, render: { bank.formatted([$0]) }) {
            let formatted = bank.formatted(group)
            let visible = Set(group.map(\.id))
            let extracted: [FactBatch.Row] = try await engine.request(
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
                    visible.contains($0.passage) && $0.chapter == 1 && bank.resolve(passage: $0.passage, sentences: $0.sentences) != nil
                        && ["实测", "一手陈述", "二手转述", "模拟推演"].contains($0.evidenceKind)
                }
                guard valid.count == reply.cards.count else { throw ResearchFailure("未找到有效的句子编号。") }
                return valid
            }
            rawFacts += extracted
        }
        guard !rawFacts.isEmpty else { throw ResearchFailure("选材没有产生可定位证据。") }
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

        // Call 2: Synthesize 5–10 trackable judgment cards with falsification conditions
        var items = [Unit]()
        var seen = Set<String>()
        var titles = [String]()
        let groups = try Self.packets(factCards) { $0.rendered(using: bank) }
        var candidates = [[Unit]]()
        for group in groups {
            let cardMap = Dictionary(uniqueKeysWithValues: group.map { ($0.id, $0) })
            let cardListing = group.map { $0.rendered(using: bank) }.joined(separator: "\n")
            let reply: TopicCardsReply = try await engine.request(
                .write,
                """
                基于以下原子证据卡，围绕「\(question)」证据充足时提炼至少 5 条，保留冲突结论和适用范围，证据不足不凑数。最多 \(bounded) 条可长期跟踪的核心判断卡。
                每条必须写明 statement（精炼判断）、falsification（什么新证据会削弱或推翻该判断）和 cardIDs（引用的 F 编号）。
                kind 仅限：事实、观点、假设。返回 JSON 对象。
                """,
                cardListing,
                ask, progress,
                detail: "生成可跟踪判断卡",
                jsonSchema: AtomicSchemas.topicCards
            ) { raw in
                let parsed = try engine.proseAnswer(TopicCardsReply.self, raw)
                guard !parsed.cards.isEmpty,
                      parsed.cards.count <= bounded, parsed.cards.allSatisfy({ card in
                          let keys = card.cardIDs
                          let quoted = keys.compactMap { cardMap[$0] }
                          let source = quoted.flatMap(\.anchors).compactMap { bank.byAnchor[$0]?.text }
                          return !keys.isEmpty && keys.count == quoted.count && keys.count == Set(keys).count
                              && ["事实","观点","假设"].contains(card.kind)
                              && (card.kind != "事实" || quoted.allSatisfy { ["实测","一手陈述"].contains($0.evidenceKind) })
                              && !card.statement.contains("[E") && !card.falsification.contains("[E")
                              && !card.statement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && !card.falsification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              && !SentenceBank.reversesDirection(card.statement, against: source)
                              && SentenceBank.ungroundedNumbers(in: card.statement, against: source).isEmpty
                      }) else {
                    throw ResearchFailure("判断卡必须引用有效的证据卡编号。")
                }
                return parsed
            }

            titles.append(reply.title)
            var batch = [Unit]()
            for card in reply.cards {
                let bound = card.cardIDs.compactMap { cardMap[$0] }
                guard !bound.isEmpty else { continue }
                let refs = Set(bound.map(\.passage)).sorted()
                let anchors = Array(Set(bound.flatMap(\.anchors))).sorted {
                    $0.passage == $1.passage ? $0.sentence < $1.sentence : $0.passage < $1.passage
                }
                let kind = card.kind
                let text = "\(card.statement.trimmingCharacters(in: .whitespacesAndNewlines))（证伪条件：\(card.falsification.trimmingCharacters(in: .whitespacesAndNewlines))）"
                batch.append(Unit(
                    id: "pending",
                    section: 1,
                    kind: kind,
                    text: text,
                    evidence: refs,
                    dependencies: [],
                    revision: 1,
                    observations: kind == "事实" ? [card.statement] : [],
                    analysis: "证伪条件：" + card.falsification,
                    anchors: anchors,
                    counterAnchors: nil,
                    confidence: nil
                ))
            }
            candidates.append(batch)
        }
        for rank in 0..<bounded {
            for batch in candidates where rank < batch.count && items.count < bounded {
                let row = batch[rank]
                let key = Self.substance(row.text.components(separatedBy: "（证伪条件：")[0])
                guard seen.insert(key).inserted else { continue }
                items.append(Unit(id: "C1.\(items.count+1)", section: 1, kind: row.kind, text: row.text,
                                  evidence: row.evidence, dependencies: [], revision: 1,
                                  observations: row.observations, analysis: row.analysis, anchors: row.anchors))
            }
        }
        guard !items.isEmpty else { throw ResearchFailure("未能生成可跟踪判断卡。") }

        var pending = ["轻量判断尚未逐条审阅。"]
        if items.count < 5 { pending.append("仅形成 \(items.count) 条不同判断，需补充材料。") }
        let title = titles.count == 1 && !titles[0].contains("[E") ? titles[0] : question
        let part = Part(number: 1, task: question, title: title, items: items)
        let front = Front(title: title, summary: [], insights: [])
        let version = Self.assemble([part], front: front, status: .partial, pending: pending, previous: nil)
        var journal = Journal()
        journal.sourceKeys = corpus.sources.map { ResearchArchive.fingerprint($0.title, $0.paragraphs) }
        journal.versions = [version]
        journal.taskKey = stream.taskKey
        journal.topicKey = stream.topicKey
        journal.signingComplete = false
        journal.scannedClaims = []
        journal.directPending = items.map(\.id)
        journal.log.append("轻量立项：\(engine.calls) 次调用生成 \(items.count) 条可跟踪判断卡")

        let cited = Set(items.flatMap(\.evidence))
        let usedSources = Set(cited.compactMap { sources.originals[$0]?.source })
        var markdown = version.markdown + "\n\n## 引用索引\n"
        for n in usedSources.sorted() {
            let ids = cited.sorted().filter { sources.originals[$0]?.source == n }
            markdown += "\n资料\(n)　" + corpus.sources[n - 1].title + "　" + ids.map { "[E\($0)]" }.joined() + "\n"
        }
        let claims = items.map { row in
            ResearchArchive.Claim(id: row.id, chapter: part.title, paragraph: row.line, pending: true)
        }
        let notes = "# 轻量判断卡底稿\n\n" + factCards.map { $0.rendered(using: bank) }.joined(separator: "\n")
        let report = Report(markdown: markdown, citedSources: usedSources, unresolved: pending, claims: claims, notebook: notes, versions: journal)
        stream.written([part])
        stream.finish(report)
        trace.milestones = stream.milestones
        complete = true
        return report
    }
}
