package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.BatchOutbox.Destination.mac
import dev.sparkcloud.spark2.core.BatchOutbox.Entry.State
import dev.sparkcloud.spark2.core.BatchTask.Action
import java.io.File
import java.util.UUID
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class BatchTaskTest {
    @get:Rule val temp = TemporaryFolder()
    private val seen = BatchTask.Conditions("L1", "合成 · 甲", "合成 · 乙")
    private fun article(i: Int) = BatchTask.Item("https://news.example/$i", "合成 $i", "信息", "合成来源")
    private val one = BatchTask.Submit(UUID.randomUUID().toString(), Action.process, seen, List(11, ::article))

    @Test fun samplesMatchTheWireAndUtf8Fingerprints() {
        val file = File(System.getProperty("spark.samples")).resolveSibling("batch-task.json")
        val samples = json.parseToJsonElement(file.readText()).jsonObject
        val submissions = samples.getValue("task_submit").jsonArray.map { value ->
            val submit = json.decodeFromJsonElement<BatchTask.Submit>(value)
            assertTrue(submit.isValid)
            assertEquals(value, MacShare.format.encodeToJsonElement(submit))
            for (item in submit.items) assertEquals(item.id, BatchTask.Item.id(item.link, item.video, item.audio))
            submit
        }
        assertEquals(BatchTask.Item.mark("https://media.example/合成-01.mp3"), submissions.last().items.single().audio)
        val box = BatchOutbox()
        submissions.forEach { box.add(it, mac, "a", 0.0) }
        for (value in samples.getValue("task_status").jsonArray) {
            val status = json.decodeFromJsonElement<BatchTask.Status>(value)
            assertEquals(value, MacShare.format.encodeToJsonElement(status))
            box.take(status.tasks)
        }
        assertEquals("已停止，完成的部分保留。", box.entries.first().note)
        assertEquals(listOf(State.done, State.done), box.entries.map { it.state })
    }

    @Test fun limitsAndValidation() {
        for ((device, n) in listOf(BatchLimit.Device.phone to 10, BatchLimit.Device.pad to 30)) {
            assertFalse(BatchLimit.isLarge(n, device))
            assertTrue(BatchLimit.isLarge(n + 1, device))
        }
        assertTrue(one.isValid)
        assertFalse(one.copy(request = "1-2-3-4-5").isValid)
        assertFalse(one.copy(items = emptyList()).isValid)
        assertFalse(one.copy(items = one.items + article(0)).isValid)
        assertFalse(one.copy(items = List(501, ::article)).isValid)
        val without = one.copy(conditions = seen.copy(articleModel = ""))
        assertFalse(without.isValid)
        assertTrue(without.copy(action = Action.collect).isValid)
        for (url in listOf("file:///sample", "https://name@example.com/a", "https://example.com/?token=x",
            "https://example.com/?X-Api_Key=x", "https://example.com/?authorization=x", "https://example.com/private.xml",
            "https://example.com/a%2Fprivate", "https://example.com/" + "abc1".repeat(8) + ".rss")) {
            assertFalse(url, article(0).copy(link = url).isValid)
        }
        assertTrue(article(0).copy(link = "https://example.com/${one.request}?token=").isValid)
        assertFalse(article(0).copy(video = "../../x").isValid)
        assertFalse(article(0).copy(kind = "未知").isValid)
        val feed = "https://audio.example/list"
        val first = BatchTask.Item(feed, "甲", "播客", "合成", audio = BatchTask.Item.mark("甲"), feed = feed)
        val second = BatchTask.Item(feed, "乙", "播客", "合成", audio = BatchTask.Item.mark("乙"), feed = feed)
        assertTrue(first.isValid)
        assertNotEquals(first.id, second.id)
        assertFalse(first.copy(audio = "https://audio.example/a.mp3").isValid)
        assertFalse(first.copy(feed = null).isValid)
        assertFalse(first.copy(feed = "$feed?key=x").isValid)
    }

    @Test fun queueResendsUntilAcceptedAndHoldsUnknownRetries() {
        val queue = BatchOutbox()
        repeat(2) { queue.add(one, mac, "a", 0.0) }
        repeat(2) { assertEquals(listOf(one), queue.due(mac, "a", seen)) }
        queue.sent(one.request)
        assertTrue(queue.due(mac, "a", seen).isEmpty())
        assertEquals(listOf(one.request), queue.open(mac, "a"))
        assertTrue(queue.open(mac, "b").isEmpty())
        queue.take(listOf(BatchTask.Progress(one.request, 0, 10, 1)))
        assertEquals(10, queue.entries.single().done)
        queue.retry(one.request)
        assertEquals(listOf(one.request), queue.toRetry(mac, "a"))
        queue.take(emptyList(), listOf(one.request))
        assertEquals(State.held, queue.entries.single().state)
        assertNotNull(queue.entries.single().note)
        val next = UUID.randomUUID().toString()
        queue.confirm(one.request, "a", seen, next)
        assertTrue(queue.toRetry(mac, "a").isEmpty())
        assertEquals(one.copy(request = next), queue.due(mac, "a", seen).single())
        assertEquals(queue, json.decodeFromString<BatchOutbox>(MacShare.format.encodeToString(queue)))
    }

    @Test fun changedPairingLibraryOrEitherModelRequiresConfirmation() {
        for ((peer, conditions) in listOf("b" to seen, "a" to seen.copy(library = "L2"),
            "a" to seen.copy(episodeModel = "丙"), "a" to seen.copy(articleModel = "丙"))) {
            val queue = BatchOutbox()
            queue.add(one, mac, "a", 0.0)
            assertTrue(queue.due(mac, peer, conditions).isEmpty())
            assertEquals(State.held, queue.entries.single().state)
        }
        val box = BatchOutbox()
        box.add(one, mac, "a", 0.0)
        box.sent(one.request)
        box.lose(mac, "b")
        assertEquals(State.held, box.entries.single().state)
        assertEquals(listOf(one.request), box.toStop())
        val next = UUID.randomUUID().toString()
        box.confirm(one.request, "b", seen, next)
        box.stop(next)
        assertTrue(box.due(mac, "b", seen).isEmpty())
        assertEquals(setOf(next, one.request), box.toStop().toSet())
        box.stopped(box.toStop())
        assertTrue(box.entries.isEmpty() && box.toStop().isEmpty())
    }

    @Test fun soundNeedsTheSameFileOrNameShowAndDay() {
        fun sound(audio: String?, day: Long?) = LocalLibrary.Entry(id = "s", title = "合成一期", source = "合成节目",
            rev = 1, created = 0, updated = 0, audio = audio, published = day?.times(86400))
        val old = sound("https://audio.example/1", 10)
        assertTrue(old.sameSound(sound(old.audio, null)))
        assertFalse(old.sameSound(sound("https://audio.example/2", 10)))
        assertTrue(old.sameSound(sound(null, 10)))
        assertFalse(old.sameSound(sound(null, 11)))
        assertFalse(old.sameSound(sound(null, null)))
        assertFalse(old.sameSound(sound(null, 10).copy(source = "另一节目")))
    }

    private val saved = SavedDevice(ServiceMode.PERSONAL, ServiceRoute(listOf("https://mac.example"), "ab".repeat(32)), "synthetic")
    private val paired = MemoryStore(saved)
    private val computer = FakeMac()
    private val submitted = mutableListOf<BatchTask.Submit>()
    private val operations = mutableListOf<String>()
    private var legacy = false
    private var lost = false
    private var finished = emptyList<String>()
    private var failed = false
    private val transport = Transport { message ->
        val op = message.url.substringAfterLast('/')
        if (!op.startsWith("task_")) return@Transport computer.send(message)
        operations += op
        if (legacy) return@Transport Transport.Reply(404, """{"error":"unknown_operation"}""")
        val body = when (op) {
            "task_conditions" -> MacShare.format.encodeToString(seen)
            "task_submit" -> {
                val submit = json.decodeFromString<BatchTask.Submit>(message.body)
                submitted += submit
                if (lost) throw ReadingProblem(ReadingProblem.Kind.LOST)
                MacShare.format.encodeToString(BatchTask.Progress(submit.request, submit.items.size, 0, 0))
            }
            "task_cancel", "task_retry", "task_status" -> {
                val ask = json.decodeFromString<BatchTask.Ask>(message.body)
                MacShare.format.encodeToString(BatchTask.Status(ask.requests.map {
                    if (failed) BatchTask.Progress(it, 0, 0, 1)
                    else BatchTask.Progress(it, if (finished.isEmpty()) 1 else 0, finished.size, 0, finished = finished)
                }))
            }
            else -> error(op)
        }
        Transport.Reply(200, body)
    }

    private fun TestScope.phone(): MobileSession {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val parts = Standalone(LocalLibrary(File(temp.root, "Local"), dispatcher) { NOW }, { error("offline") },
            { _, _ -> error("offline") }, { PictureFitter.Answer.Missing }, { _, _, _ -> error("offline") })
        return MobileSession(MemoryStore(), transport, backgroundScope, dispatcher, File(temp.root, "Reading"), parts, paired) { NOW }
    }

    @Test fun legacyMacAndLostReplyKeepTheSameRequestsOnDisk() = runTest {
        val sync = phone().mac!!
        assertEquals(MacBatchConditions(seen, true), sync.batchConditions())
        sync.handToMac(List(501, ::article) + article(0), Action.process, seen)
        val ids = sync.batches.value.outbox.entries.map { it.id }
        assertEquals(listOf(500, 1), sync.batches.value.outbox.entries.map { it.submit.items.size })
        assertTrue(ids.all { it == it.uppercase() && BatchTask.uuid.matches(it) })
        legacy = true
        assertEquals(MacBatchConditions(seen, false), sync.batchConditions())
        sync.run()
        assertTrue(sync.batches.value.problem!!.contains("版本较旧"))
        legacy = false
        lost = true
        sync.run()
        lost = false
        val again = phone().mac!!
        again.run()
        assertEquals(listOf(ids.first()) + ids, submitted.map { it.request })
        assertEquals(submitted[0], submitted[1])
        assertEquals("task_status", operations.last())
        again.removeBatch(ids.first())
        again.run()
        assertTrue("task_cancel" in operations)
        assertEquals(ids.last(), again.batches.value.outbox.entries.single().id)
    }

    @Test fun retryAndReconfirmationUseTheMacOperationsInOrder() = runTest {
        val sync = phone().mac!!
        sync.handToMac(listOf(article(1)), Action.process, null)
        val id = sync.batches.value.outbox.entries.single().id
        assertEquals(State.held, sync.batches.value.outbox.entries.single().state)
        sync.confirmBatch(id, seen)
        failed = true
        sync.run()
        assertEquals(listOf("task_cancel", "task_conditions", "task_submit", "task_status"), operations)
        val request = submitted.single().request
        assertNotEquals(id, request)
        failed = false
        operations.clear()
        sync.retryBatch(request)
        sync.run()
        assertEquals(listOf("task_retry", "task_conditions", "task_status"), operations)
        assertEquals(State.sent, sync.batches.value.outbox.entries.single().state)
        paired.device = saved.copy(token = "repaired")
        val again = phone().mac!!
        again.run()
        assertEquals(State.held, again.batches.value.outbox.entries.single().state)
        assertEquals(1, submitted.size)
    }

    @Test fun damagedMacQueueStaysIntact() = runTest {
        val file = File(temp.root, "Local/Mac/batches.json")
        file.parentFile.mkdirs()
        file.writeText("{}")
        val sync = phone().mac!!
        assertThrows(LocalLibrary.Problem::class.java) { sync.handToMac(one.items, Action.process, seen) }
        assertEquals("{}", file.readText())
    }

    @Test fun completionAndMacCopyAreBothRequired() = runTest {
        val session = phone()
        val library = session.library!!
        val sync = session.mac!!
        val feed = Feed("f", "合成来源", "信息", address = "https://news.example/feed", added = NOW, start = 0)
        val page = article(1).link
        val id = library.take(FeedItem("合成文章", page, text = "合成正文"), feed, NOW)!!
        val batch = session.batchItems(listOf(id, "absent"))
        assertEquals(1, batch.unable)
        sync.handToMac(batch.items, Action.collect, seen, listOf(id))
        computer.articles["other"] = FakeMac.Article("合成副本", link = page)
        sync.run()
        assertFalse(library.entry(id)!!.archived)
        assertFalse(MacShare.format.encodeToString(submitted.single()).contains("合成正文"))
        finished = listOf(batch.items.single().id)
        sync.run()
        assertFalse(library.entry(id)!!.archived)
        sync.run()
        assertTrue(library.entry(id)!!.archived)
        assertFalse(library.entry("other")!!.archived)
    }

    @Test fun selectionsOnlyGiveNamesAndAddressesAndStopAtTheDeviceLimit() = runTest {
        val session = phone()
        val subscriptions = session.subscriptions!!
        val list = "https://audio.example/feed"
        val feed = subscriptions.bring(MacShare.Feed(listOf(list), "合成节目", "播客", "", false))!!
        val item = FeedItem("甲".repeat(301), "https://audio.example/?key=x", text = "合成正文", audio = "https://media.example/a.mp3")
        val entry = Subscriptions.Entry(item, false)
        val candidate = Subscriptions.Candidate(feed.id, item)
        val batch = subscriptions.batchItems(listOf(entry), feed.id)
        assertEquals(batch, subscriptions.batchItems(listOf(candidate)))
        val sound = batch.items.single()
        assertEquals(300, sound.title.length)
        assertEquals(list, sound.link)
        assertEquals(BatchTask.Item.mark(item.audio), sound.audio)
        val wire = MacShare.format.encodeToString(sound)
        assertFalse(wire.contains(item.audio) || wire.contains(item.text))
        assertEquals(BatchLimit.Device.phone, session.batchDevice)
        assertEquals(11, subscriptions.collect(List(11) { entry }, feed.id).left)
        assertTrue(subscriptions.state.value.problem!!.contains("10"))
        assertTrue(session.library!!.all().isEmpty())
        val episodes = session.episodes!!
        episodes.start(List(11) { Episodes.Plan.Article("row-$it", "合成") })
        assertTrue(episodes.state.value.problem!!.contains("10"))
        assertTrue(episodes.state.value.jobs.isEmpty())
        session.batchDevice = BatchLimit.Device.pad
        assertEquals(1, subscriptions.collect(List(11) { entry }, feed.id).created)
    }
}
