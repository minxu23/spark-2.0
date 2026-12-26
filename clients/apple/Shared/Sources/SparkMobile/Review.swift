import Foundation
import SparkCore

/// A report about several articles that the person asked for.
public struct Review: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case reading, clips, topic, claims, picked, tag }

    public let kind: Kind
    /// How far back the reading or the clippings go.
    public var days: Int
    public var topic: String
    /// What was said longer ago than this is checked against what came later.
    public var months: Int
    /// The articles that the person chose.
    public var articles: [String]
    /// Every span of time ends here, also when the work goes on another day. The job does not know it, only its folder.
    var begun = Date.now
    private enum CodingKeys: CodingKey { case kind, days, topic, months, articles }
    public static func == (one: Review, other: Review) -> Bool {
        (one.kind, one.days, one.topic, one.months, one.articles) == (other.kind, other.days, other.topic, other.months, other.articles)
    }

    public init(_ kind: Kind, days: Int = 7, topic: String = "", months: Int = 6, articles: [String] = []) {
        (self.kind, self.days, self.months, self.articles) = (kind, days, months, articles)
        self.topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static let whatIsRead = "打开一篇停留\(ReaderPage.stay.components.seconds)秒，或者往下读过，就算读过。"
    /// So many articles are looked at for a topic, and so many of them are used.
    public static let mostScreened = TopicSearch.defaultCandidates, mostOnTopic = ReviewPrompt.maxTopicItems,
                      mostOld = ReviewPrompt.maxOldItems, mostNew = ReviewPrompt.maxNewItems
    static var newID: String { "report-" + UUID().uuidString.lowercased() }
    static func stamp(_ model: String) -> String { "\(ReviewLead.zhStamp(.now))（在手机上生成，\(model)）" }

    /// The name of its job until it has a title of its own.
    public var title: String {
        switch kind {
        case .reading: "阅读复盘：近 \(days) 天"
        case .clips: "剪藏复盘：近 \(days) 天"
        case .topic: "主题来龙去脉：\(topic)"
        case .claims: topic.isEmpty ? "观点检验：\(months) 个月前的判断" : "观点检验：\(topic)"
        case .picked: "综合小结：\(articles.count) 篇"
        case .tag: "主题综述：\(topic)"
        }
    }

    /// What would be sent. The person sees it before anything is.
    public struct Outlook: Sendable, Equatable {
        public let articles: Int
        /// So many would fit, of which the latest are used.
        public var all = 0
        /// How often the model is asked at most.
        public let questions: Int
        /// Why nothing can be written.
        public let problem: String?
    }

    /// What the last question asks, and what stands around its answer. Kept in a file, so that an interruption changes nothing about it.
    struct Draft: Codable, Sendable {
        let prompt: String
        /// Before the title of the model, and the whole title when it gives none.
        let prefix, title: String
        /// Lines above the text. The first ones only with a title of the model, which says nothing about the span of time.
        let titled, facts: [String]
        let lead: String
        let sources: [String]
        let names: [String]
        /// More articles whose words may be in the report, although it was not made of them.
        let seen: [String]
    }

    private var since: Date { begun.addingTimeInterval(-Double(days) * 86_400) }
    private var period: String { ReviewLead.period(lo: ReviewPrompt.ymd(since), hi: ReviewPrompt.ymd(begun), days: days) }
    private var written: String { ReviewLead.zhDate(ReviewPrompt.ymd(begun)) }

    /// There is nothing to write about. Another try begins anew, because by then there may be.
    struct Nothing: LocalizedError {
        let errorDescription: String?
        init(_ words: String) { errorDescription = words }
    }

    // MARK: Choosing

    private func read(_ texts: [LibraryText], _ states: [String: LocalLibrary.State]) -> [LibraryText] {
        texts.compactMap { text in states[text.id]?.opened.map { (text, $0) } }.filter { since <= $0.1 && $0.1 <= begun }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private func clipped(_ texts: [LibraryText]) -> [LibraryText] {
        let first = LibraryText.day(since)
        return texts.filter { $0.category == "剪藏" && $0.collected >= first }.sorted { ($0.collected, $0.id) < ($1.collected, $1.id) }
    }

    private func picked(_ texts: [LibraryText]) -> [LibraryText] {
        let wanted = Set(articles)
        return texts.filter { wanted.contains($0.id) }.sorted { ($0.collected, $0.id) < ($1.collected, $1.id) }
    }

    /// The day that divides the claims from what came later.
    private var cutoff: String { LibraryText.day(begun.addingTimeInterval(-Double(months) * 30 * 86_400)) }
    /// Only of a summary can claims be taken, and only it tells in short what came later.
    private var nothingNew: String { "最近\(months)个月\(topic.isEmpty ? "" : "跟「\(topic)」相关、")写过小结的内容一篇都没有，没有可以对照的。" }
    private func claimed(_ texts: [LibraryText]) -> (old: [LibraryText], new: [LibraryText]) {
        let cutoff = cutoff, dated = texts.filter(\.isSummarized).sorted { ($0.day, $0.id) > ($1.day, $1.id) }
        return (Array(dated.filter { $0.day < cutoff }.prefix(ReviewPrompt.maxOldItems)), Array(dated.filter { $0.day >= cutoff }.prefix(ReviewPrompt.maxNewItems)))
    }

    func outlook(_ texts: [LibraryText], _ states: [String: LocalLibrary.State]) -> Outlook {
        switch kind {
        case .reading:
            let count = read(texts, states).count
            return Outlook(articles: min(count, ReviewPrompt.maxReadItems), all: count, questions: 1, problem: count == 0 ? "近\(days)天没有阅读记录。\(Self.whatIsRead)" : nil)
        case .clips:
            let count = clipped(texts).count
            return Outlook(articles: min(count, ReviewPrompt.maxClipItems), all: count, questions: 1, problem: count == 0 ? "近\(days)天没有剪藏。" : nil)
        case .picked:
            let count = picked(texts).count
            return Outlook(articles: count, questions: 1, problem: count < 2 ? "综合小结至少要选2篇有正文的文章，报告和简报不算。" : count > ReviewPrompt.maxPicked ? "一次最多选\(ReviewPrompt.maxPicked)篇。" : nil)
        case .tag:
            let count = Topics.on(topic, texts, states).count
            return Outlook(articles: min(count, ReviewPrompt.maxTagItems), all: count, questions: 1, problem: count < SparkTags.least ? "这个主题下不到\(SparkTags.least)篇，先不写综述。" : nil)
        case .topic:
            return Outlook(articles: texts.count, questions: 6, problem: topic.isEmpty ? "先写下一个主题。" : texts.isEmpty ? "资料库里还没有文章。" : nil)
        case .claims:
            // Of a topic there cannot be more than of everything.
            let (old, new) = claimed(texts)
            return Outlook(articles: topic.isEmpty ? old.count + new.count : texts.count(where: \.isSummarized), questions: topic.isEmpty ? 2 : 7, problem: !old.isEmpty && new.isEmpty ? nothingNew : old.isEmpty ? "\(months)个月以前写过小结的内容一篇都没有，没有可检验的判断。" : nil)
        }
    }

    // MARK: Writing

    private func items(_ texts: [LibraryText], _ states: [String: LocalLibrary.State], withText: Bool = false) throws -> [ReviewPrompt.Item] {
        try texts.compactMap { try $0.item(states[$0.id], withText: withText) }
    }

    private func draft(_ prompt: String, prefix: String, title: String? = nil, titled: [String] = [], facts: [String], lead: String, seen: [String] = [], _ items: [ReviewPrompt.Item]) -> Draft {
        Draft(prompt: prompt, prefix: prefix, title: title ?? prefix + period, titled: titled, facts: facts, lead: lead, sources: items.map(\.id), names: items.map(ReviewPrompt.source), seen: seen)
    }

    private static func used(_ count: Int, of all: Int) -> String { count < all ? "，用了其中 \(count) 篇" : "" }

    /// Gathers what the last question needs. `keep` stores what earlier steps chose.
    @concurrent func draft(_ texts: [LibraryText], _ states: [String: LocalLibrary.State], ask: @escaping SpeechScript.Ask, keep: Keeper, tell: @Sendable (String) async -> Void) async throws -> Draft {
        // What an earlier step chose counts, also when the library has less by now.
        if await !keep.has("sides"), let problem = outlook(texts, states).problem { throw Nothing(problem) }
        switch kind {
        case .reading:
            let all = read(texts, states), items = try items(Array(all.suffix(ReviewPrompt.maxReadItems)), states), known = Set(all.map(\.id))
            let first = LibraryText.day(since), unread = texts.count { $0.collected >= first && !known.contains($0.id) }
            return draft(ReviewPrompt.reading(items, total: all.count, period: period), prefix: "阅读复盘：", titled: ["时间范围：\(period)"],
                         facts: ["读了 \(all.count) 篇\(Self.used(items.count, of: all.count))；这段时间新进来但没读的 \(unread) 篇"], lead: ReviewLead.reading(period: period, readTotal: all.count, unreadTotal: unread), items)
        case .clips:
            let all = clipped(texts), items = try items(all.suffix(ReviewPrompt.maxClipItems), states), known = Set(all.map(\.id))
            let old = texts.filter { $0.category == "剪藏" && !known.contains($0.id) }, tags = Set(all.flatMap { states[$0.id]?.tags ?? [] }).filter { $0.count >= 2 }, first = LibraryText.day(since)
            // What else came in at that time and names one of the tags.
            let near = Topics.newest(texts.filter { text in
                !known.contains(text.id) && text.collected >= first && tags.contains { text.title.localizedCaseInsensitiveContains($0) || text.tldr.localizedCaseInsensitiveContains($0) }
            })
            let related = try self.items(Array(near.prefix(ReviewPrompt.maxRelatedItems)), states), earlier = old.count
            return draft(ReviewPrompt.clips(items, period: period, earlier: Topics.ranked(old.lazy.map { states[$0.id]?.tags ?? [] }), related: related), prefix: "剪藏复盘：", titled: ["时间范围：\(period)"],
                         facts: ["这段时间存了 \(all.count) 篇\(Self.used(items.count, of: all.count))，更早的 \(earlier) 篇；资料库里相关的新内容 \(related.count) 篇"], lead: ReviewLead.clips(period: period, count: all.count), seen: related.map(\.id) + old.map(\.id), items)
        case .picked:
            let items = try items(picked(texts), states, withText: true)
            guard items.count > 1 else { throw Nothing("综合小结至少要选2篇有正文的文章。") }
            return draft(ReviewPrompt.picked(items), prefix: "综合小结：", title: ReviewPrompt.pickedTitle(items[0].title, count: items.count),
                         facts: ["选了 \(items.count) 篇"], lead: ReviewLead.picked(count: items.count, written: written), items)
        case .tag:
            let all = Topics.on(topic, texts, states), kinds = Dictionary(all.map { ($0.id, $0.kind) }) { first, _ in first }
            let items = try items(Array(all.prefix(ReviewPrompt.maxTagItems)), states), dates = items.map(\.date).filter { !$0.isEmpty }
            guard items.count >= SparkTags.least else { throw Nothing("这个主题下不到\(SparkTags.least)篇，先不写综述。") }
            return draft(ReviewPrompt.tag(topic, items, kinds: items.map { kinds[$0.id] ?? "文章" }, total: all.count), prefix: "主题综述：", title: title,
                         facts: ["主题：\(topic)", "读了 \(items.count) 篇" + (all.count > items.count ? "（\(ReviewPrompt.limitNote(all.count))）" : "")],
                         lead: ReviewLead.tag(topic, count: items.count, written: written, first: ReviewLead.zhCompact(dates.min() ?? ""), last: ReviewLead.zhCompact(dates.max() ?? "")), items)
        case .topic:
            let (found, sought) = try await search(texts, ask, keep, tell), remark = sought.remark, items = try items(Array(found.prefix(ReviewPrompt.maxTopicItems)), states)
            guard items.count >= 3 else { throw Nothing(items.isEmpty ? "资料库里没有找到跟「\(topic)」相关的内容。" : "资料库里跟「\(topic)」相关的内容只有\(items.count)篇，不够复盘。") }
            await tell("正在用\(items.count)篇写来龙去脉")
            let dates = items.map(\.date).filter { !$0.isEmpty }.sorted()
            let span = dates.isEmpty ? "日期不详" : "\(ReviewPrompt.fmtDate(dates[0])) 到 \(ReviewPrompt.fmtDate(dates[dates.count - 1]))"
            return draft(ReviewPrompt.topic(topic, items), prefix: "来龙去脉：", title: title, titled: ["检索的主题：\(topic)"],
                         facts: ["材料 \(items.count) 篇，时间跨度 \(ReviewLead.zhSpan(span))"] + (remark.isEmpty ? [] : [remark]),
                         lead: ReviewLead.topic(topic, count: items.count, span: span, written: written), seen: sought.sampled, items)
        case .claims:
            struct Sides: Codable { let old, new: [ReviewPrompt.Item]; let remark: String; let seen: [String] }
            let sides = try await keep("sides") {
                let result = topic.isEmpty ? nil : try await search(texts.filter(\.isSummarized), ask, keep, tell), (old, new) = claimed(result?.found ?? texts)
                return Sides(old: try items(old, states), new: try items(new, states), remark: result?.sought.remark ?? "", seen: result?.sought.sampled ?? [])
            }
            guard !sides.old.isEmpty else { throw Nothing("\(months)个月以前\(topic.isEmpty ? "" : "跟「\(topic)」相关、")写过小结的内容一篇都没有，没有可检验的判断。") }
            guard !sides.new.isEmpty else { throw Nothing(nothingNew) }
            // Before the first of two long questions, because an article may be gone after it.
            _ = try await keep.accounts(of: (sides.old + sides.new).map(\.id) + sides.seen, states)
            await tell("正在从\(sides.old.count)篇较早的内容里摘判断")
            let claims = ReviewPrompt.claims(in: try await ask(ReviewPrompt.extraction(sides.old, topic), 6000, 600), of: sides.old)
            guard !claims.isEmpty else { throw Nothing("较早的内容里没有摘出能检验的判断或预测。") }
            await tell("正在对照之后的\(sides.new.count)篇检验\(claims.count)条判断")
            let day = ReviewLead.zhCompact(cutoff.replacing("-", with: ""))
            return draft(ReviewPrompt.verdict(claims, sides.new, topic), prefix: "", title: title,
                         facts: ["判断取自 \(day) 以前的 \(sides.old.count) 篇，对照之后的 \(sides.new.count) 篇，共 \(claims.count) 条"] + (sides.remark.isEmpty ? [] : [sides.remark]),
                         lead: ReviewLead.claims(topic, cutoff: day, old: sides.old.count, new: sides.new.count, claims: claims.count, written: written), seen: sides.seen, sides.old + sides.new)
        }
    }

    /// The articles about the topic, the best ones first.
    private func search(_ texts: [LibraryText], _ ask: @escaping SpeechScript.Ask, _ keep: Keeper, _ tell: (String) async -> Void) async throws -> (found: [LibraryText], sought: TopicSearch.Sought) {
        await tell("正在看主题在资料库里怎么用")
        let sought = try await keep("sought") { try await TopicSearch.seek(topic, in: texts, now: begun, ask: ask) }
        await tell("正在检索\(texts.count)篇")
        let all = try await keep("candidates") { try TopicSearch.candidates(sought, in: texts) }
        await tell("正在判断\(all.count)篇的相关度")
        let good = try await TopicSearch.screen(topic, all, meaning: sought.meaning, ask: ask).filter { $0.relevance >= 2 }
        let known = Dictionary(texts.map { ($0.id, $0) }) { first, _ in first }
        return (good.compactMap { known[$0.id] }, sought)
    }

    /// Keeps what a step chose, so that the same questions follow after an interruption although the library went on.
    struct Keeper: Sendable {
        let library: LocalLibrary
        let desk: LocalLibrary.Desk

        func callAsFunction<Value: Codable & Sendable>(_ name: String, _ make: @Sendable () async throws -> Value) async throws -> Value {
            if let text = await library.answer(name, for: desk), let value = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)) { return value }
            let value = try await make()
            // Who stopped it wants nothing of it to stay.
            try Task.checkCancellation()
            try await library.store(String(decoding: JSONEncoder().encode(value), as: UTF8.self), as: name, for: desk)
            return value
        }

        func has(_ name: String) async -> Bool { await library.answer(name, for: desk) != nil }

        func accounts(of articles: [String], _ states: [String: LocalLibrary.State]) async throws -> Set<String> {
            try await self("accounts") { [library] in try await library.accounts(of: articles, states) }
        }
    }
}

