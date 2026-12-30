package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.time.LocalDate
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Research projects on the phone. `LiveTest` goes the whole way with a real service. */
@OptIn(ExperimentalCoroutinesApi::class)
class ResearchTest {
    private class Projects(val base: FakeService = FakeService()) : Transport {
        val asked = mutableListOf<Pair<String, JsonObject>>()
        var get: (JsonObject) -> Any? = { null }
        var write: (JsonObject) -> Any? = { mapOf("id" to "p", "rev" to 9) }
        var projects = listOf("p")
        fun asked(operation: String) = asked.filter { it.first == operation }.map { it.second }

        override suspend fun send(message: Transport.Message): Transport.Reply {
            val operation = message.url.substringAfterLast('/')
            if (!operation.startsWith("investment_")) return base.send(message)
            val input = json.parseToJsonElement(message.body) as JsonObject
            asked += operation to input
            val answer = when (operation) {
                "investment_list" -> mapOf("items" to projects.map(::project), "next" to null)
                "investment_today" -> mapOf("items" to projects.map { mapOf("id" to it, "name" to "项目", "due" to listOf(mapOf("key" to "k", "date" to "2026-01-02", "type" to "thesis", "id" to "t", "label" to "判断"), mapOf("key" to "e", "date" to "2026-01-01", "type" to "event", "id" to "e", "label" to "事件"))) }, "next" to null)
                "investment_get" -> get(input)
                "investment_write" -> write(input)
                "investment_material_read" -> mapOf("id" to "m", "title" to "材料", "body" to "一\n\n二二二", "summary" to "")
                else -> 400 to "unknown_operation"
            }
            return when (answer) {
                is Kind -> throw ReadingProblem(answer)
                is Pair<*, *> -> Transport.Reply(answer.first as Int, jsonOf(mapOf("error" to answer.second)).toString())
                else -> Transport.Reply(200, jsonOf(answer).toString())
            }
        }
    }

    companion object {
        fun project(id: String) = mapOf("id" to id, "kind" to "security", "state" to "active", "lead" to "owner", "rev" to 1, "seq" to 1, "created" to 1, "updated" to 2, "data" to mapOf("name" to "项目", "timezone" to "UTC"), "access" to "lead", "readonly" to false)
    }

    private fun record(type: String, id: String, seq: Int, rev: Int = 1, data: Any?) = mapOf("type" to type, "id" to id, "rev" to rev, "at" to seq, "author" to "owner", "seq" to seq, "data" to data)
    private fun thesis(seq: Int, rev: Int, status: String = "pending") = record("thesis", "t", seq, rev, mapOf("statement" to "判断", "status" to status, "owner" to "owner", "nextReview" to "2026-01-02", "signal" to "s", "conditions" to listOf("c")))
    private fun answer(vararg records: Any, view: String = "", next: Int? = null, reset: Boolean? = null) =
        mapOf("project" to project("p"), "records" to records.toList(), "next" to next, "view" to view, "members" to listOf(mapOf("member" to "owner", "name" to "我", "active" to true)), "materials" to emptyList<Any>(), "today" to "2026-02-01", "due" to emptyList<Any>(), "locked" to listOf("o")) +
            if (reset == null) emptyMap() else mapOf("reset" to reset)

    private val service = Projects().also { it.base.state = "allowed"; it.base.abilities = mapOf("investment" to mapOf("available" to false, "phone" to true)) }

    private fun TestScope.session(): MobileSession = makeSession(service).also { session ->
        session.pair()
        until("connected") { session.connection.value != null }
    }
    private fun TestScope.research() = session().research!!

    @Test fun anOlderServiceOffersNone() = runTest {
        assertNull(connect(FakeService()).research)
        assertNull(connect(FakeService().also { it.abilities = mapOf("investment" to mapOf("available" to true)) }).research)
    }

    @Test fun oneLineForEachProjectAndOnlyForJudgements() = runTest {
        val research = research()
        research.load()
        assertEquals(listOf("t"), research.state.value.reviews.map { it.second.id })
    }

    @Test fun aShortListOfProjectsSaysWhatElseIsToBeDone() = runTest {
        val file = research().file("p")
        fun judgement(id: String, seq: Int, rev: Int, next: String) = record("thesis", id, seq, rev, mapOf("statement" to id, "status" to "pending", "owner" to "owner", "nextReview" to next))
        val link = record("link", "l", 9, data = mapOf("evidence" to "e", "relation" to "supports", "target" to mapOf("type" to "thesis", "id" to "later")))
        service.get = { answer(judgement("shown", 5, 2, "2026-01-02"), judgement("later", 4, 1, "2026-03-01"), judgement("undated", 3, 1, ""),
                               record("evidence", "old", 2, data = emptyMap<String, Any>()), record("evidence", "e", 8, data = emptyMap<String, Any>()), link) }
        file.load()
        val state = file.state.value
        val all = state.glance(null)
        assertEquals("shown" to true, all.statement to all.isDue)
        assertEquals(listOf(1, 3, 1), listOf(all.fresh, all.judgements, all.evidence))
        val rest = state.glance("shown")
        assertEquals(Triple("later", false, "2026-03-01"), Triple(rest.statement, rest.isDue, rest.day))
    }

