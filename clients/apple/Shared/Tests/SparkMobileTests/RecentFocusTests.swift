import Foundation
import os
import SparkCore
import Testing
@testable import SparkMobile

/// 「最近关注」. No real model, search or GitHub is asked: every answer is made here.
@MainActor @Suite final class RecentFocusTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-focus-" + UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: root) }

    /// Answers each request by what it asks for, and keeps what was sent.
    private final class Wire: Sendable {
        let sent = OSAllocatedUnfairLock(initialState: [(host: String, body: String)]())
        let failure = OSAllocatedUnfairLock<URLError.Code?>(initialState: nil)
        /// How many requests are still answered before `failure` sets in.
        let spared = OSAllocatedUnfairLock(initialState: 0)

        var load: Assistant.Load {
            { [self] request in
                if let code = failure.withLock({ $0 }), sent.withLock({ $0.count }) >= spared.withLock({ $0 }) { throw URLError(code) }
                let host = request.url?.host() ?? "", body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                sent.withLock { $0.append((host, host == "api.github.com" ? request.url!.absoluteString : body)) }
                return (try JSONSerialization.data(withJSONObject: Self.answer(host, body)), 200)
            }
        }

        private static func answer(_ host: String, _ body: String) -> [String: Any] {
            if host == "api.github.com" {
                return ["items": [["full_name": "someone/atlas", "html_url": "https://github.com/someone/atlas", "stargazers_count": 900, "description": "A map"]]]
            }
            func said(_ text: String) -> [String: Any] { ["type": "text", "text": text] }
            if body.contains("web_search") {
                return ["stop_reason": "end_turn", "content": [
                    ["type": "web_search_tool_result", "content": [["type": "web_search_result", "url": "https://www.example.org/news"]]],
                    said(#"{"findings":[{"fact":"证明通过了机器检查。","url":"https://www.example.org/news","date":"12月4日"},{"fact":"编的。","url":"https://made.up/x","date":""}]}"#)]]
            }
            if body.contains("找出我这段时间最关注的主题") {
                return ["stop_reason": "end_turn", "content": [said(#"{"topics":[{"name":"形式化证明","words":["Lean"],"en":["lean proof"],"articles":[1,2,3,99]},{"name":"只有一篇","words":[],"en":[],"articles":[1]}]}"#)]]
            }
            return ["stop_reason": "end_turn", "content": [said(#"{"topics":[{"name":"形式化证明","lines":[{"text":"证明通过了 Lean 检查。","from":"W1"},{"text":"我读到人工审阅才开始。","from":"A1"},{"text":"没有出处。","from":"W9"}],"judgement":"还要看人工审阅。","projects":[{"from":"G1","about":"把证明拆开审阅"},{"from":"G7","about":"没有这个"}]}]}"#)]]
        }
    }

    private let secret = "正文里的一句话不能发给搜索"

    private func seen(_ number: Int) -> FocusWriting.Seen {
        .init(key: .init(kind: .doc, id: "a\(number)"), title: "文章\(number)", source: "某刊", words: secret, moment: 1_000 + number, isClipped: number == 1, isMarked: false)
    }

    private func client(_ wire: Wire, _ provider: ModelChoice.Provider = .anthropic) -> ModelClient {
        ModelClient(choice: ModelChoice(provider: provider, model: "m", base: "https://example.com/v1"), key: "k", load: wire.load)
    }

    private func ready(_ focus: RecentFocus, web: Bool) {
        focus.open(root)
        focus.turn(on: true)
        focus.turn(web: web)
    }

    private func run(_ focus: RecentFocus, _ wire: Wire, _ articles: [FocusWriting.Seen], accounts: Set<String> = [], now: Date = .now,
                     provider: ModelChoice.Provider = .anthropic) async {
        focus.start(client: client(wire, provider), now: now) { .init(articles: articles, quotes: [], accounts: accounts) } stillAllowed: { true }
        await focus.settled()
    }

    @Test func aLimitReachedAtTheSearchEndsTheRound() async {
        let focus = RecentFocus(), wire = Wire(), load = wire.load
        ready(focus, web: true)
        let client = ModelClient(choice: ModelChoice(provider: .anthropic, model: "m", base: ""), key: "k") { request in
            if String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("web_search") { throw Spending.Stopped(errorDescription: "到上限了") }
            return try await load(request)
        }
        let articles = [seen(1), seen(2), seen(3)]
        focus.start(client: client) { .init(articles: articles, quotes: [], accounts: []) } stillAllowed: { true }
        await focus.settled()
        // Only the topics were recognised: nothing was written without the search.
        #expect(wire.sent.withLock { $0.count } == 1 && focus.saved.topics.isEmpty && focus.saved.problem == "到上限了")
    }

    @Test func aSearchAnswerThatWasCutOffIsNoQuietWeek() async throws {
        for (provider, answer) in [(ModelChoice.Provider.anthropic, #"{"stop_reason":"max_tokens","content":[]}"#),
                                   (.openRouter, #"{"choices":[{"finish_reason":"length","message":{"content":""}}]}"#)] {
            let client = ModelClient(choice: ModelChoice(provider: provider, model: "m", base: ""), key: "k") { _ in (Data(answer.utf8), 200) }
            let search = try #require(FocusSearch(client))
            await #expect(throws: ModelClient.Failure.self) { _ = try await search.statements("某机构", now: .now) }
        }
    }

    @Test func aKeyThatTheServiceRepeatsIsNotKept() async throws {
        let key = "sk-test-repeated-key"
        let client = ModelClient(choice: ModelChoice(provider: .anthropic, model: "m", base: ""), key: key) { _ in
            (Data(#"{"error":{"message":"invalid x-api-key sk-test-repeated-key"}}"#.utf8), 401)
        }
        let search = try #require(FocusSearch(client))
        for ask in [{ _ = try await client.complete("问") }, { _ = try await search.statements("某机构", now: .now) }] as [@Sendable () async throws -> Void] {
            do {
                try await ask()
                Issue.record("A refused request went through.")
            } catch {
                #expect(!error.localizedDescription.contains(key) && error.localizedDescription.contains("invalid x-api-key"))
            }
        }
    }

    @Test func nothingIsAskedUntilItIsTurnedOn() {
        let focus = RecentFocus()
        focus.open(root)
        #expect(!focus.isOn && !focus.usesWeb && !focus.isDue(canSearch: true))
    }

    @Test func topicsAreWrittenWithTheirSourcesOnceADay() async throws {
        let focus = RecentFocus(), wire = Wire(), now = Date(timeIntervalSince1970: 1_798_300_000)
        ready(focus, web: true)
        #expect(focus.isDue(canSearch: true, now: now))
        await run(focus, wire, [seen(1), seen(2), seen(3)], now: now)

        let topic = try #require(focus.saved.topics.first)
        #expect(focus.saved.topics.count == 1 && topic.name == "形式化证明" && topic.read == 3 && topic.clipped == 1)
        // The line with a source that does not exist is gone.
        #expect(topic.lines.map(\.text) == ["证明通过了Lean检查。", "我读到人工审阅才开始。"])
        #expect(topic.lines[0].link?.absoluteString == "https://www.example.org/news" && topic.lines[0].source == "example.org")
        #expect(topic.lines[1].article?.key == .init(kind: .doc, id: "a1") && topic.lines[1].link == nil)
        #expect(topic.projects.map(\.name) == ["someone/atlas"])
        #expect(!focus.isDue(canSearch: true, now: now) && focus.isDue(canSearch: true, now: now.addingTimeInterval(86_400)))

        // What was kept is there again.
        let again = RecentFocus()
        again.open(root)
        #expect(again.saved == focus.saved)
    }

    @Test func nothingFromTheLibraryGoesToASearch() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: true)
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        let searches = wire.sent.withLock { $0 }.filter { $0.host == "api.github.com" || $0.body.contains("web_search") }
        #expect(searches.count == 2)
        #expect(searches.allSatisfy { !$0.body.contains(secret) && !$0.body.contains("文章1") && !($0.body.removingPercentEncoding ?? "").contains(secret) })
    }

    @Test func withTheWebOffOnlyTheModelIsAsked() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: false)
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        let sent = wire.sent.withLock { $0 }
        #expect(sent.count == 2 && sent.allSatisfy { $0.host == "api.anthropic.com" && !$0.body.contains("web_search") })
        // Only the line from an article has a source that exists.
        #expect(focus.saved.topics.first?.lines.map(\.text) == ["我读到人工审阅才开始。"])
        // Turned on later the same day, it runs once more, and only once.
        focus.turn(web: true)
        #expect(focus.isDue(canSearch: true))
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        #expect(!focus.isDue(canSearch: true) && focus.fromWeb)
    }

    @Test func tooLittleReadingCostsNothing() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: true)
        await run(focus, wire, [seen(1), seen(2)])
        #expect(wire.sent.withLock { $0.isEmpty } && focus.saved.topics.isEmpty && focus.isDue(canSearch: true))
    }

    @Test func droppedAndTurnedOffTopicsGo() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: false)
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        focus.drop("形式化证明")
        #expect(focus.saved.topics.isEmpty && focus.dropped == ["形式化证明"])
        focus.turn(on: false)
        #expect(!focus.isOn && focus.made == nil && focus.dropped == ["形式化证明"])
    }

    @Test func nothingOfOneAccountStaysForAnother() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: false)
        await run(focus, wire, [seen(1), seen(2), seen(3)], accounts: ["甲"])
        // Signed out, or not connected yet, takes nothing away.
        focus.leave(unless: [])
        focus.leave(unless: ["甲", "乙"])
        #expect(!focus.saved.topics.isEmpty)
        focus.drop("别的")
        focus.leave(unless: ["乙"])
        #expect(focus.saved.topics.isEmpty && focus.dropped.isEmpty && focus.made == nil && !focus.isDue(canSearch: false))
    }

    @Test func withoutANetworkItIsTriedAgain() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: true)
        wire.failure.withLock { $0 = .notConnectedToInternet }
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        #expect(focus.saved.problem != nil && focus.isDue(canSearch: true))
        // A service that does not answer is not asked again the same day without the person's word.
        wire.failure.withLock { $0 = .timedOut }
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        #expect(!focus.isDue(canSearch: true))
        focus.forgetTry()
        #expect(focus.isDue(canSearch: true))
    }

    @Test func aNetworkLostAfterAnAnswerIsNotPaidTwice() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: true)
        wire.spared.withLock { $0 = 1 }
        wire.failure.withLock { $0 = .notConnectedToInternet }
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        #expect(focus.saved.problem != nil && !focus.isDue(canSearch: true))
    }

    @Test func anotherServiceTheSameDayIsNoNewRound() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: true)
        await run(focus, wire, [seen(1), seen(2), seen(3)], provider: .compatible)
        #expect(!wire.sent.withLock { $0.isEmpty } && !focus.isDue(canSearch: true))
    }

    @Test func offlineAfterAPaidRoundKeepsItsNote() async {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: false)
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        focus.turn(web: true)
        wire.failure.withLock { $0 = .notConnectedToInternet }
        wire.spared.withLock { $0 = 0 }
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        // The round with the web is still to come, but none without it.
        #expect(focus.isDue(canSearch: true) && !focus.isDue(canSearch: false))
    }

    @Test func nothingIsPaidWhenTheTryCannotBeNoted() async throws {
        let focus = RecentFocus(), wire = Wire()
        ready(focus, web: true)
        // A folder where the file belongs can be neither read nor written.
        let file = root.appending(path: "recent-focus.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        await run(focus, wire, [seen(1), seen(2), seen(3)])
        #expect(wire.sent.withLock { $0.isEmpty })
    }

    @Test func whatCouldNotBeReadIsNotWrittenOver() throws {
        let file = root.appending(path: "recent-focus.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("locked".utf8).write(to: file)
        let focus = RecentFocus()
        focus.open(root)
        focus.turn(on: true)
        let kept = try Data(contentsOf: file)
        #expect(!focus.isOn && kept == Data("locked".utf8))
        // Readable again, it is read.
        try Data(#"{"version":1,"isOn":true,"usesWeb":false,"dropped":["甲"],"topics":[],"fromWeb":false,"accounts":[]}"#.utf8).write(to: file)
        focus.open(root)
        #expect(focus.isOn && focus.dropped == ["甲"])
    }

    @Test func eachOrderPicksItsOwnProjects() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func made(_ name: String, _ stars: Int, daysAgo: Double) throws -> FocusSearch.Repository {
            .init(name: name, about: "", stars: stars, link: try #require(URL(string: "https://github.com/a/\(name)")),
                  created: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let found = [try made("old", 900, daysAgo: 90), try made("quick", 600, daysAgo: 3)]
        #expect(ProjectOrder.rising.sorted(found, now: now).map(\.name) == ["quick", "old"])
        #expect(ProjectOrder.stars.sorted(found, now: now).map(\.name) == ["old", "quick"])
        func asked(_ order: ProjectOrder) -> String { FocusSearch.request("lean", order: order, now: now)?.url?.query(percentEncoded: false) ?? "" }
        #expect(asked(.rising).contains("created:>") && asked(.mature).contains("pushed:>") && !asked(.mature).contains("created:>"))
    }

    @Test func theChosenOrderIsKept() {
        let focus = RecentFocus()
        focus.open(root)
        #expect(focus.order == .rising)
        focus.order = .mature
        let again = RecentFocus()
        again.open(root)
        #expect(again.order == .mature)
    }

    @Test func keyWordsCarryNoPassages() {
        #expect(FocusWriting.word("Lean 4", most: 30) == "Lean 4")
        #expect(FocusWriting.word("证明通过了检查。", most: 30) == nil && FocusWriting.word("这是从文章里抄出来的一整句话啊", most: 30) == nil)
        #expect(FocusWriting.word(String(repeating: "长", count: 40), most: 30) == nil)
        #expect(FocusWriting.word("a@b.com", most: 30) == nil && FocusWriting.word("https://x", most: 30) == nil)
        #expect(FocusSearch.request("lean\" repo:secret/x", now: .now)?.url?.query(percentEncoded: false)?.contains("repo:") == false)
        #expect(FocusSearch(client(Wire(), .compatible)) == nil)
    }

    /// Only what the person read or clipped in the last two weeks, and none of their own notes.
    @Test func onlyWhatWasReadOrClippedCounts() async throws {
        let inbox = Inbox(folder: InboxFolder(root.appending(path: "Inbox")))
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    send: FakeService().send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.showLibrary()
        let library = try #require(session.local)
        let note = try #require(inbox.store(title: "想法", text: "自己记的。"))
        #expect(await session.collect(note, from: inbox))
        let files = try #require(session.library)
        let found = try await files.seen(since: .now.addingTimeInterval(-FocusWriting.window), library.store.states, nil)
        #expect(found.isEmpty)
    }
}

@Suite struct ThinkingEffortTests {
    /// The words of the service for a model that cannot be told not to think.
    @Test func aModelThatMustThinkIsToldToThinkLittle() async throws {
        let sent = OSAllocatedUnfairLock(initialState: [Data]())
        let client = ModelClient(choice: ModelChoice(provider: .anthropic, model: "m", base: ""), key: "k") { request in
            let body = request.httpBody ?? Data()
            sent.withLock { $0.append(body) }
            if String(decoding: body, as: UTF8.self).contains("disabled") {
                return (Data(#"{"error":{"message":"\"thinking.type.disabled\" is not supported for this model. Use \"thinking.type.adaptive\" and to minimize thinking, set \"output_config.effort\" to \"low\"."}}"#.utf8), 400)
            }
            return (Data(#"{"stop_reason":"end_turn","content":[{"type":"text","text":"好"}]}"#.utf8), 200)
        }
        #expect(try await client.complete("问") == "好")
        let last = try #require(sent.withLock { $0.last })
        let body = try #require(try JSONSerialization.jsonObject(with: last) as? [String: Any])
        #expect((body["thinking"] as? [String: String]) == ["type": "adaptive"] && (body["output_config"] as? [String: String]) == ["effort": "low"])
        #expect(body["max_tokens"] as? Int == 4_000 && sent.withLock { $0.count } == 2)
    }
}
