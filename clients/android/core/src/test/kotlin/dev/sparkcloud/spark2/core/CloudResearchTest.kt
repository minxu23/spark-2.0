package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.io.File
import kotlin.coroutines.EmptyCoroutineContext
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.*
import org.junit.Test

internal class CloudResearchTest {
    @Serializable private class Contract(
        val phoneMaterials: Int, val entry: Entry, val prepared: CloudResearchOffer,
        val listed: CloudResearchTask, val found: CloudResearchFindings,
    )
    @Serializable private class Entry(val reasons: List<String>, val cases: List<Case>)
    @Serializable private class Case(val name: String, val capability: CloudResearchCapability?, val entry: CloudResearchEntry)
    private val contract by lazy {
        json.decodeFromString<Contract>(File(System.getProperty("spark.samples")!!).resolveSibling("research-task.json").readText())
    }

    @Test fun theEntranceSaysWhyItIsClosed() {
        for (case in contract.entry.cases) {
            val entry = CloudResearchEntry.from(case.capability)
            assertEquals(case.name, case.entry, entry)
            assertEquals(case.name, entry == CloudResearchEntry.ready, entry.words == null)
        }
        for (reason in contract.entry.reasons) assertNotNull(CloudResearchEntry.valueOf(reason).words)
        assertEquals(contract.phoneMaterials, CloudResearch.phoneMaterials)
    }

    @Test fun samplesOfTheService() {
        val offer = contract.prepared
        assertEquals(listOf(ResearchTask.Source("a", "r1")), offer.usable)
        assertTrue(offer.canStart && !offer.takesLonger)
        val listed = contract.listed
        assertEquals("正在研究，已完成1/4", listed.words)
        assertTrue(listed.isOpen)
        assertEquals(1_000_000L, listed.limit)
        assertEquals("已花和预留0.12美元", listed.spending)
        val item = contract.found.items.first()
        assertEquals("n", item.target?.id)
        assertEquals("提到“星图”", item.words)
        assertNull(item.related)
        assertEquals("0.43美元", CloudResearch.dollars(420_001))
        assertEquals("3美元", CloudResearch.dollars(3_000_000))
        assertEquals("0美元", CloudResearch.dollars(0))
        assertEquals("0.01美元", CloudResearch.dollars(1))
    }

    private class Service : Transport {
        var version = 2
        var reason = ""
        var most = 420_000L
        var revision = "r1"
        var model = "m"
        var skipped = 0
        var left = 3_000_000L
        var prepareError: ReadingProblem? = null
        var startError: ReadingProblem? = null
        var duringList: (suspend () -> Unit)? = null
        var duringStart: (suspend () -> Unit)? = null
        var duringStop: (suspend () -> Unit)? = null
        val started = mutableMapOf<String, ResearchTask>()
        val sent = mutableListOf<JsonObject>()
        val stopped = mutableListOf<String>()
        val tasks get() = sent.map { json.decodeFromJsonElement<ResearchTask>(it.getValue("task")) }

        override suspend fun send(message: Transport.Message): Transport.Reply {
            val operation = message.url.substringAfterLast('/')
            assertEquals(operation in listOf("research_start", "research_stop"), message.once)
            val input = json.parseToJsonElement(message.body).jsonObject
            fun waiting(id: String) = mapOf("task" to id, "number" to 1, "state" to "waiting", "done" to 0, "all" to 0, "spent" to 0, "at" to 1)
            val answer = when (operation) {
                "capabilities" -> mapOf("workspace" to "s", "member" to "m", "service" to "cloud",
                    "research" to if (version == 0) null else mapOf("version" to version, "topic" to reason.isEmpty(),
                        "tracking" to (reason in listOf("", "model", "price")), "reason" to reason, "trackingModel" to "",
                        "daily" to 3_000_000, "materials" to 50, "least" to 10, "price" to listOf(1, 2)))
                "research_list" -> {
                    assertTrue(input.isEmpty())
                    val rows = started.values.map { waiting(it.id) + mapOf("kind" to it.kind.name, "question" to it.question,
                        "materials" to it.scope.materials.size, "limit" to it.consent!!.limit) }
                    duringList?.let { duringList = null; it() }
                    mapOf("items" to rows)
                }
                "research_prepare" -> {
                    prepareError?.let { throw it }
                    assertEquals(setOf("materials", "question"), input.keys)
                    val materials = input.getValue("materials").jsonArray.map {
                        val name = it.jsonPrimitive.content
                        mapOf("material" to name, "revision" to revision, "usable" to (name != "shared"))
                    }
                    mapOf("materials" to materials, "most" to most, "parts" to 2, "skipped" to skipped, "left" to left,
                        "model" to mapOf("provider" to "openrouter", "name" to model))
                }
                "research_start" -> {
                    sent += input
                    val task = tasks.last()
                    assertEquals(setOf("id", "kind", "question", "place", "scope", "consent"), input.getValue("task").jsonObject.keys)
                    assertEquals(task.id.uppercase(), task.id)
                    val failure = startError
                    if (failure != null && failure.kind != Kind.LOST) throw failure
                    started[task.id] = task
                    duringStart?.invoke()
                    if (failure != null) throw failure
                    waiting(task.id)
                }
                "research_stop" -> {
                    assertEquals(setOf("id"), input.keys)
                    val id = input.getValue("id").jsonPrimitive.content
                    stopped += id
                    duringStop?.invoke()
                    waiting(id) + mapOf("number" to 2, "state" to "finished", "at" to 2)
                }
                "research_findings" -> {
                    assertEquals(started.keys.single(), input.getValue("id").jsonPrimitive.content)
                    val after = input.getValue("after").jsonPrimitive.content.toInt()
                    mapOf("items" to listOf(mapOf("sequence" to after + 1, "material" to "n", "title" to "甲",
                        "reason" to "added", "word" to "星图", "at" to 1)), "next" to after + 1, "hasMore" to (after == 0),
                        "waiting" to 0, "missed" to 2)
                }
                "shelf" -> {
                    assertEquals("mine", input.getValue("owned").jsonPrimitive.content)
                    assertEquals("合成", input.getValue("query").jsonPrimitive.content)
                    assertEquals("a", input.getValue("after").jsonPrimitive.content)
                    page(row("b"))
                }
                else -> error(operation)
            }
            return Transport.Reply(200, jsonOf(answer).toString())
        }
    }

