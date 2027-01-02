package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.time.ZoneId
import java.time.ZonedDateTime
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The brief that the phone writes once a day. All material is made up, and so is the model. The cases are those of `DailyBriefTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class DailyBriefTest {
    @Test fun cardSkipsBothGenerationDates() {
        for (date in listOf("2026年1月2日 08:30", "2026年1月2日08:30")) {
            assertEquals("正文。", PhoneBrief.card("生成时间：$date\n\n正文。", false))
        }
    }

    private val root: File = Files.createTempDirectory("spark-brief").toFile()
    private var time = NOW
    private val asked = mutableListOf<String>()
    private var model: (String) -> String = { ANSWER }
    private val keys = object : ModelKeys {
        val all = mutableMapOf<String, String>()
        override fun key(name: String) = all[name]
        override fun set(name: String, key: String): Boolean { all[name] = key; return true }
    }
    private val load = object : FeedSource.Load {
        override suspend fun load(address: String, body: String?, mark: String?) = throw WebLoader.Refused(404)
        override suspend fun load(address: String, body: String?, mark: String?, headers: Map<String, String>) = throw WebLoader.Refused(404)
    }

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.session(choice: ModelChoice? = ModelChoice(ModelChoice.Provider.OPEN_ROUTER, "maker/weak")) = StandardTestDispatcher(testScheduler).let { here ->
        MobileSession(MemoryStore(), FakeService(), backgroundScope, here, File(root, "Reading"),
            Standalone(LocalLibrary(File(root, "Local"), here) { time }, { throw PageReader.Offline() }, { _, _ -> throw IOException("gone") }, { PictureFitter.Answer.Missing }, load, keys, { question ->
                val prompt = json.parseToJsonElement(question.body).jsonObject["messages"]!!.jsonArray[0].jsonObject["content"]!!.jsonPrimitive.content
                asked += prompt
                ModelClient.Reply(200, """{"choices":[{"finish_reason":"stop","message":{"content":${json.encodeToString(model(prompt))}}}]}""")
            })) { time }.also {
            it.showLibrary()
            if (choice != null) assertNull(it.episodes!!.assistant.save(choice, "synthetic"))
        }
    }

    private suspend fun MobileSession.add(id: String, title: String, body: String = "说的是电网。", category: String = "信息", hoursAgo: Int = 1, origin: String? = null) {
        val at = time - hoursAgo * 3600L
        library!!.make(LocalLibrary.Entry(id = id, title = title, rev = 1, created = at, updated = at, category = category, source = "某来源", origin = origin), body)
    }

    private suspend fun TestScope.write(session: MobileSession) {
        session.writeBrief()
        runCurrent()
        session.episodes!!.finished()
    }

    private val MobileSession.jobs get() = episodes!!.state.value.jobs
    private val MobileSession.status get() = episodes!!.briefStatus(episodes!!.state.value, episodes!!.assistant.state.value)
    private suspend fun MobileSession.briefs() = library!!.all().filter { it.category == "简报" }
    private suspend fun MobileSession.card() = openLibrary()!!.edition()

    @Test fun oneADayWithTheStrongModel() = runTest {
        val session = session()
        session.add("a", "甲", hoursAgo = 1)
        session.add("b", "乙", hoursAgo = 2, origin = "one")
        session.add("old", "旧的", hoursAgo = 30)
        session.add("report", "报告", category = "报告")
        write(session)
        val job = session.jobs.single()
        assertEquals(job.words, Episodes.Job.Step.DONE, job.step)
        assertTrue(job.isBrief && job.review == null && job.hasPage)
        assertNull(session.status)
        val prompt = asked.single()
        assertTrue("《甲》" in prompt && "《乙》" in prompt && "旧的" !in prompt && "《报告》" !in prompt)
        assertTrue(prompt, "（某来源，${day(time - 3600)} 收到）" in prompt && "今天是 ${day(time)}，" in prompt)
        val brief = session.briefs().single()
        // Not the model for everything else.
        assertEquals("OpenRouter · anthropic/claude-sonnet-5.6", brief.writer)
        assertEquals("今日简报", brief.source)
        assertEquals("one", brief.origin)
        assertEquals(listOf("b", "a"), brief.sources)
        val edition = session.card()!!
        assertEquals(Edition.Kind.BRIEF, edition.kind)
        assertEquals("电网排队变长[1]。储能在补位[2]。", edition.words)
        session.add("c", "丙", hoursAgo = 0)
        write(session)
        assertEquals(1, asked.size)
        // The next day has only what came since.
        assertTrue(!session.episodes!!.isBriefDue())
        time += 86_400
        assertTrue(session.episodes!!.isBriefDue())
        time -= 86_400
        // A start of Spark forgets nothing.
        val next = session(null)
        write(next)
        assertEquals(1, asked.size)
    }

    @Test fun cardOnlyKeepsTwoDistinctSourcedSentences() {
        val lead = "接入延期[1][2]。接入延期[2]。新规发布[3]。第三件事[4]。无来源。"
        val (card, rest) = PhoneBrief.cardLead(lead, setOf(1, 2, 3, 4))
        assertEquals("接入延期[1]。新规发布[3]。", card)
        assertTrue("第三件事[4]" in rest && "无来源" in rest)
        assertEquals("", PhoneBrief.cardLead("标错数字[9]。不完整[1]", setOf(1)).first)
        assertEquals("", PhoneBrief.cardLead("长".repeat(59) + "[1]。", setOf(1)).first)
        assertEquals(setOf(2), PhoneBrief.sources("正文[2]。[9](https://example.com)"))
        assertEquals("甲[2]。乙[2]。", PhoneBrief.cardLead("甲[2]。乙[2]。", setOf(2)).first)
        val excerpt = PhoneBrief.sourcedExcerpt("无引用。" + "长".repeat(62) + "[2]。另一个来源[1]。", setOf(1, 2))
        assertEquals("长".repeat(57) + "…[2]", excerpt)
    }

    /** What was written about a programme is no episode of it, and the model learns when a text came out. */
    @Test fun onlyWhatIsNewCounts() = runTest {
        val session = session()
        val at = time - 3600L
        session.library!!.make(LocalLibrary.Entry(id = "show", title = "早茶", rev = 1, created = at, updated = at, category = "播客", source = "早茶"), "## 节目总结\n\n合成。")
        session.library!!.make(LocalLibrary.Entry(id = "one", title = "第一期", rev = 1, created = at, updated = at, category = "播客", source = "早茶", published = at - 30 * 86_400L), "说的是电网。")
        write(session)
        val prompt = asked.single()
        assertTrue(prompt, "《第一期》（早茶，${day(at - 30 * 86_400L)} 发表，${day(at)} 收到）" in prompt && "《早茶》" !in prompt)
    }

    /** Clippings are mostly longer than a summary, and what counts often stands at their end. */
    @Test fun aLongTextIsReadToItsEnd() = runTest {
        val session = session()
        session.add("a", "甲", "铺垫。".repeat(1500) + "最后才说的结论。", category = "剪藏")
        write(session)
        assertTrue("最后才说的结论。" in asked.single())
    }

    /** With more articles than a few, one question chooses and the next reads what was chosen further. */
    @Test fun manyAreChosenFromFirst() = runTest {
        model = { if ("这一步只选题" in it) "**重点**：[2] 接入延期\n- 其他：[1][9] 一句话\n闲话 [3]" else "## 今天的重点\n\n1. **接入延期。** 讲透[2]。\n\n## 其他值得看\n\n- 一句话[1]。\n\n## 首页\n\n电网接入延期到2028年[2]。" }
        val session = session()
        for ((index, name) in listOf("甲", "乙", "丙", "丁").withIndex()) session.add(name, name, name.repeat(12_000) + "末尾$name", hoursAgo = index + 1)
        write(session)
        assertEquals(2, asked.size)
        val (choosing, writing) = asked
        assertTrue("共 4 篇" in choosing && "《丙》" in choosing && "末尾乙" !in choosing)
        assertTrue("《乙》" in writing && "末尾乙" in writing && "《甲》" in writing && "末尾甲" !in writing && "《丙》" !in writing && "重点：[2] 接入延期\n其他：[1] 一句话" in writing)
        val brief = session.briefs().single()
        assertEquals("电网接入延期到2028年[1]。", brief.summary)
        assertEquals(listOf("乙", "甲"), brief.sources)
        val body = session.library!!.content(brief.id).body
        assertTrue(body, body.startsWith("电网接入延期到2028年[1]。\n\n## 今天的重点") && "首页" !in body && "一句话[2]。" in body)
    }

    /** On a day with very many their titles come first, and what is there twice is read no further. */
    @Test fun titlesComeFirstOnAFullDay() = runTest {
        model = { if ("这一步只看标题" in it) "去掉：[1][2]" else if ("这一步只选题" in it) "重点：[1] 一件事" else "电网 [1]。" }
        val session = session()
        for (index in 1..16) session.add("n$index", "第${index}篇", "正文$index。", hoursAgo = index)
        write(session)
        assertEquals(3, asked.size)
        assertTrue("《第1篇》" in asked[0] && "《第16篇》" in asked[0] && "正文1。" !in asked[0])
        assertTrue("《第1篇》" !in asked[1] && "《第2篇》" !in asked[1] && "《第3篇》" in asked[1] && "共 14 篇" in asked[1])
        assertEquals(listOf("n3"), session.briefs().single().sources)
    }

    @Test fun anAnswerThatDropsNearlyAllDropsNone() {
        val all = (1..6).map { PhoneBrief.News(ShelfItem.Key(ResourceKind.DOC, "$it"), "$it", "信息", "", "", 0) }
        assertEquals(6, PhoneBrief.kept(all, "去掉：[1][2][3][4][5]").size)
        assertEquals(listOf("3", "4", "5", "6"), PhoneBrief.kept(all, "想了想\n去掉：[1]、[2][9]").map { it.title })
        assertEquals(6, PhoneBrief.kept(all, "去掉：无").size)
    }

    /** What is chosen from are the summaries, and the words themselves only where there is none. */
    @Test fun summariesAreChosenFrom() {
        val piece = PhoneBrief.Material.Piece("头", "只有摘要", "细读的原文")
        val material = PhoneBrief.Material("2027-01-02", "", listOf(piece))
        assertTrue("只有摘要" in PhoneBrief.picking(material) && "细读的原文" !in PhoneBrief.picking(material))
        assertTrue("细读的原文" in PhoneBrief.writing(material, PhoneBrief.Pick(listOf(0))))
    }

    /** An article from the Mac has its summary in the text. */
    @Test fun aSummaryInTheTextIsFound() {
        val told = "### 要点\n" + "要".repeat(80)
        for (name in listOf("摘要", "单集小结")) assertEquals(told, PhoneBrief.summaryIn("开头\n\n## $name\n\n$told\n\n## 全文\n\n原文"))
        assertEquals("", PhoneBrief.summaryIn("## 摘要\n\n太短\n\n## 全文\n\n" + "原".repeat(80)))
        val opening = (1..40).joinToString("，") { "第${it}句" }
        assertEquals("", PhoneBrief.summaryIn("## 摘要\n\n$opening，与此同时，O\n\n## 原文\n\n**第1句**，${opening.drop(4)}，与此同时，OpenAI 也来了。"))
        assertEquals("", PhoneBrief.summaryIn("## 市场\n\n" + "原".repeat(80)))
    }

    @Test fun aChoiceWithoutArticlesIsNone() {
        assertNull(PhoneBrief.picked("重点：没有编号\n其他：[1] 甲", 2))
        assertEquals(PhoneBrief.Pick(listOf(0, 1), emptyList(), "重点：[1][2] 甲"), PhoneBrief.picked("重点：[1][2] 甲", 2))
        assertEquals(PhoneBrief.Pick(listOf(1, 0), emptyList(), "首页：[2] 乙\n重点：[2] 乙\n重点：[1] 甲"), PhoneBrief.picked("首页：[2] 乙\n重点：[2] 乙\n重点：[1] 甲", 2))
        assertNull(PhoneBrief.read("## 今天的重点\n\n1. **甲。** 乙[1]。", 1))
    }

    @Test fun longTextsShareWhatShortOnesLeave() {
        assertEquals(listOf("短", "长".repeat(50) + "……", "长".repeat(49)), PhoneBrief.share(listOf("短", "长".repeat(90), "长".repeat(49)), 100))
        assertEquals(listOf("甲", "乙"), PhoneBrief.share(listOf("甲", "乙"), 2))
        assertEquals(emptyList<String>(), PhoneBrief.share(emptyList()))
    }

    @Test fun whatThePersonHoldsTrueGoesToTheModel() = runTest {
        val session = session()
        session.add("a", "甲")
        val project = session.research!!.create("电网", "competition").id!!
        val file = session.research!!.file(project)
        file.load()
        assertNull(file.addJudgement("排队时间明年会缩短", null))
        write(session)
        assertTrue(asked.single(), "「电网」里的判断，" in asked.single() && "：排队时间明年会缩短" in asked.single())
    }

    /** The one of yesterday is known, but not its numbers, nor the one of today that is written again. */
    @Test fun whatWasSaidBeforeIsKnown() = runTest {
        model = { "昨天讲过接入延期 [1]。" }
        val session = session()
        session.add("a", "甲")
        write(session)
        assertTrue("昨天讲过" !in asked.last() && "不作出处 =====\n（无）" in asked.last())
        time += 86_400
        session.add("b", "乙")
        model = { "今天的事 [1]。" }
        write(session)
        assertTrue(asked.last(), "昨天讲过接入延期。" in asked.last() && "看了 1 篇" !in asked.last())
        assertNull(session.rewriteBrief())
        runCurrent()
        session.episodes!!.finished()
        assertEquals(3, asked.size)
        assertTrue("昨天讲过接入延期。" in asked.last() && "今天的事" !in asked.last())
    }

    /** Or the brief of today would belong to an account that it has nothing of. */
    @Test fun anEarlierOneOfAnotherAccountIsLeftOut() = runTest {
        model = { "别的账号的事 [1]。" }
        val session = session()
        session.add("a", "甲", origin = "one")
        write(session)
        time += 86_400
        session.add("b", "乙")
        write(session)
        assertEquals(2, asked.size)
        assertTrue("别的账号的事" !in asked.last())
        assertEquals(setOf("one", null), session.briefs().map { it.origin }.toSet())
    }

    @Test fun nothingNewCostsNothing() = runTest {
        val session = session()
        session.add("note", "一条随手记", "记下一句话。", category = "随手记", hoursAgo = 90)
        write(session)
        assertTrue(asked.isEmpty() && session.jobs.isEmpty() && session.episodes!!.isBriefDue())
        assertEquals(Edition.Kind.NOTE, session.card()!!.kind)
    }

    @Test fun highlightsGoToTheModel() = runTest {
        val session = session()
        session.add("a", "甲")
        val mark = Highlight(section = ReadingSection.BODY, paragraph = 0, leaf = 0, start = 0, seal = PassageSeal.of("说的是".points(), 0, 3), quote = "说的是", note = "要跟进", created = time - 100, updated = time - 100)
        session.openLibrary()!!.store.change(ShelfItem.Key(ResourceKind.DOC, "a")) { it.copy(highlights = listOf(mark)) }
        write(session)
        assertTrue("- 说的是（我的批注：要跟进）" in asked.single())
    }

    @Test fun whatFailedSaysSoAndIsTriedAgain() = runTest {
        model = { "没有出处的一段话。" }
        val session = session()
        session.add("a", "甲")
        write(session)
        assertTrue((session.status as Episodes.BriefStatus.Failed).why.contains("出处"))
        assertTrue(session.briefs().isEmpty())
        model = { "电网排队变长 [1]。" }
        session.episodes!!.retry(session.jobs.single().id)
        runCurrent()
        session.episodes!!.finished()
        assertNull(session.status)
        assertEquals(2, asked.size)
        assertEquals(1, session.briefs().size)
    }

    /** The days of one that was never written belong to the next. */
    @Test fun anUnwrittenOneLeavesItsDaysToTheNext() = runTest {
        model = { throw PageReader.Offline() }
        val session = session()
        session.add("a", "甲", hoursAgo = 20)
        write(session)
        assertTrue(session.status is Episodes.BriefStatus.Waiting)
        model = { "电网 [1]。" }
        time += 86_400
        write(session)
        assertEquals(Episodes.Job.Step.DONE, session.jobs.single().step)
        assertTrue("《甲》" in asked.last())
    }

    @Test fun noModelIsPickedWhereNobodyKnowsAStrongOne() = runTest {
        val session = session(ModelChoice(ModelChoice.Provider.COMPATIBLE, "small", "https://models.example/v1"))
        val assistant = session.episodes!!.assistant
        session.add("a", "甲")
        write(session)
        assertTrue(session.jobs.isEmpty())
        assertEquals(Episodes.BriefStatus.NeedsModel, session.status)
        assertTrue(assistant.setBriefModel("large", ModelChoice.Provider.COMPATIBLE))
        assertEquals("large", assistant.state.value.briefChoice?.model)
        assertEquals("small", assistant.state.value.choice?.model)
        assistant.setWritesBriefs(false)
        write(session)
        assertTrue(session.jobs.isEmpty() && asked.isEmpty())
        assertNull(session.status)
    }

    @Test fun whatIsChosenIsKept() = runTest {
        val assistant = session().episodes!!.assistant
        assertTrue(assistant.state.value.writesBriefs)
        assistant.setBriefModel("maker/large", ModelChoice.Provider.OPEN_ROUTER)
        assistant.setWritesBriefs(false)
        val next = session(null).episodes!!.assistant
        assertTrue(!next.state.value.writesBriefs)
        assertEquals("maker/large", next.state.value.briefChoice?.model)
        // An empty name goes back to the suggestion.
        next.setBriefModel(" ", ModelChoice.Provider.OPEN_ROUTER)
        assertEquals("anthropic/claude-sonnet-5.6", next.state.value.briefChoice?.model)
    }

    @Test fun sourcesTakeTurnsAndWhatIsCaredAboutComesFirst() {
        fun news(id: Int, title: String, source: String, category: String = "会议") =
            PhoneBrief.News(ShelfItem.Key(ResourceKind.DOC, "$id"), title, category, source, "", 1000L - id)
        val all = (0 until 100).map { news(it, "议题 $it", "大会") } + news(200, "别的", "周刊", "信息") + news(300, "说到储能的一期", "节目", "播客")
        val chosen = PhoneBrief.choose(all, PhoneBrief.Interests(projects = listOf("储能")))
        assertEquals(PhoneBrief.MOST, chosen.size)
        assertEquals("300", chosen[0].key.id)
        assertTrue(chosen.take(4).any { it.key.id == "200" })
    }

    /** The card has four lines, whatever the model writes. */
    @Test fun theCardHoldsWholeSentences() {
        val sentence = "电网接入成了新建机房的主要限制 [1]。"
        val (card, others) = PhoneBrief.fit(sentence.repeat(6))
        assertEquals("电网接入成了新建机房的主要限制[1]。".repeat(3), card)
        assertEquals(card, others)
        assertTrue(PhoneBrief.width(card) <= PhoneBrief.ROOM)
        // The number may stand behind the full stop.
        assertEquals("甲变了。[1]乙没变。[2]", PhoneBrief.fit("甲变了。[1]乙没变。[2]").first)
        val long = "很长".repeat(60)
        assertEquals("", PhoneBrief.fit("$long[1]。").first)
        assertTrue(PhoneBrief.cut(long).endsWith("…") && PhoneBrief.width(PhoneBrief.cut(long)) <= PhoneBrief.ROOM)
        assertEquals("短的", PhoneBrief.cut("短的"))
        assertTrue(PhoneBrief.width("GPT") < 2)
    }

    @Test fun marksOfSourcesAreReadAsNumbers() {
        assertEquals("甲[1][2]乙[3](链接)", PhoneBrief.cited("甲【1、2】乙[3](链接)[9]", 2).replace("[9]", ""))
        assertEquals("甲[2][1]", PhoneBrief.cited("甲[资料2, 1]", 2))
        assertEquals("1月8日增长30%以上 [1]。\n1. 甲\n- 3篇", PhoneBrief.tight("1 月 8 日增长 30% 以上 [1]。\n1. 甲\n- 3 篇"))
    }

    @Test fun aLongFirstSentenceIsMadeShorterOnce() = runTest {
        model = { if ("改短" in it) "短的一句 [1]。" else "很长".repeat(60) + "[1]。" }
        val session = session()
        session.add("a", "甲")
        write(session)
        assertEquals(2, asked.size)
        assertEquals("短的一句[1]。", session.card()!!.words)
        // Not the same thing twice.
        assertTrue("很长很长" !in session.library!!.content(session.briefs().single().id).body)
    }

    /** A short sentence before one that does not fit would leave the card nearly empty. */
    @Test fun aCardThatWouldBeNearlyEmptyIsWrittenAgain() = runTest {
        model = { if ("改短" in it) "两件事合在一起说完整 [1]。" else "短的 [1]。" + "很长".repeat(40) + "[1]。" }
        val session = session()
        session.add("a", "甲")
        write(session)
        assertEquals(2, asked.size)
        assertEquals("两件事合在一起说完整[1]。", session.card()!!.words)
    }

    @Test fun theOneOfTodayIsWrittenAgainWhenAsked() = runTest {
        model = { "第一次 [1]。" }
        val session = session()
        assertTrue(session.rewriteBrief() != null && asked.isEmpty())
        session.add("a", "甲", hoursAgo = 20)
        write(session)
        model = { "第二次 [1]。" }
        time += 2
        assertNull(session.rewriteBrief())
        runCurrent()
        session.episodes!!.finished()
        assertEquals(2, asked.size)
        assertTrue("《甲》" in asked.last())
        // The earlier one stays, and the day has had its brief.
        assertEquals(2, session.briefs().size)
        assertTrue(!session.episodes!!.isBriefDue())
        assertEquals("第二次[1]。", session.card()!!.words)
        // Also when the list was cleared.
        session.episodes!!.clearDone()
        assertNull(session.rewriteBrief())
        runCurrent()
        session.episodes!!.finished()
        assertEquals(3, asked.size)
    }

    /** The second question brings nothing, and the brief is there all the same. */
    @Test fun aBriefDoesNotWaitForAShorterSentence() = runTest {
        model = { if ("改短" in it) throw PageReader.Offline() else "很长".repeat(60) + "[1]。" }
        val session = session()
        session.add("a", "甲")
        write(session)
        assertEquals(Episodes.Job.Step.DONE, session.jobs.single().step)
        val words = session.card()!!.words
        assertTrue(words, words.endsWith("…[1]") && PhoneBrief.width(words) <= PhoneBrief.ROOM)
    }

    /** What was read or marked between two attempts does not make it another question, which would be paid for again. */
    @Test fun anotherTryAsksTheSameQuestion() = runTest {
        model = { "没有出处。" }
        val session = session()
        session.add("a", "甲")
        write(session)
        session.add("b", "乙", hoursAgo = 0)
        session.episodes!!.retry(session.jobs.single().id)
        runCurrent()
        session.episodes!!.finished()
        assertEquals(asked[0], asked[1])
    }

    /** A rewrite at the person's word also goes on when the automatic work was stopped, and covers the same days after the list was cleared. */
    @Test fun aRewriteCoversTheSameDays() = runTest {
        val session = session()
        session.add("a", "甲", hoursAgo = 20)
        write(session)
        session.episodes!!.clearDone()
        time += 6 * 3600
        assertNull(session.rewriteBrief())
        runCurrent()
        session.episodes!!.finished()
        assertTrue("《甲》" in asked.last())
    }

    @Test fun theDayBeginsInTheMorning() {
        val zone = ZoneId.of("Asia/Shanghai")
        fun moment(day: Int, hour: Int) = ZonedDateTime.of(2026, 12, day, hour, 0, 0, 0, zone).toEpochSecond()
        assertEquals(moment(26, 5), PhoneBrief.day(moment(26, 8), zone))
        assertEquals(moment(25, 5), PhoneBrief.day(moment(26, 1), zone))
        assertEquals(moment(23, 8), PhoneBrief.since(moment(20, 8), moment(26, 8)))
        assertEquals(moment(25, 8), PhoneBrief.since(null, moment(26, 8)))
        assertEquals("今日简报：2026年12月26日", PhoneBrief.title(moment(26, 8), zone))
    }

    @Test fun aSourceCannotBreakItsLine() {
        val one = PhoneBrief.News(ShelfItem.Key(ResourceKind.DOC, "a"), "[坏](x)", "信息", "", "", 0, "javascript:alert(1)")
        assertEquals("《【坏】(x)》，信息", PhoneBrief.line(one))
        assertEquals("[【坏】(x)](https://a.example/b)，信息", PhoneBrief.line(one.copy(link = "https://a.example/b")))
    }

    private companion object {
        const val ANSWER = "# 简报\n\n电网排队变长 [2]。储能在补位【1、2】。\n\n## 值得看\n- 第一条 [2]\n- 没有这篇 [9]"
    }
}
