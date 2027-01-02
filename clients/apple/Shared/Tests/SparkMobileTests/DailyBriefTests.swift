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
        let prompt = try #require(world.asked.first)
        #expect(prompt.contains("《甲》") && prompt.contains("《乙》") && !prompt.contains("旧的") && !prompt.contains("《报告》"))
        for words in ["通读全部材料", "第一句", "证据", "预测", "只有一件事值得说就写一句", "今天的重点", "支持还是反驳"] {
            #expect(prompt.contains(words))
        }
        #expect(!prompt.contains("选最重要的两件"))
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

    /// What was written about a programme is no episode of it, and the model learns when a text came out.
    @Test func onlyWhatIsNewCounts() async throws {
        world.answers { _ in "电网 [1]。" }
        let session = try session(), at = Int(Date().timeIntervalSince1970) - 3600, library = try #require(session.library)
        try await library.make(LocalLibrary.Entry(id: "show", title: "早茶", rev: 1, created: at, updated: at, category: "播客", source: "早茶"), "## 节目总结\n\n合成。")
        var one = LocalLibrary.Entry(id: "one", title: "第一期", rev: 1, created: at, updated: at, category: "播客", source: "早茶")
        one.published = at - 30 * 86_400
        try await library.make(one, "说的是电网。")
        await session.writeBrief()
        await session.episodes?.finished()
        func day(_ moment: Int) -> String { LibraryText.day(Date(timeIntervalSince1970: Double(moment))) }
        let prompt = try #require(world.asked.first)
        #expect(prompt.contains("《第一期》（早茶，\(day(at - 30 * 86_400)) 发表，\(day(at)) 收到）") && !prompt.contains("《早茶》"))
    }

    /// Clippings are mostly longer than a summary, and what counts often stands at their end.
    @Test func aLongTextIsReadToItsEnd() async throws {
        world.answers { _ in "电网 [1]。" }
        let session = try session()
        try await add(session, "a", "甲", String(repeating: "铺垫。", count: 1500) + "最后才说的结论。", category: "剪藏")
        await session.writeBrief()
        await session.episodes?.finished()
        #expect(world.asked.first?.contains("最后才说的结论。") == true)
    }

    /// With more articles than a few, one question chooses and the next reads what was chosen further.
    @Test func manyAreChosenFromFirst() async throws {
        world.answers {
            $0.contains("这一步只选题") ? "**重点**：[2] 接入延期\n- 其他：[1][9] 一句话\n闲话 [3]"
                : "## 今天的重点\n\n1. **接入延期。** 讲透[2]。\n\n## 其他值得看\n\n- 一句话[1]。\n\n## 首页\n\n电网接入延期到2028年[2]。"
        }
        let session = try session()
        for (index, name) in ["甲", "乙", "丙", "丁"].enumerated() {
            try await add(session, name, name, String(repeating: name, count: 12_000) + "末尾" + name, hoursAgo: Double(index + 1))
        }
        await session.writeBrief()
        await session.episodes?.finished()
        try #require(world.asked.count == 2)
        let choosing = world.asked[0], writing = world.asked[1]
        #expect(choosing.contains("共 4 篇") && choosing.contains("《丙》") && !choosing.contains("末尾乙"))
        #expect(writing.contains("《乙》") && writing.contains("末尾乙") && writing.contains("《甲》") && !writing.contains("末尾甲") && !writing.contains("《丙》"))
        #expect(writing.contains("重点：[2] 接入延期\n其他：[1] 一句话"))
        let brief = try #require(try await briefs(session).first), body = try await session.library!.text(brief)
        #expect(brief.summary == "电网接入延期到2028年[1]。" && brief.sources == ["乙", "甲"])
        #expect(body.hasPrefix("电网接入延期到2028年[1]。\n\n## 今天的重点") && !body.contains("首页") && body.contains("一句话[2]。"))
    }

    /// On a day with very many their titles come first, and what is there twice is read no further.
    @Test func titlesComeFirstOnAFullDay() async throws {
        world.answers { $0.contains("这一步只看标题") ? "去掉：[1][2]" : $0.contains("这一步只选题") ? "重点：[1] 一件事" : "电网 [1]。" }
        let session = try session()
        for index in 1...16 { try await add(session, "n\(index)", "第\(index)篇", "正文\(index)。", hoursAgo: Double(index)) }
        await session.writeBrief()
        await session.episodes?.finished()
        try #require(world.asked.count == 3)
        #expect(world.asked[0].contains("《第1篇》") && world.asked[0].contains("《第16篇》") && !world.asked[0].contains("正文1。"))
        #expect(!world.asked[1].contains("《第1篇》") && !world.asked[1].contains("《第2篇》") && world.asked[1].contains("《第3篇》") && world.asked[1].contains("共 14 篇"))
        #expect(try await briefs(session).first?.sources == ["n3"])
    }

    @Test func anAnswerThatDropsNearlyAllDropsNone() {
        let all = (1...6).map { PhoneBrief.News(key: .init(kind: .doc, id: "\($0)"), title: "\($0)", category: "信息", source: "", summary: "", moment: 0) }
        #expect(PhoneBrief.kept(all, "去掉：[1][2][3][4][5]").count == 6)
        #expect(PhoneBrief.kept(all, "想了想\n去掉：[1]、[2][9]").map(\.title) == ["3", "4", "5", "6"])
        #expect(PhoneBrief.kept(all, "去掉：无").count == 6)
    }

    /// What is chosen from are the summaries, and the words themselves only where there is none.
    @Test func summariesAreChosenFrom() {
        let material = PhoneBrief.Material(today: "2027-01-02", context: "", pieces: [.init(head: "头", brief: "只有摘要", words: "细读的原文")])
        #expect(PhoneBrief.picking(material).contains("只有摘要") && !PhoneBrief.picking(material).contains("细读的原文"))
        #expect(PhoneBrief.writing(material, .init(main: [0])).contains("细读的原文"))
    }

    /// An article from the Mac has its summary in the text.
    @Test func aSummaryInTheTextIsFound() {
        let told = "### 要点\n" + String(repeating: "要", count: 80), long = String(repeating: "原", count: 80)
        for name in ["摘要", "单集小结"] { #expect(PhoneBrief.summary(in: "开头\n\n## \(name)\n\n\(told)\n\n## 全文\n\n原文") == told) }
        #expect(PhoneBrief.summary(in: "## 摘要\n\n太短\n\n## 全文\n\n" + long).isEmpty)
        let opening = (1...40).map { "第\($0)句" }.joined(separator: "，")
        #expect(PhoneBrief.summary(in: "## 摘要\n\n\(opening)，与此同时，O\n\n## 原文\n\n**第1句**，\(opening.dropFirst(4))，与此同时，OpenAI 也来了。").isEmpty)
        #expect(PhoneBrief.summary(in: "## 市场\n\n" + long).isEmpty)
    }

    @Test func aChoiceWithoutArticlesIsNone() {
        #expect(PhoneBrief.picked("重点：没有编号\n其他：[1] 甲", count: 2) == nil)
        #expect(PhoneBrief.picked("重点：[1][2] 甲", count: 2) == .init(main: [0, 1], notes: "重点：[1][2] 甲"))
        #expect(PhoneBrief.picked("首页：[2] 乙\n重点：[2] 乙\n重点：[1] 甲", count: 2) == .init(main: [1, 0], notes: "首页：[2] 乙\n重点：[2] 乙\n重点：[1] 甲"))
        #expect(PhoneBrief.read("## 今天的重点\n\n1. **甲。** 乙[1]。", count: 1) == nil)
    }

    @Test func longTextsShareWhatShortOnesLeave() {
        func long(_ count: Int) -> String { String(repeating: "长", count: count) }
        #expect(PhoneBrief.share(["短", long(90), long(49)], 100) == ["短", long(50) + "……", long(49)])
        #expect(PhoneBrief.share(["甲", "乙"], 2) == ["甲", "乙"] && PhoneBrief.share([]).isEmpty)
    }

    @Test func whatThePersonHoldsTrueGoesToTheModel() async throws {
        world.answers { _ in "电网 [1]。" }
        let session = try session(), research = try #require(session.research)
        try await add(session, "a", "甲")
        let made = await research.create(name: "电网", kind: "competition"), file = research.file(try #require(made.id))
        await file.load()
        #expect(await file.addJudgement("排队时间明年会缩短", next: nil) == nil)
        await session.writeBrief()
        await session.episodes?.finished()
        let prompt = try #require(world.asked.first)
        #expect(prompt.contains("「电网」里的判断，") && prompt.contains("：排队时间明年会缩短"))
    }

    /// The one of yesterday is known, but not its numbers, nor what was written today. One of another account is left out.
    @Test func whatWasSaidBeforeIsKnown() async throws {
        let session = try session(), library = try #require(session.library), now = Date()
        func brief(_ id: String, _ title: String, _ words: String, at: Date, origin: String? = nil) async throws {
            let time = Int(at.timeIntervalSince1970)
            var entry = LocalLibrary.Entry(id: id, title: title, rev: 1, created: time, updated: time, category: "简报", source: PhoneBrief.source)
            entry.origin = origin
            try await library.make(entry, words + "\n\n## 出处\n\n1. 《甲》")
        }
        let day = PhoneBrief.day(now)
        try await brief("one", "昨天", "昨天讲过接入延期[1]。", at: day.addingTimeInterval(-3600))
        try await brief("first", "昨天", "昨天的第一稿[1]。", at: day.addingTimeInterval(-7200))
        try await brief("other", "前天", "别的账号的事[1]。", at: day.addingTimeInterval(-90_000), origin: "one")
        try await brief("today", "今天", "今天的事[1]。", at: day)
        let found = try await library.earlierBriefs(before: day, [])
        #expect(found == ["昨天\n昨天讲过接入延期。"])
        #expect(try await library.earlierBriefs(before: day, ["one"]).count == 2)
        #expect(PhoneBrief.writing(PhoneBrief.material([], .init(), earlier: found)).contains("昨天讲过接入延期。"))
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
        let lead = "排队时间延长10%，" + String(repeating: "审批比以往更慢，", count: 10) + "试点也受影响[1]。"
        let short = "排队时间延长10%[1]。"
        world.answers { $0.contains(lead) ? short : lead }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲")
        await session.writeBrief()
        await episodes.finished()
        #expect(world.asked.count == 2)
        let brief = try #require(try await briefs(session).first)
        #expect(brief.summary == short)
        #expect(await session.local?.edition()?.words == brief.summary)
        let body = try await session.library!.text(brief)
        #expect(body.hasPrefix(lead + "\n\n") && !body.contains(short))
    }

    /// A short sentence before one that does not fit would leave the card nearly empty.
    @Test func aCardThatWouldBeNearlyEmptyIsWrittenAgain() async throws {
        let lead = "临时接入暂停[1]。" + String(repeating: "审批延后，", count: 18) + "排队时间延长[1]。"
        let short = "临时接入暂停[1]。排队时间延长[1]。"
        world.answers { $0.contains(lead) ? short : lead }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲")
        await session.writeBrief()
        await episodes.finished()
        #expect(world.asked.count == 2)
        #expect(await session.local?.edition()?.words == short)
    }

    @Test(arguments: [
        "储能成本下降10%[1]。",
        "储能成本下降10%[2]。电网排队变长[1]。",
        "储能成本下降10%[1]。电网排队变长[3]。",
        "储能成本下降11%[1]。电网排队变长[2]。",
    ]) func anInvalidShorteningKeepsTheFirstStoryEvenWhenTheSecondFits(_ short: String) async throws {
        let second = "电网排队变长[2]。"
        let lead = "储能成本下降10%，" + String(repeating: "试点继续推进，", count: 12) + "等待复核[1]。" + second
        world.answers { $0.contains(lead) ? short : lead + "\n\n## 值得看\n- 新线路延期[3]。" }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲", hoursAgo: 1)
        try await add(session, "b", "乙", hoursAgo: 2)
        try await add(session, "c", "丙", hoursAgo: 3)
        await session.writeBrief()
        await episodes.finished()
        let brief = try #require(try await briefs(session).first)
        let body = try await session.library!.text(brief)
        #expect(world.asked.count == 2 && body.hasPrefix(lead + "\n\n"))
        #expect(brief.summary.hasPrefix("储能成本下降10%") && brief.summary.contains("…"))
        #expect(brief.summary.hasSuffix("等待复核[1]"))
        #expect(!brief.summary.contains(second) && PhoneBrief.width(brief.summary) <= PhoneBrief.room)
        #expect(await session.local?.edition()?.words == brief.summary)
    }

    @Test func droppingTheForecastOrReversingTheDirectionIsNotShortening() {
        let original = "新规预计仅限试点，成本下降10%[1]。"
        for reply in ["成本下降10%[1]。", "预计仅限试点，成本增长10%[1]。", "预计仅限试点，成本下降10倍[1]。"] {
            #expect(PhoneBrief.preview(original, shortened: reply) == original)
        }
        #expect(PhoneBrief.read("首句没有出处。次句有出处[1]。", count: 1) == nil)
        #expect(PhoneBrief.read("这只是链接[1](https://example.org)。\n\n## 值得看\n- 内容[1]。", count: 1) == nil)
    }

    @Test func aLongPreambleCannotHideOrReassignTheFinding() {
        let lead = String(repeating: "检修周期仍在复核，", count: 10) + "甲厂停产，乙厂或已复产[1][2]。"
        for reply in ["甲厂复产[1][2]。", "甲厂停产，乙厂已复产[1][2]。", ""] {
            let card = PhoneBrief.preview(lead, shortened: reply)
            #expect(card.hasSuffix("甲厂停产，乙厂或已复产[1][2]"))
            #expect(PhoneBrief.width(card) <= PhoneBrief.room)
        }
    }

    @Test func aShortLeadKeepsItsSourcesAndNumbersBodySourcesWithoutAskingAgain() async throws {
        world.answers { _ in "电网排队变长[3][1]。\n\n## 值得看\n- 新建线路延期[2]。" }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲", hoursAgo: 1)
        try await add(session, "b", "乙", hoursAgo: 2)
        try await add(session, "c", "丙", hoursAgo: 3)
        await session.writeBrief()
        await episodes.finished()
        let brief = try #require(try await briefs(session).first)
        let body = try await session.library!.text(brief)
        #expect(world.asked.count == 1 && brief.sources == ["c", "a", "b"])
        #expect(brief.summary == "电网排队变长[1][2]。")
        #expect(await session.local?.edition()?.words == brief.summary)
        #expect(body.hasPrefix(brief.summary + "\n\n") && body.contains("新建线路延期[3]。"))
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
        let first = "储能正在补位，" + String(repeating: "试点仍在推进，", count: 12)
        let second = String(repeating: "排队时间继续延长，", count: 10)
        let lead = first + "[1][2]。" + second + "[3]。"
        world.answers { prompt in
            if prompt.contains(lead) { throw URLError(.notConnectedToInternet) }
            return lead
        }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "甲", hoursAgo: 1)
        try await add(session, "b", "乙", hoursAgo: 2)
        try await add(session, "c", "丙", hoursAgo: 3)
        await session.writeBrief()
        await episodes.finished()
        #expect(episodes.jobs.first?.state == .done && world.asked.count == 2)
        let brief = try #require(try await briefs(session).first)
        let body = try await session.library!.text(brief)
        let words = try #require(await session.local?.edition()?.words)
        #expect(words == brief.summary && body.hasPrefix(lead + "\n\n"))
        let parts = words.components(separatedBy: "…")
        #expect(parts.count == 2 && first.hasPrefix(parts[0]) && !parts[0].isEmpty)
        #expect(parts.last == "[1][2]" && PhoneBrief.width(words) <= PhoneBrief.room, "\(words)")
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
