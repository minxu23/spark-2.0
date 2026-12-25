import Foundation
import Observation

/// Questions and answers about one article or about the whole library. Nothing is sent before the person presses 「发送」.
/// Every answer was paid for, so all of them stay on this phone until the person clears them.
@MainActor @Observable public final class Discussion {
    public enum Subject: Hashable, Sendable { case library, article(String)
        /// The articles with one tag.
        case tag(String)
    }

    public struct Source: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let number: Int
        public let title, about: String
    }

    public struct Turn: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public let question, answer: String
        /// The articles that the answer names.
        public let sources: [Source]
        /// How the answer is kept in a report.
        let cited: [DiscussPrompt.Source]
        /// What the person should know about it, such as that a long text was not sent whole.
        public let remark: String
        /// Whose words the model saw, also in articles that the answer does not name.
        var accounts = Set<String>()
        /// The model that answered, and its name with that of its provider.
        var model = "", writer = ""
    }

    private struct Saved: Codable {
        var turns: [Turn]
        var kept: Int
        /// The report that all kept ones are in.
        var report: String?
    }

    public nonisolated static let longest = DiscussPrompt.maxQuestionChars
    /// So many articles give their text to an answer, and so many their titles.
    public nonisolated static let mostTexts = DiscussPrompt.maxDocs, mostTitles = DiscussPrompt.listMax
    public let subject: Subject
    public private(set) var turns = [Turn]()
    /// So many of them are in the article, or in a report.
    public private(set) var kept = 0
    /// The question that is being answered.
    public private(set) var asking: String?
    public private(set) var isKeeping = false
    public private(set) var status = ""
    public private(set) var problem: String? { didSet { if problem != nil { news += 1 } } }
    /// Grows with every message, so that the page shows it.
    public private(set) var news = 0
    /// What the person is writing. A question without an answer stays here, also when its page was left.
    public var draft = ""
    /// The report that was made last.
    public private(set) var report: String?
    public var assistant: Assistant { episodes.assistant }
    public var isBusy: Bool { asking != nil || isKeeping }
    public var canKeep: Bool { !isBusy && kept < turns.count }

    @ObservationIgnored private let episodes: Episodes
    @ObservationIgnored private var work: Task<Bool, Never>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var keptIn: String?
    private var library: LocalLibrary { episodes.library }
    private var desk: LocalLibrary.Desk { .questions(subject) }
    /// The tag that the questions keep to, or nothing.
    private var topic: String { if case .tag(let tag) = subject { tag } else { "" } }

    init(_ subject: Subject, _ episodes: Episodes) { (self.subject, self.episodes) = (subject, episodes) }

    /// The conversation of an earlier day. What was kept in a report that is gone is not kept any more.
    public func load() async {
        await read()
        guard !isBusy, let id = keptIn, let entry = try? await library.entry(id) as LocalLibrary.Entry??, entry?.archived != false, !isBusy, keptIn == id else { return }
        (kept, keptIn, report, status) = (0, nil, nil, "")
    }

    private func read() async {
        guard !loaded else { return }
        let text = await library.answer("turns", for: desk)
        guard !loaded else { return }
        loaded = true
        if let text, let saved = try? JSONDecoder().decode(Saved.self, from: Data(text.utf8)) { (turns, kept, keptIn) = (saved.turns + turns, saved.kept, saved.report) }
    }

    /// False when it could not be written down. The answer is on the screen all the same.
    @discardableResult private func write() async -> Bool {
        guard let data = try? JSONEncoder().encode(Saved(turns: turns, kept: kept, report: keptIn)) else { return false }
        return (try? await library.keep(answer: String(decoding: data, as: UTF8.self), to: "turns", for: desk)) != nil
    }

    public func clear() async {
        guard !isBusy else { return }
        (turns, kept, status, problem, report, keptIn) = ([], 0, "", nil, nil, nil)
        await library.forgetAnswers(for: desk)
    }

    /// Goes on when the person leaves the page. True when there is an answer.
    @discardableResult
    public func ask(_ question: String) async -> Bool {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isBusy else { return false }
        guard question.count <= Self.longest else {
            problem = "问题不要超过 \(Self.longest) 字。"
            return false
        }
        guard turns.count < DiscussPrompt.maxSaveTurns else {
            problem = "一次对话最多 \(DiscussPrompt.maxSaveTurns) 轮。先存下来，再重新开始。"
            return false
        }
        (asking, problem, report, status) = (question, nil, nil, "正在回答…")
        episodes.asking += 1
        let task = Task {
            defer { episodes.asking -= 1 }
            await read()
            do {
                var turn = try await answer(question)
                // Earlier answers were a part of the question.
                turn.accounts.formUnion(turns.flatMap(\.accounts))
                turns.append(turn)
                if await !write() { problem = "回答没有存下来，离开前先复制。请检查剩余空间。" }
                (asking, status) = (nil, "")
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == question { draft = "" }
                return true
            } catch {
                (asking, status, problem) = (nil, "", Task.isCancelled ? nil : (error as? ModelClient.Interrupted).map { _ in "网络断了，没有收到回答。问题还在输入框里，连上后请再发一次。" } ?? Episodes.words(for: error))
                return false
            }
        }
        work = task
        return await task.value
    }

    public func stop() { work?.cancel() }

    private func answer(_ question: String) async throws -> Turn {
        let client = try episodes.chosen(), complete = episodes.ask(desk, client), history = turns.map { DiscussPrompt.Turn(q: $0.question, a: $0.answer) }
        switch subject {
        case .article(let id):
            guard let entry = try await library.entry(id), !entry.archived else { throw ModelClient.Failure("这篇已经不在资料库里。") }
            var (text, isShortened) = try await library.readable(id)
            let isPaper = entry.isPaper
            if isPaper { text = Paper.beforeReferences(text) }
            guard !text.isEmpty else { throw ModelClient.Failure("这篇还没有正文，没法追问。") }
            let part = String(text.prefix(isPaper ? Paper.most : EpisodePrompt.most)), accounts = try await library.accounts(of: [id] + (entry.sources ?? []), [:])
            let answer = try await complete(FollowUp.prompt(title: entry.title, text: part, question: question, history: history, isPaper: isPaper), 3000, 600)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Turn(question: question, answer: answer.isEmpty ? FollowUp.nothing : answer, sources: [], cited: [],
                        remark: part.count < text.count ? "这篇太长，只把前 \(max(1, part.count * 100 / text.count))% 交给了模型。" : isShortened ? "用到的原文里，太长的只把前面一部分交给了模型。" : "",
                        accounts: accounts, model: client.choice.model, writer: client.choice.title)
        case .library, .tag:
            // Before anything is paid for.
            let states = episodes.states, all = try await library.texts(), texts = topic.isEmpty ? all : Topics.on(topic, all, states)
            guard topic.isEmpty || !texts.isEmpty else { throw ModelClient.Failure("「\(topic)」这个主题下已经没有文章。") }
            status = "正在想检索词…"
            let raw = try await complete(DiscussPrompt.queryPrompt(question: question, history: history, today: LibraryText.day(.now)), 300, 180)
            let reply = DiscussPrompt.parseReply(raw, question: question)
            let span = reply.start.isEmpty ? nil : LibraryQuestions.Span(start: reply.start, end: reply.end)
            var found = [LibraryQuestions.Found](), total: Int?
            if reply.full {
                let listed = await Task.detached { LibraryQuestions.list(texts, states, reply.terms, span) }.value
                if !listed.found.isEmpty { (found, total) = (listed.found, listed.total) }
            }
            if found.isEmpty {
                status = "正在资料库里找相关内容\(DiscussPrompt.dateSpan(reply.start, reply.end))…"
                found = try await LibraryQuestions.search(texts, states, reply.terms, span)
            }
            if !topic.isEmpty, total == nil, found.count < DiscussPrompt.tagMinDocs {
                // Few of them hold the words, but all are about the topic. The newest ones help out with their summaries.
                let texts = texts, chosen = found
                found = await Task.detached { LibraryQuestions.filled(chosen, from: texts, span) }.value
            }
            try Task.checkCancellation()
            guard !found.isEmpty else { return Turn(question: question, answer: DiscussPrompt.notFound, sources: [], cited: [], remark: "找的是：" + reply.terms.joined(separator: "、")) }
            status = "正在用 \(found.count) 篇材料写回答…"
            let materials = found.map(\.material), accounts = try await library.accounts(of: found.map(\.source.path), states)
            let prompt = if let total { DiscussPrompt.listPrompt(question: question, history: history, materials: materials, total: total, tag: topic, style: ReviewPrompt.style) } else {
                DiscussPrompt.answerPrompt(question: question, history: history, materials: materials, tag: topic, style: ReviewPrompt.style)
            }
            let answer = try await complete(prompt, total == nil ? 4000 : DiscussPrompt.listMaxTokens, 600)
            let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw ModelClient.Failure("模型没有写出内容，请重试。") }
            let cited = LibraryQuestions.cited(text, found)
            return Turn(question: question, answer: text, sources: cited.map { Source(id: $0.path, number: $0.n, title: $0.title, about: ($0.source == $0.kind ? [$0.kind, $0.date] : [$0.source, $0.kind, $0.date]).joined(separator: " · ")) },
                        cited: cited, remark: "", accounts: accounts, model: client.choice.model, writer: client.choice.title)
        }
    }

    /// Puts the answers at the end of the article, or makes a report of the conversation.
    public func keep() async {
        guard canKeep else { return }
        (isKeeping, problem) = (true, nil)
        defer { isKeeping = false }
        let count = turns.count, local = episodes.session?.local
        do {
            switch subject {
            case .article(let id):
                guard let new = try await library.append(turns[kept...].map { .init(q: $0.question, a: $0.answer) }, to: id, accounts: Set(turns[kept...].flatMap(\.accounts))) else { throw ModelClient.Failure("这篇已经不在资料库里。") }
                await local?.changed(.init(kind: .doc, id: id), title: new.title, rev: new.rev)
                status = "已存进本文末尾的「追问」。"
            case .library, .tag:
                var models = Set<String>()
                let model = turns.map(\.model).filter { !$0.isEmpty && models.insert($0).inserted }.joined(separator: "、")
                let made = DiscussPrompt.document(turns: turns.map { .init(q: $0.question, a: $0.answer, sources: $0.cited) }, tag: topic,
                                                  generated: Review.stamp(model.isEmpty ? "模型" : model))
                var known = Set<String>()
                // The same conversation again is the same report, also when the app ended before it knew that it was kept.
                var id = "report-" + turns[count - 1].id.uuidString.lowercased()
                // Unless the person threw that one away.
                if try await library.entry(id)?.archived == true { id = Review.newID }
                let body = made.meta.map { "- " + $0 }.joined(separator: "\n") + "\n\n" + made.body
                let new = try await library.report(id, title: made.title, body: body, summary: ArticleText.plain(turns[0].answer).replacing(/\s+/, with: " "), writer: turns.last { !$0.writer.isEmpty }?.writer ?? "",
                                                   sources: turns.flatMap(\.sources).map(\.id).filter { known.insert($0).inserted }, accounts: Set(turns.flatMap(\.accounts)))
                await local?.changed(.init(kind: .doc, id: id), title: new.title, rev: new.rev)
                (status, report, keptIn) = ("已存成一篇复盘。", id, id)
            }
            kept = count
            news += 1
            await write()
        } catch { problem = "没有存上：" + Episodes.words(for: error) }
    }

    /// An article or a report by its name, to open it.
    public func page(_ id: String, title: String) -> ReaderPage? { episodes.session?.local?.page(kind: .doc, id: id, title: title, updated: 0) }
}

