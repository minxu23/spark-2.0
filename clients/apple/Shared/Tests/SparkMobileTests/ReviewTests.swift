import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// Translations, questions and reports that the phone makes with the model of the person. The model here is a made one.
@MainActor @Suite final class ReviewTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-reviews-" + UUID().uuidString)
    private let world = World(), keys = Keys(), store = MemoryStore()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func session(hasModel: Bool = true) throws -> MobileSession {
        let session = MobileSession(store: store, notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, loadFeed: world.load, keys: keys, askModel: world.model,
                                    hear: { _, _, _ in [] }, send: FakeService().send)
        held.append(session)
        session.showLibrary()
        if hasModel { #expect(try #require(session.episodes).assistant.save(ModelChoice(provider: .openRouter, model: "maker/model"), key: "synthetic") == nil) }
        return session
    }

    private nonisolated static let english = """
    # A quiet morning

    The first paragraph talks about how people plan a quiet morning and what they leave out of it.

    ![A picture](https://example.com/a.png)

    - The first item of the list is about tea
    - The second item of the list is about bread

    ```
    let code = stays
    ```

    The last paragraph says that nobody has to finish anything before noon, which surprised the author a lot.
    """

    @discardableResult private func add(_ session: MobileSession, _ id: String, _ title: String, _ body: String, category: String = "剪藏", source: String = "报", daysAgo: Int = 0,
                                        writer: String? = nil, tldr: String = "", origin: String? = nil) async throws -> String {
        let time = Int(Date().timeIntervalSince1970) - daysAgo * 86_400
        var entry = LocalLibrary.Entry(id: id, title: title, rev: 1, created: time, updated: time, category: category, source: source, summary: tldr)
        (entry.writer, entry.origin) = (writer, origin)
        let library = try #require(session.library)
        try await library.make(entry, body)
        return id
    }

    private func body(_ session: MobileSession, _ id: String) async throws -> String { try await #require(session.local).client.reader(kind: .doc, id: id).body }

    /// Translates every numbered paragraph of a prompt.
    private nonisolated static func translated(_ prompt: String) -> String {
        prompt.components(separatedBy: "\n").compactMap { line in
            line.firstMatch(of: #/^\[(\d+)\] (.*)/#).map { "[\($0.1)] 这是译文" + String(repeating: "安静", count: max(0, $0.2.count / 6 - 2)) }
        }.joined(separator: "\n")
    }

    // MARK: Translation

    @Test func theTextComesBackWhole() {
        for text in [Self.english, "", "\n\n", "a b\nc d\n\n\n1. one two\n2. three four\n\nend of it", "```\nopen fence\n\nmore", "> quoted words here\n\nplain words here", "Windows words\r\n\r\nmore words"] {
            #expect(ArticleTranslation.pieces(text).map { $0.original + $0.gap }.joined() == text.replacing("\r\n", with: "\n"))
        }
    }

    @Test func linesOfWindowsAndLongFencesAreUnderstood() {
        #expect(ArticleTranslation.missing("Windows words here\r\n\r\nmore words here\r\n\r\nand the last ones") == 3)
        #expect(ArticleTranslation.missing("Words above it\n\n````\n```\nlet code = stays the same\n```\nmore code of it\n````\n\nWords below it") == 2)
    }

    /// The person marked something before, and it still stands on its own words afterwards.
    @Test func highlightsStayOnTheirWordsWhenATranslationComes() async throws {
        world.answers(Self.translated)
        let session = try session(), episodes = try #require(session.episodes)
        let id = try await add(session, "a", "A quiet morning", Self.english)
        let page = try #require(session.local).page(kind: .doc, id: id, title: "", updated: 0)
        await page.open()
        let last = try #require(Passage.all(in: page.current).last), mark = try #require(page.highlight(4..<18, at: last.path)), quote = page.spots[mark]?.quote
        episodes.translate(id, title: "")
        await episodes.finished()
        await page.open()
        #expect(try await body(session, id).contains("这是译文"))
        #expect(quote == "last paragraph" && page.spots[mark]?.quote == quote && page.spots[mark]?.path != last.path, "\(String(describing: page.spots[mark]))")
    }

    @Test func anArticleIsTranslatedOnceAndCanBeTakenApartAgain() async throws {
        world.answers(Self.translated)
        let session = try session(), episodes = try #require(session.episodes)
        let id = try await add(session, "a", "A quiet morning", Self.english)
        await episodes.look(id)
        #expect(episodes.offers[id]?.canTranslate == true)
        #expect(world.asked.isEmpty)
        episodes.translate(id, title: "A quiet morning")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done, "\(episodes.job(id)?.words ?? "")")
        #expect(world.asked.count == 1 && world.asked[0].contains("英文段落翻译成中文"))
        let text = try await body(session, id)
        #expect(text.contains("> - 这是译文") && text.contains("let code = stays") && !text.contains("> let code"))
        #expect(ArticleTranslation.original(text).filter { !$0.isWhitespace } == Self.english.filter { !$0.isWhitespace })
        #expect(Bilingual(ArticleBlock.parse(text)) != nil)
        // There is nothing left to do, but a summary can still be asked for if the text is long enough.
        #expect(episodes.offers[id]?.canTranslate == false && episodes.offers[id]?.writer == nil)
    }

    @Test func whatWouldNotBeKnownAgainIsNoTranslation() {
        let pieces = ArticleTranslation.pieces("## Introducing GPT-5\n\nSome more words here")
        #expect(!ArticleTranslation.fits("GPT-5", pieces[0]) && ArticleTranslation.fits("GPT-5 来了", pieces[0]) && ArticleTranslation.fits("Introducing GPT-5", pieces[0]))
        #expect(ArticleTranslation.missing("日本語の文章がここにあります。\n\n> これは引用された文です。") == 2)
    }

    @Test func aSecondTryAsksOnlyForWhatIsMissing() async throws {
        world.answers { prompt in Self.translated(prompt.components(separatedBy: "\n").filter { !$0.contains("nobody has to finish") }.joined(separator: "\n")) }
        let session = try session(), episodes = try #require(session.episodes)
        let id = try await add(session, "a", "A quiet morning", Self.english)
        episodes.translate(id, title: "")
        await episodes.finished()
        #expect(ArticleTranslation.missing(try await body(session, id)) == 1)
        let before = world.asked.count
        world.answers(Self.translated)
        episodes.translate(id, title: "")
        await episodes.finished()
        #expect(world.asked.dropFirst(before).allSatisfy { !$0.contains("The first paragraph") })
        #expect(ArticleTranslation.missing(try await body(session, id)) == 0)
    }

    /// One paragraph alone comes back without its number, or with a footnote that looks like one.
    @Test func whatIsLeftIsTranslatedAlsoWithoutANumber() async throws {
        world.answers { prompt in Self.translated(prompt.components(separatedBy: "\n").filter { !$0.contains("nobody has to finish") }.joined(separator: "\n")) }
        let session = try session(), episodes = try #require(session.episodes)
        let id = try await add(session, "a", "A quiet morning", Self.english)
        func again() async -> Episodes.Job? { episodes.translate(id, title: ""); await episodes.finished(); return episodes.job(id) }
        _ = await again()
        #expect(ArticleTranslation.missing(try await body(session, id)) == 1)
        world.answers { _ in "很抱歉，我无法翻译。" }
        var job = await again()
        #expect(job?.state == .done && job?.words == "其余译文都在，有1段模型没有译出", "\(job?.words ?? "")")
        world.answers { _ in "最后一段说，中午之前什么都不必做完。" }
        job = await again()
        #expect(job?.state == .done && job?.words == "已配上中文译文", "\(job?.words ?? "")")
        #expect(ArticleTranslation.missing(try await body(session, id)) == 0)
        let (found, _) = try await SpeechScript.translated(["See this line\n[2] and its footnote"], langName: "英文") { _, _, _ in "[1] 看这一行\n[2] 和它的脚注" }
        #expect(found[1] == "看这一行\n[2] 和它的脚注")
    }

    /// A name stays as it is, a heading may end with a full stop, and a note for the stage is no paragraph. Nothing of it may fail for ever.
    @Test func namesAndHeadingsDoNotStayOpenForEver() {
        func piece(_ text: String) -> ArticleTranslation.Piece { ArticleTranslation.pieces(text)[0] }
        #expect(ArticleTranslation.usable("安静的早晨。", for: piece("## A quiet morning")) == "安静的早晨")
        #expect(ArticleTranslation.usable("先停。再想。", for: piece("## Stop first. Then think.")) == "先停。再想")
        #expect(ArticleTranslation.usable("GPT-5", for: piece("## Introducing GPT-5")) == nil)
        #expect(ArticleTranslation.usable("GPT-5", for: piece("## Introducing GPT-5"), settles: true) == "Introducing GPT-5")
        #expect(ArticleTranslation.usable("Words that go on", for: piece(String(repeating: "Words that go on ", count: 8) + "and on"), settles: true) == nil)
        #expect(ArticleTranslation.missing("[applause]\n\n**Host**: [music]") == 0)
    }

    /// A picture arrives, or the Mac sends its version, while the model is at work.
    @Test func aTextThatChangesMeanwhileKeepsTheChangeAndGetsItsTranslation() async throws {
        let session = try session(), id = try await add(session, "a", "A quiet morning", Self.english), library = try #require(session.library)
        let rest = try #require(try await library.rest(id))
        _ = try await library.amend(id, over: rest.rev, text: rest.text.replacing("https://example.com/a.png", with: "attachments/a.png"))
        // These were made from the text before the picture came.
        let pieces = ArticleTranslation.pieces(Self.english).filter(\.wants)
        let result = try #require(try await library.translate(id, Dictionary(uniqueKeysWithValues: pieces.map { ($0.marker + $0.source, "这是译文") })))
        let text = try await body(session, id)
        #expect(result.placed == pieces.count && result.missing == 0 && text.contains("attachments/a.png") && ArticleTranslation.missing(text) == 0)
        #expect(try await library.translate(id, ["Words that are gone": "译文"])?.placed == 0)
    }

    /// Lines with nothing but a word joiner, as X keeps them. The numbers of the paragraphs stay.
    @Test func anUnseenLineTakesNoRoom() {
        #expect(ArticleBlock.parse("一段\n\n\u{2060}\n\n二段").map(\.paragraph) == [0, 2])
        #expect(ArticleBlock.parse("一段\n\n>\n\n二段").map(\.paragraph) == [0, 2])
    }

    @Test func aRefusalCostsOneQuestionAndChangesNothing() async throws {
        world.answers { _ in throw ModelClient.Failure("密钥不对", isRefusal: true) }
        let session = try session(), episodes = try #require(session.episodes)
        let id = try await add(session, "a", "A quiet morning", Self.english)
        episodes.translate(id, title: "")
        await episodes.finished()
        #expect(world.asked.count == 1 && episodes.job(id)?.state == .failed)
        #expect(try await body(session, id) == Self.english)
    }

    @Test func aTextWithATranslationAndAnswersGetsItsSummaryWithoutThem() async throws {
        let long = Self.english + "\n\n" + (0..<8).map { "Paragraph number \($0) tells a little more about mornings, about tea and about reading slowly." }.joined(separator: "\n\n")
        world.answers { $0.contains("你是资讯编辑") ? "TLDR: 一句话\n- 要点一" : Self.translated($0) }
        let session = try session(), episodes = try #require(session.episodes)
        let id = try await add(session, "a", "A quiet morning", long)
        episodes.translate(id, title: "")
        await episodes.finished()
        _ = try await session.library!.append([.init(q: "为什么？", a: "## 因为\n\n安静。")], to: id, accounts: [])
        #expect(episodes.offers[id]?.canSum == true)
        episodes.start(id, title: "")
        await episodes.finished()
        let prompt = try #require(world.asked.last)
        #expect(prompt.contains("你是资讯编辑") && !prompt.contains("这是译文") && !prompt.contains("为什么？"))
        let text = try await body(session, id)
        #expect(text.contains("## 小结") && text.contains("## 追问\n\n### 为什么？\n\n#### 因为") && ArticleTranslation.missing(text) == 0)
        #expect(text.components(separatedBy: "## 追问").count == 2)
        _ = try await session.library!.append([.init(q: "还有呢？", a: "```\nopen")], to: id, accounts: [])
        let more = try await body(session, id)
        #expect(more.components(separatedBy: "## 追问").count == 2 && more.hasSuffix("### 还有呢？\n\n```\nopen\n```\n"))
    }

    @Test func aHeadingOfTheArticleItselfIsNoPlaceForAnswers() {
        #expect(FollowUp.before("正文\n\n## 追问\n\n作者自己写的") == "正文\n\n## 追问\n\n作者自己写的")
        #expect(FollowUp.before("正文\n\n## 追问\n\n### 问\n\n答") == "正文")
    }

    // MARK: Reports

    private nonisolated static let report = "TITLE: 早晨与留白\n## 共同的线索\n大家都说要留白。"

    @Test func chosenArticlesBecomeOneReport() async throws {
        world.answers { _ in Self.report }
        let session = try session(), episodes = try #require(session.episodes)
        for name in ["a", "b", "c"] { try await add(session, name, "标题 \(name)", "正文 \(name)。" + String(repeating: "说一点早晨。", count: 40)) }
        let review = Review(.picked, articles: ["a", "b"])
        let outlook = await episodes.outlook(review)
        #expect(outlook == .init(articles: 2, questions: 1, problem: nil) && world.asked.isEmpty)
        #expect(await episodes.outlook(Review(.picked, articles: ["a"])).problem != nil)
        episodes.start(review)
        episodes.start(review)
        #expect(episodes.jobs.count == 1)
        await episodes.finished()
        let job = try #require(episodes.jobs.first)
        #expect(job.state == .done && job.title == "综合小结：早晨与留白", "\(job.words)")
        #expect(world.asked.count == 1 && world.asked[0].contains("标题 a") && !world.asked[0].contains("标题 c"))
        let entry = try #require(try await session.library!.entry(job.id))
        #expect(entry.category == "报告" && entry.sources == ["a", "b"] && entry.origin == nil && entry.writer?.contains("maker/model") == true)
        let text = try await body(session, job.id)
        #expect(text.contains("大家都说要留白") && text.contains("## 出处") && text.contains("《标题 b》") && !text.contains("TITLE"))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Local/Reports/\(job.id)").path))
        // A report is no material for the next one.
        #expect(try await session.library!.texts().count == 3)
    }

    /// Every question is answered once, wherever the work breaks off, and the report is written once.
    @Test func anInterruptedReportGoesOnWhereItStopped() async throws {
        let first = try session(), topics = 5
        for number in 0..<topics { try await add(first, "n\(number)", "早晨 \(number)", String(repeating: "早晨要留白，不要排满。", count: 40), daysAgo: number * 90, writer: "x", tldr: "一句话 \(number)") }
        let answers: @Sendable (String) throws -> String = { prompt in
            if prompt.contains("摘") && prompt.contains("判断") && !prompt.contains("检验") { return Self.claims }
            if prompt.contains("相关") && prompt.contains("片段：") { return (1...topics).map { "\($0) | 5 | 直接说这个" }.joined(separator: "\n") }
            return Self.report
        }
        var stops = 0, complete = [String]()
        // Let through one more question each time.
        for allowed in 1...12 {
            let counter = Counter()
            let known = world.asked.count
            world.answers { prompt in
                guard counter.next() <= 1 else { throw URLError(.notConnectedToInternet) }
                return try answers(prompt)
            }
            let session = try session(), episodes = try #require(session.episodes)
            if allowed == 1 { episodes.start(Review(.topic, topic: "早晨")) } else { episodes.goOn() }
            await episodes.finished()
            complete += world.asked.dropFirst(known).prefix(1)
            if episodes.jobs.first?.state == .done { break }
            #expect(episodes.jobs.first?.state == .waiting, "\(episodes.jobs.first?.words ?? "")")
            stops += 1
        }
        #expect(stops > 1 && Set(complete).count == complete.count)
        let reports = try await first.library!.all().filter { $0.category == "报告" }
        // Another session wrote it, so the first one reads the folder anew.
        let fresh = LocalLibrary(root.appending(path: "Local"))
        #expect(reports.count <= 1)
        #expect(try await fresh.all().filter { $0.category == "报告" }.count == 1)
    }

    private nonisolated static let claims = "1 | 早晨会越来越长 | 作者 | 一年"
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
    }

    @Test func anAnswerWithoutATextIsAskedForAgain() async throws {
        world.answers { _ in "TITLE: 只有标题" }
        let session = try session(), episodes = try #require(session.episodes)
        for id in ["a", "b"] { try await add(session, id, "标题 " + id, String(repeating: "早晨要留白。", count: 40)) }
        episodes.start(Review(.picked, articles: ["a", "b"]))
        await episodes.finished()
        let id = try #require(episodes.jobs.first?.id)
        #expect(episodes.job(id)?.state == .failed)
        world.answers { _ in "TITLE:\n## 这几篇在讲什么\n都说要留白。" }
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done && world.asked.count == 2)
        #expect(try await body(session, id).contains("## 这几篇在讲什么"))
    }

    @Test func claimsAreCheckedAgainstWhatCameLater() async throws {
        world.answers { $0.contains("只输出 JSON 行") ? #"{"claim": "早晨会变长", "who": "作者", "source": 1, "horizon": "一年"}"# : "## 检验结果\n应验了。\n```\n没有结束的代码" }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "旧的", "早晨会越来越长。", daysAgo: 300, writer: "x", tldr: "一句话", origin: "one")
        try await add(session, "b", "新的", "早晨变长了。", writer: "x", tldr: "一句话")
        episodes.start(Review(.claims))
        await episodes.finished()
        let job = try #require(episodes.jobs.first), text = try await body(session, job.id)
        #expect(job.state == .done && world.asked.count == 2, "\(job.words)")
        #expect(world.asked[1].contains("[C1] 早晨会变长（作者") && world.asked[1].contains("[E1] 《新的》"))
        #expect(text.contains("应验了") && text.contains("代码\n```\n\n## 出处") && text.contains("《旧的》"))
        #expect(try await session.library!.entry(job.id)?.origin == "one")
    }

    /// The others were sent already, so what they bring is kept, and another try asks for the one that failed.
    @Test func aBatchThatFailsDoesNotCostTheOthers() async throws {
        let counter = Counter()
        let answers: @Sendable (String) throws -> String = { prompt in
            if prompt.contains("你是检索助手") { return "含义|A|书店|书店|1\n近期|A\nA|3|书店" }
            if prompt.contains("片段：") { return (1...15).map { "\($0) | 5 | 讲这个" }.joined(separator: "\n") }
            return Self.report
        }
        world.answers { prompt in
            if prompt.contains("片段："), counter.next() == 1 { throw ModelClient.Failure("服务出错") }
            return try answers(prompt)
        }
        let session = try session(), episodes = try #require(session.episodes)
        for place in 0..<40 { try await add(session, "s\(place)", "书店 \(place)", "说的是第 \(place) 家书店。") }
        episodes.start(Review(.topic, topic: "书店"))
        await episodes.finished()
        let id = try #require(episodes.jobs.first?.id)
        #expect(episodes.job(id)?.state == .failed)
        world.answers(answers)
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done, "\(episodes.job(id)?.words ?? "")")
        // One about the meaning, three batches, one of them again, and the report.
        #expect(world.asked.count == 6 && Set(world.asked).count == 5)
    }

    @Test func claimsOnATopicAreNotPaidForWithoutSummaries() async throws {
        let session = try session(), episodes = try #require(session.episodes)
        for place in 0..<20 { try await add(session, "s\(place)", "书店 \(place)", "说的是书店。", daysAgo: place * 30) }
        #expect(await episodes.outlook(Review(.claims, topic: "书店")).problem != nil)
        episodes.start(Review(.claims, topic: "书店"))
        await episodes.finished()
        #expect(episodes.jobs.first?.state == .failed && world.asked.isEmpty)
    }

    @Test func claimsNeedSomethingThatCameLater() async throws {
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "旧的", "早晨会越来越长。", daysAgo: 300, writer: "x", tldr: "一句话")
        #expect(await episodes.outlook(Review(.claims)).problem?.contains("没有可以对照的") == true)
        try await add(session, "b", "新的", "早晨变长了。", writer: "x", tldr: "一句话")
        #expect(await episodes.outlook(Review(.claims)).problem == nil)
    }

    /// Text from outside may begin many pictures and end none.
    @Test(.timeLimit(.minutes(1))) func hostileTextIsReadQuickly() async throws {
        let session = try session()
        try await add(session, "a", "怪文", String(repeating: "![", count: 150_000) + String(repeating: "![a](", count: 50_000) + " ![图](<attachments/a (1).png>)![见 [1]](https://a.example/attachments_(b).png \"题\")尾巴")
        let begun = Date(), text = try #require(try await session.library!.texts().first), whole = try text.whole(.max)
        #expect(whole?.hasSuffix("尾巴") == true && whole?.contains("attachments") == false && Date().timeIntervalSince(begun) < 5)
    }

    @Test func aTopicIsAlsoFoundByTheTitleAlone() async throws {
        let session = try session()
        try await add(session, "a", "小城的旧书店", "说的是一条街。")
        try await add(session, "b", "别的事", "说说晚饭。")
        let texts = try await session.library!.texts()
        let sought = TopicSearch.Sought(meaning: "", terms: [.init(word: "书店", weight: 3)], remark: "", sampled: [])
        #expect(try TopicSearch.candidates(sought, in: texts).map(\.id) == ["a"])
    }

    /// Nobody is asked which meaning is wanted, so the one that most articles have is taken, and the report says so.
    @Test func ofSeveralMeaningsTheCommonOneIsTaken() async throws {
        let session = try session()
        for place in 0..<4 { try await add(session, "\(place)", "文章 \(place)", "这里说到 Agent 的事，编号 \(place)。") }
        let sought = try await TopicSearch.seek("Agent", in: try await session.library!.texts(), now: .now) { _, _, _ in
            "含义|A|中介|房产中介|1\n含义|B|智能体|会用工具的模型|2,3,4\n近期|-\nA|3|中介\nB|3|智能体"
        }
        #expect(sought.meaning == "会用工具的模型" && sought.terms.contains { $0.word == "智能体" })
        #expect(sought.remark == "「Agent」有几种含义（中介、智能体），按「智能体」检索")
    }

    @Test func anotherTryLooksForNewArticles() async throws {
        world.answers { $0.contains("你是检索助手") ? "含义|A|书店|书店|1\n近期|A\nA|3|书店" : $0.contains("检索筛选") ? "1|5|讲这个\n2|5|讲这个\n3|5|讲这个" : Self.report }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "小城的旧书店", "说的是一条街。")
        episodes.start(Review(.topic, topic: "书店"))
        await episodes.finished()
        let id = try #require(episodes.jobs.first?.id)
        #expect(episodes.job(id)?.state == .failed && episodes.job(id)?.words.contains("只有1篇") == true, "\(episodes.job(id)?.words ?? "")")
        for name in ["b", "c"] { try await add(session, name, "又一家书店 \(name)", "说的是另一条街。") }
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done, "\(episodes.job(id)?.words ?? "")")
        #expect(try await session.library!.entry(id)?.sources?.count == 3)
    }

    @Test func oneRefusalEndsAReport() async throws {
        world.answers { _ in throw ModelClient.Failure("密钥不对", isRefusal: true) }
        let session = try session(), episodes = try #require(session.episodes)
        for number in 0..<4 { try await add(session, "n\(number)", "早晨 \(number)", String(repeating: "早晨要留白。", count: 80)) }
        for kind in [Review(.topic, topic: "早晨"), Review(.clips, days: 30)] {
            let before = world.asked.count
            episodes.start(kind)
            await episodes.finished()
            #expect(world.asked.count == before + 1)
        }
        #expect(try await session.library!.all().allSatisfy { $0.category != "报告" })
    }

    @Test func aReportThatWasTakenOffTheListLeavesNothing() async throws {
        world.answers { _ in throw URLError(.notConnectedToInternet) }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "早晨", String(repeating: "早晨要留白。", count: 80))
        episodes.start(Review(.clips, days: 30))
        await episodes.finished()
        let id = try #require(episodes.jobs.first?.id)
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "Local/Reports/\(id)").path))
        episodes.remove(id)
        for _ in 0..<100 where FileManager.default.fileExists(atPath: root.appending(path: "Local/Reports/\(id)").path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Local/Reports/\(id)").path))
    }

    @Test func onlyWhatWasOnTheScreenLongEnoughWasRead() async throws {
        world.answers { _ in Self.report }
        let session = try session(), episodes = try #require(session.episodes)
        for name in ["a", "b"] { try await add(session, name, "标题 \(name)", String(repeating: "早晨要留白。", count: 80)) }
        #expect(await episodes.outlook(Review(.reading)).problem != nil)
        let page = try #require(session.local?.page(kind: .doc, id: "a", title: "标题 a", updated: 0))
        await page.open()
        #expect(await episodes.outlook(Review(.reading)).articles == 0)
        page.stayed()
        #expect(await episodes.outlook(Review(.reading)).articles == 1)
        episodes.start(Review(.reading))
        await episodes.finished()
        #expect(world.asked.count == 1 && world.asked[0].contains("标题 a") && !world.asked[0].contains("标题 b"))
        // It counted for this span only.
        page.stayed(Date.now.addingTimeInterval(-10 * 86_400))
        #expect(await episodes.outlook(Review(.reading, days: 7)).articles == 0)
        #expect(await episodes.outlook(Review(.reading, days: 30)).articles == 1)
    }

    /// What came from an account goes back to no other one, also not in the words of a report.
    @Test func aReportBelongsToTheAccountOfItsSources() async throws {
        world.answers { _ in Self.report }
        let session = try session(), episodes = try #require(session.episodes), text = String(repeating: "早晨要留白。", count: 80)
        try await add(session, "own", "自己的", text)
        try await add(session, "one", "甲的", text, origin: "one")
        try await add(session, "two", "乙的", text, origin: "two")
        // A note can come from an account although its article is the person's own.
        try await add(session, "noted", "有笔记的", text)
        session.local?.store.change(.init(kind: .doc, id: "noted")) { ($0.reflection, $0.reflectionOrigin) = ("丙写的", "three") }
        for (articles, origin) in [(["own", "one"], "one"), (["one", "two"], "several"), (["own", "noted"], "three")] {
            episodes.start(Review(.picked, articles: articles))
            await episodes.finished()
            #expect(try await session.library!.entry(try #require(episodes.jobs.last?.id))?.origin == origin)
        }
    }

    // MARK: Questions

    @Test func anAnswerStaysUntilThePersonClearsItAndGoesIntoTheArticle() async throws {
        world.answers { _ in "因为早晨安静。" }
        let session = try session(), episodes = try #require(session.episodes)
        let id = try await add(session, "a", "早晨", String(repeating: "早晨要留白。", count: 80))
        let talk = episodes.discussion(.article(id))
        #expect(await talk.ask("为什么？"))
        #expect(world.asked.count == 1 && world.asked[0].contains("下面是一篇文章的正文") && !world.asked[0].contains("论文"))
        let next = try self.session(), again = try #require(next.episodes).discussion(.article(id))
        await again.load()
        #expect(again.turns.map(\.answer) == ["因为早晨安静。"] && again.canKeep)
        await again.keep()
        #expect(!again.canKeep && again.problem == nil)
        #expect(try await body(next, id).hasSuffix("## 追问\n\n### 为什么？\n\n因为早晨安静。\n"))
        #expect(await again.ask("还有呢？"))
        #expect(world.asked[1].contains("问：为什么？") && !world.asked[1].contains("## 追问"))
        await again.keep()
        #expect(try await body(next, id).components(separatedBy: "### 为什么？").count == 2)
        await again.clear()
        #expect(again.turns.isEmpty && !FileManager.default.fileExists(atPath: root.appending(path: "Local/Questions/a").path))
    }

    /// The app may end after the article was written and before it knows that.
    @Test func answersAreKeptOnce() {
        let turns = [FollowUp.Turn(q: "为什么？", a: "安静。"), .init(q: "还有呢？", a: "没有了。")]
        let once = FollowUp.appending("正文", [turns[0]])
        #expect(FollowUp.appending(once, turns) == FollowUp.appending("正文", turns))
        // A shorter answer to the same question is another one.
        #expect(FollowUp.appending(once, [.init(q: "为什么？", a: "安")]).hasSuffix("### 为什么？\n\n安\n"))
    }

    /// A report of the person's own can stand on an article that has the words of an account by now.
    @Test func answersMadeOfAnAccountsWordsBelongToIt() async throws {
        world.answers { _ in "因为早晨安静。" }
        let session = try session(), episodes = try #require(session.episodes), library = try #require(session.library)
        try await add(session, "x", "来源", String(repeating: "早晨要留白。", count: 80), origin: "one")
        _ = try await library.report("report-r", title: "我的复盘", body: "正文", summary: "", writer: "m", sources: ["x"], accounts: [])
        let talk = episodes.discussion(.article("report-r"))
        #expect(await talk.ask("为什么？"))
        await talk.keep()
        #expect(try await library.entry("report-r")?.origin == "one")
    }

    @Test func aQuestionThatFailsIsNotLostAndCostsNothingMore() async throws {
        world.answers { _ in throw ModelClient.Failure("密钥不对", isRefusal: true) }
        let session = try session(), talk = try #require(session.episodes).discussion(.library)
        try await add(session, "a", "早晨", "早晨要留白。")
        #expect(await !talk.ask("早晨怎么过？"))
        #expect(world.asked.count == 1 && talk.turns.isEmpty && talk.problem != nil && !talk.isBusy)
    }

    /// The words to look for were paid for already when the second question fails.
    @Test func aQuestionThatIsSentAgainPaysOnlyForWhatIsMissing() async throws {
        world.answers { if $0.contains("[1]") { throw URLError(.networkConnectionLost) } else { return "早晨 留白" } }
        let session = try session(), talk = try #require(session.episodes).discussion(.library)
        try await add(session, "a", "早晨", String(repeating: "早晨要留白。", count: 80))
        talk.draft = "早晨怎么过？"
        #expect(await !talk.ask(talk.draft))
        #expect(talk.draft == "早晨怎么过？" && talk.problem != nil)
        let before = world.asked.count
        world.answers { _ in "要留白 [1]。" }
        #expect(await talk.ask(talk.draft), "\(talk.problem ?? "")")
        #expect(world.asked.count == before + 1 && talk.draft.isEmpty && talk.turns.count == 1)
    }

    @Test func aLongArticleSaysHowMuchOfItWasSent() async throws {
        world.answers { _ in "在开头。" }
        let session = try session(), episodes = try #require(session.episodes)
        let id = try await add(session, "a", "长文", String(repeating: "很长的一段话。\n\n", count: 45_000))
        let talk = episodes.discussion(.article(id))
        #expect(await talk.ask("在哪？"))
        let all = 45_000 * 9 - 2
        #expect(talk.turns[0].remark.contains("前 \(EpisodePrompt.most * 100 / all)%"), "\(talk.turns[0].remark)")
    }

    @Test func aQuestionToTheLibraryNamesItsSourcesAndBecomesAReport() async throws {
        world.answers { $0.contains("检索词") && !$0.contains("[1]") ? "早晨 留白" : "要留白 [1]。" }
        let session = try session(), episodes = try #require(session.episodes)
        try await add(session, "a", "怎样过早晨", String(repeating: "早晨要留白。", count: 80))
        try await add(session, "b", "别的事", "说说晚饭。")
        let talk = episodes.discussion(.library)
        #expect(await talk.ask("早晨怎么过？"), "\(talk.problem ?? "")")
        #expect(talk.turns[0].sources.map(\.id) == ["a"], "\(world.asked)")
        await talk.keep()
        let id = try #require(talk.report)
        #expect(try await session.library!.entry(id)?.sources == ["a"])
        #expect(try await body(session, id).contains("怎样过早晨"))
        // Thrown away, it is not kept any more, and can be kept again.
        #expect(!talk.canKeep)
        try await session.library!.setArchived(id, true)
        await talk.load()
        #expect(talk.canKeep && talk.report == nil)
        await talk.keep()
        #expect(talk.report != nil && talk.report != id && !talk.canKeep)
        // Nothing fits, so nothing more is asked.
        world.answers { _ in "火星" }
        let before = world.asked.count
        #expect(await talk.ask("火星呢？"))
        #expect(world.asked.count == before + 1 && talk.turns[1].answer == DiscussPrompt.notFound)
        // Everything that there is.
        world.answers { $0.contains("[1]") ? "有一篇 [1]。" : "早晨\n列全：是" }
        #expect(await talk.ask("有哪些早晨的？"))
        #expect(talk.turns[2].sources.map(\.id) == ["a"] && world.asked.last?.contains("说说晚饭") == false)
    }

    /// The same cases that Spark 1.0 checks on both of its sides.
    @Test func theReplyWithTheWordsIsReadAsIn1_0() throws {
        struct Cases: Decodable {
            struct Case: Decodable {
                struct Want: Decodable { let terms: [String]; let full: Bool; let start, end: String }
                let raw, question: String
                let want: Want
            }
            let replies: [Case]
        }
        let data = try Data(contentsOf: #require(Bundle.module.url(forResource: "discuss_query_cases", withExtension: "json", subdirectory: "Fixtures")))
        for one in try JSONDecoder().decode(Cases.self, from: data).replies {
            let reply = DiscussPrompt.parseReply(one.raw, question: one.question)
            #expect(reply.terms == one.want.terms && reply.full == one.want.full && reply.start == one.want.start && reply.end == one.want.end, "\(one.raw)")
        }
    }
}

extension LocalLibrary {
    func make(_ entry: Entry, _ body: String) throws {
        _ = try all()
        try create(entry, body: body, files: [])
    }
}