    @Test fun onlyNewVersionsAreAskedFor() = runTest {
        val file = research().file("p")
        service.get = { if ("after" in it) answer(record("event", "e", 6, data = mapOf("title" to "事", "date" to "2026-03-01", "status" to "expected"))) else answer(thesis(5, 1), record("memo", "x", 4, data = mapOf("snapshot" to "很长")), next = 5) }
        file.load()
        val first = file.state.value
        assertEquals(listOf("t"), first.judgements.map { it.id })
        assertTrue(first.isDue(first.judgements[0]))
        assertEquals("", first.record("memo", "x")!!.text("snapshot"))
        assertEquals(listOf("t" to false, "e" to false), first.days.map { it.record.id to it.isDue })
        service.get = { answer(thesis(8, 2, "refuted")) }
        file.load()
        val asked = service.asked("investment_get").last()
        assertEquals("6" to "", asked["since"]!!.jsonPrimitive.content to asked["view"]!!.jsonPrimitive.content)
        assertEquals(listOf("refuted" to 2), file.state.value.judgements.map { it.text("status") to it.rev })
        assertEquals(listOf("e"), file.state.value.days.map { it.record.id })
    }

    @Test fun whatIsHiddenNowGoesFromTheMemory() = runTest {
        val file = research().file("p")
        service.get = { answer(thesis(5, 1), record("report", "r", 6, data = mapOf("title" to "报告", "asOf" to "2026-01-01"))) }
        file.load()
        assertEquals(1, file.state.value.reports.size)
        service.get = { answer(thesis(5, 1), view = "v2", reset = true) }
        file.load()
        assertEquals(0, file.state.value.reports.size)
        assertEquals(1, file.state.value.judgements.size)
        // It changes while the pages come in, so they are read again from the beginning.
        var count = 0
        service.get = { count += 1; when (count) { 1 -> answer(record("report", "r", 9, data = mapOf("title" to "旧", "asOf" to "2026-01-01")), view = "v2", next = 9); 2 -> answer(view = "v3"); else -> answer(thesis(5, 1), view = "v3") } }
        file.load()
        assertEquals(3, count)
        assertEquals("0", service.asked("investment_get").last()["since"]!!.jsonPrimitive.content)
        assertEquals(0, file.state.value.reports.size)
    }

    @Test fun nothingStaysAfterTheAccessEnds() = runTest {
        val session = session()
        val research = session.research!!
        val file = research.file("p")
        service.get = { answer(thesis(5, 1)) }
        research.load()
        file.load()
        // An absent material must not be fetched, even if the service would return it.
        assertNull(file.text("m").text)
        assertTrue(service.asked("investment_material_read").isEmpty())
        service.get = { answer(thesis(5, 1)) + ("materials" to listOf(mapOf("id" to "m", "owner" to "owner", "readable" to true))) }
        file.load()
        assertEquals("一", file.text("m").text!!.body.take(1))
        service.get = { 404 to "not_found" }
        file.load()
        assertTrue(file.state.value.let { it.isGone && it.project == null && it.judgements.isEmpty() })
        // The project came back, and then the person was taken out of it.
        service.get = { answer(thesis(5, 1)) }
        file.load()
        assertEquals(1, file.state.value.judgements.size)
        service.projects = emptyList()
        research.load()
        assertTrue(file.state.value.let { it.isGone && it.judgements.isEmpty() })
        service.projects = listOf("p")
        research.load()
        file.load()
        session.disconnect().join()
        assertNull(research.state.value.projects)
        assertNull(file.state.value.project)
        file.load()
        assertNull(file.state.value.project)
        assertEquals(Research.GONE, file.text("m").problem)
    }

    @Test fun aLostAnswerSendsTheSameAgain() = runTest {
        val file = research().file("p")
        service.get = { answer(thesis(5, 1)) }
        file.load()
        service.write = { Kind.LOST }
        assertTrue(file.addTask("问", null) != null)
        service.write = { mapOf("id" to "p", "rev" to 9) }
        assertNull(file.addTask("问 ", null))
        val (one, two) = service.asked("investment_write")
        assertEquals(one, two)
        // A second one with the same words is another wish.
        assertNull(file.addTask("问", null))
        assertNotEquals(one["request"], service.asked("investment_write").last()["request"])
        // What was refused was not stored. The next try starts from the latest version.
        service.write = { 409 to "revision_conflict" }
        assertTrue(file.review(file.state.value.judgements[0], "supported", null, "因为")!!.contains("别处"))
        service.write = { mapOf("id" to "p", "rev" to 9) }
        service.get = { answer(thesis(7, 2, "partial")) }
        file.load()
        assertNull(file.review(file.state.value.judgements[0], "supported", LocalDate.of(2026, 5, 1), "因为"))
        val change = service.asked("investment_write").last()["changes"]!!.jsonArray.single().jsonObject
        assertEquals("2", change["base"]!!.jsonPrimitive.content)
        // Everything else stays, only the reminder is not the reason of this review.
        assertEquals(setOf("statement", "status", "owner", "nextReview", "conditions", "reason"), change["data"]!!.jsonObject.keys)
    }

