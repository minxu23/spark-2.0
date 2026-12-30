import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The brief that the phone writes once a day. All material is made up, and so is the model.
@MainActor @Suite final class DailyBriefTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-brief-" + UUID().uuidString)
    private let world = World(), keys = Keys(), store = MemoryStore()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func session(_ choice: ModelChoice? = ModelChoice(provider: .openRouter, model: "maker/weak")) throws -> MobileSession {
        let session = MobileSession(store: store, notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, loadFeed: world.load, keys: keys, askModel: world.model,
                                    hear: { _, _, _ in [] }, send: FakeService().send)
        held.append(session)
        session.showLibrary()
        if let choice { #expect(try #require(session.episodes).assistant.save(choice, key: "synthetic") == nil) }
        return session
    }

    private func add(_ session: MobileSession, _ id: String, _ title: String, _ body: String = "说的是电网。", category: String = "信息", source: String = "某来源", hoursAgo: Double = 1, origin: String? = nil) async throws {
        let time = Int(Date().timeIntervalSince1970 - hoursAgo * 3600)
        var entry = LocalLibrary.Entry(id: id, title: title, rev: 1, created: time, updated: time, category: category, source: source)
        entry.origin = origin
        try await session.library!.make(entry, body)
    }

    private nonisolated static let answer = "# 简报\n\n电网排队变长 [2]。储能在补位【1、2】。\n\n## 值得看\n- 第一条 [2]\n- 没有这篇 [9]"

    private func briefs(_ session: MobileSession) async throws -> [LocalLibrary.Entry] { try await session.library!.all().filter { $0.category == "简报" } }

    @Test func oneADayWithTheStrongModel() async throws {
        world.answers { _ in Self.answer }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲", hoursAgo: 1)
        try await add(session, "b", "乙", hoursAgo: 2, origin: "one")
        try await add(session, "old", "旧的", hoursAgo: 30)
        try await add(session, "report", "报告", category: "报告")
        await session.writeBrief()
        await episodes.finished()
        let job = try #require(episodes.jobs.first)
        #expect(job.state == .done && job.isBrief && !job.isReview, "\(job.words)")
        #expect(episodes.briefStatus == nil && world.asked.count == 1)
        #expect(world.asked[0].contains("《甲》") && world.asked[0].contains("《乙》") && !world.asked[0].contains("旧的") && !world.asked[0].contains("《报告》"))
        #expect(world.asked[0].contains("一件事一句话"))
        let brief = try #require(try await briefs(session).first)
        // Not the model for everything else.
        #expect(brief.writer?.hasSuffix("anthropic/claude-sonnet-5.6") == true && brief.source == PhoneBrief.source && brief.origin == "one" && brief.sources == ["b", "a"])
        let edition = try #require(await session.local?.edition())
        #expect(edition.kind == .brief && edition.words == "电网排队变长[1]。储能在补位[2][1]。", "\(edition.words)")
        try await add(session, "c", "丙", hoursAgo: 0)
        await session.writeBrief()
        await episodes.finished()
        #expect(world.asked.count == 1)
        // The next day has only what came since.
        #expect(!episodes.isBriefDue() && episodes.isBriefDue(now: .now.addingTimeInterval(86_400)))
        // A start of Spark forgets nothing.
        let next = try self.session()
        await next.writeBrief()
        await next.episodes?.finished()
        #expect(world.asked.count == 1)
    }

    @Test func nothingNewCostsNothingAndTheLastWordsStandThere() async throws {
        let session = try session()
        #expect(await session.local?.edition() == nil)
        try await add(session, "note", "一条随手记", "记下一句话。", category: "随手记", hoursAgo: 90)
        await session.writeBrief()
        #expect(world.asked.isEmpty && session.episodes?.jobs.isEmpty == true && session.episodes?.isBriefDue() == true)
        #expect(await session.local?.edition()?.kind == .note)
        #expect(await session.local?.edition()?.words == "记下一句话。")
        try await add(session, "a", "甲", hoursAgo: 80)
        let mark = Highlight(id: UUID(), section: .body, paragraph: 0, leaf: 0, start: 0, seal: PassageSeal(Substring("说的是").unicodeScalars[...]), quote: "说的是", note: "", created: .now, updated: .now)
        session.local?.store.change(.init(kind: .doc, id: "a")) { $0.highlights = [mark] }
        let edition = await session.local?.edition()
        #expect(edition?.kind == .highlight && edition?.item.id == "a" && edition?.words == "说的是")
    }

    @Test func whatFailedSaysSoAndIsTriedAgain() async throws {
        world.answers { _ in "没有出处的一段话。" }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲")
        await session.writeBrief()
        await episodes.finished()
        guard case .failed(let words)? = episodes.briefStatus else { Issue.record("\(String(describing: episodes.briefStatus))"); return }
        #expect(words.contains("出处"))
        #expect(try await briefs(session).isEmpty)
        world.answers { _ in "电网排队变长 [1]。" }
        episodes.retry(try #require(episodes.jobs.first?.id))
        await episodes.finished()
        #expect(episodes.briefStatus == nil && world.asked.count == 2)
        #expect(try await briefs(session).count == 1)
    }

    /// The days of one that was never written belong to the next.
    @Test func anUnwrittenOneLeavesItsDaysToTheNext() async throws {
        world.answers { _ in throw URLError(.notConnectedToInternet) }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲", hoursAgo: 20)
        await session.writeBrief()
        await episodes.finished()
        guard case .waiting? = episodes.briefStatus else { Issue.record("\(String(describing: episodes.briefStatus))"); return }
        world.answers { _ in "电网 [1]。" }
        await episodes.startBrief(now: .now.addingTimeInterval(86_400))
        await episodes.finished()
        #expect(episodes.jobs.count == 1 && episodes.jobs[0].state == .done && world.asked.last?.contains("《甲》") == true)
    }

    @Test func noModelIsPickedWhereNobodyKnowsAStrongOne() async throws {
        let session = try session(ModelChoice(provider: .compatible, model: "small", base: "https://models.example/v1")), episodes = try #require(session.episodes)
        try await add(session, "a", "甲")
        await session.writeBrief()
        #expect(episodes.jobs.isEmpty && episodes.briefStatus == .needsModel)
        #expect(episodes.assistant.setBriefModel("large", for: .compatible) && episodes.assistant.briefChoice?.model == "large" && episodes.assistant.choice?.model == "small")
        episodes.assistant.writesBriefs = false
        await session.writeBrief()
        #expect(episodes.jobs.isEmpty && episodes.briefStatus == nil && world.asked.isEmpty)
    }

    @Test func sourcesTakeTurnsAndWhatIsCaredAboutComesFirst() {
        func news(_ id: Int, _ title: String, _ source: String, category: String = "会议") -> PhoneBrief.News {
            .init(key: .init(kind: .doc, id: "\(id)"), title: title, category: category, source: source, summary: "", moment: 1000 - id)
        }
        let all = (0..<100).map { news($0, "议题 \($0)", "大会") } + [news(200, "别的", "周刊", category: "信息"), news(300, "说到储能的一期", "节目", category: "播客")]
        let chosen = PhoneBrief.choose(all, .init(projects: ["储能"]))
        #expect(chosen.count == PhoneBrief.most && chosen[0].key.id == "300" && chosen.prefix(4).contains { $0.key.id == "200" })
    }

    /// The card has four lines, whatever the model writes.
    @Test func theCardHoldsWholeSentences() {
        let sentence = "电网接入成了新建机房的主要限制 [1]。"
        let (card, others) = PhoneBrief.fit(String(repeating: sentence, count: 2) + "另一家公司交付了首批设备[2]。")
        #expect(card == "电网接入成了新建机房的主要限制[1]。另一家公司交付了首批设备[2]。" && others.isEmpty)
        let six = (1...6).map { "第\($0)个项目正在等待电网接入[1]。" }
        let split = PhoneBrief.fit(six.joined())
        #expect(split.card + split.others == six.joined() && !split.others.isEmpty)
        #expect(PhoneBrief.width(split.card) <= PhoneBrief.room)
        // The number may stand behind the full stop.
        #expect(PhoneBrief.fit("甲变了。[1]乙没变。[2]").card == "甲变了。[1]乙没变。[2]")
        let long = String(repeating: "很长", count: 60)
        #expect(PhoneBrief.fit(long + "[1]。").card.isEmpty)
        #expect(PhoneBrief.cut(long).hasSuffix("…") && PhoneBrief.width(PhoneBrief.cut(long)) <= PhoneBrief.room && PhoneBrief.cut("短的") == "短的")
        #expect(PhoneBrief.width("GPT") < 2)
    }

    @Test func numbersStandCloseToTheWords() {
        #expect(PhoneBrief.tight("1 月 8 日增长 30% 以上 [1]。\n1. 甲\n- 3 篇") == "1月8日增长30%以上 [1]。\n1. 甲\n- 3篇")
    }

    @Test func aLongFirstSentenceIsMadeShorterOnce() async throws {
        world.answers { $0.contains("改短") ? "短的一句 [1]。" : String(repeating: "很长", count: 60) + "[1]。" }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲")
        await session.writeBrief()
        await episodes.finished()
        #expect(world.asked.count == 2)
        #expect(await session.local?.edition()?.words == "短的一句[1]。")
        // Not the same thing twice.
        #expect(try await !session.library!.text(try #require(try await briefs(session).first)).contains("很长很长"))
    }

    /// A short sentence before one that does not fit would leave the card nearly empty.
    @Test func aCardThatWouldBeNearlyEmptyIsWrittenAgain() async throws {
        let long = String(repeating: "很长", count: 40) + "[1]。"
        world.answers { $0.contains("改短") ? "两件事合在一起说完整 [1]。" : "短的 [1]。" + long }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲")
        await session.writeBrief()
        await episodes.finished()
        #expect(world.asked.count == 2)
        #expect(await session.local?.edition()?.words == "两件事合在一起说完整[1]。")
    }

    @Test func theOneOfTodayIsWrittenAgainWhenAsked() async throws {
        world.answers { _ in "第一次 [1]。" }
        let session = try session(), episodes = try #require(session.episodes)
        #expect(await session.rewriteBrief() != nil && world.asked.isEmpty)
        try await add(session, "a", "甲", hoursAgo: 20)
        await session.writeBrief()
        await episodes.finished()
        world.answers { _ in "第二次 [1]。" }
        // Times are kept in whole seconds, and the newer one is shown.
        try await Task.sleep(for: .seconds(1.1))
        #expect(await session.rewriteBrief() == nil)
        await episodes.finished()
        #expect(world.asked.count == 2 && world.asked.last?.contains("《甲》") == true && episodes.canRewriteBrief)
        // The earlier one stays, and the day has had its brief.
        #expect(try await briefs(session).count == 2 && !episodes.isBriefDue())
        #expect(await session.local?.edition()?.words == "第二次[1]。")
        // Also when the list was cleared.
        episodes.clearDone()
        #expect(await session.rewriteBrief() == nil)
        await episodes.finished()
        #expect(world.asked.count == 3)
    }

    /// The second question brings nothing, and the brief is there all the same.
    @Test func aBriefDoesNotWaitForAShorterSentence() async throws {
        world.answers { prompt in
            if prompt.contains("改短") { throw URLError(.notConnectedToInternet) }
            return String(repeating: "很长", count: 60) + "[1]。"
        }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲")
        await session.writeBrief()
        await episodes.finished()
        #expect(episodes.jobs.first?.state == .done)
        let words = try #require(await session.local?.edition()?.words)
        #expect(words.hasSuffix("…[1]") && PhoneBrief.width(words) <= PhoneBrief.room, "\(words)")
    }

    @Test func oneTakenOffTheListAlsoLeavesItsDays() async throws {
        world.answers { _ in "没有出处。" }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲", hoursAgo: 20)
        await session.writeBrief()
        await episodes.finished()
        episodes.clearDone()
        world.answers { _ in "电网 [1]。" }
        await episodes.startBrief(now: .now.addingTimeInterval(86_400))
        await episodes.finished()
        #expect(episodes.jobs.last?.state == .done && world.asked.last?.contains("《甲》") == true)
    }

    @Test func theDayBeginsInTheMorning() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        func moment(_ day: Int, _ hour: Int) -> Date { calendar.date(from: .init(year: 2026, month: 12, day: day, hour: hour))! }
        #expect(PhoneBrief.day(moment(26, 8), calendar) == moment(26, 5) && PhoneBrief.day(moment(26, 1), calendar) == moment(25, 5))
        #expect(PhoneBrief.since(moment(20, 8), now: moment(26, 8)) == moment(23, 8) && PhoneBrief.since(nil, now: moment(26, 8)) == moment(25, 8))
    }

    @Test func aSourceCannotBreakItsLine() {
        var one = PhoneBrief.News(key: .init(kind: .doc, id: "a"), title: "[坏](x)", category: "信息", source: "", summary: "", moment: 0)
        one.link = "javascript:alert(1)"
        #expect(PhoneBrief.line(one) == "《【坏】(x)》，信息")
        one.link = "https://a.example/b"
        #expect(PhoneBrief.line(one) == "[【坏】(x)](https://a.example/b)，信息")
    }

    @Test func theTitleSaysTheYear() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 8)))
        #expect(PhoneBrief.title(day, calendar) == "今日简报：2026年12月26日")
    }
}