    private val service = Service()
    private fun TestScope.research(isPhone: Boolean = false): CloudResearch {
        val route = ServiceRoute(listOf("https://synthetic.invalid", "https://second.invalid"))
        return CloudResearch(ReadingClient(route, "", service), WritingClient(route, "", service, EmptyCoroutineContext),
            backgroundScope, isPhone) { 1000L }
    }

    private suspend fun TestScope.ready() = research().also {
        it.load()
        it.question = " 合成问题 "
        it.toggle(item("a"))
        it.toggle(item("b", ResourceKind.JOB))
        it.toggle(item("shared"))
    }

    @Test fun nothingStartsBeforeThePriceWasSeen() = runTest {
        val model = ready()
        assertTrue(model.state.value.canPrepare)
        assertFalse(model.start())
        model.prepare()
        assertEquals(420_000L, model.state.value.offer!!.most)
        assertEquals(listOf("shared"), model.state.value.left.map { it.id })
        model.question = "合成问题二"
        assertNull(model.state.value.offer)
        assertFalse(model.start())
        model.prepare()
        assertTrue(model.start())
        val task = service.tasks.single()
        assertEquals(ResearchTask.Place.cloud, task.place)
        assertEquals(ResearchTask.Scope("s", "m", listOf(ResearchTask.Source("a", "r1"), ResearchTask.Source("job:b", "r1"))), task.scope)
        assertEquals(ResearchTask.Consent(true, 420_000, 1000 + 30L * 86_400), task.consent)
        assertEquals("合成问题二", task.question)
        assertTrue(model.question.isEmpty() && model.state.value.picked.isEmpty())
        assertEquals(task.id, model.state.value.tasks!!.single().id)
        assertEquals("b", model.shelf("合成", "a").items.single().id)
    }

    @Test fun whatChangedMeanwhileIsAskedAgain() = runTest {
        val model = ready()
        model.prepare()
        service.most = 500_000
        assertFalse(model.start())
        assertTrue(service.sent.isEmpty())
        assertEquals(500_000L, model.state.value.offer!!.most)
        assertNotNull(model.state.value.note)
        assertTrue(model.start())
        assertEquals(500_000L, service.tasks.single().consent!!.limit)
    }

    @Test fun revisionsSkippedAndModelCountButBalanceDoesNot() = runTest {
        val model = ready()
        model.prepare()
        service.revision = "r2"
        assertFalse(model.start())
        service.skipped++
        assertFalse(model.start())
        service.model = "m2"
        assertFalse(model.start())
        service.left = 0
        assertTrue(model.start())
        assertEquals("r2", service.tasks.single().scope.materials.first().revision)
        assertEquals("m2", service.sent.single().getValue("model").jsonObject.getValue("name").jsonPrimitive.content)
    }

