package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import dev.sparkcloud.spark2.core.SyncedService.Article
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/** Found by the two adversarial reviews of the sync. */
@OptIn(ExperimentalCoroutinesApi::class)
class SyncAttackTest {
    private val root: File = Files.createTempDirectory("attack-").toFile()
    private val service = SyncedService()
    private var before: suspend (String, JsonObject) -> Transport.Reply? = { _, _ -> null }
    private val wire = Transport { m ->
        before(m.url.substringAfterLast('/'), json.parseToJsonElement(m.body).jsonObject) ?: service.send(m)
    }
    @After fun clean() { root.deleteRecursively() }

    private class Phone(val session: MobileSession, val sync: LibrarySync, val far: Connection) {
        val library get() = session.library!!
        val local get() = session.openLibrary()!!
        fun record(id: String) = local.store.record(item(id).key)
        fun star(id: String, on: Boolean = true) = local.set(ReadingFlag.STARRED, on, item(id).key)
        suspend fun edit(id: String, body: String) = library.save(id, library.entry(id)!!.rev, library.entry(id)!!.title, body)
        suspend fun delete(id: String) { library.setArchived(id, true); assertNull(local.deleteForever(id)) }
        suspend fun collect(title: String, text: String) = library.collect(Clip(title, text = text))
    }
    private fun TestScope.connected(name: String = "one", member: String = "owner", place: String = "0f"): Phone {
        val here = StandardTestDispatcher(testScheduler)
        service.base.abilities += "member" to member
        val dir = File(root, name)
        val session = MobileSession(MemoryStore(), wire, backgroundScope, here, File(dir, "Reading"),
            Standalone(LocalLibrary(File(dir, "Local"), here) { NOW }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() },
                { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { NOW + testScheduler.currentTime / 1000 }
        session.open(FakeService.link(certificate = place.repeat(32)))
        session.confirmPairing("合成手机", false)
        until("connected") { session.connection.value != null }
        return Phone(session, session.librarySync.value!!, session.connection.value!!)
    }
    private fun TestScope.start(phone: Phone) {
        phone.sync.turn(true)
        until("first round") { phone.sync.state.value.let { it.last != null && !it.isWorking } }
    }
    private fun there(id: String) = service.articles.getValue(id)

    @Test fun anUnreadableArticleThatOnceWasDeletedIsNotTrashedOnTheService() = runTest {
        service.put("a", Article("甲", "一"))
        val phone = connected().also { start(it) }
        phone.delete("a"); phone.sync.run(true)
        assertTrue(there("a").archived)
        there("a").archived = false; there("a").rewrite("服务上恢复并改过")
        phone.sync.run(true)
        assertNotNull(phone.library.entry("a"))
        phone.session.disconnect().join()
        File(root, "one/Local/Documents/a/entry.json").writeText("""{"version":9}""")
        val again = connected()
        again.sync.run(true)
        assertFalse("a deletion that nobody asked for reached the service", there("a").archived)
    }

    @Test fun wordsOfAnotherDeviceWaitUntilTheWritingIsDone() = runTest {
        service.put("a", Article("甲", "一", remark = "从前"))
        val phone = connected().also { start(it) }
        val page = phone.local.page(item("a").key)!!
        page.open()
        page.writing += 1
        there("a").remark = "电脑上写的"
        page.setReflection("手机上写的")
        phone.sync.run(true)
        assertEquals("手机上写的", phone.record("a").reflection)
        page.writing -= 1
        advanceTimeBy(30_000); runCurrent()
        assertTrue(phone.record("a").reflection.let { "手机上写的" in it && "电脑上写的" in it })
        assertEquals(phone.record("a").reflection, there("a").remark)
    }

    @Test fun unstarringReachesTheServiceAfterARestart() = runTest {
        service.put("a", Article("甲", "一", starred = true))
        val phone = connected().also { start(it) }
        assertEquals(true, phone.record("a").starred?.value)
        phone.session.disconnect().join()
        advanceTimeBy(5_000)
        val again = connected()
        advanceTimeBy(2_000); again.far.shelf.reload(); runCurrent()
        again.star("a", false)
        again.sync.run(false)
        advanceTimeBy(1_000_000)
        again.sync.run(true)
        assertFalse("service", there("a").starred)
        assertEquals("phone", false, again.record("a").starred?.value ?: false)
    }

    @Test fun switchingOffLastsAlthoughTheNotesCannotBeStored() = runTest {
        val phone = connected().also { start(it) }
        phone.collect("甲", "一"); phone.sync.run(false)
        phone.star(phone.collect("乙", "二"))
        // The file of the notes cannot be replaced for a while, the one of the sync can.
        val notes = File(root, "one/Local/Reading")
        notes.deleteRecursively(); notes.writeText("x")
        phone.local.store.flush()
        assertNotNull(phone.local.store.problem.value)
        phone.sync.turn(false)
        assertFalse(phone.sync.state.value.isOn)
        // Spark is ended without another word, and starts again.
        File(root, "one").copyRecursively(File(root, "next")); File(root, "next/Local/Reading").delete()
        val again = connected("next")
        val id = again.collect("私密", "关掉同步以后写的")
        advanceTimeBy(30_000); runCurrent()
        assertFalse("sent after switching off", id in service.articles)
    }

    @Test fun nothingIsSentAfterSwitchingOffDuringARefusal() = runTest {
        val phone = connected().also { start(it) }
        val id = phone.collect("甲", "一")
        service.taken = setOf(id)
        before = { op, _ -> if (op == "put") delay(1000); null }
        val run = launch { phone.sync.run(false) }
        advanceTimeBy(500)
        val sent = service.operations.count { it == "put" }
        phone.sync.turn(false)
        run.join()
        assertTrue("article stored after switching off", service.articles.isEmpty())
    }

    @Test fun anArticleDeletedAfterALostReplyStaysDeleted() = runTest {
        val phone = connected().also { start(it) }
        val id = phone.collect("甲", "一")
        service.losing += "put"; service.breaksOff = true
        phone.sync.run(false)
        assertTrue(id in service.articles)
        phone.delete(id)
        service.away = false
        phone.sync.run(true)
        assertNull("came back", phone.library.entry(id))
        assertTrue(there(id).archived)
    }

    @Test fun cursorsWithoutAnEndStop() = runTest {
        val phone = connected()
        var pages = 0
        before = { op, _ -> if (op == "shelf") { pages += 1; if (pages > 20_000) throw ReadingProblem(Kind.CERTIFICATE); Transport.Reply(200, """{"items":[],"next":"n$pages"}""") } else null }
        phone.sync.turn(true)
        until { !phone.sync.state.value.isWorking }
        assertTrue(pages < 20_000)
    }

    @Test fun oneBrokenPersonalStateDoesNotHoldTheNotesOfTheOthers() = runTest {
        service.put("a", Article("甲", "一")); service.put("b", Article("乙", "二"))
        val phone = connected().also { start(it) }
        before = { op, input -> if (op == "personal_get" && "\"a\"" in input.toString()) Transport.Reply(500, """{"error":"internal"}""") else null }
        phone.star("a"); phone.star("b")
        repeat(5) { phone.sync.run(true); advanceTimeBy(70_000); runCurrent() }
        assertTrue("b never got its star", there("b").starred)
    }

    @Test fun aLongArticleOnAWeakNetworkDoesNotHoldTheNotesOfTheOthers() = runTest {
        service.put("a", Article("甲", "一")); service.put("b", Article("乙", "二"))
        val phone = connected().also { start(it) }
        before = { op, input -> if (op == "reader" && "\"a\"" in input.toString()) throw ReadingProblem(Kind.LOST) else null }
        phone.star("a"); phone.star("b")
        repeat(5) { phone.sync.run(true); advanceTimeBy(70_000); runCurrent() }
        assertTrue("b never got its star", there("b").starred)
    }

    @Test fun aLongTitleSurvivesAnEdit() = runTest {
        val title = "长".repeat(450)
        service.put("a", Article(title, "一"))
        val phone = connected().also { start(it) }
        phone.edit("a", "二"); phone.sync.run(false)
        assertEquals("二", there("a").body)
        assertEquals(450, there("a").title.length)
    }

    @Test fun quotesOfOwnArticlesComeToTheLibrary() = runTest {
        service.base.abilities += "reports" to mapOf("version" to 1)
        service.put("a", Article("甲", "第一段的字"))
        val phone = connected().also { start(it) }
        there("a").marks = mapOf("m" to mapOf("section" to JsonPrimitive("body"), "paragraph" to JsonPrimitive(0), "start" to JsonPrimitive(0), "end" to JsonPrimitive(3), "quote" to JsonPrimitive("第一段"),
            "note" to JsonPrimitive("想法"), "state" to JsonPrimitive("current"), "updatedAt" to JsonPrimitive(5)))
        there("a").version += 1
        phone.sync.run(true)
        assertEquals(listOf("想法"), phone.record("a").highlights.map { it.note })
        assertEquals("第一段", phone.record("a").highlights[0].quote)
    }

    @Test fun aBackupInWhichTheOnlyArticleLiesInTheTrashTakesNothingAway() = runTest {
        val phone = connected()
        service.restored = "one"
        val id = phone.collect("甲", "一")
        start(phone); phone.sync.run(true)
        phone.edit(id, "二"); phone.sync.run(false)
        phone.edit(id, "三"); phone.sync.run(false)
        there(id).let { it.archived = true; it.rev = 2; it.body = "一" }
        service.restored = "two"
        phone.sync.run(true)
        assertFalse(phone.library.entry(id)!!.archived)
    }

    @Test fun wordsOfTheServiceSurviveARestoreWhoseReadingFailed() = runTest {
        val phone = connected().also { start(it) }
        val id = phone.collect("甲", "一"); phone.sync.run(false)
        there(id).rewrite("一\n\n在 Mac 上写的一大段"); there(id).archived = true; there(id).rev += 1
        phone.sync.run(true)
        assertTrue(phone.library.entry(id)!!.archived)
        phone.library.setArchived(id, false)
        // The article is taken out of the trash there, and then the network gets weak for a moment.
        var restored = false
        before = { op, _ -> if (op == "restore") restored = true; if (op == "read" && restored) throw ReadingProblem(Kind.LOST) else null }
        phone.sync.run(false)
        before = { _, _ -> null }
        phone.sync.run(true)
        phone.edit(id, phone.library.whole(id)!!.body + "\n\n手机上加的"); phone.sync.run(true)
        val all = service.articles.values.map { it.body } + phone.library.all().map { phone.library.whole(it.id)!!.body }
        assertTrue("overwritten without a copy: $all", all.any { "Mac" in it })
    }

    @Test fun aTextPutBackAfterTheTrashOfTheServiceStillGoesThere() = runTest {
        val phone = connected().also { start(it) }
        val id = phone.collect("甲", "一"); phone.sync.run(false)
        there(id).archived = true; there(id).rev += 1
        phone.edit(id, "一\n\n手机上写的")
        phone.sync.run(true)
        there(id).archived = false; there(id).rev += 1
        phone.sync.run(true); phone.sync.run(true)
        val shown = phone.library.whole(id)!!.body
        // With two that read the same the person removes the copy. If the copy alone has the words, it stays.
        if ("手机上写的" in shown) phone.library.all().filter { it.id != id }.forEach { phone.delete(it.id) }
        phone.sync.run(true)
        there(id).rewrite("一\n\n另一处改的"); phone.sync.run(true)
        val bodies = phone.library.all().map { phone.library.whole(it.id)!!.body }
        assertTrue("gone: $bodies", bodies.any { "手机上写的" in it })
    }

    @Test fun aFullAccountDoesNotForgetWhatWaits() = runTest {
        val phone = connected().also { start(it) }
        val id = phone.collect("甲", "一"); phone.sync.run(false)
        there(id).archived = true; there(id).rev += 1
        phone.edit(id, "一\n\n手机上写的"); phone.sync.run(true)
        phone.library.setArchived(id, false)
        before = { op, _ -> if (op == "put") Transport.Reply(413, """{"error":"storage_limit"}""") else null }
        phone.sync.run(false)
        before = { _, _ -> null }
        repeat(3) { phone.sync.run(true) }
        assertEquals("phone and service differ for good", there(id).body, phone.library.whole(id)!!.body)
    }

    @Test fun afterAServerErrorItGoesOnByItself() = runTest {
        val phone = connected().also { start(it) }
        advanceTimeBy(20_000); runCurrent()
        var fails = true
        before = { op, _ -> if (fails && op == "put") Transport.Reply(503, "{}") else null }
        val id = phone.collect("甲", "一"); advanceTimeBy(20_000); runCurrent()
        fails = false
        advanceTimeBy(3_600_000); runCurrent()
        assertTrue(id in service.articles)
    }

    @Test fun nothingOfOneAccountReachesAnotherInTheMiddleOfARun() = runTest {
        // Every place where the first account may end.
        for (stop in 1..40) {
            val name = "p$stop"; service.articles.clear(); service.operations.clear()
            repeat(4) { service.put("a$it", Article("甲$it", "甲的正文$it", remark = "甲的想法$it")) }
            var n = 0; var hold: CompletableDeferred<Unit>? = null
            val phone = connected(name, "ann")
            before = { _, _ -> n += 1; if (n == stop) { hold = CompletableDeferred(); hold!!.await() }; null }
            phone.sync.turn(true); runCurrent(); advanceTimeBy(3000); runCurrent()
            val old = service.articles.toMap()
            phone.session.disconnect(); runCurrent()
            service.articles.clear(); hold?.complete(Unit); before = { _, _ -> null }
            runCurrent()
            val second = connected(name, "bob")
            second.sync.turn(true); advanceTimeBy(20_000); runCurrent()
            for (e in second.library.all()) if ("甲的" in second.library.whole(e.id)!!.body && !e.archived) { second.library.save(e.id, e.rev, e.title, "甲的正文改") ; second.star(e.id) }
            advanceTimeBy(20_000); runCurrent()
            val leaked = service.articles.values.filter { "甲的" in it.body || "甲的" in it.remark }.map { it.body + it.remark }
            assertTrue("stop $stop leaked $leaked", leaked.isEmpty())
            second.session.disconnect(); runCurrent()
            assertTrue(old.isNotEmpty())
        }
    }

    @Test fun aHighlightThatWentAwayElsewhereStaysAwayAfterAnUpdate() = runTest {
        val mark = mapOf("section" to JsonPrimitive("body"), "paragraph" to JsonPrimitive(0), "start" to JsonPrimitive(0), "end" to JsonPrimitive(1), "quote" to JsonPrimitive("一"),
            "note" to JsonPrimitive("想法"), "state" to JsonPrimitive("current"), "updatedAt" to JsonPrimitive(5))
        service.put("a", Article("甲", "一").also { it.marks = mapOf("m" to mark); it.version = 1 })
        val phone = connected().also { start(it) }
        assertEquals(1, phone.record("a").highlights.size)
        phone.session.disconnect().join()
        // The file of an earlier Spark has no mark of its own.
        val notes = File(root, "one/Local/Reading").walk().single { it.extension == "json" }
        notes.writeText(JsonObject(json.parseToJsonElement(notes.readText()).jsonObject - "mark").toString())
        val sync = File(root, "one/Local/Sync").listFiles()!!.single { it.extension == "json" }
        val updated = connected()
        until { !updated.sync.state.value.isWorking }
        updated.sync.run(true)
        updated.session.disconnect().join()
        there("a").marks = emptyMap(); there("a").version += 1
        assertTrue(sync.exists())
        val again = connected()
        again.sync.run(true)
        assertEquals(0, again.record("a").highlights.size)
        assertEquals(0, there("a").marks.size)
    }

    @Test fun aNoteTakenAwayElsewhereRightAfterItWentThereGoesAwayHere() = runTest {
        val phone = connected().also { start(it) }
        val id = phone.collect("甲", "第一段的字")
        val page = phone.local.page(item(id)).also { it.open() }
        page.highlight(listOf(0), 0, 3)
        phone.sync.run(false)
        assertEquals(1, there(id).marks.size)
        there(id).marks = emptyMap(); there(id).version += 1
        phone.sync.run(true)
        assertEquals(0, phone.record(id).highlights.size)
    }

    // Second review

    @Test fun aThoughtAloneArrivesOnTheOtherPhone() = runTest {
        for (tells in listOf(true, false)) {
            service.tellsVersions = tells
            val id = "a$tells"
            service.put(id, Article("甲", "一", remark = "先写的"))
            val phone = connected("phone$tells").also { start(it) }
            assertEquals("先写的", phone.record(id).reflection)
            there(id).fields["remark"] = JsonPrimitive("后来改的"); there(id).version += 1
            phone.sync.run(true)
            // An older service cannot tell.
            assertEquals(if (tells) "后来改的" else "先写的", phone.record(id).reflection)
            service.operations.clear()
            phone.sync.run(true)
            assertFalse("asked although nothing changed", "reader" in service.operations)
            phone.session.disconnect().join()
        }
    }

    @Test fun aFullDiskOfTheServiceIsNotFloodedWithUploads() = runTest {
        val phone = connected().also { start(it) }
        var puts = 0
        before = { op, _ -> if (op == "put") { puts += 1; Transport.Reply(507, """{"error":"storage_full"}""") } else null }
        phone.collect("甲", "一"); phone.collect("乙", "二")
        advanceTimeBy(3_600_000); runCurrent()
        assertTrue("$puts uploads", puts <= 3)
        assertTrue("空间不够" in phone.sync.state.value.problem!!)
    }

    @Test fun aServiceInTroubleGetsMoreAndMoreTime() = runTest {
        val phone = connected().also { start(it) }
        var asked = 0
        before = { op, _ -> if (op == "put" || op == "versions") { asked += 1; Transport.Reply(503, "{}") } else null }
        phone.collect("甲", "一")
        advanceTimeBy(3_600_000); runCurrent()
        assertTrue("$asked times", asked <= 8)
    }

    @Test fun notesDoNotFloodAServiceInTrouble() = runTest {
        repeat(100) { service.put("a$it", Article("甲$it", "一")) }
        val phone = connected()
        phone.sync.turn(false)
        service.away = true
        repeat(100) { phone.far.set(ReadingFlag.STARRED, true, item("a$it").key) }
        advanceTimeBy(5000); runCurrent()
        service.away = false
        var asked = 0
        before = { op, _ -> asked += 1; if (op == "personal_patch") Transport.Reply(507, """{"error":"storage_full"}""") else null }
        phone.session.resume(); advanceTimeBy(600_000); runCurrent()
        assertTrue("$asked requests", asked < 60)
        before = { _, _ -> null }
        phone.session.resume(); advanceTimeBy(60_000); runCurrent()
        assertTrue(service.articles.values.all { it.starred })
    }

    @Test fun oneArticleThatTheServiceCannotReadDoesNotHoldTheOthers() = runTest {
        for (i in 0..4) service.put("a$i", Article("甲$i", "一"))
        before = { op, i -> if (op == "read" && "\"a1\"" in i.toString()) Transport.Reply(500, """{"error":"internal"}""") else null }
        val phone = connected()
        phone.sync.turn(true)
        val own = phone.collect("乙", "二")
        advanceTimeBy(60_000); runCurrent()
        assertTrue(phone.library.all().map { it.id }.containsAll(listOf("a0", "a2", "a3", "a4")))
        assertTrue(own in service.articles)
    }

    @Test fun oneArticleThatCannotBeSentDoesNotHoldTheOthers() = runTest {
        val phone = connected().also { start(it) }
        val ids = (1..6).map { phone.collect("乙$it", "二$it") }.sorted()
        before = { op, i -> if (op == "put" && ids[0] in i.toString()) Transport.Reply(504, "gateway") else null }
        advanceTimeBy(60_000); runCurrent()
        assertEquals(ids.drop(1).toSet(), service.articles.keys.toSet())
    }

    @Test fun aShareThatRanOutNoLongerHoldsAnEdit() = runTest {
        service.put("a", Article("甲", "一", shared = true))
        val phone = connected().also { start(it) }
        there("a").shared = false
        phone.edit("a", "二")
        phone.sync.run(true)
        assertEquals("二", there("a").body)
        assertEquals(emptyList<LibrarySync.Held>(), phone.sync.state.value.held)
    }

    @Test fun whatWasDeletedIsNotReadAgainInEveryRoundAfterABackup() = runTest {
        service.restored = "one"
        repeat(3) { service.put("a$it", Article("甲$it", "一$it")) }
        val phone = connected().also { start(it) }
        phone.delete("a0")
        phone.sync.run(true)
        there("a0").let { it.archived = false; it.rev = 1 }
        service.restored = "two"
        phone.sync.run(true); phone.sync.run(true)
        service.operations.clear()
        phone.sync.run(true)
        assertFalse("read" in service.operations)
        there("a0").rewrite("服务上又改了")
        phone.sync.run(true)
        assertNotNull(phone.library.entry("a0"))
    }

    @Test fun anArticleThatABackupDoesNotHaveGoesThereAgain() = runTest {
        service.restored = "one"
        val phone = connected().also { start(it) }
        val id = phone.collect("甲", "一")
        phone.sync.run(true)
        phone.edit(id, "二")
        service.articles.clear(); service.restored = "two"
        phone.sync.run(false); phone.sync.run(true); phone.sync.run(true)
        assertEquals("二", service.articles[id]?.body)
    }
}
