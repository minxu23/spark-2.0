package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.BatchTask.Action
import dev.sparkcloud.spark2.core.ServiceOutbox.State
import dev.sparkcloud.spark2.core.ServiceOutbox.Terms
import java.io.File
import java.io.IOException
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ServiceBatchTest {
    @get:Rule val temp = TemporaryFolder()
    private val agreed = Terms(true, "model-a")
    private var model = "model-a"
    private var offline = false
    private var lost = false
    private var refusal: Pair<Int, String>? = null
    private var broken = false
    private var previews = 0
    private val sent = mutableListOf<JsonObject>()
    private val transport = Transport { message ->
        val fields = json.parseToJsonElement(message.body).jsonObject
        val video = fields.getValue("video").jsonPrimitive.content
        assertFalse(fields.getValue("allowAudio").jsonPrimitive.boolean)
        when (val op = message.url.substringAfterLast('/')) {
            "preview" -> {
                previews++
                if (offline) throw ReadingProblem(ReadingProblem.Kind.UNREACHABLE)
                Transport.Reply(200, """{"video":"$video","allowAudio":false,"result":"private","paidModel":true,"modelCost":0,"audioUploadBytes":0,"remaining":5,"payer":"member","model":"$model"}""")
            }
            "submit" -> {
                sent += fields
                val receipt = ServiceBatches(temp.root).outbox.items.single { it.id == fields.getValue("request").jsonPrimitive.content }
                assertEquals(State.asked, receipt.state)
                assertEquals(video, receipt.video)
                if (lost) throw ReadingProblem(ReadingProblem.Kind.LOST)
                val error = if (broken && video.startsWith("a")) 500 to "internal" else refusal
                if (error == null) Transport.Reply(200, """{"id":"job-$video","state":"queued"}""")
                else Transport.Reply(error.first, """{"error":"${error.second}"}""")
            }
            else -> error(op)
        }
    }

    private fun TestScope.connection(episodes: Boolean = true, workspace: String = "w", mode: ServiceMode = ServiceMode.TEAM): Connection {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val session = MobileSession(MemoryStore(), transport, backgroundScope, dispatcher, temp.root) { NOW }
        val info = Capabilities(1, workspace, mode.key, "m", "member", true, taskExecution = episodes, episode = true, articleEdition = true)
        val store = ReadingStore(null, ReadingStore.Identity(mode.key, workspace, "m"), backgroundScope, dispatcher)
        return Connection(ReadingClient(ServiceRoute(listOf("https://service.example")), "synthetic", transport),
            "synthetic", info, mode, NOW + 10000, session, store)
    }

    private fun videos(letters: String) = letters.map {
        val video = it.toString().repeat(11)
        BatchTask.Item("https://video.example/$video", "合成 $it", "播客", "合成节目", video = video)
    }

    @Test fun onlyVideosAreSubmittedOnceEach() = runTest {
        val connection = connection(mode = ServiceMode.CLOUD)
        val queue = connection.session.serviceBatches
        val article = BatchTask.Item("https://news.example/a", "合成文章", "信息", "合成")
        val sound = BatchTask.Item(article.link, "合成音频", "播客", "合成", audio = BatchTask.Item.mark("合成"), feed = article.link)
        assertEquals(2, queue.add(videos("ab") + article + sound + videos("a"), Action.process, connection, agreed))
        assertEquals(queue.outbox, ServiceBatches(temp.root).outbox)
        queue.run(connection)
        assertEquals(1, previews)
        assertEquals(listOf(State.sent, State.sent), queue.outbox.items.map { it.state })
        assertEquals("job-aaaaaaaaaaa", queue.outbox.items.first().task)
        assertEquals(listOf("model-a", "model-a"), sent.map { it.getValue("model").jsonPrimitive.content })
        assertEquals(0, queue.add(videos("a"), Action.collect, connection, agreed))
    }

    @Test fun lostReplyKeepsTheNameThroughRestartAndCollectOmitsModel() = runTest {
        val c = connection()
        val queue = c.session.serviceBatches
        queue.add(videos("abc"), Action.collect, c, agreed)
        lost = true
        queue.run(c)
        assertEquals(listOf(State.asked, State.queued, State.queued), queue.outbox.items.map { it.state })
        lost = false
        val again = ServiceBatches(temp.root)
        again.run(c)
        assertTrue(again.outbox.items.all { it.state == State.sent })
        val names = sent.map { it.getValue("request").jsonPrimitive.content }
        assertEquals(4, names.size)
        assertEquals(names[0], names[1])
        assertEquals(3, names.distinct().size)
        assertTrue(names.all { it.startsWith("phone-") && it == it.lowercase() && BatchTask.uuid.matches(it.removePrefix("phone-")) })
        assertTrue(sent.none { "model" in it })
    }

    @Test fun changedAndUnseenTermsWaitForConfirmation() = runTest {
        val c = connection()
        val queue = c.session.serviceBatches
        queue.add(videos("a"), Action.process, c, agreed)
        queue.run(c)
        queue.add(videos("b"), Action.process, c, agreed)
        model = "model-b"
        queue.run(c)
        assertEquals(listOf(State.sent, State.held), queue.outbox.items.map { it.state })
        assertEquals(1, sent.size)
        queue.confirm(c, Terms(true, model))
        queue.run(c)
        assertEquals(listOf("model-a", "model-b"), sent.map { it.getValue("model").jsonPrimitive.content })
        queue.add(videos("c"), Action.process, c, null)
        queue.run(c)
        assertEquals(State.held, queue.outbox.items.last().state)
        offline = true
        val previous = ServiceBatches(temp.root).conditions(c, "aaaaaaaaaaa")
        assertFalse(previous.isCurrent)
        assertEquals(Terms(true, model), previous.terms)
    }

    @Test fun quotaStorageAndDisabledServiceKeepTheRestQueued() = runTest {
        val c = connection()
        val queue = c.session.serviceBatches
        queue.add(videos("ab"), Action.collect, c, agreed)
        for (answer in listOf(429 to "quota_exhausted", 413 to "storage_limit", 503 to "disabled")) {
            refusal = answer
            queue.run(c)
            assertEquals(listOf(State.queued, State.queued), queue.outbox.items.map { it.state })
            assertNotNull(queue.problem)
            assertEquals(previews, sent.size)
        }
        assertEquals(1, queue.add(videos("a"), Action.process, c, agreed))
        assertEquals(2, queue.outbox.items.size)
        assertEquals(Action.process, queue.outbox.items.last().action)
    }

    @Test fun ownModelsWithoutASelectionPromiseOnlyTranscripts() {
        val offer = Inbox.EpisodeOffer("aaaaaaaaaaa", "private", false, false, 0, 0, 5)
        assertFalse(Terms.from(offer, true)!!.summarizes)
        assertTrue(Terms.from(offer, false)!!.summarizes)
        assertNull(Terms.from(offer.copy(paidModel = true), true))
    }

    @Test fun repeatedRefusalStepsAsideAndCanBeRemoved() = runTest {
        val c = connection()
        val queue = c.session.serviceBatches
        queue.add(videos("abc"), Action.collect, c, agreed)
        lost = true
        queue.run(c)
        lost = false
        broken = true
        queue.run(c)
        assertEquals(listOf(State.asked, State.sent, State.sent), queue.outbox.items.map { it.state })
        assertNotNull(queue.outbox.items.first().note)
        queue.remove(queue.outbox.items.first().id)
        assertEquals(2, queue.outbox.items.size)
    }

    @Test fun onlyTheOriginalAccountLibraryAndPlaceWithEpisodesCanSend() = runTest {
        val c = connection()
        val queue = c.session.serviceBatches
        queue.add(videos("a"), Action.process, c, agreed)
        val owner = ServiceBatches.owner(c)
        queue.run(connection(episodes = false))
        queue.run(connection(workspace = "other"))
        assertEquals(0, previews)
        assertTrue(sent.isEmpty())
        assertTrue(queue.outbox.due(owner.copy(account = "other")).isEmpty())
        assertTrue(queue.outbox.due(owner.copy(place = "elsewhere")).isEmpty())
        assertEquals(1, queue.outbox.due(owner).size)
    }

    @Test fun unreadableQueueIsNeverOverwritten() = runTest {
        val file = File(temp.root, "service-batches.json")
        file.writeText("{}")
        val c = connection()
        val queue = c.session.serviceBatches
        assertNotNull(queue.problem)
        assertThrows(IOException::class.java) { queue.add(videos("a"), Action.collect, c, agreed) }
        assertEquals("{}", file.readText())
    }
}