    @Test fun aLostAnswerStartsNothingTwice() = runTest {
        val model = ready()
        model.prepare()
        service.startError = ReadingProblem(Kind.LOST)
        assertFalse(model.start())
        assertEquals(service.tasks.single(), model.state.value.uncertain)
        assertFalse(model.state.value.canPrepare)
        service.startError = ReadingProblem(Kind.REFUSED, 429, "rate_limit")
        assertFalse(model.start())
        assertNotNull(model.state.value.uncertain)
        service.startError = null
        assertTrue(model.start())
        assertNull(model.state.value.uncertain)
        assertEquals(3, service.sent.size)
        assertEquals(1, service.sent.distinct().size)
        assertEquals(listOf("m", "m", "m"), service.sent.map { it.getValue("model").jsonObject.getValue("name").jsonPrimitive.content })
        assertEquals(1, service.started.size)
    }

    @Test fun aRefusalLetsThePersonChange() = runTest {
        val model = ready()
        model.prepare()
        service.prepareError = ReadingProblem(Kind.REFUSED, 413, "too_large")
        assertFalse(model.start())
        val state = model.state.value
        assertTrue(state.note!!.contains("40万字") && state.uncertain == null && state.canPrepare && !state.busy)
    }

    @Test fun onlyAnAmbiguousStartLocksTheDraft() = runTest {
        val model = ready()
        model.prepare()
        for (failure in listOf(ReadingProblem(Kind.UNREACHABLE), ReadingProblem(Kind.CERTIFICATE),
            ReadingProblem(Kind.REFUSED, 403, ReadingProblem.EXPIRED), ReadingProblem(Kind.REFUSED, 413, "too_large"))) {
            service.startError = failure
            assertFalse(model.start())
            assertNull(model.state.value.uncertain)
        }
        for (failure in listOf(ReadingProblem(Kind.UNREADABLE), ReadingProblem(Kind.REFUSED, 502))) {
            model.prepare()
            service.startError = failure
            assertFalse(model.start())
            val task = service.tasks.last()
            assertEquals(task, model.state.value.uncertain)
            service.startError = ReadingProblem(Kind.REFUSED, 503, "research_disabled")
            assertFalse(model.start())
            assertEquals(task, service.tasks.last())
            assertNull(model.state.value.uncertain)
            assertNull(model.state.value.offer)
            assertEquals(CloudResearchEntry.off.words, model.state.value.note)
        }
    }

    @Test fun aPhoneTakesTenAndNamesTheOthers() = runTest {
        val model = research(true)
        model.load()
        repeat(10) { assertTrue(model.toggle(item(it.toString()))) }
        assertFalse(model.toggle(item("10")))
        assertEquals(10, model.state.value.picked.size)
        assertTrue(model.state.value.tooMany.contains("iPad或Mac"))
        model.isPhone = false
        assertTrue(model.toggle(item("10")))
        assertFalse(model.state.value.tooMany.contains("iPad"))
        model.question = "问题"
        model.isPhone = true
        assertFalse(model.state.value.canPrepare)
    }

    @Test fun trackingNeedsNoModel() = runTest {
        service.reason = "model"
        val model = research(true)
        model.load()
        assertEquals(CloudResearchEntry.model, model.state.value.entry)
        assertTrue(model.state.value.canBegin)
        assertEquals(ResearchTask.Kind.tracking, model.kind)
        model.question = "星图、 云帆\n星图，一"
        assertEquals(listOf("星图", "云帆"), model.state.value.names)
        assertTrue(model.start())
        val task = service.tasks.single()
        assertEquals(setOf("task"), service.sent.single().keys)
        assertEquals(ResearchTask.Kind.tracking, task.kind)
        assertEquals("星图\n云帆", task.question)
        assertEquals(ResearchTask.Consent(false, 0, 1000 + 365L * 86_400), task.consent)
        assertTrue(task.scope.materials.isEmpty())
        val found = model.findings(task.id)
        assertEquals(listOf(2, 1), found.items.map { it.sequence })
        assertTrue(found.note(true)!!.contains("2篇"))
        assertTrue(found.note(false)!!.startsWith("只按名称"))
    }

    @Test fun lengthsCountCodePoints() = runTest {
        val model = ready()
        val one = "𠀀"
        model.question = one.repeat(2000)
        assertTrue(model.state.value.canPrepare)
        model.question += one
        assertFalse(model.state.value.canPrepare)
        model.kind = ResearchTask.Kind.tracking
        model.question = listOf(one, one.repeat(2), one.repeat(60), one.repeat(61)).joinToString("；")
        assertEquals(listOf(one.repeat(2), one.repeat(60)), model.state.value.names)
    }

    @Test fun aClosedServiceOffersNothing() = runTest {
        val model = research()
        for ((version, reason) in listOf(0 to "", 1 to "", 2 to "off", 2 to "role", 2 to "account")) {
            service.version = version
            service.reason = reason
            model.load()
            val state = model.state.value
            assertTrue(!state.canBegin && state.entry?.words != null && state.problem == null)
            assertEquals(if (version < 2) "old" else reason, state.entry!!.name)
        }
    }

