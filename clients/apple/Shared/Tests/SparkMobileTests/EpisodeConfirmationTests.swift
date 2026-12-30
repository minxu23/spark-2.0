import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor @Suite final class EpisodeConfirmationTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-consent-" + UUID().uuidString)
    private let feed = Feed(title: "测试周刊", kind: "信息", address: "https://feed.invalid/test", start: 2)
    private let choice = ModelChoice(provider: .compatible, model: "synthetic", base: "https://model.invalid/v1")
    private let wire = Wire()

    deinit { try? FileManager.default.removeItem(at: root) }

    @MainActor private final class Wire {
        var requests = [URLRequest]()
        var first: (@MainActor () async throws -> Void)?
        var truncate = false
        var prompts = [String]()
        var response: ((String) throws -> String)?

        func answer(_ request: URLRequest) async throws -> (data: Data, status: Int) {
            requests.append(request)
            if requests.count == 1 {
                let action = first
                first = nil
                try await action?()
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            let prompt = (body?["messages"] as? [[String: String]])?.first?["content"] ?? ""
            prompts.append(prompt)
            let answer = try response?(prompt) ?? "TLDR: 合成小结\n- 合成要点"
            let reason = truncate && requests.count == 1 ? "length" : "stop"
            let result: [String: Any] = ["choices": [["finish_reason": reason, "message": ["content": answer]]],
                                         "usage": ["cost": 0.01]]
            return (try JSONSerialization.data(withJSONObject: result), 200)
        }
    }

    private func fixture() async throws -> (MobileSession, Episodes, [Episodes.SubscriptionItem]) {
        let library = LocalLibrary(root.appending(path: "Local"))
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: library,
                                    readPage: { _ in throw URLError(.notConnectedToInternet) },
                                    loadFeed: { _ in throw URLError(.notConnectedToInternet) },
                                    keys: Keys(), askModel: { [wire] in try await wire.answer($0) }, send: FakeService().send)
        session.openLibrary()
        session.showsLocal = true
        session.spending.open(library.root)
        session.spending.turn(on: true)
        let subscriptions = try #require(session.subscriptions), episodes = try #require(session.episodes)
        try #require(subscriptions.open() && subscriptions.save(feed))
        try #require(episodes.assistant.save(choice, key: "test-only") == nil)
        var picks = [Episodes.SubscriptionItem]()
        for title in ["甲篇", "乙篇"] {
            var item = FeedItem()
            (item.title, item.key, item.text) = (title, title, String(repeating: title + "合成文字。", count: 100))
            let id = try #require(try await library.take(item, of: feed, at: .now))
            try #require(try await library.feed(of: id) == feed.id)
            let row = ShelfItem(kind: .doc, id: id, title: title, rev: 1, updated: 0, source: feed.title)
            picks.append(.init(row, from: .init(feed)))
        }
        return (session, episodes, picks)
    }

    @Test(arguments: ["model", "endpoint", "key", "revision", "sameRevision", "budget", "off", "duplicate", "paused", "library"])
    func changedSecondItemNeverLeavesThePhone(_ change: String) async throws {
        let (session, episodes, picks) = try await fixture()
        let plan = try #require(await episodes.subscriptionPlan(picks))
        let second = picks[1].item.id
        wire.first = { [choice, feed] in
            switch change {
            case "model":
                _ = episodes.assistant.setBriefModel(choice.model, for: choice.provider)
                _ = episodes.assistant.save(.init(provider: choice.provider, model: "other", base: choice.base), key: "")
                #expect(episodes.assistant.briefChoice == choice)
            case "endpoint":
                _ = episodes.assistant.save(.init(provider: choice.provider, model: choice.model, base: "https://other.invalid/v1"), key: "test-only")
            case "key":
                _ = episodes.assistant.save(choice, key: "replacement")
            case "revision":
                _ = try await episodes.library.amend(second, over: 1, text: String(repeating: "已修改。", count: 200))
            case "sameRevision":
                let body = await episodes.library.folder(second).appending(path: "body-1.md")
                try Data(String(repeating: "改稿。", count: 200).utf8).write(to: body)
            case "budget": session.spending.set(limit: 2)
            case "off": session.spending.turn(on: false)
            case "duplicate": session.subscriptions?.save(Feed(title: feed.title, kind: feed.kind, address: "https://other.invalid/feed", start: 2))
            case "paused": session.subscriptions?.setPaused(feed.id, true)
            default: session.showService()
            }
        }
        let started = await episodes.startSubscription(plan, selection: picks, choice: choice, dailyLimit: session.spending.limit)
        try #require(started)
        await episodes.finished()
        #expect(wire.requests.count == 1)
        #expect(episodes.job(second)?.needsConfirmation == true)
        #expect(episodes.job(second)?.paid == nil)
        #expect(abs(session.spending.spent() - 0.01) < 0.000001)
        episodes.retry(second)
        await episodes.finished()
        #expect(wire.requests.count == 1)
        #expect(episodes.job(second)?.state == .failed)
    }

    @Test func changedWhileReviewingAndMismatchedFeedAreRejected() async throws {
        let (session, episodes, picks) = try await fixture()
        let plan = try #require(await episodes.subscriptionPlan(picks))
        let other = Feed(title: "其他", kind: feed.kind, address: "https://other.invalid/feed", start: 1)
        session.subscriptions?.save(other)
        let original = picks[0].item
        let row = ShelfItem(kind: .doc, id: original.id, title: original.title, rev: original.rev, updated: 0, source: other.title)
        #expect(await episodes.subscriptionPlan([.init(row, from: .init(other))]) == nil)
        let limit = session.spending.limit
        session.spending.set(limit: 2)
        #expect(await episodes.startSubscription(plan, selection: picks, choice: choice, dailyLimit: limit) == false)
        session.spending.set(limit: limit)
        _ = try await episodes.library.amend(row.id, over: 1, text: String(repeating: "新稿。", count: 200))
        #expect(await episodes.startSubscription(plan, selection: picks, choice: choice, dailyLimit: limit) == false)
        #expect(episodes.jobs.isEmpty && wire.requests.isEmpty)
    }

    @Test func truncatedReplyDoesNotAuthorizeAnotherPostAfterModelChange() async throws {
        let (session, episodes, picks) = try await fixture()
        defer { withExtendedLifetime(session) {} }
        let first = [picks[0]]
        let plan = try #require(await episodes.subscriptionPlan(first))
        wire.truncate = true
        wire.first = { [choice] in
            _ = episodes.assistant.save(.init(provider: choice.provider, model: "other", base: choice.base), key: "")
        }
        let started = await episodes.startSubscription(plan, selection: first, choice: choice, dailyLimit: session.spending.limit)
        try #require(started)
        await episodes.finished()
        #expect(wire.requests.count == 1)
        #expect(episodes.jobs.first?.needsConfirmation == true)
        #expect(episodes.jobs.first?.paid == 1)
    }

    @Test func insufficientReservationStopsBeforeTheFirstPost() async throws {
        let (session, episodes, picks) = try await fixture()
        let plan = try #require(await episodes.subscriptionPlan(picks))
        // The synthetic model uses the unknown-price fallback, over $0.10 for 4000 output tokens.
        try #require(session.spending.set(limit: 0.1))
        let started = await episodes.startSubscription(plan, selection: picks, choice: choice, dailyLimit: 0.1)
        try #require(started)
        await episodes.finished()
        #expect(session.spending.isStopped())
        #expect(wire.requests.isEmpty && session.spending.spent() == 0)
        #expect(episodes.jobs.allSatisfy { $0.paid == nil })
    }

    @Test(arguments: [false, true])
    func incompleteTranslationNeedsFreshConsentAndNeverRewritesSummary(_ storedTranscript: Bool) async throws {
        let (session, episodes, _) = try await fixture()
        let library = episodes.library
        let source = Feed(title: "合成节目", kind: "播客", address: "https://feed.invalid/show", start: 1)
        try #require(session.subscriptions?.save(source) == true)
        let lines = (1...(storedTranscript ? 80 : 125)).map { "Paragraph \($0) says that good work needs quiet hours and a clear plan for every single day of the week." }
        let talk = lines.joined(separator: "\n\n")
        let item = FeedItem(title: "测试节目", text: storedTranscript ? "简介" : talk, key: "spoken", seconds: 900)
        let id = try #require(try await library.take(item, of: source, at: .now))
        try #require(try await library.feed(of: id) == source.id)
        if storedTranscript {
            let parts = lines.enumerated().map { Transcript.Part(at: Double($0.offset * 10), text: $0.element,
                                                                  speaker: $0.offset.isMultiple(of: 2) ? "Alice" : "Bob") }
            _ = try await library.keep(Transcript(parts: parts, language: "en", origin: .published), of: id)
        }
        func picks(_ rev: Int) -> [Episodes.SubscriptionItem] {
            [.init(ShelfItem(kind: .doc, id: id, title: item.title, rev: rev, updated: 0, source: source.title), from: .init(source))]
        }
        try #require(session.spending.set(limit: 10))
        wire.response = { prompt in
            if prompt.contains("单集标题：") { return "TLDR: 保留这份小结\n### 本期要点\n- 合成要点" }
            if prompt.contains("你是文字编辑") { return talk }
            if !storedTranscript, prompt.contains("Paragraph 1 says") {
                return prompt.matches(of: /(?m)^\[(\d+)\]\s/).map { "[\($0.1)] 首批已经完成的译文。" }.joined(separator: "\n\n")
            }
            throw ModelClient.Failure("模拟翻译服务拒绝请求", isRefusal: true)
        }
        let first = try #require(await episodes.subscriptionPlan(picks(1)))
        try #require(await episodes.startSubscription(first, selection: picks(1), choice: choice, dailyLimit: 10))
        await episodes.finished()
        let partial = try #require(try await library.entry(id))
        try #require(partial.rev > 1 && partial.writer == choice.title)
        try #require(episodes.job(id)?.needsConfirmation == true)
        let before = wire.requests.count
        episodes.retry(id)
        await episodes.finished()
        #expect(await episodes.startSubscription(first, selection: picks(1), choice: choice, dailyLimit: 10) == false)
        #expect(wire.requests.count == before)
        if storedTranscript { episodes.clearDone() }
        let current = picks(partial.rev)
        let repair = try #require(await episodes.subscriptionPlan(current))
        try #require(repair.translationsOnly == [id] && repair.review.articles.map(\.id) == [id])
        let other = ModelChoice(provider: choice.provider, model: "translator", base: choice.base)
        try #require(episodes.assistant.save(other, key: "") == nil)
        #expect(await episodes.startSubscription(repair, selection: current, choice: choice, dailyLimit: 10) == false)
        #expect(wire.requests.count == before)
        wire.response = { prompt in
            prompt.matches(of: /(?m)^\[(\d+)\]\s/).map { "[\($0.1)] 安静的环境和明确的计划有助于每天的工作。" }.joined(separator: "\n\n")
        }
        try #require(await episodes.startSubscription(repair, selection: current, choice: other, dailyLimit: 10))
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done)
        #expect(wire.requests.count > before)
        #expect(wire.prompts.dropFirst(before).allSatisfy { $0.contains("你是专业译者") && !$0.contains("保留这份小结") })
        let completed = try #require(try await library.entry(id))
        let result = try await library.text(completed)
        #expect(result.contains("保留这份小结") && result.contains("> 安静的环境"))
        if !storedTranscript {
            #expect(result.contains("> 首批已经完成的译文。"))
            #expect(wire.prompts.dropFirst(before).allSatisfy { !$0.contains("Paragraph 1 says") && !$0.contains("首批已经完成") })
        }
        #expect(completed.writer == partial.writer)
        let done = try #require(await episodes.subscriptionPlan(picks(completed.rev)))
        #expect(done.review.done == 1 && done.review.articles.isEmpty)
    }

    @Test func unchangedItemsAreMeteredAndQueueContainsNoKeyOrText() async throws {
        let (session, episodes, picks) = try await fixture()
        let plan = try #require(await episodes.subscriptionPlan(picks))
        let started = await episodes.startSubscription(plan, selection: picks, choice: choice, dailyLimit: session.spending.limit)
        try #require(started)
        await episodes.finished()
        #expect(wire.requests.count == 2)
        #expect(episodes.jobs.count == 2 && episodes.jobs.allSatisfy { $0.state == .done && $0.paid == 1 })
        #expect(abs(session.spending.spent() - 0.02) < 0.000001)
        let data = try JSONEncoder().encode(episodes.jobs)
        let encoded = String(decoding: data, as: UTF8.self)
        #expect(!encoded.contains("test-only") && !encoded.contains("合成文字"))
        #expect(try JSONDecoder().decode([Episodes.Job].self, from: data) == episodes.jobs)
    }
}
