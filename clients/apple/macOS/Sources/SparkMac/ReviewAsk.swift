import Foundation

/// A question to the library before it is sent, with the materials that would go along.
@MainActor @Observable final class ReviewAsk {
    enum Scope: String, CaseIterable {
        case all = "全部资料", recent = "近 30 天", noted = "有笔记的文章", chosen = "本次复盘"
    }

    static let most = 8

    private(set) var scope = Scope.all
    /// The question that the materials were looked up for.
    fileprivate(set) var question = ""
    fileprivate(set) var found = [String]()
    fileprivate(set) var reasons = [String: String]()
    fileprivate(set) var searching = false
    var excluded = Set<String>()
    /// Goes on from the open answer.
    var continues = false
    /// A cloud model gets the earlier answers only when the person says so.
    var sendsHistory = false
    @ObservationIgnored fileprivate var search: Task<Void, Never>?

    func open(_ scope: Scope) {
        search?.cancel()
        searching = false
        self.scope = scope
        question = ""
        found = []
        reasons = [:]
        excluded = []
        sendsHistory = false
    }
}

extension Workspace {
    /// All materials of the question, also those that are taken out of it.
    var askMaterials: [Article] {
        guard let ask = jobs?.review.ask else { return [] }
        if ask.scope == .chosen { return selectedMaterials }
        let wanted = Set(ask.found)
        let known = Dictionary(articles.filter { wanted.contains($0.id) }.map { ($0.id, $0) }) { first, _ in first }
        return ask.found.compactMap { known[$0] }
    }

    /// What goes along when the question is sent.
    var askSelection: [Article] {
        guard let ask = jobs?.review.ask else { return [] }
        return askMaterials.filter { !ask.excluded.contains($0.id) && ReviewPermission.forArticle($0, localLibrary: true) != .readOnly }
    }

    /// Whether the list below the question was made for this question.
    var askIsReady: Bool {
        guard let jobs else { return false }
        let ask = jobs.review.ask
        return !ask.searching && (ask.scope == .chosen || ask.question == jobs.question.trimmingCharacters(in: .whitespacesAndNewlines) && !ask.question.isEmpty)
    }

    /// Opens the page of the question with the materials chosen on the shelf.
    func askAboutSelection() {
        guard let jobs else { return show(.ask) }
        if !jobs.review.pending {
            jobs.review.ask.open(.chosen)
            jobs.review.ask.continues = false
            jobs.activeTurn = nil
            jobs.answer = ""
        }
        show(.ask)
    }

    func newQuestion() {
        guard let jobs, !jobs.review.pending else { return }
        jobs.answer = ""
        jobs.question = ""
        jobs.sources = []
        jobs.activeTurn = nil
        jobs.review.failure = ""
        jobs.review.ask.continues = false
        jobs.review.ask.open(selection.isEmpty ? .all : .chosen)
    }

    func open(_ turn: ReviewTurn) {
        guard let jobs, !jobs.review.pending else { return }
        let known = Dictionary(articles.map { ($0.id, $0) }) { first, _ in first }
        jobs.activeTurn = turn.id
        jobs.answer = turn.text
        jobs.sources = turn.sources.compactMap { known[$0] }
        jobs.question = ""
        jobs.review.failure = ""
        show(.ask)
    }

    /// Looks up what a question could be answered from, and shows it. Nothing leaves this Mac here.
    func ask(in scope: ReviewAsk.Scope? = nil, continuing: Bool = false, relationIndex: ContentRelationIndex) {
        guard let jobs, !jobs.review.pending else { return }
        let ask = jobs.review.ask, question = jobs.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = continuing ? jobs.turns.first { $0.id == jobs.activeTurn } : nil
        ask.open(scope ?? ask.scope)
        ask.continues = parent != nil
        jobs.review.failure = ""
        guard !question.isEmpty else { return }
        ask.question = question
        jobs.answer = ""
        if parent == nil { jobs.activeTurn = nil }
        show(.ask)
        guard ask.scope != .chosen else { return }
        let since = Date.now.addingTimeInterval(-30 * 86_400)
        let pool = articles.filter { article in
            guard !isFolded(article), ReviewPermission.forArticle(article, localLibrary: true) != .readOnly else { return false }
            return switch ask.scope {
            case .recent: (BriefScope.arrival(article) ?? .distantPast) >= since
            case .noted: noted(article)
            default: true
            }
        }
        // Without the articles of the earlier answer it could not be sent along.
        let earlier = (parent?.sources ?? []).filter { id in pool.contains { $0.id == id } }
        ask.searching = true
        ask.search = Task {
            do {
                let result = try await ReviewAgent.retrieve(question, workspace: self, selected: [], discover: jobs.discoversRelated,
                                                            includeSelection: false, relationIndex: relationIndex, pool: pool)
                try Task.checkCancellation()
                let allowed = Set(pool.map(\.id))
                ask.found = Array(orderedUnique(earlier + result.items.map(\.id).filter(allowed.contains)).prefix(ReviewAsk.most))
                ask.reasons = result.reasons
            } catch {
                guard !Task.isCancelled else { return }
                jobs.review.failure = "资料库已更新，请重新查找。"
            }
            ask.searching = false
        }
    }

