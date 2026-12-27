package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.encodeToString
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 「最近关注」, 「机构观点」 and their limit. All material is made up, and so are the model and the web. */
@OptIn(ExperimentalCoroutinesApi::class)
class FocusTest {
    private val root: File = Files.createTempDirectory("spark-focus").toFile()
    private var time = NOW
    private val asked = mutableListOf<ModelClient.Question>()
    private val searched = mutableListOf<String>()
    private var answer: (ModelClient.Question) -> ModelClient.Reply = ::usual
    private val keys = object : ModelKeys {
        val all = mutableMapOf<String, String>()
        override fun key(name: String) = all[name]
        override fun set(name: String, key: String): Boolean { all[name] = key; return true }
    }
    private val load = object : FeedSource.Load {
        override suspend fun load(address: String, body: String?, mark: String?) = load(address, body, mark, emptyMap())
        override suspend fun load(address: String, body: String?, mark: String?, headers: Map<String, String>): WebLoader.Answer {
            searched += address
            return WebLoader.Answer("""{"items":[{"full_name":"maker/grid","html_url":"https://github.com/maker/grid","description":"A grid tool","stargazers_count":900}]}""".toByteArray(), address)
        }
    }

    @After fun clean() { root.deleteRecursively() }

    private fun reply(text: String) = ModelClient.Reply(200, """{"stop_reason":"end_turn","content":[{"type":"web_search_tool_result","content":[{"url":"https://www.example.org/a"},{"url":"https://example.org/b"}]},{"type":"text","text":${json.encodeToString(text)}}],"usage":{"input_tokens":1000,"output_tokens":500}}""")

    private fun usual(question: ModelClient.Question): ModelClient.Reply = when {
        "web_search" in question.body && "过去一年" in question.body -> reply("""{"findings":[{"fact":"甲：电力够用","url":"https://example.org/b","date":"2026年1月8日"},{"fact":"甲：电力会短缺","url":"https://www.example.org/a","date":"2026年12月1日"}]}""")
        "web_search" in question.body -> reply("""{"findings":[{"fact":"并网排队变长","url":"https://www.example.org/a","date":"12月1日"},{"fact":"编的","url":"https://made.up/x","date":""}]}""")
        "认出" in question.body || "最关注的主题" in question.body -> reply("""{"topics":[{"name":"电网接入","words":["并网","这是一整句从文章里抄出来的很长的话"],"en":["grid"],"articles":[1,2,9]}]}""")
        "前后说法" in question.body -> reply("""{"changes":[{"who":"电力，甲","kind":"观点改变","summary":"从够用改为短缺","before":{"from":"W1","text":"够用"},"after":{"from":"W2","text":"短缺"}}]}""")
        else -> reply("""{"topics":[{"name":"电网接入","lines":[{"text":"并网排队时间在变长 [W1]","from":"W1"},{"text":"自备燃气能在 1 年内供电","from":"A1"},{"text":"没有出处","from":"W9"}],"judgement":"接下来看排队。","projects":[{"from":"G1","about":"看电网的工具"}]}]}""")
    }

