import Foundation
import SparkMobile

/// One question of a long report to a model, with the most the model may answer. Tests put their own in its place.
typealias LongReportAsk = @MainActor (_ target: ModelConnection, _ prompt: String, _ most: Int) async throws -> String

/// The long report of 复盘: its articles are found by topic or chosen by hand, and it is written section by section.
extension Workspace {
    /// What may go to a model, of the things that are not reports themselves.
    private var longReportArticles: [Article] {
        articles.filter { !["报告", "简报"].contains($0.kind) && !isFolded($0) && ReviewPermission.forArticle($0, localLibrary: true) == .modelAllowed }
    }

    /// The summary, the text and what was noted in it.
    func longReportText(_ article: Article) -> String {
        let body = article.sections.joined(separator: "\n")
        let marks = extracts(article).map { "- " + $0.text + ($0.comment.isEmpty ? "" : "（批注：\($0.comment)）") }
        return [article.summary,
                marks.isEmpty ? "" : "我的划线和批注：\n" + marks.joined(separator: "\n"),
                article.remark.isEmpty ? "" : "备注：" + article.remark,
                body]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // MARK: Search

    func searchLongReport(_ draft: ReportDraft,
                          ask: @escaping LongReportAsk = { try await $0.piece($1, most: $2) }) {
        guard let jobs, let library = local, !jobs.review.pending, draft.picked.isEmpty, draft.stage == .choosing else { return }
        let topic = draft.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty else { return }
        let target = jobs.target(.summary)
        guard ReviewScope.Targets(planner: nil, response: target).isConfigured else {
            draft.error = "检索要用日常摘要模型，请先设置它和服务地址。"
            return
        }
        let usable = longReportArticles
        let articles = usable.map {
            TopicFinder.Article(id: $0.id, title: $0.title, kind: $0.kind, source: $0.source, day: $0.modified ?? $0.meta.collected, text: longReportText($0))
        }
        let sent = Set(usable.map(\.id))
        draft.error = ""
        draft.searching = true
        jobs.review.start("检索相关资料") { [weak self] in
            defer { draft.searching = false }
            do {
                let result = try await TopicFinder.find(topic, in: articles) { [weak self] prompt, most in
                    try await Self.asked(self, target, prompt, most: most, library: library.location, sent: sent, ask: ask)
                }
                try Task.checkCancellation()
                draft.found = result.hits
                draft.remark = result.remark
                draft.searched = topic
                draft.excluded = Set(result.hits.map(\.id)).subtracting(TopicFinder.taken(result.hits))
                draft.trail = result.trail
                // A focus that was typed or changed by hand stays. One that was made here goes with its topic, also
                // when no new one can be made.
                if draft.focus.trimmingCharacters(in: .whitespacesAndNewlines) == draft.autoFocus { (draft.focus, draft.autoFocus) = ("", "") }
                let now = draft.focus.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !result.hits.isEmpty, now.isEmpty else { return }
                let answer = try? await Self.asked(self, target, result.focus, most: 400, library: library.location, sent: sent, ask: ask)
                // The field can be typed into while the model writes.
                guard let made = answer?.trimmingCharacters(in: .whitespacesAndNewlines), !made.isEmpty, !Task.isCancelled,
                      draft.focus.trimmingCharacters(in: .whitespacesAndNewlines) == now else { return }
                (draft.focus, draft.autoFocus) = (made, made)
            } catch {
                guard !Task.isCancelled else { return }
                draft.error = Self.longReportProblem(error)
            }
        }
    }

    /// Asks only while the library, the model and the permission of the articles are as they were.
    @MainActor private static func asked(_ workspace: Workspace?, _ target: ModelConnection, _ prompt: String, most: Int,
                                         library: LibraryLocation, sent: Set<String>, ask: LongReportAsk) async throws -> String {
        try Task.checkCancellation()
        guard let workspace, workspace.local?.location == library, workspace.jobs?.target(.summary) == target,
              sent.isSubset(of: Set(workspace.longReportArticles.map(\.id))) else { throw LibraryIssue.changed }
        return try await ask(target, prompt, most)
    }

    private static func longReportProblem(_ error: any Error) -> String {
        if error is LibraryIssue { return "资料、权限或模型已变化，请重新检索。" }
        return (error as? LibraryWriter.Failure)?.errorDescription ?? (error as? LongReport.Problem)?.message ?? "没有写成，请检查模型和服务连接。"
    }

    // MARK: Cost

    /// How often the models are asked and about what that costs.
    func longReportCost(_ draft: ReportDraft, _ articles: [Article]) -> String {
        longReportCost(articles.map { longReportText($0).count }, depth: draft.depth)
    }

    func longReportCost(_ lengths: [Int], depth: LongReport.Depth) -> String {
        guard let jobs else { return "" }
        let small = jobs.target(.summary), large = jobs.target(.report)
        if small.model.isEmpty || large.model.isEmpty { return "还没有设置日常摘要模型和报告模型" }
        let estimate = LongReport.estimate(lengths, depth: depth, smallRoom: small.longRoom, largeRoom: large.longRoom)
        let book = try? ModelUsage.store.read()
        func cost(_ target: ModelConnection, _ input: Int, _ output: Int) -> Decimal? {
            if target.provider == .local { return 0 }
            return (book?.rates[ModelUsage.key(target)] ?? ModelUsage.reference(target))?.charge(input, output)
        }
        var money = "费用未知，这个模型没有单价"
        if let one = cost(small, estimate.cardInput, estimate.cardOutput), // Many of the large models think before they write, and that is paid for too. A real run wrote 1.7 times the estimate.
           let other = cost(large, estimate.writeInput, estimate.writeOutput * 17 / 10) {
            let sum = NSDecimalNumber(decimal: one + other).doubleValue
            money = sum == 0 ? "本机模型，不花钱" : "大约" + (sum < 0.01 ? "不到0.01" : String(format: "%.2f", sum)) + "美元"
        }
        let weak = small.provider == .local || ["haiku", "mini", "flash", "nano", "lite"].contains { small.model.lowercased().split { !$0.isLetter }.map(String.init).contains($0) }
        return "预计调用约\(estimate.calls)次，\(money)。摘要卡用\(small.description)，成文和核对出处用\(large.description)"
            + (weak ? "。摘要卡用的是小模型，容易把意思说反或写错年份，重要的报告建议在模型设置里换大一些的" : "")
    }

    // MARK: Writing

    func writeLongReport(_ draft: ReportDraft,
                         ask model: @escaping LongReportAsk = { try await $0.piece($1, most: $2) }) {
        guard let jobs, let library = local, !jobs.review.pending, !draft.saving else { return }
        let again = draft.stage == .draft
        let materials = reportMaterials(draft)
        // Written once more, a report keeps its articles.
        let ids = again ? draft.used.map(\.id) : materials.items.map(\.id).filter { !draft.excluded.contains($0) }
        let known = Dictionary(articles.map { ($0.id, $0) }) { first, _ in first }
        let chosen = ids.compactMap { known[$0] }
        draft.error = ""
        guard !chosen.isEmpty, chosen.count == ids.count, again || reportProblem(draft, materials) == nil else {
            draft.error = "有资料已不在资料库，请重新选择。"
            return
        }
        let small = jobs.target(.summary), large = jobs.target(.report)
        let route = ReviewScope.Targets(planner: small, response: large)
        guard route.isConfigured else {
            draft.error = "请检查日常摘要模型、报告模型和服务地址。"
            return
        }
        let subject = draft.subject
        let question = "洞察长报告：" + subject + draft.focus + draft.depth.rawValue
        let approval: @MainActor () -> ReviewScope.Confirmation? = { [weak self] in
            guard let self, let jobs = self.jobs, (try? LibraryLocation(library.location.folder)) == library.location,
                  let now = try? ReviewReport.materials(ids: ids, in: self.articles, excluding: nil), now.map(\.id) == ids else { return nil }
            return .init(generation: library.generation, selection: Set(ids),
                         materials: now.map { .init($0, localLibrary: true, excerpts: self.extracts($0)) },
                         targets: .init(planner: jobs.target(.summary), response: jobs.target(.report)),
                         question: question, previous: nil, history: "", limit: LongReport.mostMaterials)
        }
        guard let approved = approval(), !route.usesCloud || approved.canSend else {
            draft.error = "资料、权限或模型已变化，请重新选择。"
            return
        }
        let texts = chosen.map { article in
            LongReport.Material(id: article.id, title: article.title,
                                day: (article.modified ?? article.meta.collected).map { $0.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) } ?? "",
                                text: longReportText(article))
        }
        let focus = [subject, draft.focus.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: "。")
        let depth = draft.depth
        var method: [String] = []
        if draft.picked.isEmpty, let trail = draft.trail {
            method = trail.lines(used: Set(ids), allowed: Set(longReportArticles.map(\.id)))
        } else {
            method = ["资料由手动选择，共\(ids.count)篇。"]
        }
        method += ["", "摘要卡用\(small.description)，成文和核对出处用\(large.description)。"]
        let earlier = (used: draft.used, title: draft.title, text: draft.text, writer: draft.writer)
        draft.used = chosen.map { ($0.id, $0.title) }
        (draft.stage, draft.wrote) = (.running, true)
        draft.step = 1
        draft.detail = ""
        jobs.review.start("生成洞察长报告") { [weak self] in
            @MainActor func ask(_ target: ModelConnection, _ prompt: String, _ most: Int) async throws -> String {
                let request: @MainActor () async throws -> String = {
                    guard self != nil else { throw LibraryIssue.changed }
                    return try await model(target, prompt, most)
                }
                if route.usesCloud { return try await ReviewScope.send(approved, current: approval, request: request) }
                try Task.checkCancellation()
                guard approval() == approved else { throw LibraryIssue.changed }
                return try await request()
            }
            do {
                let result = try await LongReport.write(texts, focus: focus, about: subject, method: method, depth: depth, smallRoom: small.longRoom, largeRoom: large.longRoom,
                                                        maker: small.description + large.description,
                                                        cards: draft.cards,
                                                        small: { prompt, most, _ in try await ask(small, prompt, most) },
                                                        large: { prompt, most, _ in try await ask(large, prompt, most) }) { step in
                    switch step {
                    case let .cards(done, total): (draft.step, draft.detail) = (1, "\(done)/\(total)")
                    case .outline: (draft.step, draft.detail) = (2, "")
                    case let .writing(done, total): (draft.step, draft.detail) = (3, "\(done + 1)/\(total)")
                    case let .checking(done, total): (draft.step, draft.detail) = (3, "核对出处 \(done + 1)/\(total)")
                    }
                }
                guard self?.local?.location == library.location else { throw LibraryIssue.changed }
                let text = ReviewWriting.cited(result.body, count: texts.count).trimmingCharacters(in: .whitespacesAndNewlines)
                draft.text = text
                draft.title = draft.title(result.title)
                draft.writer = large.model
                draft.stage = .draft
            } catch {
                (draft.used, draft.title, draft.text, draft.writer) = earlier
                draft.stage = again ? .draft : .choosing
                guard !Task.isCancelled else { return }
                draft.error = Self.longReportProblem(error)
            }
        }
    }
}

