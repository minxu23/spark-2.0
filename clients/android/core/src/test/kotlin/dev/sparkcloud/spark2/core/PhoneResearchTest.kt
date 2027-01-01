package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.io.File
import java.time.LocalDate
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Research projects that live on the phone, with no service. */
@OptIn(ExperimentalCoroutinesApi::class)
class PhoneResearchTest {
    @get:Rule val folder = TemporaryFolder()
    private val studies get() = File(folder.root, "Local/研究项目")
    private var time = NOW

    /** Answers about research as [answer] says, and otherwise like the usual one. */
    private class Service(val base: FakeService = FakeService()) : Transport {
        var answer: suspend (String, JsonObject) -> Any = { _, _ -> 500 to "broken" }
        val asked = mutableListOf<Pair<String, JsonObject>>()
        override suspend fun send(message: Transport.Message): Transport.Reply {
            val operation = message.url.substringAfterLast('/')
            if (!operation.startsWith("investment_")) return base.send(message)
            val input = json.parseToJsonElement(message.body).jsonObject
            asked += operation to input
            return when (val answer = answer(operation, input)) {
                is Kind -> throw ReadingProblem(answer)
                is Pair<*, *> -> Transport.Reply(answer.first as Int, jsonOf(mapOf("error" to answer.second)).toString())
                else -> Transport.Reply(200, jsonOf(answer).toString())
            }
        }
    }
    private val service = Service()