    private fun TestScope.session() = StandardTestDispatcher(testScheduler).let { here ->
        MobileSession(MemoryStore(), FakeService(), backgroundScope, here, File(root, "Reading"),
            Standalone(LocalLibrary(File(root, "Local"), here) { time }, { throw PageReader.Offline() }, { _, _ -> throw IOException("gone") }, { PictureFitter.Answer.Missing }, load, keys,
                       { question -> asked += question; answer(question) })) { time }.also {
            it.showLibrary()
            assertNull(it.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.ANTHROPIC, "claude-sonnet-5-6"), "synthetic"))
            it.openFocus()
        }
    }

    private suspend fun MobileSession.clip(id: String, title: String, source: String = "某来源") {
        val at = time - 3600
        library!!.make(LocalLibrary.Entry(id = id, title = title, rev = 1, created = at, updated = at, category = "剪藏", source = source), "说的是电网接入。")
    }

    private suspend fun MobileSession.three() { clip("a", "甲"); clip("b", "乙"); clip("c", "丙") }

    private suspend fun TestScope.run(session: MobileSession) {
        session.updateFocus()
        runCurrent()
        session.recentFocus.settled()
    }

    @Test fun offUntilBothSwitchesAreOn() = runTest {
        val session = session()
        session.three()
        run(session)
        session.recentFocus.turn(true)
        run(session)
        assertTrue(asked.isEmpty() && searched.isEmpty())
        assertEquals(FocusStatus.NeedsSpending, focusStatus(session.recentFocus.state.value, null, session.episodes!!.assistant.state.value.briefChoice, false))
        assertEquals(1.0, session.spending.state.value.limit, 0.0)
    }

    @Test fun oneRoundADayWithSourcesAndNothingOfTheLibraryInTheSearches() = runTest {
        val session = session()
        session.three()
        session.spending.turn(true)
        session.recentFocus.turn(true)
        run(session)
        val saved = session.recentFocus.state.value
        assertNull(saved.problem)
        val topic = session.focusTopics(saved).single()
        assertEquals(listOf("并网"), topic.words)
        assertEquals(2, topic.read)
        assertEquals(listOf("example.org", "某来源"), topic.lines.map { it.source })
        assertEquals("自备燃气能在1年内供电", topic.lines[1].text)
        assertNotNull(topic.lines[1].article)
        assertEquals("maker/grid", topic.projects.single().name)
        // The searches get the name and key words alone.
        val search = asked.single { "web_search" in it.body }
        assertTrue("电网接入" in search.body && "grid" in search.body)
        assertTrue("甲" !in search.body && "说的是" !in search.body && "一整句" !in search.body)
        assertTrue(searched.single().startsWith("https://api.github.com/search/repositories?q="))
        assertTrue(session.spending.state.value.spentOn(time) > 0)
        val count = asked.size
        run(session)
        assertEquals(count, asked.size)
        session.recentFocus.drop("电网接入")
        assertTrue(session.focusTopics(session.recentFocus.state.value).isEmpty())
        session.recentFocus.turn(false)
        assertNull(session.recentFocus.state.value.made)
    }

    @Test fun theLimitStopsBeforeARequestIsSent() = runTest {
        val session = session()
        session.three()
        session.spending.turn(true)
        assertTrue(session.spending.set(0.1))
        session.recentFocus.turn(true)
        // Twenty thousand tokens of an answer of an unknown model are one dollar.
        assertNull(session.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.ANTHROPIC, "claude-new"), ""))
        session.episodes!!.assistant.setBriefModel("claude-new", ModelChoice.Provider.ANTHROPIC)
        run(session)
        assertTrue(asked.isEmpty())
        val saved = session.recentFocus.state.value
        assertTrue(saved.problem!!, "上限" in saved.problem!!)
        // Nothing was paid, so it goes on by itself.
        assertNull(saved.tried)
        assertTrue(session.spending.state.value.isStoppedOn(time))
        assertEquals(0.0, session.spending.state.value.spent, 0.0)
    }

    @Test fun whatNeverLeftCostsNothingAndWhatBrokeOffIsCounted() = runTest {
        val session = session()
        session.three()
        session.spending.turn(true)
        session.spending.set(5.0)
        session.recentFocus.turn(true)
        answer = { throw PageReader.Offline() }
        run(session)
        assertEquals(0.0, session.spending.state.value.spent, 1e-9)
        assertNull(session.recentFocus.state.value.tried)
        answer = { throw ModelClient.Broken() }
        run(session)
        assertTrue(session.spending.state.value.spent > 0.01)
        assertEquals(time, session.recentFocus.state.value.tried)
    }

    @Test fun anInstitutionIsComparedOnceAWeek() = runTest {
        val session = session()
        session.spending.turn(true)
        assertEquals("请填一个机构名称。", session.orgViews.add("这是一句话，不是名称。"))
        assertNull(session.addOrg("https://www.a16z.example/posts"))
        assertEquals("已经在跟踪了。", session.addOrg("A16Z.example"))
        runCurrent()
        session.orgViews.settled()
        val org = session.orgViews.state.value.orgs.single()
        assertEquals("a16z.example", org.name)
        assertNull(org.problem)
        assertEquals("从够用改为短缺", org.changes.single().summary)
        assertEquals("2026年1月8日", org.changes.single().before.date)
        val count = asked.size
        session.updateOrgViews()
        session.orgViews.settled()
        assertEquals(count, asked.size)
        // Taken away and added again, it is no new paid check.
        session.orgViews.remove(org.id)
        assertNull(session.addOrg("a16z.example"))
        runCurrent()
        session.orgViews.settled()
        assertEquals(count, asked.size)
        assertEquals(1, session.orgViews.state.value.orgs.single().changes.size)
    }

    private companion object {
        /** 2026-12-27, noon in Beijing. */
        const val NOW = 1_798_344_000L
    }
}
