package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.nio.file.Files
import kotlin.time.Duration.Companion.seconds
import kotlin.time.measureTime
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Translations, questions and reports that the phone makes with the model of the person. The model here is a made one. The cases are those of `ReviewTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class ReviewTest {
    @Test fun generatedHeadingsKeepTheOriginalTitleAndAnswer() {
        assertEquals("综合小结：《样本 2》等3篇", ReviewPrompt.pickedTitle("样本 2", 3))
        val turn = DiscussPrompt.Answered("问题", "答案 1", emptyList())
        assertEquals("- 生成时间：时间\n- 范围：整个资料库\n- 共1轮\n\n## 问：问题\n\n答案 1",
            DiscussPrompt.document(listOf(turn), "时间"))
    }

    private val root: File = Files.createTempDirectory("spark-reviews").toFile()
    private var time = NOW
    private val asked = mutableListOf<String>()
    private var model: suspend (String) -> String = { REPORT }
    private val keys = object : ModelKeys {
        val all = mutableMapOf<String, String>()
        override fun key(name: String) = all[name]
        override fun set(name: String, key: String): Boolean { all[name] = key; return true }
    }
    private val load = object : FeedSource.Load {
        override suspend fun load(address: String, body: String?, mark: String?) = throw WebLoader.Refused(404)
        override suspend fun load(address: String, body: String?, mark: String?, headers: Map<String, String>) = throw WebLoader.Refused(404)
    }

    /** The model refuses, and would refuse the next question as well. */
    private class Refusing : Exception()

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.session() = StandardTestDispatcher(testScheduler).let { here ->
        MobileSession(MemoryStore(), FakeService(), backgroundScope, here, File(root, "Reading"),
            Standalone(LocalLibrary(File(root, "Local"), here) { time }, { throw PageReader.Offline() }, { _, _ -> throw IOException("gone") }, { PictureFitter.Answer.Missing }, load, keys, { question ->
                val prompt = json.parseToJsonElement(question.body).jsonObject["messages"]!!.jsonArray[0].jsonObject["content"]!!.jsonPrimitive.content
                asked += prompt
                try { ModelClient.Reply(200, """{"choices":[{"finish_reason":"stop","message":{"content":${json.encodeToString(model(prompt))}}}]}""") }
                catch (_: Refusing) { ModelClient.Reply(401, """{"error":{"message":"no"}}""") }
            })) { time }.also {
            it.showLibrary()
            assertNull(it.work.assistant.save(ModelChoice(ModelChoice.Provider.OPEN_ROUTER, "maker/model"), "synthetic"))
        }
    }

    private val MobileSession.work get() = episodes!!
    private val Episodes.jobs get() = state.value.jobs
    private fun Episodes.job(id: String) = state.value.job(id)!!
    private suspend fun MobileSession.run(review: Review): Episodes.Job { work.start(review); work.finished(); return work.jobs.last() }
    private suspend fun MobileSession.translate(id: String): Episodes.Job { work.translate(id, id); work.finished(); return work.job(id) }
    private suspend fun MobileSession.body(id: String) = library!!.content(id).body
    private suspend fun MobileSession.add(id: String, title: String, body: String, category: String = "剪藏", daysAgo: Int = 0, writer: String? = null, tldr: String = "", origin: String? = null): String {
        val at = time - daysAgo * 86_400L
        library!!.make(LocalLibrary.Entry(id = id, title = title, rev = 1, created = at, updated = at, category = category, source = "报", summary = tldr, writer = writer, origin = origin), body)
        return id
    }
    private fun TestScope.ask(talk: Discussion, question: String): Boolean {
        val before = talk.state.value.turns.size
        talk.ask(question)
        runCurrent()
        return talk.state.value.turns.size > before
    }

    // Tags

    private fun MobileSession.tag(id: String, vararg tags: String) = openLibrary()!!.retag(listOf(ShelfItem.Key(ResourceKind.DOC, id))) { tags.toList() }
    private fun MobileSession.tags(id: String) = openLibrary()!!.store.record(ShelfItem.Key(ResourceKind.DOC, id)).tags
    private suspend fun MobileSession.sum(id: String): Episodes.Job { work.start(id, id); work.finished(); return work.job(id) }
    private val long = "正文要足够长。".repeat(60)

    @Test fun aSummaryBringsItsTags() = runTest {
        model = { "TLDR: 一句话\nTAGS: 具身智能、机器人\n- 要点一" }
        val session = session()
        session.add("a", "甲", long)
        session.tag("a", "自己的")
        assertEquals(Episodes.Job.Step.DONE, session.sum("a").step)
        assertEquals(listOf("自己的", "具身智能", "机器人"), session.tags("a"))
        assertTrue("）：自己的\n" in asked.last())
        assertTrue(session.body("a").let { "TAGS" !in it && "话题：" !in it })
        // The tag that the person took away stays away.
        session.tag("a", "自己的", "具身智能")
        assertEquals(Episodes.Job.Step.DONE, session.sum("a").step)
        assertEquals(listOf("自己的", "具身智能"), session.tags("a"))
    }

    /** The question names the tags in use. Others that come meanwhile must not make another question of it. */
    @Test fun aRetryAsksTheSameQuestion() = runTest {
        model = { throw Refusing() }
        val session = session()
        session.add("a", "甲", long)
        session.add("b", "乙", long)
        session.tag("b", "先有的")
        session.sum("a")
        val first = asked.last()
        session.tag("b", "先有的", "后来的")
        model = { "TLDR: 一句话\nTAGS: 甲类\n- 要点一" }
        session.work.goOn()
        session.work.retry("a")
        runCurrent()
        session.work.finished()
        assertEquals(Episodes.Job.Step.DONE, session.work.job("a").step)
        assertEquals(first, asked.last())
        assertTrue("先有的" in first)
    }

    @Test fun topicsAreCountedAndMerged() = runTest {
        val session = session()
        for ((id, days) in listOf("a" to 40, "b" to 1, "d" to 0)) session.add(id, id, long, daysAgo = days)
        session.add("r", "报告", long, category = "报告")
        session.tag("a", "机器人", "芯片")
        session.tag("b", "机器人", "机器人技术")
        session.tag("d", "机器人")
        session.tag("r", "机器人")
        session.library!!.setArchived("d", true)
        val local = session.openLibrary()!!
        val topics = local.topics()!!
        assertEquals(listOf("机器人" to 2, "机器人技术" to 1, "芯片" to 1), topics.all.map { it.name to it.count })
        assertEquals(listOf("b", "a"), topics.articles("机器人").map { it.id })
        assertEquals(listOf("机器人", "机器人技术"), topics.latest.map { it.name })
        val pair = topics.alike.single()
        assertEquals("机器人" to "机器人技术", pair.one.name to pair.other.name)
        assertEquals(listOf("芯片"), topics.search("芯").map { it.name })
        val earlier = local.mergeTopics("机器人技术", "机器人")
        assertEquals(listOf("机器人"), session.tags("b"))
        local.restoreTags(earlier)
        assertEquals(listOf("机器人", "机器人技术"), session.tags("b"))
        local.setApart(pair)
        local.setKind("芯片", Topics.Kind.BUSINESS)
        local.topics()!!.let { assertTrue(it.alike.isEmpty() && it.kind("芯片") == Topics.Kind.BUSINESS && it.kind("机器人") == Topics.Kind.TECHNOLOGY) }
        val list = local.shelf
        list.reload("芯片")
        assertEquals(listOf("a" to ShelfHit.Place.TAG), list.state.value.hits.map { it.key.id to it.value.place })
    }

    @Test fun aTopicBecomesAReport() = runTest {
        model = { "TITLE: 机器人的几条主线\n## 这些内容合起来在讲什么\n一段。" }
        val session = session()
        suspend fun add(index: Int) { session.add("a$index", "第${index}篇", long, daysAgo = index, writer = "m", tldr = "一句$index"); session.tag("a$index", "机器人") }
        for (index in 0..1) add(index)
        val review = Review(Review.Kind.TAG, topic = "机器人")
        assertNotNull(session.work.outlook(review).problem)
        for (index in 2..42) add(index)
        session.add("x", "不相干", long)
        assertEquals(Review.Outlook(40, 43), session.work.outlook(review))
        assertEquals(Episodes.Job.Step.DONE, session.run(review).step)
        val prompt = asked.single()
        assertTrue(prompt, "[1] 剪藏　《第0篇》" in prompt && "第二行单独写一句：「这个主题共 43 篇，这里只读了最近 40 篇。」" in prompt && "不相干" !in prompt && "《第40篇》" !in prompt)
        assertEquals("主题综述：机器人的几条主线", session.library!!.all().single { it.category == "报告" }.title)
    }

    @Test fun theReportOnClippingsKnowsTheTags() = runTest {
        val session = session()
        session.add("new", "新的剪藏", long)
        session.add("old", "旧的剪藏", long, daysAgo = 60)
        session.add("near", "机器人量产", long, category = "播客", writer = "m", tldr = "年底前量产")
        session.add("far", "谈谈晚饭", long, category = "播客", writer = "m", tldr = "吃什么")
        session.tag("new", "机器人")
        session.tag("old", "芯片", "机器人")
        session.run(Review(Review.Kind.CLIPS, days = 30))
        val prompt = asked.single()
        assertTrue(prompt, "标签：机器人" in prompt && "机器人（1 篇）、芯片（1 篇）" in prompt && "共 1 篇）=====\n- 《机器人量产》" in prompt && "年底前量产" in prompt && "谈谈晚饭" !in prompt)
    }

    @Test fun aDiscussionKeepsToItsTopic() = runTest {
        model = { if ("检索词" in it && "[1]" !in it) "量产" else "年底 [1]。" }
        val session = session()
        val name = "AI/机器人" + "长".repeat(50)
        session.add("a", "量产的时间", long, writer = "m", tldr = "年底")
        session.add("b", "另一篇", long, daysAgo = 1, writer = "m", tldr = "补上来的一句")
        session.add("c", "别处的量产", long, writer = "m", tldr = "不该出现")
        for (id in listOf("a", "b")) session.tag(id, name)
        // Nothing is paid for before it is clear that there is something to read.
        assertFalse(ask(session.work.discussion(null, "没有的主题"), "有吗？"))
        assertTrue(asked.isEmpty())
        val talk = session.work.discussion(null, name)
        assertTrue(ask(talk, "什么时候？"))
        val prompt = asked.last()
        assertTrue(prompt, "（范围限定在「$name」这个主题下的文章）" in prompt && "补上来的一句" in prompt && "不该出现" !in prompt)
        assertEquals(listOf("a"), talk.state.value.turns.single().sources.map { it.id })
        assertTrue(session.work.discussion(null).state.value.turns.isEmpty())
        talk.keep()
        runCurrent()
        assertTrue("范围：主题「$name」" in session.body(talk.state.value.report!!))
    }

    // Translation

    @Test fun theTextComesBackWhole() {
        for (text in listOf(ENGLISH, "", "\n\n", "a b\nc d\n\n\n1. one two\n2. three four\n\nend of it", "```\nopen fence\n\nmore", "> quoted words here\n\nplain words here", "Windows words\r\n\r\nmore words"))
            assertEquals(text.replace("\r\n", "\n"), ArticleTranslation.pieces(text).joinToString("") { it.whole })
        assertEquals(3, ArticleTranslation.missing("Windows words here\r\n\r\nmore words here\r\n\r\nand the last ones"))
        assertEquals(2, ArticleTranslation.missing("Words above it\n\n````\n```\nlet code = stays the same\n```\nmore code of it\n````\n\nWords below it"))
    }

    /** The person marked something before, and it still stands on its own words afterwards. */
    @Test fun anArticleIsTranslatedOnceAndCanBeTakenApartAgain() = runTest {
        model = TRANSLATED
        val session = session()
        val id = session.add("a", "A quiet morning", ENGLISH)
        session.work.look(id)
        assertTrue(session.work.state.value.offers.getValue(id).canTranslate)
        val page = session.openLibrary()!!.page(session.library!!.item(id)!!)
        page.open()
        val last = Passage.all(page.state.value.current).last()
        val mark = page.highlight(last.path, 4, 18)!!
        assertEquals("last paragraph", page.state.value.spots[mark]!!.quote)
        assertEquals(Episodes.Job.Step.DONE to "已配上中文译文", session.translate(id).run { step to words })
        assertTrue(asked.single().contains("英文段落翻译成中文"))
        val text = session.body(id)
        assertTrue(text, "> - 这是译文" in text && "let code = stays" in text && "> let code" !in text)
        assertEquals(ENGLISH.filterNot { it.isWhitespace() }, ArticleTranslation.original(text).filterNot { it.isWhitespace() })
        assertNotNull(Bilingual.of(ArticleBlock.parse(text)))
        assertFalse(session.work.state.value.offers.getValue(id).run { canTranslate || writer != null })
        page.open()
        assertTrue(page.state.value.spots[mark]!!.run { quote == "last paragraph" && path != last.path })
        assertEquals("没有要翻译的段落", session.translate(id).words)
        assertEquals(1, asked.size)
    }

    @Test fun whatWouldNotBeKnownAgainIsNoTranslation() {
        val piece = ArticleTranslation.pieces("## Introducing GPT-5\n\nSome more words here")[0]
        assertEquals(listOf(false, true, true), listOf("GPT-5", "GPT-5 来了", "Introducing GPT-5").map { ArticleTranslation.fits(it, piece) })
        assertEquals(2, ArticleTranslation.missing("日本語の文章がここにあります。\n\n> これは引用された文です。"))
    }

    @Test fun aSecondTryAsksOnlyForWhatIsMissing() = runTest {
        model = { prompt -> TRANSLATED(prompt.lines().filter { "nobody has to finish" !in it }.joinToString("\n")) }
        val session = session()
        val id = session.add("a", "A quiet morning", ENGLISH)
        session.translate(id)
        assertEquals(1, ArticleTranslation.missing(session.body(id)))
        val before = asked.size
        model = TRANSLATED
        session.translate(id)
        assertTrue(asked.drop(before).none { "The first paragraph" in it })
        assertEquals(0, ArticleTranslation.missing(session.body(id)))
    }

    /** One paragraph alone comes back without its number, or with a footnote that looks like one. */
    @Test fun whatIsLeftIsTranslatedAlsoWithoutANumber() = runTest {
        model = { prompt -> TRANSLATED(prompt.lines().filter { "nobody has to finish" !in it }.joinToString("\n")) }
        val session = session()
        val id = session.add("a", "A quiet morning", ENGLISH)
        session.translate(id)
        assertEquals(1, ArticleTranslation.missing(session.body(id)))
        model = { "很抱歉，我无法翻译。" }
        assertEquals(Episodes.Job.Step.DONE to "其余译文都在，有1段模型没有译出", session.translate(id).run { step to words })
        model = { "最后一段说，中午之前什么都不必做完。" }
        assertEquals(Episodes.Job.Step.DONE to "已配上中文译文", session.translate(id).run { step to words })
        assertEquals(0, ArticleTranslation.missing(session.body(id)))
        val (found, _) = SpeechScript.translated(listOf("See this line\n[2] and its footnote"), "英文") { _, _, _ -> "[1] 看这一行\n[2] 和它的脚注" }
        assertEquals("看这一行\n[2] 和它的脚注", found[1])
    }

    /** A name stays as it is, a heading may end with a full stop, and a note for the stage is no paragraph. Nothing of it may fail for ever. */
    @Test fun namesAndHeadingsDoNotStayOpenForEver() {
        fun piece(text: String) = ArticleTranslation.pieces(text)[0]
        assertEquals("安静的早晨", ArticleTranslation.usable("安静的早晨。", piece("## A quiet morning")))
        assertEquals("先停。再想", ArticleTranslation.usable("先停。再想。", piece("## Stop first. Then think.")))
        assertEquals(null, ArticleTranslation.usable("GPT-5", piece("## Introducing GPT-5")))
        assertEquals("Introducing GPT-5", ArticleTranslation.usable("GPT-5", piece("## Introducing GPT-5"), settles = true))
        assertEquals(null, ArticleTranslation.usable("Words that go on", piece("Words that go on ".repeat(8) + "and on"), settles = true))
        assertEquals(0, ArticleTranslation.missing("[applause]\n\n**Host**: [music]"))
    }

    /** A picture arrives, or the Mac sends its version, while the model is at work. */
    @Test fun aTextThatChangesMeanwhileKeepsTheChangeAndGetsItsTranslation() = runTest {
        val session = session()
        val id = session.add("a", "A quiet morning", ENGLISH)
        model = { prompt ->
            val rest = session.library!!.rest(id)!!
            session.library!!.amend(id, rest.rev, rest.text.replace("https://example.com/a.png", "attachments/a.png")) { it }
            TRANSLATED(prompt)
        }
        assertEquals(Episodes.Job.Step.DONE to "已配上中文译文", session.translate(id).run { step to words })
        assertTrue(session.body(id), "attachments/a.png" in session.body(id))
        assertEquals(0, ArticleTranslation.missing(session.body(id)))
    }

    /** Lines with nothing but a word joiner, as X keeps them. The numbers of the paragraphs stay. */
    @Test fun anUnseenLineTakesNoRoom() {
        assertEquals(listOf(0, 2), ArticleBlock.parse("一段\n\n\u2060\n\n二段").map { it.paragraph })
        assertEquals(listOf(0, 2), ArticleBlock.parse("一段\n\n>\n\n二段").map { it.paragraph })
    }

    @Test fun aRefusalCostsOneQuestionAndChangesNothing() = runTest {
        model = { throw Refusing() }
        val session = session()
        val id = session.add("a", "A quiet morning", ENGLISH)
        assertEquals(Episodes.Job.Step.FAILED, session.translate(id).step)
        assertEquals(1, asked.size)
        assertEquals(ENGLISH, session.body(id))
    }

    @Test fun aTextWithATranslationAndAnswersGetsItsSummaryWithoutThem() = runTest {
        model = { if ("你是资讯编辑" in it) "TLDR: 一句话\n- 要点一" else TRANSLATED(it) }
        val session = session()
        val id = session.add("a", "A quiet morning", ENGLISH + "\n\n" + (0..7).joinToString("\n\n") { "Paragraph number $it tells a little more about mornings, about tea and about reading slowly." })
        session.translate(id)
        session.library!!.append(listOf(DiscussPrompt.Turn("为什么？", "## 因为\n\n安静。")), id, emptySet())
        assertTrue(session.work.state.value.offers.getValue(id).canSum)
        session.work.start(id, "")
        session.work.finished()
        assertTrue(asked.last().run { "你是资讯编辑" in this && "这是译文" !in this && "为什么？" !in this })
        val text = session.body(id)
        assertTrue(text, "## 小结" in text && "## 追问\n\n### 为什么？\n\n#### 因为" in text)
        assertEquals(0, ArticleTranslation.missing(text))
        session.library!!.append(listOf(DiscussPrompt.Turn("还有呢？", "```\nopen")), id, emptySet())
        val more = session.body(id)
        assertEquals(2, more.split("## 追问").size)
        assertTrue(more, more.endsWith("### 还有呢？\n\n```\nopen\n```\n"))
    }

    // Reports

    @Test fun chosenArticlesBecomeOneReport() = runTest {
        val session = session()
        for (name in listOf("a", "b", "c")) session.add(name, "标题 $name", "正文 $name。" + "说一点早晨。".repeat(40))
        val review = Review(Review.Kind.PICKED, articles = listOf("a", "b"))
        assertEquals(Review.Outlook(2), session.work.outlook(review))
        assertNotNull(session.work.outlook(review.copy(articles = listOf("a"))).problem)
        assertTrue(asked.isEmpty())
        session.work.start(review)
        session.work.start(review)
        assertEquals(1, session.work.jobs.size)
        session.work.finished()
        val job = session.work.jobs.single()
        assertEquals("综合小结：早晨与留白" to "已写好", job.title to job.words)
        assertTrue(asked.single().run { "标题 a" in this && "标题 c" !in this })
        val entry = session.library!!.entry(job.id)!!
        assertEquals(listOf("报告", listOf("a", "b"), null, "OpenRouter · maker/model"), listOf(entry.category, entry.sources, entry.origin, entry.writer))
        val text = session.body(job.id)
        assertTrue(text, "大家都说要留白" in text && "## 出处" in text && "《标题 b》" in text && "TITLE" !in text)
        assertFalse(File(root, "Local/Reports/${job.id}").exists())
        // A report is no material for the next one.
        assertEquals(3, session.library!!.texts().size)
        session.library!!.setArchived("b", true)
        assertEquals(listOf("标题 a", null), session.library!!.sources(job.id).map { it.title })
    }

    /** Every question is answered once, wherever the work breaks off, and the report is written once. */
    @Test fun anInterruptedReportGoesOnWhereItStopped() = runTest {
        val first = session()
        for (number in 0..4) first.add("n$number", "早晨 $number", "早晨要留白，不要排满。".repeat(40), daysAgo = number * 90, writer = "x", tldr = "一句话 $number")
        val complete = mutableListOf<String>()
        var stops = 0
        for (round in 1..12) {
            var count = 0
            model = { prompt ->
                if (++count > 1) throw PageReader.Offline()
                complete += prompt
                if ("相关" in prompt && "片段：" in prompt) (1..5).joinToString("\n") { "$it | 5 | 直接说这个" } else REPORT
            }
            val session = session()
            if (round == 1) session.work.start(Review(Review.Kind.TOPIC, topic = "早晨")) else session.work.goOn()
            // The list of jobs comes from a real file, so the work may begin a moment later.
            repeat(400) {
                runCurrent()
                session.work.finished()
                if (count < 2 && session.work.jobs.singleOrNull()?.step != Episodes.Job.Step.DONE) withContext(Dispatchers.IO) { Thread.sleep(5) }
            }
            val job = session.work.jobs.single()
            if (job.step == Episodes.Job.Step.DONE) break
            assertEquals(Episodes.Job.Step.WAITING, job.step)
            stops += 1
        }
        assertTrue(stops > 1)
        assertEquals(3, complete.size)
        assertEquals(1, session().library!!.all().count { it.category == "报告" })
    }

    @Test fun anAnswerWithoutATextIsAskedForAgain() = runTest {
        model = { "TITLE: 只有标题" }
        val session = session()
        for (id in listOf("a", "b")) session.add(id, "标题 $id", "早晨要留白。".repeat(40))
        val job = session.run(Review(Review.Kind.PICKED, articles = listOf("a", "b")))
        assertEquals(Episodes.Job.Step.FAILED, job.step)
        model = { "TITLE:\n## 这几篇在讲什么\n都说要留白。" }
        session.work.retry(job.id)
        runCurrent()
        session.work.finished()
        assertEquals(Episodes.Job.Step.DONE, session.work.job(job.id).step)
        assertEquals(2, asked.size)
        assertTrue("## 这几篇在讲什么" in session.body(job.id))
    }

    @Test fun claimsAreCheckedAgainstWhatCameLater() = runTest {
        model = { if ("只输出 JSON 行" in it) """{"claim": "早晨会变长", "who": "作者", "source": 1, "horizon": "一年"}""" else "## 检验结果\n应验了。\n```\n没有结束的代码" }
        val session = session()
        session.add("a", "旧的", "早晨会越来越长。", daysAgo = 300, writer = "x", tldr = "一句话", origin = "one")
        assertTrue("没有可以对照的" in session.work.outlook(Review(Review.Kind.CLAIMS)).problem!!)
        session.add("b", "新的", "早晨变长了。", writer = "x", tldr = "一句话")
        assertNull(session.work.outlook(Review(Review.Kind.CLAIMS)).problem)
        val job = session.run(Review(Review.Kind.CLAIMS))
        assertEquals("已写好", job.words)
        assertEquals(2, asked.size)
        assertTrue(asked[1], "[C1] 早晨会变长（作者" in asked[1] && "[E1] 《新的》" in asked[1])
        val text = session.body(job.id)
        assertTrue(text, "应验了" in text && "代码\n```\n\n## 出处" in text && "《旧的》" in text)
        assertEquals("one", session.library!!.entry(job.id)!!.origin)
    }

    @Test fun claimsAreReadFromUntidyAnswers() {
        val item = ReviewPrompt.Item("a", "旧的", "报", "2026-01-01", "2026-01-01", "", "")
        fun claims(answer: String) = ReviewPrompt.claims(answer, listOf(item)).map { it.claim + "/" + it.who }
        assertEquals(listOf("一/甲", "二/", "三/"), claims("好的：\n```json\n{\"claim\":\"一\",\"who\":\"甲\",\"source\":\"1\"},\n{\"claim\":\"二\",\"who\":null,\"source\":1.0}\n{\"claim\":\"三\",\"source\":1}\n{\"claim\":\"四\",\"source\":2}\n{\"claim\":\"\",\"source\":1}\n{坏的"))
        assertEquals("甲" to "正文", ReviewPrompt.splitTitle("**TITLE**：《甲》\n正文"))
        assertEquals("" to "正文", ReviewPrompt.splitTitle("正文"))
    }

    /** The others were sent already, so what they bring is kept, and another try asks for the one that failed. */
    @Test fun aBatchThatFailsDoesNotCostTheOthers() = runTest {
        val answers: suspend (String) -> String = { if ("你是检索助手" in it) "含义|A|书店|书店|1\n近期|A\nA|3|书店" else if ("片段：" in it) (1..15).joinToString("\n") { place -> "$place | 5 | 讲这个" } else REPORT }
        var count = 0
        model = { if ("片段：" in it && ++count == 1) throw IOException("broken") else answers(it) }
        val session = session()
        for (place in 0..39) session.add("s$place", "书店 $place", "说的是第 $place 家书店。")
        val job = session.run(Review(Review.Kind.TOPIC, topic = "书店"))
        assertEquals(job.words, Episodes.Job.Step.FAILED, job.step)
        model = answers
        session.work.retry(job.id)
        runCurrent()
        session.work.finished()
        assertEquals("已写好", session.work.job(job.id).words)
        // One about the meaning, three batches, one of them again, and the report.
        assertEquals(6 to 5, asked.size to asked.toSet().size)
        assertEquals(Review.MOST_ON_TOPIC, session.library!!.entry(job.id)!!.sources!!.size)
    }

    @Test fun claimsOnATopicAreNotPaidForWithoutSummaries() = runTest {
        val session = session()
        for (place in 0..19) session.add("s$place", "书店 $place", "说的是书店。", daysAgo = place * 30)
        val review = Review(Review.Kind.CLAIMS, topic = "书店")
        assertNotNull(session.work.outlook(review).problem)
        assertEquals(Episodes.Job.Step.FAILED, session.run(review).step)
        assertTrue(asked.isEmpty())
    }

    /** Text from outside may begin many pictures and end none. */
    @Test fun hostileTextIsReadQuickly() = runTest {
        val session = session()
        session.add("a", "怪文", "![".repeat(150_000) + "![a](".repeat(50_000) + " ![图](<attachments/a (1).png>)![见 [1]](https://a.example/attachments_(b).png \"题\")尾巴")
        val text = session.library!!.texts().single()
        assertTrue(measureTime { text.whole(Int.MAX_VALUE)!!.let { assertTrue(it.endsWith("尾巴") && "attachments" !in it) } } < 5.seconds)
        assertEquals("字尾", "![${"长".repeat(100_000)}](a.png)字尾".let { session.add("b", "长", it); session.library!!.texts().first { text -> text.id == "b" }.whole() })
    }

    @Test fun aTopicIsAlsoFoundByTheTitleAlone() = runTest {
        val session = session()
        session.add("a", "小城的旧书店", "说的是一条街。")
        session.add("b", "别的事", "说说晚饭。")
        session.add("c", "别处", "Two book shops and a book-shop.")
        fun sought(vararg words: String) = TopicSearch.Sought("", words.map { TopicSearch.Term(it, 3) }, "", emptyList())
        assertEquals(listOf("a"), TopicSearch.candidates(sought("书店"), session.library!!.texts()).map { it.id })
        assertEquals(listOf("c"), TopicSearch.candidates(sought("book shop", "晚"), session.library!!.texts()).map { it.id }.minus("b"))
    }

    /** Nobody is asked which meaning is wanted, so the one that most articles have is taken, and the report says so. */
    @Test fun ofSeveralMeaningsTheCommonOneIsTaken() = runTest {
        val session = session()
        for (place in 0..3) session.add("$place", "文章 $place", "这里说到 Agent 的事，编号 $place。")
        val sought = TopicSearch.seek("Agent", session.library!!.texts(), time) { _, _, _ -> "含义|A|中介|房产中介|1\n含义|B|智能体|会用工具的模型|2,3,4\n近期|-\nA|3|中介\nB|3|智能体" }
        assertEquals("会用工具的模型", sought.meaning)
        assertTrue(sought.terms.any { it.word == "智能体" } && sought.terms.none { it.word == "中介" })
        assertEquals("「Agent」有几种含义（中介、智能体），按「智能体」检索", sought.remark)
    }

    @Test fun anotherTryLooksForNewArticles() = runTest {
        model = { if ("你是检索助手" in it) "含义|A|书店|书店|1\n近期|A\nA|3|书店" else if ("检索筛选" in it) "1|5|讲这个\n2|5|讲这个\n3|5|讲这个" else REPORT }
        val session = session()
        session.add("a", "小城的旧书店", "说的是一条街。")
        val job = session.run(Review(Review.Kind.TOPIC, topic = "书店"))
        assertTrue(job.words, job.step == Episodes.Job.Step.FAILED && "只有1篇" in job.words)
        for (name in listOf("b", "c")) session.add(name, "又一家书店 $name", "说的是另一条街。")
        session.work.retry(job.id)
        runCurrent()
        session.work.finished()
        assertEquals("已写好", session.work.job(job.id).words)
        assertEquals(3, session.library!!.entry(job.id)!!.sources!!.size)
    }

    @Test fun oneRefusalEndsAReport() = runTest {
        model = { throw Refusing() }
        val session = session()
        for (number in 0..3) session.add("n$number", "早晨 $number", "早晨要留白。".repeat(80))
        for ((place, review) in listOf(Review(Review.Kind.TOPIC, topic = "早晨"), Review(Review.Kind.CLIPS, days = 30)).withIndex()) {
            session.run(review)
            assertEquals(place + 1, asked.size)
        }
        assertTrue(session.library!!.all().none { it.category == "报告" })
    }

    @Test fun aReportThatWasTakenOffTheListLeavesNothing() = runTest {
        model = { throw PageReader.Offline() }
        val session = session()
        session.add("a", "早晨", "早晨要留白。".repeat(80))
        val job = session.run(Review(Review.Kind.CLIPS, days = 30))
        assertEquals(0, job.paid)
        val folder = File(root, "Local/Reports/${job.id}")
        assertTrue(folder.exists())
        session.work.remove(job.id)
        runCurrent()
        assertFalse(folder.exists())
    }

    @Test fun onlyWhatWasOnTheScreenLongEnoughWasRead() = runTest {
        val session = session()
        for (name in listOf("a", "b")) session.add(name, "标题 $name", "早晨要留白。".repeat(80))
        suspend fun count(days: Int = 7) = session.work.outlook(Review(Review.Kind.READING, days = days)).articles
        assertNotNull(session.work.outlook(Review(Review.Kind.READING)).problem)
        val page = session.openLibrary()!!.page(session.library!!.item("a")!!)
        page.open()
        assertEquals(0, count())
        page.stayed()
        assertEquals(1, count())
        session.run(Review(Review.Kind.READING))
        assertTrue(asked.single().run { "标题 a" in this && "标题 b" !in this })
        // It counted for this span only.
        time += 10 * 86_400
        assertEquals(0 to 1, count() to count(30))
    }

    /** What came from an account goes back to no other one, also not in the words of a report. */
    @Test fun aReportBelongsToTheAccountOfItsSources() = runTest {
        val session = session()
        val text = "早晨要留白。".repeat(80)
        session.add("own", "自己的", text)
        session.add("one", "甲的", text, origin = "one")
        session.add("two", "乙的", text, origin = "two")
        // A note can come from an account although its article is the person's own.
        session.add("noted", "有笔记的", text)
        session.openLibrary()!!.store.change(ShelfItem.Key(ResourceKind.DOC, "noted")) { it.copy(reflection = "丙写的", reflectionOrigin = "three") }
        for ((articles, origin) in listOf(listOf("own", "one") to "one", listOf("one", "two") to "several", listOf("own", "noted") to "three"))
            assertEquals(origin, session.library!!.entry(session.run(Review(Review.Kind.PICKED, articles = articles)).id)!!.origin)
    }

    // Questions

    @Test fun anAnswerStaysUntilThePersonClearsItAndGoesIntoTheArticle() = runTest {
        model = { "因为早晨安静。" }
        val session = session()
        val id = session.add("a", "早晨", "早晨要留白。".repeat(80))
        assertTrue(ask(session.work.discussion(id), "为什么？"))
        assertTrue(asked.single().run { "下面是一篇文章的正文" in this && "论文" !in this })
        val next = session()
        val again = next.work.discussion(id)
        again.load()
        assertEquals(listOf("因为早晨安静。"), again.state.value.turns.map { it.answer })
        assertTrue(again.state.value.canKeep)
        again.keep()
        runCurrent()
        assertFalse(again.state.value.canKeep)
        assertTrue(next.body(id).endsWith("## 追问\n\n### 为什么？\n\n因为早晨安静。\n"))
        assertTrue(ask(again, "还有呢？"))
        assertTrue("问：为什么？" in asked[1] && "## 追问" !in asked[1])
        again.keep()
        runCurrent()
        assertEquals(2, next.body(id).split("### 为什么？").size)
        again.clear()
        runCurrent()
        assertTrue(again.state.value.turns.isEmpty() && !File(root, "Local/Questions/a").exists())
    }

    /** The app may end after the article was written and before it knows that. */
    @Test fun answersAreKeptOnce() {
        val turns = listOf(DiscussPrompt.Turn("为什么？", "安静。"), DiscussPrompt.Turn("还有呢？", "没有了。"))
        val once = FollowUp.appending("正文", turns.take(1))
        assertEquals(FollowUp.appending("正文", turns), FollowUp.appending(once, turns))
        // A shorter answer to the same question is another one.
        assertTrue(FollowUp.appending(once, listOf(DiscussPrompt.Turn("为什么？", "安"))).endsWith("### 为什么？\n\n安\n"))
        // A heading of the article itself is no place for answers.
        assertEquals("正文\n\n## 追问\n\n作者自己写的", FollowUp.before("正文\n\n## 追问\n\n作者自己写的"))
        assertEquals("正文", FollowUp.before("正文\n\n## 追问\n\n### 问\n\n答"))
    }

    /** A report of the person's own can stand on an article that has the words of an account by now. */
    @Test fun answersMadeOfAnAccountsWordsBelongToIt() = runTest {
        model = { "因为早晨安静。" }
        val session = session()
        session.add("x", "来源", "早晨要留白。".repeat(80), origin = "one")
        session.library!!.report("report-r", "我的复盘", "正文", "", "m", listOf("x"), emptySet())
        val talk = session.work.discussion("report-r")
        assertTrue(ask(talk, "为什么？"))
        assertTrue("===== 原文 =====\n《来源》" in asked.single())
        talk.keep()
        runCurrent()
        assertEquals("one", session.library!!.entry("report-r")!!.origin)
    }

    @Test fun aQuestionThatFailsIsNotLostAndCostsNothingMore() = runTest {
        model = { throw Refusing() }
        val session = session()
        session.add("a", "早晨", "早晨要留白。")
        val talk = session.work.discussion(null)
        assertFalse(ask(talk, "早晨怎么过？"))
        assertEquals(1, asked.size)
        assertTrue(talk.state.value.run { problem != null && !isBusy } && session.work.state.value.asking == 0)
    }

    /** The words to look for were paid for already when the second question fails. */
    @Test fun aQuestionThatIsSentAgainPaysOnlyForWhatIsMissing() = runTest {
        model = { if ("[1]" in it) throw ModelClient.Broken() else "早晨 留白" }
        val session = session()
        session.add("a", "早晨", "早晨要留白。".repeat(80))
        val talk = session.work.discussion(null)
        talk.draft = "早晨怎么过？"
        assertFalse(ask(talk, talk.draft))
        assertTrue(talk.draft == "早晨怎么过？" && talk.state.value.problem != null)
        val before = asked.size
        model = { "要留白 [1]。" }
        assertTrue(ask(talk, talk.draft))
        assertEquals(before + 1, asked.size)
        assertEquals("" to 1, talk.draft to talk.state.value.turns.size)
    }

    @Test fun aQuestionCanBeStopped() = runTest {
        model = { kotlinx.coroutines.awaitCancellation() }
        val session = session()
        session.add("a", "早晨", "早晨要留白。".repeat(80))
        val talk = session.work.discussion("a")
        talk.ask("为什么？")
        runCurrent()
        assertEquals("为什么？" to 1, talk.state.value.asking to session.work.state.value.asking)
        talk.stop()
        runCurrent()
        assertTrue(talk.state.value.run { !isBusy && problem == null && turns.isEmpty() } && session.work.state.value.asking == 0)
    }

    @Test fun aLongArticleSaysHowMuchOfItWasSent() = runTest {
        model = { "在开头。" }
        val session = session()
        val id = session.add("a", "长文", "很长的一段话。\n\n".repeat(45_000))
        val talk = session.work.discussion(id)
        assertTrue(ask(talk, "在哪？"))
        assertTrue(talk.state.value.turns[0].remark, "前${EpisodePrompt.MOST * 100L / (45_000 * 9 - 2)}%" in talk.state.value.turns[0].remark)
    }

    @Test fun aQuestionToTheLibraryNamesItsSourcesAndBecomesAReport() = runTest {
        model = { if ("检索词" in it && "[1]" !in it) "早晨 留白" else "要留白 [1]。" }
        val session = session()
        session.add("a", "怎样过早晨", "早晨要留白。".repeat(80))
        session.add("b", "别的事", "说说晚饭。")
        val talk = session.work.discussion(null)
        assertTrue(ask(talk, "早晨怎么过？"))
        assertEquals(listOf("a"), talk.state.value.turns[0].sources.map { it.id })
        suspend fun keep() { talk.keep(); runCurrent() }
        keep()
        val id = talk.state.value.report!!
        assertEquals(listOf("a"), session.library!!.entry(id)!!.sources)
        assertTrue("怎样过早晨" in session.body(id))
        // Thrown away, it is not kept any more, and can be kept again.
        assertFalse(talk.state.value.canKeep)
        session.library!!.setArchived(id, true)
        talk.load()
        assertTrue(talk.state.value.run { canKeep && report == null })
        keep()
        assertTrue(talk.state.value.run { report != null && report != id && !canKeep })
        // Nothing fits, so nothing more is asked.
        model = { "火星" }
        val before = asked.size
        assertTrue(ask(talk, "火星呢？"))
        assertEquals(before + 1, asked.size)
        assertEquals(DiscussPrompt.NOT_FOUND, talk.state.value.turns[1].answer)
        // Everything that there is.
        model = { if ("[1]" in it) "有一篇 [1]。" else "早晨\n列全：是" }
        assertTrue(ask(talk, "有哪些早晨的？"))
        assertEquals(listOf("a"), talk.state.value.turns[2].sources.map { it.id })
        assertFalse("说说晚饭" in asked.last())
    }

    /** The same cases that Spark 1.0 checks on both of its sides. */
    @Test fun theReplyWithTheWordsIsReadAsIn1_0() {
        val all = json.parseToJsonElement(File(System.getProperty("spark.questions")).readText()).jsonObject
        fun JsonElement.word(name: String) = jsonObject.getValue(name).jsonPrimitive.content
        val replies = all.getValue("replies").jsonArray
        assertTrue(replies.size > 5)
        for (link in all.getValue("links").jsonArray) assertEquals(link.word("want"), DiscussPrompt.linkKey(link.word("raw")))
        for (case in replies) {
            val want = case.jsonObject.getValue("want").jsonObject
            assertEquals(case.word("raw"), DiscussPrompt.Reply(want.getValue("terms").jsonArray.map { it.jsonPrimitive.content }, want.getValue("full").jsonPrimitive.boolean, want.word("start"), want.word("end")),
                         DiscussPrompt.reply(case.word("raw"), case.word("question")))
        }
    }

    private companion object {
        const val REPORT = "TITLE: 早晨与留白\n## 共同的线索\n大家都说要留白。"
        val NUMBERED = Regex("^\\[(\\d+)\\] (.*)")
        /** Translates every numbered paragraph of a prompt. */
        val TRANSLATED: suspend (String) -> String = { prompt ->
            prompt.lines().mapNotNull { NUMBERED.find(it) }.joinToString("\n") { "[${it.groupValues[1]}] 这是译文" + "安静".repeat(maxOf(0, it.groupValues[2].length / 6 - 2)) }
        }
        val ENGLISH = """
            # A quiet morning

            The first paragraph talks about how people plan a quiet morning and what they leave out of it.

            ![A picture](https://example.com/a.png)

            - The first item of the list is about tea
            - The second item of the list is about bread

            ```
            let code = stays
            ```

            The last paragraph says that nobody has to finish anything before noon, which surprised the author a lot.
        """.trimIndent()
    }
}