    @Test fun aListThatIsOnItsWayHidesNothing() = runTest {
        val model = ready()
        model.prepare()
        service.duringList = { assertTrue(model.start()) }
        model.load()
        val task = model.state.value.tasks!!.single()
        service.duringList = { model.stop(task) }
        model.load()
        assertEquals("已停止", model.state.value.tasks!!.single().words)
    }

    @Test fun stoppingShowsAtOnce() = runTest {
        val model = ready()
        model.prepare()
        assertTrue(model.start())
        val task = model.state.value.tasks!!.single()
        assertTrue(task.isOpen && task.words == "等待开始" && model.state.value.isWatching)
        model.stop(task)
        assertEquals(task.id, service.stopped.single())
        val state = model.state.value
        assertEquals("已停止", state.tasks!!.single().words)
        assertTrue(!state.isWatching && state.stopping.isEmpty())
    }

    @Test fun aLostStopIsNotResent() = runTest {
        val model = ready()
        model.prepare()
        assertTrue(model.start())
        val task = model.state.value.tasks!!.single()
        service.duringStop = { throw ReadingProblem(Kind.LOST) }
        model.stop(task)
        assertEquals(listOf(task.id), service.stopped)
        assertEquals("没有确认停止。没有收到完整答复，请重试。", model.state.value.problem)
        assertTrue(model.state.value.stopping.isEmpty())
        assertTrue(model.state.value.tasks!!.single().isOpen)
    }

    @Test fun cancellationDuringSendStillKeepsTheOriginalTask() = runTest {
        val model = ready()
        model.prepare()
        val sending = CompletableDeferred<Job>()
        service.duringStart = {
            sending.complete(currentCoroutineContext().job)
            awaitCancellation()
        }
        val caller = launch { model.start() }
        sending.await().cancelAndJoin()
        caller.join()
        assertEquals(service.tasks.single(), model.state.value.uncertain)
        assertFalse(model.state.value.busy)
        assertFalse(model.state.value.canPrepare)
        service.duringStart = null
        model.question = "另一合成问题"
        assertTrue(model.start())
        assertEquals(service.sent.first(), service.sent.last())
        assertEquals(1, service.started.size)
    }

    @Test fun closingThePageDoesNotCancelWrites() = runTest {
        val model = ready()
        model.prepare()
        val startReply = CompletableDeferred<Unit>()
        service.duringStart = { startReply.await() }
        val startPage = launch { model.start() }
        until { service.sent.isNotEmpty() }
        startPage.cancelAndJoin()
        startReply.complete(Unit)
        until { model.state.value.tasks?.size == 1 }
        val task = model.state.value.tasks!!.single()
        val stopReply = CompletableDeferred<Unit>()
        service.duringStop = { stopReply.await() }
        val stopPage = launch { model.stop(task) }
        until { task.id in model.state.value.stopping }
        stopPage.cancelAndJoin()
        stopReply.complete(Unit)
        until { model.state.value.stopping.isEmpty() }
        assertEquals("已停止", model.state.value.tasks!!.single().words)
    }

    @Test fun theDraftBelongsToOnePairedConnection() = runTest {
        val base = FakeService().also { it.state = "allowed" }
        val session = makeSession(Transport { message ->
            if (message.url.substringAfterLast('/').startsWith("research_")) service.send(message) else base.send(message)
        })
        assertNull(session.cloudResearch(true))
        session.pair()
        until { session.connection.value != null }
        val connection = session.connection.value!!
        val model = session.cloudResearch(true)!!
        model.load()
        assertEquals(CloudResearchEntry.old, model.state.value.entry)
        assertFalse(model.state.value.canBegin)
        assertNull(model.state.value.problem)
        base.abilities = mapOf("research" to mapOf("version" to 2, "topic" to true, "tracking" to true))
        model.load()
        assertEquals(CloudResearchEntry.ready, model.state.value.entry)
        assertTrue(model.state.value.tasks!!.isEmpty())
        model.question = "合成问题"
        model.toggle(item("a"))
        model.prepare()
        assertSame(model, session.cloudResearch(false))
        assertFalse(model.state.value.isPhone)
        assertTrue(model.start())
        val task = service.tasks.single()
        assertEquals(ResearchTask.Place.team, task.place)
        assertEquals("synthetic", task.scope.space)
        session.disconnect().join()
        assertNull(connection.cloudResearch(true))
        assertNull(session.cloudResearch(true))
        session.pair()
        until { session.connection.value != null }
        assertNotSame(model, session.cloudResearch(true)!!)
    }
}