    private fun TestScope.alone(): MobileSession {
        val here = StandardTestDispatcher(testScheduler)
        return MobileSession(MemoryStore(), service, backgroundScope, here, File(folder.root, "Reading"),
                             Standalone(LocalLibrary(File(folder.root, "Local"), here) { time }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { time }
    }

    private fun TestScope.connect(session: MobileSession, upload: Boolean = false, member: String = "owner") {
        service.base.state = "allowed"
        service.base.abilities = mapOf("member" to member, "investment" to mapOf("available" to false, "phone" to true, "upload" to upload))
        session.pair()
        until("connected") { session.connection.value != null }
    }

    private suspend fun made(research: Research, kind: String = "security", name: String = "项目"): ResearchFile {
        val answer = research.create(name, kind)
        assertNull(answer.problem)
        return research.file(answer.id!!).also { it.load() }
    }

    private suspend fun article(session: MobileSession, title: String, text: String): ReaderPage {
        val id = session.library!!.collect(Clip(title, text = text))
        val local = session.openLibrary()!!
        return local.page(local.client.shelf().items.first { it.id == id })
    }

    private suspend fun write(session: MobileSession, id: String, vararg changes: ResearchChange, material: JsonObject? = null) =
        session.openLibrary()!!.writer.writeResearch(id, "r" + changes.contentHashCode(), changes.toList(), material)
    private fun change(type: String, id: String, base: Int = 0, vararg data: Pair<String, Any?>) = ResearchChange(type, id, base, jsonOf(mapOf(*data)).jsonObject)
    private suspend fun refused(reason: String, run: suspend () -> Unit) = try { run(); fail("not refused: $reason") } catch (problem: ReadingProblem) { assertEquals(reason, problem.reason) }

    @Test fun reschedulePreservesReasonAndRejectsStaleEdits() = runTest {
        val research = alone().research!!
        research.load()
        val file = made(research)
        val day = file.state.value.reviewDay()
        assertNull(file.addJudgement("并行实验会更快", day))
        assertNull(file.review(file.state.value.judgements.single(), "partial", day, "仅计算部分有效"))
        val initial = file.state.value.judgements.single()
        assertTrue(file.reschedule(initial, day) != null)
        assertNull(file.reschedule(initial, day.plusDays(7)))
        val shifted = file.state.value.judgements.single()
        assertEquals(initial.data!! - "nextReview", shifted.data!! - "nextReview")
        assertTrue(file.reschedule(initial, day.plusDays(1)) != null)
        assertTrue(file.keepJudgement(initial, "旧页面") != null)
        assertTrue(file.keepJudgement(shifted, " ") != null)
        assertNull(file.keepJudgement(shifted, "再次测量"))
        assertEquals(shifted, file.state.value.judgements.single())
        assertEquals(1, file.state.value.diary.size)
    }

    @Test fun aProjectIsStartedAndWrittenWithoutAService() = runTest {
        val research = alone().research!!
        assertFalse(research.isRead)
        research.load()
        assertTrue(research.isRead && !research.hasTwoPlaces && research.targetName == null)
        assertEquals(emptyList<ResearchProject>(), research.state.value.projects)
        val file = made(research)
        assertEquals(listOf("项目"), research.state.value.projects!!.map { it.name })
        assertTrue(Research.isOnPhone(file.id))
        assertNull(file.addJudgement("需求会继续增长", LocalDate.of(2000, 1, 1)))
        assertNull(file.addTask("核对产能", null))
        val thesis = file.state.value.judgements.single()
        assertTrue(file.state.value.isDue(thesis) && file.mayReview(thesis))
        assertEquals("需求会继续增长", research.state.value.reviews.single().second.label)
        assertNull(file.review(thesis, "pending", LocalDate.of(2999, 1, 1), "看过了"))
        assertEquals(0, research.state.value.reviews.size)
        // The old version may not be written over.
        assertTrue(file.review(thesis, "pending", null, "迟了")!!.contains("别处改过"))
        assertEquals("看过了", file.state.value.confirmed!!.text("reason"))
        val current = file.state.value.confirmed!!
        assertNull(file.review(current, "pending", null, "新证据", "修订后的判断"))
        val versions = file.judgementHistory(thesis.id)!!
        assertEquals(listOf(3, 2, 1), versions.map { it.rev })
        assertEquals("修订后的判断", versions.first().text("statement"))
        assertNull(file.review(versions.first(), "pending", null, "恢复", versions.last().text("statement")))
        assertEquals(4, file.judgementHistory(thesis.id)!!.size)
        assertEquals(thesis.text("statement"), file.state.value.confirmed!!.text("statement"))
        assertNull(file.closeTask(file.state.value.tasks.single(), "对过"))
        assertEquals(0, file.state.value.tasks.size)
        assertEquals(0, service.asked.size)
    }

    @Test fun everyKindOfProjectCanBeStarted() = runTest {
        val session = alone()
        val research = session.research!!
        for (kind in ResearchWords.kinds.keys) made(research, kind, kind)
        val projects = research.state.value.projects!!
        assertEquals(ResearchWords.kinds.keys, projects.map { it.kind }.toSet())
        for (project in projects.filter { it.hasDiary }) assertNull(research.file(project.id).also { it.load() }.addDiary("理由", project.actions.first()))
        // An answer of the other kind of project.
        assertNotNull(research.file(projects.first { it.kind == "competition" }.id).addDiary("理由", "buy"))
    }

    @Test fun allOfItIsThereAfterSparkStartsAnew() = runTest {
        val file = made(alone().research!!)
        assertNull(file.addJudgement("判断", null))
        assertNull(file.addFigure(null, "产能", "万吨", "12.5", ResearchPeriod("year", 2025, 1), true, ""))
        val again = alone().research!!
        again.load()
        val same = again.file(file.id).also { it.load() }
        assertEquals(listOf(file.id), again.state.value.projects!!.map { it.id })
        assertEquals(listOf("判断"), same.state.value.judgements.map { it.text("statement") })
        val metric = same.state.value.figures.single().metric
        assertNull(same.addFigure(metric, "", "", "13", ResearchPeriod("year", 2025, 1), true, "录错"))
        assertEquals("13 万吨", same.state.value.let { it.value(it.figures.single().values.single()) })
    }

    @Test fun aSentenceOfAnArticleStaysAsItStood() = runTest {
        val session = alone()
        val research = session.research!!
        val page = article(session, "报道", "第一段。\n\n产能在去年翻了一倍。")
        val file = made(research)
        assertNull(file.addJudgement("产能过剩", null))
        val thesis = file.state.value.judgements.single()
        val source = research.source(page, file.id)!!
        suspend fun add(relation: String = "supports") = file.addEvidence(source, ReadingSection.BODY, listOf("产能在去年翻了一倍。"), "翻了一倍", thesis, relation)
        assertNull(add())
        val snapshot = file.state.value
        assertTrue(snapshot.referencesAvailable(thesis.id))
        assertTrue(snapshot.hasNewEvidence(thesis.id, 0))
        val recent = snapshot.proofs("thesis", thesis.id).single().link.seq
        assertFalse(snapshot.hasNewEvidence(thesis.id, recent))
        val unreadableSnapshot = snapshot.copy(materials = snapshot.materials.map { it.copy(readable = false) })
        assertFalse(unreadableSnapshot.hasNewEvidence(thesis.id, 0))
        assertFalse(snapshot.copy(records = snapshot.all.filterValues { it.type != "evidence" }).referencesAvailable(thesis.id))
        assertFalse(unreadableSnapshot.referencesAvailable(thesis.id))
        assertEquals("这一处已经加入过。", add())
        assertTrue(add("opposes")!!.contains("支持"))
        val proof = file.state.value.proofs("thesis", thesis.id).single()
        assertEquals("报道", proof.material!!.title)
        assertEquals("翻了一倍", file.quote(proof))
        // The article changes and goes. The project keeps the words it quoted.
        val entry = session.library!!.entry(page.key.id)!!
        session.library!!.save(entry.id, entry.rev, entry.title, "全改了。")
        session.library!!.setArchived(entry.id, true)
        assertNull(session.openLibrary()!!.deleteForever(entry.id))
        val again = alone().research!!.file(file.id).also { it.load() }
        assertEquals("翻了一倍", again.quote(again.state.value.proofs("thesis", thesis.id).single()))
    }

    @Test fun whatIsWrittenHasTheFormatOfTheOtherClients() = runTest {
        val session = alone()
        val file = made(session.research!!, "competition")
        assertNull(file.addJudgement("判断", null))
        val thesis = file.state.value.judgements.single()
        assertNull(file.addEvidence(session.research!!.source(article(session, "报道", "正文一句。"), file.id)!!, ReadingSection.BODY, listOf("正文一句。"), "", thesis, "context"))
        assertNull(file.addDiary("先看", "track"))
        val home = File(studies, file.id)
        assertTrue(Regex("phone-[0-9a-f]{12}").matches(home.name))
        val lines = File(home, "项目.jsonl").readText().also { assertTrue(it.endsWith("\n")) }.trimEnd().split('\n')
        fun nulls(value: JsonElement): Boolean = value is kotlinx.serialization.json.JsonNull || value is JsonObject && value.values.any(::nulls) || value is JsonArray && value.any(::nulls)
        fun isSorted(value: JsonElement): Boolean = when (value) { is JsonObject -> value.keys.toList() == value.keys.sorted() && value.values.all(::isSorted); is JsonArray -> value.all(::isSorted); else -> true }
        val commits = lines.map { json.parseToJsonElement(it).jsonObject }
        for (commit in commits) assertTrue(setOf("version", "id", "at", "items") == commit.keys && !nulls(commit) && isSorted(commit) && commit["version"]!!.jsonPrimitive.content == "1")
        fun item(at: Int, name: String) = commits[at]["items"]!!.jsonArray.mapNotNull { it.jsonObject[name]?.jsonObject }
        assertEquals(setOf("kind", "state", "lead", "seq", "data"), item(0, "project").single().keys)
        assertEquals("local", item(1, "record").single()["author"]!!.jsonPrimitive.content)
        assertEquals(setOf("type", "id", "rev", "seq", "at", "author", "data"), item(1, "record").single().keys)
        val material = item(2, "material").single()
        // Every field that the Mac's reader requires.
        assertEquals(setOf("id", "owner", "kind", "resource", "sourceRev", "digest", "title", "origin", "published", "added", "model", "export", "withdrawn", "seq"), material.keys)
        assertEquals(listOf(material["digest"]!!.jsonPrimitive.content + ".txt"), File(home, "原文").list()!!.toList())
        // The entry of the diary says what was known.
        val snapshot = item(3, "record").single()["data"]!!.jsonObject["snapshot"]!!.jsonObject
        assertEquals(setOf("evidence", "link", "thesis"), snapshot["records"]!!.jsonArray.map { it.jsonArray[0].jsonPrimitive.content }.toSet())
        assertEquals(1, snapshot["materials"]!!.jsonArray.size)
    }

    @Test fun theProjectsOfThePhoneStayWhateverTheServiceDoes() = runTest {
        val session = alone()
        val research = session.research!!
        val file = made(research)
        connect(session)
        research.load()
        assertTrue(research.hasTwoPlaces && !research.isRead)
        assertEquals(listOf(file.id), research.state.value.projects!!.map { it.id })
        assertNotNull(research.state.value.problem)
        assertNull(file.addJudgement("判断", null))
        // The service answers now, and then puts the person out. It also names a project like one of this phone.
        service.answer = { operation, _ ->
            if (operation == "investment_list") mapOf("items" to listOf(ResearchTest.project("p"), ResearchTest.project(file.id)), "next" to null) else mapOf("items" to emptyList<Any>(), "next" to null)
        }
        research.load()
        assertEquals(setOf(file.id, "p"), research.state.value.projects!!.map { it.id }.toSet())
        assertEquals(2, research.state.value.projects!!.size)
        assertEquals(1, file.state.value.judgements.size)
        service.answer = { _, _ -> 403 to "read_only" }
        research.load()
        assertEquals(listOf(file.id), research.state.value.projects!!.map { it.id })
        assertFalse(research.state.value.loading)
        session.disconnect().join()
        assertEquals(listOf(file.id), research.state.value.projects!!.map { it.id })
        assertEquals(1, file.state.value.judgements.size)
        assertTrue(research.isRead)
    }

    @Test fun aSlowServiceDoesNotBringBackWhatThePhoneHadBefore() = runTest {
        val session = alone()
        val research = session.research!!
        connect(session)
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        service.answer = { _, _ -> gate.await(); mapOf("items" to emptyList<Any>(), "next" to null) }
        val loading = backgroundScope.async { research.load() }
        until("the phone") { research.state.value.projects != null }
        val file = made(research)
        gate.complete(Unit)
        loading.await()
        assertEquals(listOf(file.id), research.state.value.projects!!.map { it.id })
        assertNotNull(file.state.value.project)
        // The connection ends in the middle of reading.
        val second = kotlinx.coroutines.CompletableDeferred<Unit>()
        service.answer = { _, _ -> second.await(); mapOf("items" to listOf(ResearchTest.project("p")), "next" to null) }
        val late = backgroundScope.async { research.load() }
        until("asked") { service.asked.size > 2 }
        session.disconnect().join()
        second.complete(Unit)
        late.await()
        assertEquals(listOf(file.id), research.state.value.projects!!.map { it.id })
        assertFalse(research.state.value.loading)
    }

    @Test fun aNewProjectGoesWhereThePersonSaid() = runTest {
        val session = alone()
        connect(session)
        service.answer = { operation, _ -> if (operation == "investment_create") mapOf("id" to "p", "rev" to 1) else mapOf("items" to listOf(ResearchTest.project("p")), "next" to null) }
        assertEquals("p", session.research!!.create("项目", "security", onService = true).id)
        assertFalse(studies.exists())
        assertTrue(Research.isOnPhone(session.research!!.create("项目", "security").id!!))
        assertEquals(1, service.asked.count { it.first == "investment_create" })
    }

    @Test fun whatStaysOfAFailedStartIsNoProject() = runTest {
        val research = alone().research!!
        File(studies, "phone-000000000000").mkdirs()
        File(studies, "别的").mkdirs()
        research.load()
        assertEquals(emptyList<ResearchProject>(), research.state.value.projects)
        assertNull(research.state.value.problem)
    }

    @Test fun aBrokenLineIsLeftOutAndTheRestStays() = runTest {
        val file = made(alone().research!!)
        assertNull(file.addJudgement("判断", null))
        val log = File(studies, "${file.id}/项目.jsonl")
        log.appendText("{半行")
        assertNull(file.addJudgement("又一条", null))
        assertEquals(2, file.state.value.judgements.size)
        assertTrue("\n{半行\n" in log.readText())
    }

    @Test fun damagedProjectsAreNeitherWrittenNorTakenForNone() = runTest {
        val research = alone().research!!
        val file = made(research)
        val log = File(studies, "${file.id}/项目.jsonl")
        val good = log.readText()
        // From a later version of Spark.
        val newer = good + """{"version":2,"id":"x","at":1,"items":"anders"}""" + "\n"
        log.writeText(newer)
        assertTrue(file.addJudgement("判断", null)!!.contains("更新版本"))
        assertEquals(newer, log.readText())
        research.load()
        assertNotNull(research.state.value.problem)
        // Another one still shows.
        val other = made(research, name = "另一个")
        assertTrue(other.id in research.state.value.projects!!.map { it.id })
        log.writeText("全坏了\n")
        file.load()
        assertTrue(file.state.value.problem!!.contains("读不出来"))
        assertTrue(file.addTask("问", null)!!.contains("读不出来"))
        assertEquals("全坏了\n", log.readText())
    }

    @Test fun aChangedTextIsNotQuoted() = runTest {
        val session = alone()
        val file = made(session.research!!)
        assertNull(file.addJudgement("判断", null))
        val thesis = file.state.value.judgements.single()
        assertNull(file.addEvidence(session.research!!.source(article(session, "报道", "正文一句。"), file.id)!!, ReadingSection.BODY, listOf("正文一句。"), "", thesis, "supports"))
        File(studies, "${file.id}/原文").listFiles()!!.single().writeText("别的一句。")
        val again = alone().research!!.file(file.id).also { it.load() }
        assertNull(again.quote(again.state.value.proofs("thesis", thesis.id).single()))
    }

    @Test fun theWordsOfSomebodyElseStayOut() = runTest {
        val session = alone()
        val research = session.research!!
        val id = made(research).id
        val local = session.openLibrary()!!
        // The lists of the phone also show what others shared on the service.
        assertNull(research.source(local.page(item("far").copy(away = ShelfItem.Away.SHARED)), id))
        assertNotNull(research.source(local.page(item("mine").copy(away = ShelfItem.Away.OWN)), id))
    }

    @Test fun theSameRequestIsStoredOnce() = runTest {
        val session = alone()
        val file = made(session.research!!)
        val writer = session.openLibrary()!!.writer
        assertEquals(writer.createResearch("anfrage", "security", "项目", "UTC"), writer.createResearch("ANFRAGE", "security", "项目", "UTC"))
        val task = change("task", "k", 0, "question" to "问", "owner" to "local", "blocking" to false, "state" to "open")
        repeat(2) { writer.writeResearch(file.id, "eins", listOf(task), null) }
        file.load()
        assertEquals(1 to 1, file.state.value.tasks.size to file.state.value.tasks.single().rev)
    }

    @Test fun theRulesOfWritingHold() = runTest {
        val session = alone()
        val id = made(session.research!!).id
        val task = arrayOf<Pair<String, Any?>>("question" to "问", "owner" to "local", "blocking" to false, "state" to "open")
        refused("primary_only") { write(session, id, change("condition", "c", 0, "text" to "条件")) }
        refused("invalid_request") { write(session, id, change("task", "k", 0, *task, "more" to 1)) }
        refused("invalid_request") { write(session, id, change("task", "k", 0, *task, "owner" to "someone")) }
        refused("invalid_request") { write(session, id, change("task", "k", 0, *task), change("task", "k", 0, *task)) }
        refused("invalid_request") { write(session, id, *(0..20).map { change("task", "k$it", 0, *task) }.toTypedArray()) }
        refused("revision_conflict") { write(session, id, change("task", "k", 1, *task)) }
        refused("missing_reference") { write(session, id, change("link", "l", 0, "evidence" to "e", "target" to mapOf("type" to "thesis", "id" to "t"), "relation" to "supports")) }
        // Nothing of a refused write is stored, not even its good part.
        refused("missing_reference") { write(session, id, change("task", "k", 0, *task), change("observation", "o", 0, "metric" to "m", "kind" to "actual", "value" to "1", "confirmed" to true, "period" to mapOf("type" to "year", "year" to 2025, "n" to 1, "end" to "2025-12-31"))) }
        val content = jsonOf(mapOf("id" to "m1", "title" to "", "text" to "正文。", "summary" to "")).jsonObject
        refused("invalid_request") { write(session, id, change("evidence", "e", 0, "material" to "m1", "position" to mapOf("section" to "body", "paragraph" to 7), "nature" to "third"), material = content) }
        refused("project_limit") { write(session, id, material = jsonOf(mapOf("id" to "m2", "text" to "长".repeat(700_000))).jsonObject) }
        assertEquals(1, File(studies, "$id/项目.jsonl").readLines().size)
        write(session, id, change("evidence", "e", 0, "material" to "m1", "position" to mapOf("section" to "body", "paragraph" to 0), "nature" to "third"), material = content)
        // The clock goes back. The order of the log stays.
        time -= 1000
        write(session, id, change("task", "k", 0, *task))
        val file = session.research!!.file(id).also { it.load() }
        assertEquals(1, file.state.value.tasks.size)
        val times = File(studies, "$id/项目.jsonl").readLines().map { json.parseToJsonElement(it).jsonObject["at"]!!.jsonPrimitive.content.toLong() }
        assertEquals(times.sorted(), times)
        refused("not_found") { write(session, "phone-../../x", change("task", "k", 0, *task)) }
    }

    @Test fun aFullDiskLeavesWhatWasThere() = runTest {
        val file = made(alone().research!!)
        val log = File(studies, "${file.id}/项目.jsonl")
        val before = log.readText()
        // The new file cannot be laid down beside the old one.
        val blocked = File(log.parentFile, ".项目.jsonl.new").also { File(it, "x").mkdirs() }
        assertTrue(file.addJudgement("判断", null)!!.contains("剩余空间"))
        assertEquals(before, log.readText())
        blocked.deleteRecursively()
        assertNull(file.addJudgement("判断", null))
        assertEquals(1, file.state.value.judgements.size)
    }

    // Onto a service

    /** Keeps what comes up like a service, each request once. */
    private inner class Taker {
        val created = mutableListOf<String>()
        val writes = linkedMapOf<String, JsonObject>()
        var trouble: Pair<Int, Kind>? = null
        private var count = 0
        fun answer(operation: String, input: JsonObject): Any {
            if (operation == "investment_list" || operation == "investment_today") return mapOf("items" to emptyList<Any>(), "next" to null)
            val request = input["request"]!!.jsonPrimitive.content
            if (operation == "investment_create") { if (request !in created) created += request } else writes.putIfAbsent(request, input)
            count += 1
            trouble?.let { (at, kind) -> if (count == at) { trouble = null; return kind } }
            return mapOf("id" to "p", "rev" to count)
        }
        val changes get() = writes.values.flatMap { it["changes"]!!.jsonArray }.map { it.jsonObject }
    }

    @Test fun anUploadGoesOnAfterALostAnswer() = runTest {
        val session = alone()
        val research = session.research!!
        val file = made(research)
        assertNull(file.addJudgement("需求会继续增长", null))
        assertNull(file.review(file.state.value.judgements.single(), "supported", null, "看过了"))
        val thesis = file.state.value.judgements.single()
        assertNull(file.addEvidence(research.source(article(session, "报道", "正文一句。"), file.id)!!, ReadingSection.BODY, listOf("正文一句。"), "", thesis, "supports"))
        assertNull(file.addDiary("日记", "follow"))
        connect(session, upload = true, member = "me")
        assertEquals("Team", research.targetName)
        val taker = Taker()
        service.answer = taker::answer
        // The answer to the start is lost. What is written before the next try goes along.
        taker.trouble = 1 to Kind.LOST
        assertNotNull(research.upload(file.id))
        assertNull(file.addTask("核对产能", null))
        taker.trouble = 4 to Kind.LOST
        assertNotNull(research.upload(file.id))
        assertNull(research.uploaded(file.id))
        // The project is there now, so this one stays on the phone.
        assertNull(file.addTask("迟了", null))
        assertNull(research.upload(file.id))
        assertEquals(NOW, research.uploaded(file.id))
        assertEquals(1, taker.created.size)
        assertEquals(listOf("thesis", "thesis", "evidence", "link", "decision", "task"), taker.changes.map { it["type"]!!.jsonPrimitive.content })
        assertEquals(listOf("0", "1"), taker.changes.take(2).map { it["base"]!!.jsonPrimitive.content })
        assertTrue(taker.changes.all { "snapshot" !in it["data"]!!.jsonObject })
        assertEquals("me", taker.changes[0]["data"]!!.jsonObject["owner"]!!.jsonPrimitive.content)
        assertEquals("正文一句。", taker.writes.values.mapNotNull { it["material"] as? JsonObject }.single()["text"]!!.jsonPrimitive.content)
        // No text lies in the file of the upload, and pressing again sends nothing.
        assertFalse("正文一句" in File(studies, "${file.id}/上传.json").readText())
        val count = taker.writes.size
        assertNull(research.upload(file.id))
        assertEquals(count, taker.writes.size)
    }

    @Test fun anotherAccountStartsOverAndAnOlderServiceTakesNone() = runTest {
        val session = alone()
        val research = session.research!!
        val file = made(research)
        val taker = Taker()
        service.answer = taker::answer
        connect(session)
        assertNull(research.targetName)
        assertNotNull(research.upload(file.id))
        assertEquals(0, taker.created.size)
        session.disconnect().join()
        for (member in listOf("one", "two")) {
            connect(session, upload = true, member = member)
            assertNull(research.uploaded(file.id))
            assertNull(research.upload(file.id))
            assertNotNull(research.uploaded(file.id))
            session.disconnect().join()
        }
        assertEquals(2, taker.created.size)
    }

    @Test fun anUploadThatCannotBeReadIsNotStartedAnew() = runTest {
        val session = alone()
        val file = made(session.research!!)
        val taker = Taker()
        service.answer = taker::answer
        connect(session, upload = true)
        File(studies, "${file.id}/上传.json").writeText("{halb")
        assertNotNull(session.research!!.upload(file.id))
        assertEquals(0, taker.created.size)
    }

    // The contract

    private fun contract(name: String) = json.parseToJsonElement(File(System.getProperty("spark.investment"), name).readText()).jsonObject
    private fun fields(value: JsonElement?) = value!!.jsonObject.mapValues { it.value.jsonPrimitive.content }

    @Test fun theFieldsAreThoseOfTheContract() {
        val schema = contract("records.json")
        assertEquals(fields(schema["project"]), ResearchRules.project)
        for ((name, rules) in ResearchRules.objects) assertEquals(name, fields(schema["objects"]!!.jsonObject[name]), rules)
        for ((name, rules) in ResearchRules.types) assertEquals(name, fields(schema["types"]!!.jsonObject[name]), rules)
    }

    @Test fun theSamplesOfTheContractAreJudgedAlike() {
        var count = 0
        for (sample in contract("samples.json")["samples"]!!.jsonArray.map { it.jsonObject }) {
            val type = sample["type"]!!.jsonPrimitive.content
            val data = sample["data"]!!.jsonObject
            if (type !in ResearchRules.types) continue
            // A phone writes no other decision than an entry of the diary.
            val ok = sample["ok"]!!.jsonPrimitive.booleanOrNull!! && (type != "decision" || data.text("kind") == "diary")
            val answer = try { ResearchRules.check(type, data); true } catch (_: ResearchRefusal) { false }
            assertEquals(sample["name"]!!.jsonPrimitive.content, ok, answer)
            count += 1
        }
        assertTrue(count > 30)
    }
}