extension Episodes {
    static func words(for error: any Error) -> String { interruption(error) ?? message(error) }

    /// One conversation for each article and one for the library, also after its page was left.
    public func discussion(_ subject: Discussion.Subject) -> Discussion {
        if let known = discussions[subject] { return known }
        let new = Discussion(subject, self)
        discussions[subject] = new
        return new
    }
}

extension LocalLibrary {
    /// What a question about an article is answered from: all that it says, every sentence once. For a report also the articles that it was made of.
    /// Shortened when not all of those went in.
    func readable(_ id: String) throws -> (text: String, isShortened: Bool) {
        guard let entry = try entry(id) else { return ("", false) }
        let own = ArticleTranslation.original(try LibraryText(entry, in: folder(id)).whole(.max) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sources = entry.sources, !sources.isEmpty, !own.isEmpty else { return (own, false) }
        let each = ReviewPrompt.share(of: sources.count)
        var isShortened = false
        let originals = try sources.compactMap { id -> String? in
            guard let entry = try self.entry(id), !entry.archived, let (summary, text) = try LibraryText(entry, in: folder(id)).parts() else { return nil }
            let all = [summary, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            if all.count > each { isShortened = true }
            return "《\(entry.title)》\n" + ReviewPrompt.cut(all, each)
        }
        return (own + (originals.isEmpty ? "" : "\n\n===== 原文 =====\n" + originals.joined(separator: "\n\n")), isShortened)
    }
}