    /// What a cloud model would get. Made again before every request, and any difference stops the work.
    private func approval(_ ids: [String], question: String, parent: UUID?, route: ReviewScope.Targets) -> ReviewScope.Confirmation? {
        guard let library = local, let jobs, (try? LibraryLocation(library.location.folder)) == library.location else { return nil }
        let known = Dictionary(articles.map { ($0.id, $0) }) { first, _ in first }
        let chosen = ids.compactMap { known[$0] }
        guard chosen.count == ids.count else { return nil }
        let turn = parent.flatMap { id in jobs.turns.first { $0.id == id } }
        guard (parent == nil) == (turn == nil), let history = ReviewScope.history(from: turn, in: jobs.turns, allowed: Set(ids)) else { return nil }
        return .init(generation: library.generation, selection: Set(ids),
                     materials: chosen.map { .init($0, localLibrary: true, excerpts: extracts($0)) },
                     targets: route, question: question, previous: parent, history: history)
    }

    /// The earlier answers that can go along with the chosen materials.
    var askHistory: String? {
        guard let jobs, jobs.review.ask.continues, let turn = jobs.turns.first(where: { $0.id == jobs.activeTurn }) else { return nil }
        return ReviewScope.history(from: turn, in: jobs.turns, allowed: Set(askSelection.map(\.id)))
    }

    private func localAskHistory(from parent: UUID?, in turns: [ReviewTurn]) -> String? {
        guard let parent else { return "" }
        guard let turn = turns.first(where: { $0.id == parent }) else { return nil }
        let allowed = Set(articles.filter {
            ReviewPermission.forArticle($0, localLibrary: true) != .readOnly
        }.map(\.id))
        return ReviewScope.history(from: turn, in: turns, allowed: allowed)
    }

    /// Why the question cannot go to the model as it stands.
    func askProblem(_ route: ReviewScope.Targets) -> String? {
        let chosen = askSelection
        if chosen.isEmpty { return askMaterials.isEmpty ? nil : "请至少保留一篇资料。" }
        if chosen.count > ReviewAsk.most { return "一次最多 \(ReviewAsk.most) 篇，请再去掉 \(chosen.count - ReviewAsk.most) 篇。" }
        if route.usesCloud, chosen.contains(where: { ReviewPermission.forArticle($0, localLibrary: true) != .modelAllowed }) { return "有资料只能在本机使用。" }
        return nil
    }

