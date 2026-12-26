import Foundation
import os
import SparkCore
import Testing
@testable import SparkMobile

/// 「机构观点」. No real model or search is asked.
@MainActor @Suite final class OrgViewsTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-orgs-" + UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: root) }

    private final class Wire: Sendable {
        let sent = OSAllocatedUnfairLock(initialState: [String]())
        let status = OSAllocatedUnfairLock(initialState: 200)

        var load: Assistant.Load {
            { [self] request in
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                sent.withLock { $0.append(body) }
                func said(_ text: String) -> [String: Any] { ["type": "text", "text": text] }
                let content: [[String: Any]] = body.contains("web_search")
                    ? [["type": "web_search_tool_result", "content": [["type": "web_search_result", "url": "https://a.example/old"]]],
                       said(#"{"findings":[{"fact":"甲：重点是支付","url":"https://a.example/old","date":"2025年12月"}]}"#)]
                    : [said(#"{"changes":[{"who":"加密团队","kind":"重点转移","summary":"不再提支付","before":{"from":"W1","text":"重点是支付"},"after":{"from":"A1","text":"重点是智能体"}},{"who":"乙","kind":"别的","summary":"同一出处","before":{"from":"A1","text":"一"},"after":{"from":"A1","text":"二"}}]}"#)]
                return (try JSONSerialization.data(withJSONObject: ["stop_reason": "end_turn", "content": content]), status.withLock { $0 })
            }
        }
    }

    private let secret = "正文里的话不能发给搜索"

    private func run(_ orgs: OrgViews, _ wire: Wire, web: Bool, articles: Int, now: Date = .now, accounts: Set<String> = [],
                     reading: @escaping @MainActor () -> Void = {}, asked: @escaping @MainActor () -> Void = {}) async {
        let client = ModelClient(choice: ModelChoice(provider: .anthropic, model: "m"), key: "k", load: wire.load)
        let seen = (0..<articles).map { FocusWriting.Seen(key: .init(kind: .doc, id: "a\($0)"), title: "文章", source: "某机构", words: secret, moment: 1_798_000_000, isClipped: false, isMarked: false) }
        orgs.start(client: client, web: web, now: now) { _ in
            reading()
            return .init(articles: seen, accounts: accounts)
        } stillAllowed: {
            asked()
            return true
        }
        await orgs.settled()
    }

    @Test func changesCarryTheirSourcesAndAreCheckedOnceAWeek() async throws {
        let orgs = OrgViews(), wire = Wire(), now = Date(timeIntervalSince1970: 1_798_300_000)
        orgs.open(root)
        #expect(orgs.add("某机构") == nil && orgs.add("某机构") != nil && orgs.add("这是一整句话，不是名称。") != nil)
        await run(orgs, wire, web: true, articles: 1, now: now)
        let org = try #require(orgs.orgs.first), change = try #require(org.changes.first)
        #expect(org.changes.count == 1 && change.kind == "重点转移")
        #expect(change.before.link?.absoluteString == "https://a.example/old" && change.before.date == "2025年12月")
        #expect(change.after.article?.key == .init(kind: .doc, id: "a0") && change.after.link == nil)
        // The search got the name and nothing from the library.
        let searches = wire.sent.withLock { $0 }.filter { $0.contains("web_search") }
        #expect(searches.count == 1 && !searches[0].contains(secret))
        #expect(orgs.due(now: now.addingTimeInterval(6 * 86_400)).isEmpty && orgs.due(now: now.addingTimeInterval(7 * 86_400)).count == 1)
        let again = OrgViews()
        again.open(root)
        #expect(again.saved == orgs.saved)
    }

    @Test func removingAndAddingAgainIsNoNewCheck() async throws {
        let orgs = OrgViews(), wire = Wire()
        orgs.open(root)
        #expect(orgs.add("某机构") == nil)
        await run(orgs, wire, web: true, articles: 1)
        let org = try #require(orgs.orgs.first)
        orgs.remove(org.id)
        #expect(orgs.orgs.isEmpty && orgs.add("某机构") == nil)
        #expect(orgs.orgs == [org] && orgs.due().isEmpty)
    }

    /// A copy from the person's own Mac belongs to no service, and what another account wrote is not read.
    @Test func onlyAccountsOfServicesCount() {
        #expect(LocalLibrary.services([PhoneCopy.origin, LibrarySync.episodes, "甲", "several"]) == ["甲", "several"])
    }

    /// Else 「重试」 could be pressed while the next try is on its way, and pay once more.
    @Test func theOldProblemGoesBeforeTheNextTryIsPaid() async {
        let orgs = OrgViews(), wire = Wire(), now = Date(timeIntervalSince1970: 1_798_300_000)
        orgs.open(root)
        _ = orgs.add("某机构")
        wire.status.withLock { $0 = 500 }
        await run(orgs, wire, web: true, articles: 2, now: now)
        #expect(orgs.orgs.first?.problem != nil)
        wire.status.withLock { $0 = 200 }
        var problems = [String?]()
        await run(orgs, wire, web: true, articles: 2, now: now.addingTimeInterval(8 * 86_400)) { } asked: { problems.append(orgs.orgs.first?.problem) }
        #expect(problems.count == 2 && problems.last == .some(nil))
    }

    @Test func oneRemovedWhileItsArticlesAreReadIsNotPaidFor() async {
        let orgs = OrgViews(), wire = Wire()
        orgs.open(root)
        _ = orgs.add("某机构")
        await run(orgs, wire, web: true, articles: 2) { orgs.remove(orgs.orgs[0].id) }
        #expect(wire.sent.withLock { $0.isEmpty })
    }

    @Test func onlyWhatAnotherAccountWasReadForGoes() async throws {
        let orgs = OrgViews(), wire = Wire()
        orgs.open(root)
        _ = orgs.add("某机构")
        await run(orgs, wire, web: true, articles: 1, accounts: ["甲"])
        _ = orgs.add("另一家")
        await run(orgs, wire, web: true, articles: 1)
        orgs.leave(unless: ["乙"])
        #expect(orgs.orgs.map(\.changes.isEmpty) == [true, false])
    }

    @Test func articlesOfAnotherAccountAreNotRead() async throws {
        let library = LocalLibrary(root.appending(path: "Local"))
        for (id, account) in [("a", "甲"), ("b", PhoneCopy.origin)] {
            _ = try await library.report(id, title: "文章\(id)", body: "正文", summary: "摘要", writer: "w", sources: [], accounts: [account], category: "剪藏", source: "某机构")
        }
        let none = try await library.naming("某机构", since: .distantPast, [:], nil)
        let here = try await library.naming("某机构", since: .distantPast, [:], nil, here: ["甲"])
        #expect(none.map(\.key.id) == ["b"] && Set(here.map(\.key.id)) == ["a", "b"])
        let seen = try await library.seen(since: .distantPast, [:], nil)
        #expect(seen.map(\.key.id) == ["b"])
    }

    /// An article that came with a summary has one short line in the list. The model reads more than that line.
    @Test func moreThanTheLineOfTheListIsRead() async throws {
        let library = LocalLibrary(root.appending(path: "Local"))
        _ = try await library.report("a", title: "文章", body: "## 摘要\n\n先说结论。\n\n## 原文\n\n正文里才有的细节。", summary: "一句话", writer: "w", sources: [],
                                     accounts: [PhoneCopy.origin], category: "剪藏", source: "某机构")
        let named = try await library.naming("某机构", since: .distantPast, [:], nil)
        let seen = try await library.seen(since: .distantPast, [:], nil)
        #expect(named.first?.words.contains("正文里才有的细节") == true && seen.first?.words.contains("正文里才有的细节") == true)
    }

    @Test func aLongNameThatWasTypedIsTaken() {
        let orgs = OrgViews()
        orgs.open(root)
        #expect(orgs.add("中国社会科学院世界经济与政治研究所") == nil)
    }

    @Test func stoppedByTheLimitAfterTheSearchItComesBackTomorrow() async {
        let orgs = OrgViews(), wire = Wire(), count = OSAllocatedUnfairLock(initialState: 0)
        orgs.open(root)
        #expect(orgs.add("某机构") == nil)
        let load = wire.load, now = Date(timeIntervalSince1970: 1_798_300_000)
        let limited: Assistant.Load = { request in
            guard count.withLock({ $0 += 1; return $0 }) == 1 else { throw Spending.Stopped(errorDescription: "明天恢复") }
            return try await load(request)
        }
        orgs.start(client: ModelClient(choice: ModelChoice(provider: .anthropic, model: "m"), key: "k", load: limited), web: true, now: now) { _ in
            .init(articles: (0..<2).map { .init(key: .init(kind: .doc, id: "a\($0)"), title: "文章", source: "某机构", words: "话", moment: 1_798_000_000, isClipped: false, isMarked: false) }, accounts: [])
        } stillAllowed: { true }
        await orgs.settled()
        let tomorrow = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400)
        #expect(count.withLock { $0 } == 2 && orgs.due(now: now).isEmpty && orgs.due(now: tomorrow).count == 1)
    }

    @Test func withoutTheWebAndWithoutArticlesNothingIsAsked() async {
        let orgs = OrgViews(), wire = Wire()
        orgs.open(root)
        #expect(orgs.orgs.isEmpty && orgs.add("某机构") == nil)
        await run(orgs, wire, web: false, articles: 1)
        #expect(wire.sent.withLock { $0.isEmpty } && orgs.due().count == 1)
    }
}