extension Episodes {
    var states: [String: LocalLibrary.State] { session?.local?.store.states ?? [:] }

    public func outlook(_ review: Review) async -> Review.Outlook {
        guard let texts = try? await library.texts() else { return .init(articles: 0, questions: 0, problem: LocalLibrary.Problem.closed.localizedDescription) }
        let states = states
        return await Task.detached { review.outlook(texts, states) }.value
    }

    /// Puts a report on the list. It has its name from the beginning, so it is written once however often the work is interrupted.
    /// False when it is on the list already, or the list cannot be read now.
    @discardableResult public func start(_ review: Review) -> Bool { start(review, as: Review.newID) }

    func start(_ review: Review, as id: String) -> Bool {
        guard loadList() else { return false }
        // Two taps are one wish.
        guard !open.contains(where: { $0.work == .review(review) }) else { return false }
        add(id, title: review.title, work: .review(review))
        begin()
        return true
    }

    func write(_ review: Review, as job: Job) async throws -> String {
        let id = job.id, desk = job.desk, keep = Review.Keeper(library: library, desk: desk), client = try chosen()
        var written = try await library.entry(id).map { ($0.title, $0.rev) }
        if written == nil {
            let states = states, ask = ask(desk, client), texts = try await library.texts()
            step(id, "正在读资料库")
            var review = review
            review.begun = try await keep("begun") { .now }
            let draft: Review.Draft
            do {
                draft = try await keep("draft") { [review] in
                    try await review.draft(texts, states, ask: ask, keep: keep) { words in await self.step(id, words) }
                }
            } catch let error as Review.Nothing {
                await library.forgetAnswers(for: desk)
                throw error
            }
            // Now, because an article may be gone when the answer comes.
            let accounts = try await keep.accounts(of: draft.sources + draft.seen, states)
            step(id, "正在用\(draft.sources.count)篇写复盘")
            let (title, text) = review.kind == .claims ? ("", try await ask(draft.prompt, 8000, 1200)) : ReviewPrompt.splitTitle(try await ask(draft.prompt, 8000, 1200))
            let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Another try has to ask again.
            if answer.isEmpty { await library.forget(Episodes.question(draft.prompt, client), for: desk) }
            guard !answer.isEmpty else { throw ModelClient.Failure("模型没有写出内容，请重试。") }
            try Task.checkCancellation()
            // The person may have taken it off the list during the last answer.
            guard self.job(id)?.wish == job.wish else { throw Gone() }
            let facts = ["生成时间：" + Review.stamp(client.choice.model)] + (title.isEmpty ? [] : draft.titled) + draft.facts
            let body = [facts.map { "- " + $0 }.joined(separator: "\n"), draft.lead, answer, "## 出处\n\n" + draft.names.map { "- " + $0 }.joined(separator: "\n")].map(EpisodePrompt.contained).joined(separator: "\n\n")
            written = try await library.report(id, title: title.isEmpty ? draft.title : draft.prefix + title, body: body, summary: draft.lead, writer: client.choice.title, sources: draft.sources, accounts: accounts)
        }
        guard let written else { throw Gone() }
        rename(id, written.0)
        await library.forgetAnswers(for: desk)
        await session?.local?.changed(.init(kind: .doc, id: id), title: written.0, rev: written.1)
        return "已写好"
    }
}