    @Test fun aRefusedChangeAsksWhetherTheProjectIsStillOpen() = runTest {
        val file = research().file("p")
        service.get = { answer(thesis(5, 1)) }
        file.load()
        // Only this change is not theirs, so the project stays.
        service.write = { 403 to "not_responsible" }
        assertTrue(file.addTask("问", null)!!.contains("责任人"))
        assertEquals(1, file.state.value.judgements.size)
        // The person is a guest now.
        service.write = { 403 to "access_denied" }
        service.get = { 403 to "access_denied" }
        assertTrue(file.addTask("问", null) != null)
        assertTrue(file.state.value.let { it.judgements.isEmpty() && it.project == null })
    }

    @Test fun twoWishesAtOnceKeepTheirRequests() = runTest {
        val file = research().file("p")
        service.get = { answer(thesis(5, 1)) }
        file.load()
        service.write = { if (it["changes"].toString().contains("甲")) Kind.LOST else mapOf("id" to "p", "rev" to 9) }
        val one = backgroundScope.async { file.addTask("甲", null) }
        val two = backgroundScope.async { file.addTask("乙", null) }
        until("both") { one.isCompleted && two.isCompleted }
        assertTrue(one.await() != null && two.await() == null)
    }

    @Test fun aLockedFigureShowsNothing() = runTest {
        val file = research().file("p")
        service.get = { answer(record("metric", "m", 1, data = mapOf("name" to "占比", "unit" to "%", "scope" to "consolidated", "span" to "single")),
                               record("observation", "o", 2, data = mapOf("metric" to "m", "kind" to "actual", "value" to "7", "confirmed" to true, "period" to mapOf("type" to "year", "year" to 2025, "n" to 1, "end" to "2025-12-31")))) }
        file.load()
        val now = file.state.value
        assertEquals("依据的材料你无权查看", now.value(now.figures.single().values.single()))
        assertTrue(file.addFigure(now.figures.single().metric, "", "", "8", ResearchPeriod("year", 2025, 1), true, "改")!!.contains("无权查看"))
        assertTrue(file.addFigure(null, "新", "%", "007", ResearchPeriod("year", 2025, 1), true, "") != null)
        assertEquals(0, service.asked("investment_write").size)
    }

    @Test fun placesAreCountedAsOnTheService() {
        fun find(body: String, passages: List<String>, words: String, summary: String = "", section: ReadingSection = ReadingSection.BODY) =
            ResearchPlaces.find(ReaderDocument(ResourceKind.DOC, "d", "d", 1, 0, body, summary, ReadingSection.BODY, 0), section, passages, words)
        val body = "😀一二一\n\n重复\n\n重复\n\n有 **重点** 的"
        val text = ResearchText("m", "", "", body, "")
        fun words(place: JsonObject?) = place?.let { ResearchPlaces.quote(text, it) }
        assertEquals("二", words(find(body, listOf("😀一二一"), "二")))
        // Twice in the paragraph, so the whole of it.
        assertEquals("😀一二一", words(find(body, listOf("😀一二一"), "一")))
        assertEquals("有 **重点** 的", words(find(body, listOf("有 重点 的"), "重点 的")))
        assertNull(find(body, listOf("重复"), "重复"))
        assertEquals("重复\n\n有 **重点** 的", words(find(body, listOf("重复", "有 重点 的"), "")))
        assertNull(find(body, listOf("没有"), "没有"))
        assertEquals("summary", find("甲", listOf("乙"), "乙", summary = "乙")!!["section"]!!.jsonPrimitive.content)
        // Never outside the text.
        assertNull(ResearchPlaces.quote(text, JsonObject(mapOf("section" to JsonPrimitive("body"), "paragraph" to JsonPrimitive(9)))))
        assertNull(ResearchPlaces.quote(text, JsonObject(mapOf("section" to JsonPrimitive("body"), "paragraph" to JsonPrimitive(1), "start" to JsonPrimitive(1), "end" to JsonPrimitive(9)))))
        assertEquals("第2页", ResearchPlaces.title(JsonObject(mapOf("page" to JsonPrimitive(2)))))
    }

    @Test fun periods() {
        val day = LocalDate.of(2026, 2, 10)
        assertEquals(listOf("2025年", "2025年下半年", "2025年第4季度", "2026年1月"), ResearchWords.periods.keys.map { ResearchPeriod.last(it, day).title })
        assertEquals("2026-02-28", ResearchPeriod("month", 2026, 1).stepped(1).field["end"]!!.jsonPrimitive.content)
        assertEquals(ResearchPeriod("quarter", 2024, 4), ResearchPeriod("quarter", 2025, 1).stepped(-1))
    }
}