extension ModelConnection {
    /// One part of a long report, or of its search. A model that thinks first spends the same limit on it, so it is
    /// told not to, and an answer that was cut off is never taken for a whole one. `research` does neither.
    func piece(_ prompt: String, most: Int,
               send: ((URLRequest) async throws -> (Data, Int))? = nil,
               credentials: ((ModelService) throws -> String)? = nil) async throws -> String {
        if provider == .local { return try await LocalTasks.ask(prompt, context: "", model: model, long: true) }
        let name = provider.rawValue + "/" + model
        var limit = most, quiet = provider != .compatible, grown = false, repeated = false
        if quiet, await AlwaysThinking.shared.contains(name) { quiet = false; limit = max(limit, 20_000) }
        while true {
            try Task.checkCancellation()
            var request = try provider.request(model: model, prompt: prompt, token: credentials?(provider) ?? checkedSecret(),
                                               maxTokens: limit, base: base, limit: longRoom, timeout: 600)
            if quiet, let data = request.httpBody, var body = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if provider == .router { body["reasoning"] = ["effort": "none"] } else { body["thinking"] = ["type": "disabled"] }
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let data: Data, status: Int
            do {
                if let send { (data, status) = try await send(request) }
                else { (data, status) = try await ModelUsage.perform(self, request: request, send: Self.send) }
            } catch let lost as URLError where !repeated && lost.code != .cancelled {
                repeated = true
                continue
            }
            // Some models always think, and then there has to be room for it.
            if quiet, status == 400 || status == 422 {
                // Kept for the rest of this run of the app, so that the refusal is met once and not for every part.
                if String(decoding: data.prefix(2000), as: UTF8.self).lowercased().contains("reasoning") { await AlwaysThinking.shared.insert(name) }
                quiet = false
                limit = max(limit, 20_000)
                continue
            }
            guard status == 200 else { throw Self.failure(status) }
            let value = try ForeignJSON.object(data) as? [String: Any]
            let reason = (value?["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String ?? value?["stop_reason"] as? String
            if reason == "length" || reason == "max_tokens" {
                guard !grown, limit < 20_000 else { throw LibraryWriter.Failure("模型的答复超过了长度上限，没有写完。请换一个模型再试。") }
                (grown, limit) = (true, 20_000)
                continue
            }
            return try provider.parse(data)
        }
    }
}

/// The models that have refused to be told not to think.
private actor AlwaysThinking {
    static let shared = AlwaysThinking()
    private var names: Set<String> = []
    func contains(_ name: String) -> Bool { names.contains(name) }
    func insert(_ name: String) { names.insert(name) }
}