    /// Asks the model, or without one lists what the materials say.
    func sendQuestion(deepResearch: Bool = false, model: Bool = true, relationIndex: ContentRelationIndex) {
        guard let jobs, let generation = local?.generation, !jobs.review.pending, askIsReady else { return }
        let review = jobs.review, ask = review.ask
        let question = jobs.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = askSelection, ids = chosen.map(\.id)
        let route = ReviewScope.Targets.review(in: jobs, deepResearch: deepResearch)
        guard !question.isEmpty, !ids.isEmpty, !model || route.isConfigured && askProblem(route) == nil else { return }
        let earlier = model && ask.continues ? jobs.turns.first { $0.id == jobs.activeTurn } : nil
        let parent = route.usesCloud && !(ask.sendsHistory && askHistory != nil) ? nil : earlier?.id
        let approved = model && route.usesCloud ? approval(ids, question: question, parent: parent, route: route) : nil
        guard !(model && route.usesCloud) || approved?.canSend == true else {
            review.failure = "资料或模型已变化，请核对后重新发送。"
            return
        }
        guard let history = approved?.history ?? localAskHistory(from: parent, in: jobs.turns) else {
            review.failure = "历史资料的权限已变化，请重新发起问答。"
            return
        }
        let prompt = question + (history.isEmpty ? "" : "\n历史对话（仅供理解问题）\n" + history)
        let reasons = ask.scope == .chosen ? [:] : ask.reasons.filter { ids.contains($0.key) }
        review.failure = ""
        review.start(model ? "读取资料" : "摘录资料") { [weak self] in
            guard let self else { return }
            do {
                var paragraphs = [String: Int](), references = [String: EvidenceAnchor]()
                let answer: (String, [Article])
                if model {
                    @MainActor func send(_ target: ModelConnection, _ question: String, _ context: String) async throws -> String {
                        if let approved {
                            return try await ReviewScope.send(approved) {
                                self.approval(ids, question: approved.question, parent: parent, route: .review(in: jobs, deepResearch: deepResearch))
                            } request: { try await target.ask(question, context: context) }
                        }
                        try Task.checkCancellation()
                        guard !route.usesCloud, route == .review(in: jobs, deepResearch: deepResearch),
                              generation == self.local?.generation,
                              self.localAskHistory(from: parent, in: jobs.turns) == history else { throw LibraryIssue.changed }
                        return try await target.ask(question, context: context)
                    }
                    answer = try await ReviewAgent.answer(prompt, workspace: self, selection: chosen, discoverLocally: false,
                        relationIndex: relationIndex, usesCloud: route.usesCloud, deepResearch: deepResearch,
                        plan: { try await send(route.planner ?? route.response, $0, $1) },
                        evidence: { paragraphs = $0 }, references: { references = $0 }, progress: { review.step = $0 }) {
                            try await send(route.response, $0, $1)
                        }
                } else {
                    answer = (chosen.enumerated().map { index, item in
                        "[\(index + 1)] " + (item.summary.isEmpty ? String((item.sections.first ?? item.title).prefix(200)) : item.summary)
                    }.joined(separator: "\n\n"), chosen)
                }
                try Task.checkCancellation()
                guard self.local?.generation == generation else { throw LibraryIssue.changed }
                var anchors = [String: EvidenceAnchor]()
                for article in answer.1 where !model || paragraphs[article.id] != nil {
                    let block = paragraphs[article.id] ?? article.sections.firstIndex { $0.localizedCaseInsensitiveContains(question) } ?? 0
                    anchors[article.id] = EvidenceAnchor(article, block: block)
                }
                let turn = ReviewTurn(text: question + "\n\n" + answer.0, sources: answer.1.map(\.id), parent: parent, paragraphs: paragraphs,
                                      anchors: anchors, references: references, question: question, relationReasons: reasons.isEmpty ? nil : reasons)
                jobs.sources = answer.1
                jobs.answer = turn.text
                jobs.activeTurn = turn.id
                jobs.turns = Array(([turn] + jobs.turns).prefix(30))
                // The box below the answer begins empty. Anything typed meanwhile stays.
                if jobs.question.trimmingCharacters(in: .whitespacesAndNewlines) == question { jobs.question = "" }
            } catch {
                guard !Task.isCancelled else { return }
                review.failure = error is LibraryIssue ? "资料库已更新，请重新发送。" :
                    (error as? LibraryWriter.Failure)?.errorDescription ?? (route.usesCloud ? "没有得到回答，请检查网络、服务和模型。" : "没有得到回答，请检查 Ollama 和模型名称。")
            }
        }
    }

    /// Back to the materials of the open answer.
    func reviseQuestion() {
        guard let jobs, !jobs.review.pending, let turn = jobs.turns.first(where: { $0.id == jobs.activeTurn }) else { return }
        let ask = jobs.review.ask
        ask.open(.all)
        ask.found = turn.sources
        ask.reasons = turn.relationReasons ?? [:]
        jobs.question = turn.dialogue.question ?? ""
        ask.question = jobs.question.trimmingCharacters(in: .whitespacesAndNewlines)
        jobs.answer = ""
        jobs.activeTurn = turn.parent
        ask.continues = turn.parent != nil && jobs.turns.contains { $0.id == turn.parent }
    }
}
