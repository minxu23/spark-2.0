package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.nio.file.Files
import kotlin.time.Duration.Companion.seconds
import kotlin.time.measureTime
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Summaries that the phone writes by itself. Nothing here goes to a network, to a model or to a microphone. The cases are those of `EpisodeTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class EpisodeTest {
    private val root: File = Files.createTempDirectory("spark-episodes").toFile()
    private var time = NOW
    private val web = mutableMapOf<String, String>()
    private val broken = mutableMapOf<String, IOException>()
    private val headers = mutableListOf<Map<String, String>>()
    /** What the model was asked. */
    private val asked = mutableListOf<String>()
    private var model: suspend (String) -> String = GOOD
    private var heard: suspend (String) -> List<Transcript.Part> = { listOf(Transcript.Part(0.0, "我们今天谈谈读书。".repeat(30))) }
    private val keys = object : ModelKeys {
        val all = mutableMapOf<String, String>()
        var isFull = false
        override fun key(name: String) = all[name]
        override fun set(name: String, key: String): Boolean {
            if (isFull) return false
            if (key.isEmpty()) all -= name else all[name] = key
            return true
        }
    }
    private val load = object : FeedSource.Load {
        override suspend fun load(address: String, body: String?, mark: String?) = load(address, body, mark, emptyMap())
        override suspend fun load(address: String, body: String?, mark: String?, headers: Map<String, String>): WebLoader.Answer {
            this@EpisodeTest.headers += headers
            broken[address]?.let { throw it }
            return WebLoader.Answer(web[address]?.toByteArray() ?: throw WebLoader.Refused(404), address)
        }
    }

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.session(listens: Boolean = true, listener: Listener? = null) = StandardTestDispatcher(testScheduler).let { here ->
        MobileSession(MemoryStore(), FakeService(), backgroundScope, here, File(root, "Reading"),
            Standalone(LocalLibrary(File(root, "Local"), here) { time }, { throw PageReader.Offline() }, { _, _ -> throw IOException("gone") }, { PictureFitter.Answer.Missing }, load, keys, { question ->
                val body = json.parseToJsonElement(question.body).jsonObject
                val prompt = body["messages"]!!.jsonArray[0].jsonObject["content"]!!.jsonPrimitive.content
                asked += prompt
                ModelClient.Reply(200, """{"choices":[{"finish_reason":"stop","message":{"content":${json.encodeToString(model(prompt))}}}]}""")
            }, listener ?: if (listens) Listener { _, language, _ -> heard(language) } else null)) { time }.also { it.showLibrary() }
    }

    private val MobileSession.work get() = episodes!!
    private fun MobileSession.choose() = assertNull(work.assistant.save(ModelChoice(ModelChoice.Provider.OPEN_ROUTER, "maker/model"), "synthetic"))
    private fun Episodes.job(id: String) = state.value.job(id)
    private suspend fun Episodes.run(id: String, listens: String? = null) { start(id, "一期", listens); finished() }
    private suspend fun MobileSession.body(id: String) = library!!.content(id).body
    private fun count(words: String) = asked.count { words in it }

    private fun offerCaptions() {
        web[PLAYER] = """{"playabilityStatus":{"status":"OK"},"videoDetails":{"title":"一期节目","author":"书房","lengthSeconds":"1200","shortDescription":"嘉宾：小林"},
            "captions":{"playerCaptionsTracklistRenderer":{"captionTracks":[{"baseUrl":"https://www.youtube.com/api/timedtext?v=1","languageCode":"zh-Hans"}]}}}"""
        web["https://www.youtube.com/api/timedtext?v=1&fmt=vtt"] = "WEBVTT\n\n00:00:01.000 --> 00:00:05.000\n$SPOKEN\n\n00:01:00.000 --> 00:01:05.000\n${SPOKEN}尾声。\n"
    }

    /** A video that the person collected. */
    private suspend fun MobileSession.collected() = library!!.collect(Clip(VIDEO, address = VIDEO))

    private suspend fun MobileSession.taken(item: FeedItem, kind: String = "播客") = library!!.take(item, feed(kind), time)!!
    private fun feed(kind: String) = Feed("F", "电台", kind, address = "https://example.com/feed", added = 0, start = 1)
    private suspend fun MobileSession.podcast(text: String = "节目简介。", transcript: String = "") =
        taken(FeedItem("只有声音的一期", "https://example.com/1", text, published = time, key = "1", audio = "https://example.com/1.mp3", transcript = transcript, seconds = 1800))
    private suspend fun MobileSession.article(name: String = "a", text: String = "这是一句正文。".repeat(100)) =
        taken(FeedItem(name, "https://example.com/$name", text, isWhole = true, key = name), "信息")

    @Test fun aVideoGetsItsSummaryAndItsEditedText() = runTest {
        offerCaptions()
        val session = session()
        session.choose()
        val id = session.collected()
        session.work.look(id)
        assertEquals(Episodes.Offer.Kind.EPISODE to null, session.work.state.value.offers.getValue(id).run { kind to writer })
        session.work.run(id)
        assertEquals("已写好小结和整理稿", session.work.job(id)!!.words)
        val item = session.library!!.item(id)!!
        assertEquals(listOf("一期节目", "播客", "书房", "时间要留白"), listOf(item.title, item.category, item.source, item.summary))
        val body = session.body(id)
        assertTrue(body, body.startsWith("原网页：") && "## 小结\n\n**时间要留白**" in body && "嘉宾：小林（编辑）" in body && "## 整理稿" in body && LocalLibrary.PLACEHOLDER !in body)
        assertTrue("[1:00](https://www.youtube.com/watch?v=abcdefghijk&t=60s)" in body)
        assertTrue(session.work.state.value.offers.getValue(id).run { hasWords && writer == "OpenRouter · maker/model" })
        assertEquals(2, session.work.words(id)!!.parts.size)
        assertFalse(File(root, "Local/Documents/$id/Answers").exists())
        assertEquals("5", headers.first { "X-YouTube-Client-Name" in it }["X-YouTube-Client-Name"])

        // Doing it again puts the new summary in the place of the old one.
        model = { GOOD(it).replace("时间要留白", "换了一句") }
        session.work.run(id)
        val again = session.body(id)
        assertTrue("换了一句" in again && "时间要留白" !in again && again.split("## 小结").size == 2)
    }

    @Test fun aLostNetworkCostsNothingTwice() = runTest {
        offerCaptions()
        model = { if ("单集标题：" in it) GOOD(it) else throw PageReader.Offline() }
        var session = session()
        session.choose()
        val id = session.collected()
        session.work.run(id)
        assertEquals(Episodes.Job.Step.WAITING, session.work.job(id)!!.step)
        assertNull(session.work.state.value.halt)
        model = GOOD
        // As after a restart.
        session = session()
        runCurrent()
        session.work.resume()
        session.work.finished()
        assertEquals(Episodes.Job.Step.DONE, session.work.job(id)!!.step)
        assertEquals(1, count("单集标题："))
    }

    @Test fun withoutAModelTheWordsAreKeptAndNothingIsAsked() = runTest {
        offerCaptions()
        val session = session()
        val id = session.collected()
        session.work.run(id)
        assertEquals(Episodes.Job.Step.DONE, session.work.job(id)!!.step)
        assertTrue(asked.isEmpty())
        assertEquals(Transcript.Origin.PUBLISHED, session.work.words(id)!!.origin)
    }

    @Test fun audioIsOnlyHeardWhenThePersonAsks() = runTest {
        val session = session()
        session.choose()
        val id = session.podcast()
        session.work.look(id)
        assertEquals(Episodes.Offer.Kind.AUDIO to 1800, session.work.state.value.offers.getValue(id).run { kind to seconds })
        session.work.run(id)
        assertTrue(session.work.job(id)!!.run { step == Episodes.Job.Step.FAILED && isWordless } && asked.isEmpty())
        session.work.run(id, "zh")
        assertEquals("已写好小结和整理稿", session.work.job(id)!!.words)
        val body = session.body(id)
        assertTrue(body, "本机转写的文字" in body && "## 节目简介\n\n节目简介。" in body)
    }

    @Test fun aPhoneThatCannotListenSaysSo() = runTest {
        val session = session(listens = false)
        val id = session.podcast()
        assertFalse(session.work.canListen)
        session.work.run(id, "zh")
        assertEquals("这台设备不能在本机转写。", session.work.job(id)!!.words)
    }

    @Test fun anEditedSummaryIsNotLost() = runTest {
        val session = session()
        session.choose()
        val id = session.article()
        session.work.run(id)
        val first = session.library!!.content(id)
        assertTrue("**一句话**" in first.body && "## 原文" in first.body)
        session.library!!.save(id, first.rev, first.title, first.body.replace("一句话", "我改的话"))
        session.work.run(id)
        assertTrue(session.body(id).run { "**一句话**" in this && "我改的话" in this })
    }

    @Test fun threeFailuresInARowStopTheRest() = runTest {
        model = { throw IOException("bad answer") }
        val session = session()
        session.choose()
        val ids = listOf("a", "b", "c", "d").map { session.article(it) }
        session.work.start(session.work.plan(ids).articles)
        session.work.finished()
        assertEquals(listOf("FAILED", "FAILED", "FAILED", "WAITING"), session.work.state.value.jobs.map { it.step.name })
        assertNotNull(session.work.state.value.halt)
    }

    @Test fun aSecondTryThatFailsKeepsTheOldTextAndAFirstOneItsSummary() = runTest {
        offerCaptions()
        val session = session()
        session.choose()
        val id = session.collected()
        val slow: suspend (String) -> String = { if ("单集标题：" in it || "你是转写编辑" in it) GOOD(it) else throw InterruptedIOException() }
        model = slow
        session.work.run(id)
        assertTrue(session.work.job(id)!!.words, session.work.job(id)!!.words.startsWith("已写好小结。整理稿没有写成：模型没有及时回应"))
        assertTrue("## 小结" in session.body(id))
        model = GOOD
        session.work.retry(id)
        runCurrent()
        session.work.finished()
        assertEquals(1, count("单集标题："))
        val first = session.body(id)
        assertTrue("## 整理稿" in first)
        model = slow
        session.work.run(id)
        assertEquals(Episodes.Job.Step.FAILED, session.work.job(id)!!.step)
        assertEquals(first, session.body(id))
    }

    @Test fun stoppingAndStartingAtOnceGoesOnAndPausingWaits() = runTest {
        offerCaptions()
        val session = session()
        session.choose()
        val id = session.collected()
        val gate = CompletableDeferred<Unit>()
        model = { gate.await(); GOOD(it) }
        session.work.start(id, "一期")
        runCurrent()
        assertNotNull(session.work.state.value.running)
        session.work.pause()
        session.work.finished()
        assertEquals("已停下，打开 Spark 时接着做", session.work.job(id)!!.words)
        session.work.resume()
        runCurrent()
        session.work.remove(id)
        session.work.start(id, "一期")
        gate.complete(Unit)
        session.work.finished()
        assertEquals(Episodes.Job.Step.DONE, session.work.job(id)!!.step)
    }

    @Test fun theTrashEndsThePaidWork() = runTest {
        offerCaptions()
        val session = session()
        session.choose()
        val id = session.collected()
        model = { session.library!!.setArchived(id, true); GOOD(it) }
        session.work.run(id)
        assertEquals(1, asked.size)
        assertEquals("这篇已经不在资料库里", session.work.job(id)!!.words)
    }

    private suspend fun MobileSession.english() = podcast((0 until 60).joinToString("\n\n") { "Paragraph $it says that good work needs quiet hours and a clear plan for every single day of the week." } +
        "\n\nMore words follow here so that it counts as spoken text in full length.".repeat(200))
    private val translating: suspend (String) -> String = { prompt ->
        if ("单集标题：" in prompt) GOOD(prompt) else Regex("(?m)^\\[(\\d+)]\\s").findAll(prompt).joinToString("\n\n") { "[${it.groupValues[1]}] 这一段说的是好的工作需要安静的时间和清楚的安排，每天都是这样。" }
    }

    @Test fun aTranslationThatWasRefusedIsAskedForAgainAlsoAfterTheListWasCleared() = runTest {
        val session = session()
        session.choose()
        val id = session.english()
        model = { if ("单集标题：" in it) GOOD(it) else throw InterruptedIOException() }
        session.work.run(id)
        assertTrue(session.work.job(id)!!.words, session.work.job(id)!!.run { step == Episodes.Job.Step.FAILED && "译文没有写全" in words })
        assertTrue("## 小结" in session.body(id))
        session.work.clearDone()
        assertTrue(session.work.state.value.jobs.isEmpty())
        model = translating
        session.work.run(id)
        assertEquals("已写好小结，文字稿配了译文", session.work.job(id)!!.words)
        assertTrue("> 这一段说的是好的工作" in session.body(id))
        assertEquals(1, count("单集标题："))
    }

    @Test fun aParagraphThatTheModelRefusesCostsOnlyItself() = runTest {
        val texts = (1..3).map { "Paragraph number $it speaks about quiet work and clear plans for the coming day." }
        val (found, problem) = SpeechScript.translated(texts, "英语") { prompt, _, _ ->
            if ("number 2" in prompt) throw ModelClient.Failure("不写", isAboutText = true)
            translating(prompt)
        }
        assertNull(problem)
        assertEquals(setOf(1, 3), found.keys)
        var times = 0
        val many = (0 until 200).map { "Paragraph number $it " + "speaks about quiet work and clear plans. ".repeat(12) }
        val (none, refusal) = SpeechScript.translated(many, "英语") { _, _, _ -> times += 1; throw ModelClient.Failure("不写", isAboutText = true) }
        assertTrue(none.isEmpty() && (refusal as ModelClient.Failure).isAboutText)
        assertEquals(SpeechScript.batches(many.withIndex().toList(), SpeechScript.BATCH).size, times)
    }

    @Test fun aHostThatBreaksOffDoesNotHoldUpTheOthers() = runTest {
        offerCaptions()
        broken["https://example.com/1.srt"] = IOException("reset")
        val session = session()
        session.choose()
        val first = session.podcast(transcript = "https://example.com/1.srt")
        val second = session.collected()
        session.work.start(first, "一")
        session.work.start(second, "二")
        session.work.finished()
        assertTrue(session.work.job(first)!!.run { step == Episodes.Job.Step.FAILED && !isWordless })
        assertEquals(Episodes.Job.Step.DONE, session.work.job(second)!!.step)
    }

    @Test fun aRefusalOfYouTubeHoldsEveryVideoAndNothingElse() = runTest {
        web[PLAYER] = """{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"""
        web["https://example.com/1.srt"] = "1\n00:00:01,000 --> 00:00:05,000\n${SPOKEN.repeat(20)}\n"
        val session = session()
        session.choose()
        val first = session.collected()
        val second = session.library!!.collect(Clip("https://www.youtube.com/watch?v=bbbbbbbbbbb", address = "https://www.youtube.com/watch?v=bbbbbbbbbbb"))
        val third = session.podcast(transcript = "https://example.com/1.srt")
        session.work.start(first, "一")
        session.work.start(second, "二")
        session.work.start(third, "三")
        session.work.finished()
        fun asked() = headers.count { "X-YouTube-Client-Name" in it }
        // Three programs asked about one video, and none about the other. The podcast did not wait.
        assertEquals(3, asked())
        assertTrue(session.work.job(first)!!.awaitsYouTube && session.work.job(second)!!.awaitsYouTube)
        assertEquals(Episodes.Job.Step.DONE, session.work.job(third)!!.step)
        session.work.resume()
        session.work.finished()
        assertEquals(3, asked())
        val until = session.work.state.value.youtube!!.until
        assertEquals(time + 120, until)
        // One try for another network, and no more within the same pause.
        repeat(2) {
            session.work.networkChanged()
            session.work.finished()
        }
        assertEquals(6, asked())
        assertEquals(until, session.work.state.value.youtube!!.until)
        session.work.retryYouTube()
        runCurrent()
        session.work.finished()
        assertEquals(9, asked())
        assertEquals(time + 300, session.work.state.value.youtube!!.until)
        session.work.stopYouTube()
        session.work.resume()
        session.work.finished()
        assertEquals(9, asked())
        offerCaptions()
        session.work.retryYouTube()
        runCurrent()
        session.work.finished()
        assertNull(session.work.state.value.youtube)
        assertEquals(Episodes.Job.Step.DONE, session.work.job(first)!!.step)
        assertEquals(Episodes.Job.Step.DONE, session.work.job(second)!!.step)
    }

    @Test fun aNewEpisodeWaitsForItsTranscript() = runTest {
        broken["https://example.com/1.srt"] = WebLoader.Refused(503)
        val session = session()
        session.choose()
        session.work.assistant.setAutomatic(true)
        val id = session.podcast(transcript = "https://example.com/1.srt")
        session.work.arrived(id, "新的一期")
        session.work.resume()
        session.work.finished()
        assertEquals(Episodes.Job.Step.WAITING, session.work.job(id)!!.step)
        broken.clear()
        web["https://example.com/1.srt"] = "1\n00:00:01,000 --> 00:00:05,000\n${SPOKEN.repeat(20)}\n"
        session.work.resume()
        session.work.finished()
        assertEquals(Episodes.Job.Step.DONE, session.work.job(id)!!.step)
        assertTrue(session.work.words(id)!!.origin == Transcript.Origin.PUBLISHED)
    }

    @Test fun subscriptionsBringTheirNewEpisodesOnlyWhenThatIsWanted() = runTest {
        fun feed(vararg days: Int) = "<rss><channel><title>电台</title>" + days.joinToString("") {
            "<item><title>第${it}期</title><guid>$it</guid><pubDate>${"%02d".format(it)} Dec 2026 08:00:00 +0000</pubDate><enclosure url=\"https://example.com/$it.mp3\" type=\"audio/mpeg\"/><podcast:transcript url=\"https://example.com/$it.srt\" type=\"application/x-subrip\"/></item>" } + "</channel></rss>"
        (1..5).forEach { web["https://example.com/$it.srt"] = "1\n00:00:01,000 --> 00:00:05,000\n${SPOKEN.repeat(2)}\n" }
        web["https://example.com/feed"] = feed(1, 2)
        val session = session()
        session.choose()
        val feeds = session.subscriptions!!
        val offer = feeds.look("example.com/feed")
        assertTrue(feeds.add(offer, "", "播客", "", 5))
        assertTrue(session.work.state.value.jobs.isEmpty())
        web["https://example.com/feed"] = feed(1, 2, 3)
        feeds.check()
        runCurrent()
        assertTrue(session.work.state.value.jobs.isEmpty())
        session.work.assistant.setAutomatic(true)
        web["https://example.com/feed"] = feed(1, 2, 3, 4)
        feeds.check()
        runCurrent()
        session.work.finished()
        assertEquals(listOf("第4期"), session.work.state.value.jobs.map { it.title })
        assertEquals("已写好小结和整理稿", session.work.state.value.jobs.single().words)
        // Who leaves the subscription does not want what still waits.
        model = { throw PageReader.Offline() }
        web["https://example.com/feed"] = feed(1, 2, 3, 4, 5)
        feeds.check()
        runCurrent()
        session.work.finished()
        assertEquals(1, session.work.state.value.open.size)
        feeds.remove(feeds.state.value.feeds.single().id)
        assertTrue(session.work.state.value.open.isEmpty())
    }

    @Test fun afterThreeFailuresOnlyThePersonsOwnWishGoesOn() = runTest {
        model = { throw IOException("bad answer") }
        val session = session()
        session.choose()
        session.work.assistant.setAutomatic(true)
        val ids = listOf("a", "b", "c", "d", "e", "f").map { session.article(it) }
        ids.dropLast(1).forEach { session.work.arrived(it, it) }
        session.work.resume()
        session.work.finished()
        assertNotNull(session.work.state.value.halt)
        model = GOOD
        val before = asked.size
        session.work.run(ids[5])
        assertEquals(before + 1, asked.size)
        assertTrue(session.work.job(ids[5])!!.step == Episodes.Job.Step.DONE && session.work.state.value.halt != null)
        assertEquals(2, session.work.state.value.open.size)
        session.work.goOn()
        runCurrent()
        session.work.finished()
        assertTrue(session.work.state.value.open.isEmpty())
        // Turning it off takes away what only waited because of it.
        val late = session.article("g")
        session.work.arrived(late, "g")
        session.work.assistant.setAutomatic(false)
        runCurrent()
        assertNull(session.work.job(late))
    }

    @Test fun aConnectionThatBreaksThreeTimesIsNoLongerPaidFor() = runTest {
        model = { throw ModelClient.Broken() }
        val session = session()
        session.choose()
        val id = session.article()
        session.work.run(id)
        repeat(3) { session.work.resume(); session.work.finished() }
        assertEquals(3, asked.size)
        assertTrue(session.work.job(id)!!.words, session.work.job(id)!!.run { step == Episodes.Job.Step.FAILED && "连续断了3次" in words })
    }

    @Test fun aFullPhoneStopsBeforeTheNextQuestion() = runTest {
        offerCaptions()
        val session = session()
        session.choose()
        val id = session.collected()
        model = { File(root, "Local/Documents/$id/Answers").run { if (!exists()) writeText("") }; GOOD(it) }
        session.work.run(id)
        assertEquals(1, asked.size)
        assertEquals("没有存下进度，请检查剩余空间", session.work.state.value.halt)
        assertEquals(Episodes.Job.Step.WAITING, session.work.job(id)!!.step)
    }

    @Test fun aFileThatIsBuiltToHurtIsOnlyRefused() = runTest {
        val session = session()
        for ((place, text) in listOf("[".repeat(200_000), "[" + "{},".repeat(900_000) + "{}]", "\\[ ".repeat(30_000)).withIndex()) {
            val id = session.taken(FeedItem("第${place}期", "https://example.com/$place", "简介。", published = time, key = "$place", transcript = "https://example.com/$place.json", seconds = 60))
            web["https://example.com/$place.json"] = text
            session.work.run(id)
            assertFalse(session.work.job(id)!!.isOpen)
        }
    }

    @Test fun whatEndedSparkThreeTimesIsNotTriedAgainByItself() = runTest {
        val id = session().article()
        File(root, "Local/jobs.json").writeText("""{"jobs":[{"id":"$id","title":"a","step":"running","begun":3},{"id":"b","title":"b","step":"running","begun":1}]}""")
        val session = session()
        assertTrue(session.work.open())
        assertEquals(Episodes.Job.Step.FAILED, session.work.job(id)!!.step)
        // The other one goes on, and may have begun already.
        assertTrue(session.work.job("b")?.step != Episodes.Job.Step.FAILED)
    }

    @Test fun anAnswerThatIsNeverWholeEndsAfterSomeQuestions() = runTest {
        val session = session()
        session.choose()
        val id = session.podcast((0 until 3000).joinToString("\n\n") { "Some words about the $it things" })
        model = { if ("单集标题：" in it) GOOD(it) else "[7] 只有这一段的译文" }
        session.work.run(id)
        assertTrue("${asked.size}", asked.size in 300..401)
        assertTrue(session.work.job(id)!!.words, "免得多花钱" in session.work.job(id)!!.words)
    }

    @Test fun theNamesComeBeforeTheTextOrNotAtAll() = runTest {
        web["https://example.com/1.srt"] = "1\n00:00:01,000 --> 00:00:05,000\n${SPOKEN.repeat(20)}\n"
        val session = session()
        session.choose()
        val id = session.podcast(transcript = "https://example.com/1.srt")
        model = { if ("你是转写编辑" in it) throw InterruptedIOException() else GOOD(it) }
        session.work.run(id)
        assertTrue(session.work.job(id)!!.words, session.work.job(id)!!.words.startsWith("已写好小结。整理稿没有写成"))
        assertEquals(listOf(1, 2), listOf(count("你是转写编辑"), asked.size))
        // The second time it goes on without them, and that stays so.
        model = { if ("你是转写编辑" in it) throw InterruptedIOException() else if ("单集标题：" in it) GOOD(it) else throw ModelClient.Broken() }
        session.work.run(id)
        model = GOOD
        session.work.resume()
        session.work.finished()
        assertEquals("已写好小结和整理稿", session.work.job(id)!!.words)
        assertEquals(2, count("你是转写编辑"))
        assertEquals(1, count("单集标题："))
    }

    @Test fun waitingForATranscriptIsNoPaidWork() = runTest {
        broken["https://example.com/1.srt"] = WebLoader.Refused(503)
        val session = session()
        session.choose()
        session.work.assistant.setAutomatic(true)
        session.work.arrived(session.podcast(transcript = "https://example.com/1.srt"), "新的一期")
        repeat(35) { session.work.resume(); session.work.finished() }
        assertNull(session.work.state.value.halt)
        assertTrue(asked.isEmpty())
    }

    @Test fun leavingOneTranscriptionKeepsTheAudioOfAnother() = runTest {
        val forgotten = mutableListOf<Int>()
        val gate = CompletableDeferred<Unit>()
        val session = session(listener = object : Listener {
            override suspend fun hear(audio: String, language: String, tell: (String) -> Unit): List<Transcript.Part> { gate.await(); throw Listener.Paused("等一等") }
            override suspend fun forget() { forgotten += 1 }
        })
        session.choose()
        assertTrue(session.work.open())
        forgotten.clear()
        val first = session.podcast()
        val second = session.taken(FeedItem("第二期", "https://example.com/2", "简介。", published = time, key = "2", audio = "https://example.com/2.mp3", seconds = 60))
        val article = session.article()
        session.work.start(first, "一", "zh")
        session.work.start(second, "二", "zh")
        session.work.start(article, "三")
        session.work.remove(second)
        runCurrent()
        assertTrue(forgotten.isEmpty())
        gate.complete(Unit)
        session.work.finished()
        // What has to wait for the recognizer holds nothing else back.
        assertEquals("等一等", session.work.job(first)!!.words)
        assertEquals(Episodes.Job.Step.DONE, session.work.job(article)!!.step)
        assertTrue(forgotten.isEmpty())
        session.work.remove(first)
        runCurrent()
        assertEquals(1, forgotten.size)
    }

    @Test fun oneDayHasAnEndForWorkThatNobodyAskedFor() = runTest {
        val session = session()
        session.choose()
        session.work.assistant.setAutomatic(true)
        (0..31).map { session.article("n$it") }.forEach { session.work.arrived(it, it) }
        session.work.resume()
        session.work.finished()
        assertEquals(30, asked.size)
        assertTrue("一天内" in session.work.state.value.halt.orEmpty())
        session.work.goOn()
        runCurrent()
        session.work.finished()
        assertEquals(32, asked.size)
    }

    @Test fun aChangedKeyEndsTheWorkThatBeganWithTheOldOne() = runTest {
        val session = session()
        session.choose()
        val id = session.english()
        model = { if ("单集标题：" in it) session.choose(); translating(it) }
        session.work.run(id)
        assertEquals(1, asked.size)
        assertTrue("刚刚改过" in session.work.job(id)!!.words)
    }

    @Test fun whatAModelOpensEndsWithItsPart() {
        assertEquals("用 `< !--` 写注释", EpisodePrompt.contained("用 `<!--` 写注释"))
        assertEquals("a\n```\nb\n```", EpisodePrompt.contained("a\n```\nb"))
        assertEquals("a\n```\nb\n```\nc", EpisodePrompt.contained("a\n```\nb\n```\nc"))
        assertEquals("$$\nx\n$$", EpisodePrompt.contained("$$\nx"))
    }

    @Test fun severalAtOnceAreCountedBeforeAnythingIsSent() = runTest {
        offerCaptions()
        val session = session()
        session.choose()
        val article = session.article()
        val short = session.article("b", "短。")
        val audio = session.podcast()
        val done = session.article("c")
        session.work.run(done)
        val plan = session.work.plan(listOf(article, short, audio, done))
        assertEquals(listOf(article), plan.articles.map { it.id })
        assertEquals("1篇已有小结或正在排队，1篇只有音频，要逐篇点「转写」，1篇正文太短或还没取到", plan.skipped)
    }

    @Test fun aSummaryOfTheBeginningSaysSo() = runTest {
        val session = session()
        session.choose()
        val id = session.article(text = "这是一句正文。".repeat(30_000))
        session.work.run(id)
        assertTrue(session.body(id).takeLast(300_000).contains("原文的前57%写成"))
    }

    @Test fun aSearchFindsWhatWasSaid() = runTest {
        offerCaptions()
        val session = session()
        val id = session.collected()
        session.work.run(id)
        val list = session.current.value!!.shelf
        list.reload("尾声")
        val hit = list.state.value.hits.getValue(ShelfItem.Key(ResourceKind.DOC, id))
        assertEquals(ShelfHit.Place.TRANSCRIPT to 1, hit.place to hit.part)
        val page = session.current.value!!.page(ShelfItem.Key(ResourceKind.DOC, id))!!
        page.seek("尾声", hit)
        page.open()
        assertEquals(1, page.state.value.asksWords)
    }

    // Reading captions

    @Test fun rollingCaptionsAreReadOnce() {
        val lines = Transcript.cues("WEBVTT\n\n00:01.000 --> 00:02.000\nhello there\n\n00:02.000 --> 00:03.000\nhello there\nhow <c>are</c> you\n\n00:20,000 --> 00:21,000\n&gt;&gt; fine\n")
        assertEquals(listOf("hello there", "how are you", "fine"), lines.map { it.text })
        assertTrue(lines.last().run { isTurn && at == 20.0 })
        assertEquals(listOf("hello there how are you", "fine"), Transcript.parts(lines).map { it.text })
        assertEquals("小林" to "你好", Transcript.cues("WEBVTT\n\n1\n00:01.000 --> 00:02.000\n<v 小林>你好</v>\n").single().run { speaker to text })
        assertTrue(measureTime { Transcript.cues("00:00 --> 00:01\n<v" + " ".repeat(100_000)) } < 2.seconds)
    }

    @Test fun thePublishersCaptionsComeBeforeAutomaticOnes() {
        fun track(language: String, automatic: Boolean) = Captions.Track(language, language, automatic)
        assertEquals("zh-Hans", Captions.choose(listOf(track("ar", true), track("en", true), track("zh-Hans", false)))?.language)
        assertEquals("en-US", Captions.choose(listOf(track("ar", true), track("en-US", true)))?.language)
        assertEquals("fr", Captions.choose(listOf(track("ja", false), track("fr", true)))?.language)
        assertNull(Captions.choose(emptyList()))
    }

    @Test fun aPageThatAsksForALoginIsNoTranscript() {
        val page = "<html><body><p>" + "Please sign in to read this page. ".repeat(12) + "</p></body></html>"
        assertNull(Transcript.published(page.toByteArray(), seconds = 3600))
        val file = "1\n00:00:01,000 --> 00:00:05,000\n$SPOKEN$SPOKEN\n"
        val old = "1\n00:00:01,000 --> 00:00:05,000\n" + "我們這個節目說的是時間，還有怎麼樣過好每一天。".repeat(12) + "\n"
        for (name in listOf("UTF-8", "UTF-16", "UTF-16LE", "GB18030")) assertTrue(name, Transcript.published(file.toByteArray(charset(name)))!!.parts.first().text.startsWith("这一段说的是"))
        assertTrue(Transcript.published(old.toByteArray(charset("Big5")))!!.run { parts.first().text.startsWith("我們這個") && language == "zh-Hant" })
        val named = Transcript.published("""{"segments":[{"speaker":"Ann","startTime":1.5,"body":"${"one two three ".repeat(20)}"},{"speaker":"Bob","startTime":3,"body":"yes"}]}""".toByteArray())!!
        assertEquals(listOf("Ann", "Bob"), named.named!!.speakers)
    }

    @Test fun languagesAreTold() {
        mapOf("这是一篇关于 Kotlin 的文章" to "zh-Hans", "The quick brown fox and the dog that is not here" to "en", "これは日本語の文章です" to "ja", "이것은 한국어 문장입니다" to "ko",
              "Dies ist ein Satz und er ist nicht sehr lang" to "de", "Это русский текст" to "ru", "C'est une phrase qui est dans la langue de Molière, pas vous" to "fr", "" to "en")
            .forEach { (text, language) -> assertEquals(text, language, Transcript.language(text)) }
    }

    @Test fun aTextWithoutParagraphsIsCutAfterItsSentences() {
        val whole = Transcript(listOf(Transcript.Part(3.0, "这是一句。".repeat(2000), "甲")), "zh", Transcript.Origin.PUBLISHED).inPieces()
        assertEquals(10_000, whole.parts.sumOf { it.text.length })
        assertTrue(whole.parts.all { it.text.length <= 3000 && it.text.endsWith("。") && it.speaker == "甲" })
    }

    // The model

    @Test fun aKeyStaysWithItsAddress() = runTest {
        val assistant = session().work.assistant
        fun choice(base: String) = ModelChoice(ModelChoice.Provider.COMPATIBLE, "m", base)
        assertNull(assistant.client)
        assertNotNull(assistant.save(choice("http://example.com/v1"), "k"))
        assertEquals("请填密钥。", assistant.save(choice("https://example.com/v1"), ""))
        assertNull(assistant.save(choice("https://example.com/v1/"), "k"))
        assertEquals("换了接口地址，请重新填这个地址的密钥。", assistant.save(choice("https://other.example/v1"), ""))
        assertEquals("https://example.com/v1/", assistant.state.value.choice?.base)
        assertEquals("https://example.com/v1/chat/completions", ModelClient.address("https://example.com/v1/").toString())
        listOf("https://a@example.com/v1", "https://example.com/v1?x=1", "example.com").forEach { assertNull(it, ModelClient.address(it)) }
        // The app ended after the key was stored and before the address was.
        val settings = File(root, "Local/model.json")
        val text = settings.readText()
        settings.writeText(text.replace("example.com", "old.example"))
        assertNull(session().work.assistant.client)
        settings.writeText(text)
        // As after a restart.
        assertEquals("m", session().work.assistant.state.value.choice?.model)
        assertFalse("synthetic" in File(root, "Local/model.json").readText())
        assistant.setAutomatic(true)
        assistant.removeKey(ModelChoice.Provider.COMPATIBLE)
        assertTrue(assistant.state.value.run { choice == null && !isAutomatic })
        keys.isFull = true
        assertEquals("密钥存不进这台设备。", assistant.save(choice("https://example.com/v1"), "k"))
    }

    @Test fun answersAreTidied() {
        assertEquals("用Swift写3行，`a 中 b` 不动", ModelClient.tidy("<think>想一想</think>用 Swift 写 3 行，`a 中 b` 不动"))
        assertTrue(ModelClient.tidy("要点一\n模型用 <think> 标签\n要点二").endsWith("要点二"))
        assertEquals("好", ModelClient.tidy("想过了</think>好"))
        assertEquals("", ModelClient.tidy("<think>没想完"))
        assertEquals("在 [1:02:03](https://www.youtube.com/watch?v=v&t=3723s) 和 [0:05](x)", EpisodePrompt.linked("在 [1:02:03] 和 [0:05](x)", "v"))
        assertEquals("[1:02]", EpisodePrompt.linked("[1:02]", null))
        assertEquals(listOf("小林（编辑，主持人）", "小王"), EpisodePrompt.parse("TLDR：好\n**嘉宾**：小林（编辑，主持人）、小王\n\n### 要点\n- 一").guests)
    }

    private fun client(provider: ModelChoice.Provider, answer: (String) -> Pair<String, Int>) =
        ModelClient(ModelChoice(provider, "m", "https://example.com/v1"), "k") { question -> answer(question.body).let { ModelClient.Reply(it.second, it.first) } }

    private suspend fun failure(run: suspend () -> Unit): ModelClient.Failure {
        try { run() } catch (failure: ModelClient.Failure) { return failure }
        fail()
        error("")
    }

    @Test fun answersThatBrokeOffAreNoAnswers() = runTest {
        assertTrue(failure { client(ModelChoice.Provider.COMPATIBLE) { """{"choices":[{"finish_reason":"content_filter","message":{"content":"半句"}}]}""" to 200 }.complete("问") }.isAboutText)
        assertTrue(failure { client(ModelChoice.Provider.ANTHROPIC) { """{"stop_reason":"refusal","content":[{"type":"text","text":"半句"}]}""" to 200 }.complete("问") }.isAboutText)
        assertTrue(failure { client(ModelChoice.Provider.ANTHROPIC) { """{"error":{"message":"no"}}""" to 401 }.complete("问") }.run { isRefusal && message == "密钥无效，请到「助手与模型」重新填写。原话：no" })
        val limits = mutableListOf<Boolean>()
        assertEquals("好", client(ModelChoice.Provider.COMPATIBLE) { body ->
            limits += "20000" in body || "32000" in body
            """{"choices":[{"finish_reason":"${if (limits.last()) "stop" else "length"}","message":{"content":"好"}}]}""" to 200
        }.complete("问"))
        assertEquals(listOf(false, true), limits)
    }

    @Test fun modelsThatDifferAreAskedInTheirOwnWay() = runTest {
        assertEquals("好", client(ModelChoice.Provider.COMPATIBLE) { body ->
            if ("max_completion_tokens" !in body) """{"error":{"message":"Unsupported parameter: 'max_tokens'. Use 'max_completion_tokens' instead."}}""" to 400
            else """{"choices":[{"finish_reason":"stop","message":{"content":"好"}}]}""" to 200
        }.complete("问"))
        // One that always thinks is not asked the same twice.
        val limits = mutableListOf<String>()
        failure {
            client(ModelChoice.Provider.ANTHROPIC) { body ->
                if ("\"thinking\"" in body) """{"error":{"message":"thinking cannot be disabled"}}""" to 400
                else """{"stop_reason":"max_tokens","content":[{"type":"text","text":"半句"}]}""".also { limits += Regex("max_tokens\":(\\d+)").find(body)!!.groupValues[1] } to 200
            }.complete("问")
        }
        assertEquals(listOf("20000"), limits)
        // One that names the way to think little is asked that way, with no more room than was wanted.
        limits.clear()
        assertEquals("好", client(ModelChoice.Provider.ANTHROPIC) { body ->
            if ("disabled" in body) """{"error":{"message":"thinking.type.disabled is not supported, use output_config.effort"}}""" to 400
            else """{"stop_reason":"end_turn","content":[{"type":"text","text":"好"}]}""".also {
                assertTrue(body, "\"adaptive\"" in body && "\"effort\":\"low\"" in body)
                limits += Regex("max_tokens\":(\\d+)").find(body)!!.groupValues[1]
            } to 200
        }.complete("问", 6000))
        assertEquals(listOf("6000"), limits)
    }

    @Test fun thePromptsAreThoseOfTheOtherClients() {
        val swift = File(System.getProperty("spark.samples")).parentFile.parentFile.parentFile.resolve("clients/apple/Shared/Sources/SparkMobile")
        val script = File(swift, "SpeechScript.swift").readText() + File(swift, "SpeakerLabels.swift").readText()
        listOf(Prompts.tidyOriginal, Prompts.tidyChinese, Prompts.translate, Prompts.englishStretches, Prompts.speakers).forEach { assertTrue(it.take(40), it.isNotEmpty() && it in script) }
        assertTrue(Prompts.episode.replace("\"", "\\\"").replace("\n", "\\n") in File(swift, "EpisodePrompt.swift").readText())
        assertEquals("{b} 与 1", Prompts.fill("{a} 与 {b}", "a" to "{b}", "b" to 1))
    }

    private companion object {
        const val PLAYER = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"
        const val VIDEO = "https://www.youtube.com/watch?v=abcdefghijk"
        val SPOKEN = "这一段说的是怎样安排时间。".repeat(12)
        val GOOD: suspend (String) -> String = { prompt ->
            when {
                "单集标题：" in prompt -> "TLDR: 时间要留白\n嘉宾: 小林（编辑）\n话题: 时间, 读书\n\n### 本期要点\n- 先留白 [1:00]"
                "你是资讯编辑" in prompt -> "TLDR: 一句话\n- 要点一"
                "你是转写编辑" in prompt -> "1: 主持人\n2: 小林"
                else -> "**主持人**：整理好的正文。$SPOKEN$SPOKEN"
            }
        }
    }
}
