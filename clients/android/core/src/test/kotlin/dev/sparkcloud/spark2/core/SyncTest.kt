package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.SyncedService.Article
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Notes, choices and places on the pages of a service. The cases follow `SyncTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class SyncTest {
    private val root: File = Files.createTempDirectory("spark-sync").toFile()
    private val service = SyncedService()
    private val there = Article("标题", "第一段，先列出两项**安排**。\n\n第二段\n\n第三段")

    init { service.put("a", there) }

    @After fun clean() { root.deleteRecursively() }

    /** Each phone keeps its own files. */
    private fun TestScope.phone(name: String = "one", store: DeviceStore = MemoryStore(), remember: Boolean = false, place: String = "0f"): Connection {
        val session = MobileSession(store, service, backgroundScope, StandardTestDispatcher(testScheduler), File(root, name)) { NOW }
        session.open(FakeService.link(certificate = place.repeat(32)))
        session.confirmPairing("合成手机", remember)
        until("connected") { session.connection.value != null }
        return session.connection.value!!
    }

    private suspend fun Connection.open(id: String = "a") = page(item(id)).also { it.open() }
    private val ReaderPage.marks get() = state.value.record.highlights
    private val ReaderPage.waits get() = connection.store.record(item.key).waits
    private fun TestScope.settled(page: ReaderPage) = until("everything arrived") { !page.waits }

    @Test fun highlightsReachTheOtherPhone() = runTest {
        val one = phone().open()
        val id = one.highlight(listOf(0), 7, 11)!!
        one.setNote(id, "想法")
        one.setReflection("读后感")
        one.connection.set(ReadingFlag.STARRED, true, one.item.key)
        settled(one)
        assertEquals("两项**安排**", there.marks.getValue(id).getValue("quote").jsonPrimitiveContent)
        assertEquals("读后感", there.remark)

        val two = phone("two").open()
        assertEquals(listOf("想法"), two.marks.map { it.note })
        assertEquals("读后感", two.state.value.record.reflection)
        assertEquals(true, two.connection.merged(two.item).starred)
        val spot = two.state.value.spots.getValue(two.marks[0].id)
        assertEquals(listOf(listOf(0), 7, 11, "两项安排"), listOf(spot.path, spot.start, spot.end, spot.quote))

        two.removeHighlight(two.marks[0].id)
        two.connection.set(ReadingFlag.STARRED, false, two.item.key)
        settled(two)
        assertTrue(there.marks.isEmpty())
        one.open()
        assertTrue(one.marks.isEmpty() && one.state.value.spots.isEmpty())
        assertEquals(false, one.connection.merged(one.item).starred)
    }

    @Test fun bothNotesStayWhenTwoPhonesChangeOne() = runTest {
        val one = phone().open()
        val two = phone("two").open()
        val id = one.highlight(listOf(1), 0, 3)!!
        settled(one)
        two.open()
        service.away = true
        two.setNote(two.marks[0].id, "平板写的")
        two.setReflection("平板")
        until { two.connection.sync.isCutOff }
        service.away = false
        one.setNote(id, "手机写的")
        one.setReflection("手机")
        settled(one)
        two.open()
        settled(two)
        for (page in listOf(two, one)) {
            page.open()
            assertEquals(setOf("平板写的", "手机写的"), page.marks.map { it.note }.toSet())
            assertEquals("手机\n\n平板", page.state.value.record.reflection)
        }
        assertTrue(two.marks.all { it.doubled })
    }

    /** Another device, by the words that the service has. */
    private fun elsewhere(words: String) {
        there.remark = words
        there.marks = there.marks.mapValues { it.value + ("note" to JsonPrimitive(words)) }
    }

    @Test fun anOpenArticleShowsWhatAnotherDeviceWrote() = runTest {
        val page = phone().open()
        val id = page.highlight(listOf(1), 0, 3)!!
        settled(page)
        page.keepPlace(ReadingSection.BODY, 1)
        until { there.paragraph == 1 }
        val watching = launch { page.connection.sync.watch(page) }
        // The other device also read on, which is no reason to move this one.
        there.readingVersion += 1
        there.paragraph = 2
        elsewhere("别处写的")
        advanceTimeBy(31_000)
        runCurrent()
        assertEquals("别处写的", page.state.value.record.reflection)
        assertEquals(listOf(id to "别处写的"), page.marks.map { it.id to it.note })
        assertEquals(1, page.place(ReadingSection.BODY))
        assertFalse(page.waits)
        watching.cancel()
        service.operations.clear()
        advanceTimeBy(100_000)
        assertFalse(service.did("personal_get"))
    }

    @Test fun aLookThatComesLateBringsNothingBack() = runTest {
        val page = phone().open()
        page.setReflection("旧")
        settled(page)
        there.version += 1
        service.slow = 10_000
        val look = launch { page.connection.sync.glance(page) }
        runCurrent()
        service.slow = 0
        page.setReflection("新")
        advanceTimeBy(5_000)
        assertEquals("新", there.remark)
        look.join()
        assertEquals("新", page.state.value.record.reflection)
        settled(page)
        assertEquals("新", there.remark)
    }

    @Test fun aLookLeavesAChangedTextForTheNextOpening() = runTest {
        val page = phone().open()
        there.rewrite("新的正文")
        elsewhere("别处")
        page.connection.sync.glance(page)
        assertEquals(1, page.state.value.document?.rev)
        assertEquals("", page.state.value.record.reflection)
        page.open()
        assertEquals(2, page.state.value.document?.rev)
        assertEquals("别处", page.state.value.record.reflection)
    }

    @Test fun aRefusedSaveKeepsWhatWasWritten() = runTest {
        val page = phone().open()
        val id = page.highlight(listOf(1), 0, 3)!!
        settled(page)
        // Sent, but another device was faster.
        service.rival = "别处一"
        page.setReflection("这里一")
        settled(page)
        assertEquals("别处一\n\n这里一", page.state.value.record.reflection)
        service.rival = "别处二"
        page.setNote(id, "这里二")
        settled(page)
        assertEquals(setOf("别处二", "这里二"), page.marks.map { it.note }.toSet())
        assertEquals(setOf("别处二", "这里二"), there.markNotes.toSet())
    }

    @Test fun aLostReplyDoublesNothing() = runTest {
        val page = phone().open()
        service.losing += "personal_patch"
        page.connection.set(ReadingFlag.STARRED, true, page.item.key)
        val id = page.highlight(listOf(1), 0, 3)!!
        settled(page)
        page.open()
        assertEquals(1, page.marks.size)
        assertEquals(1, there.marks.size)
        page.setNote(id, "一")
        settled(page)
        assertEquals(listOf("一" to false), page.marks.map { it.note to it.doubled })
    }

    @Test fun whatWasWrittenWithoutANetworkFollowsAfterANewStart() = runTest {
        val first = phone()
        val page = first.open()
        service.away = true
        first.set(ReadingFlag.LATER, true, page.item.key)
        page.highlight(listOf(1), 0, 3)
        until { first.sync.isCutOff && first.sync.waiting == 1 }
        first.store.flush()
        first.sync.stop()
        service.away = false
        // The article is not opened again.
        val again = phone()
        until { again.sync.waiting == 0 }
        assertEquals(1, there.marks.size)
        assertTrue(there.on("later"))
        assertTrue(again.pages.isEmpty())
    }

    @Test fun oneRefusedHighlightDoesNotHoldTheOthers() = runTest {
        service.refusedQuotes = setOf("第二段")
        val page = phone().open()
        val bad = page.highlight(listOf(1), 0, 3)!!
        val good = page.highlight(listOf(2), 0, 3)!!
        until { there.marks.size == 1 && page.state.value.stuck == setOf(bad) }
        assertEquals(setOf(good), there.marks.keys)
        assertEquals(2, page.marks.size)
    }

    @Test fun aMovedHighlightWaitsForThePerson() = runTest {
        val page = phone().open()
        val id = page.highlight(listOf(1), 0, 3)!!
        val other = page.highlight(listOf(2), 0, 3)!!
        settled(page)
        there.rewrite("新的一段\n\n" + there.body)
        there.marks = there.marks.mapValues { it.value + mapOf("paragraph" to JsonPrimitive(if (it.key == id) 2 else 3), "state" to JsonPrimitive(if (it.key == id) "moved" else "current")) }
        page.open()
        assertEquals(setOf(id), page.state.value.moved)
        assertEquals(listOf(listOf(2), listOf(3)), listOf(id, other).map { page.state.value.spots.getValue(it).path })
        page.confirmPlace(id)
        until { there.marks.getValue(id).getValue("state").jsonPrimitiveContent == "current" }
        assertTrue(page.state.value.moved.isEmpty())
        page.open()
        assertTrue(page.state.value.moved.isEmpty())
    }

    @Test fun theLaterPlaceCounts() = runTest {
        val page = phone().open()
        page.keepPlace(ReadingSection.BODY, 2)
        until { there.paragraph == 2 }
        there.paragraph = 1
        there.readingVersion += 1
        page.open()
        assertEquals(1, page.place(ReadingSection.BODY))
        assertEquals(1, page.state.value.jump?.row)
        // The save arrived and the reply did not: this phone must not follow itself.
        service.losing += "reading_save"
        page.keepPlace(ReadingSection.BODY, 0)
        until { there.paragraph == 0 }
        page.state.value.jump?.let(page::followed)
        page.keepPlace(ReadingSection.BODY, 2)
        until { there.paragraph == 2 }
        assertEquals(2, page.place(ReadingSection.BODY))
        assertNull(page.state.value.jump)
    }

    @Test fun offlineColdStartReadsOnlyMyOpenedArticlesUntilDisconnected() = runTest {
        val saved = MemoryStore()
        val first = phone(store = saved, remember = true)
        first.open()
        val offline = first.session.offline
        assertTrue(offline.entries.value.isEmpty())
        offline.turn(first, true)
        first.open()
        service.put("other", Article("分享", "别人的话", owner = "other"))
        first.open("other")
        assertEquals(listOf("a"), offline.entries.value.map { it.id })
        service.away = true
        val session = MobileSession(saved, service, backgroundScope, StandardTestDispatcher(testScheduler), File(root, "one")) { NOW }
        session.restore()
        until("offline start") { session.connection.value != null }
        val restored = session.connection.value!!
        val page = restored.open()
        assertEquals(there.body, page.state.value.document?.body)
        assertTrue(page.state.value.problem.orEmpty().contains("离线"))
        assertNull(restored.open("other").state.value.document)
        service.away = false
        there.rewrite("新正文")
        page.open()
        assertEquals("新正文", page.state.value.document?.body)
        assertEquals(there.rev, session.offline.entries.value.single().rev)
        session.disconnect()
        assertFalse(File(root, "one/Offline").exists())
    }

    @Test fun anOfflineCopyStaysWhenTheServiceDoesNotSayWhatItIs() = runTest {
        service.base.abilities += "reports" to mapOf("version" to 1)
        val connection = phone(remember = true)
        val offline = connection.session.offline
        offline.turn(connection, true)
        val page = connection.open()
        assertEquals(listOf("a"), offline.entries.value.map { it.id })
        service.reportsFail = true
        page.open()
        assertEquals(listOf("a"), offline.entries.value.map { it.id })
        // Now it says so.
        service.reportsFail = false
        service.reports += "a"
        page.open()
        assertTrue(offline.entries.value.isEmpty())
    }

    @Test fun offlineCopiesRefuseAnotherCredentialAndAnExpiredDevice() = runTest {
        val saved = MemoryStore()
        val first = phone(store = saved, remember = true)
        val shelf = first.session.offline
        val directory = File(root, "one")
        shelf.turn(first, true)
        first.open()
        assertNull(OfflineShelf(directory) { NOW }.resume(saved.load()!!.copy(token = "other")))
        assertFalse(File(directory, "Offline").exists())
        shelf.clear()
        shelf.turn(first, true)
        first.open()
        assertNull(OfflineShelf(directory) { first.expires }.resume(saved.load()!!))
        assertFalse(File(directory, "Offline").exists())
    }

    @Test fun offlineShelfRejectsDuplicateEntriesOnColdStart() = runTest {
        val saved = MemoryStore()
        val first = phone(store = saved, remember = true)
        val shelf = first.session.offline
        shelf.turn(first, true)
        first.open()
        val directory = File(root, "one")
        val file = File(directory, "Offline/index.json")
        val index = json.decodeFromString<OfflineShelf.Index>(file.readText())
        file.writeText(json.encodeToString(OfflineShelf.Index.serializer(), index.copy(entries = index.entries + index.entries)))
        assertNull(OfflineShelf(directory) { NOW }.resume(saved.load()!!))
    }

    @Test fun offlineShelfCannotRevertToAnOlderReplyOrRetainAnotherOwner() = runTest {
        val first = phone(store = MemoryStore(), remember = true)
        val shelf = first.session.offline
        shelf.turn(first, true)
        val page = first.open()
        val original = page.state.value.document!!
        val latest = original.copy(rev = original.rev + 1, title = "更新")
        shelf.keep(first, latest)
        shelf.keep(first, original)
        assertEquals(latest, shelf.read(first, page.item.key))
        shelf.keep(first, latest.copy(owner = "other"))
        assertFalse(shelf.entries.value.any { it.id == original.id })
        assertNull(shelf.read(first, page.item.key))
    }

    @Test fun offlineCorruptionWithdrawalAndOptOutNeverReturnOldText() = runTest {
        val first = phone(store = MemoryStore(), remember = true)
        val shelf = first.session.offline
        shelf.turn(first, true)
        val page = first.open()
        val directory = File(root, "one/Offline")
        File(directory, shelf.entries.value.single().digest).writeText("broken")
        assertNull(shelf.read(first, page.item.key))
        assertTrue(shelf.entries.value.isEmpty())
        first.open()
        there.archived = true
        first.open()
        assertTrue(shelf.entries.value.isEmpty())
        there.archived = false
        first.open()
        first.session.setRemember(false)
        assertFalse(directory.exists())
        assertFalse(shelf.on.value)
    }

    @Test fun offlineIndexWriteFailureNeverDowngradesTheOpenPage() = runTest {
        val first = phone(store = MemoryStore(), remember = true)
        val shelf = first.session.offline
        shelf.turn(first, true)
        val page = first.open()
        val before = shelf.entries.value.single()
        val directory = File(root, "one/Offline")
        // A blocked staging file simulates failure of the atomic index write.
        assertTrue(File(directory, ".index.json.new").mkdir())
        there.rewrite("新的在线正文")
        page.open()
        assertNotNull(shelf.problem.value)
        assertEquals(before, shelf.entries.value.single())
        assertEquals(setOf("index.json", before.digest), directory.list()!!.toSet())
        service.away = true
        page.open()
        assertEquals("新的在线正文", page.state.value.document?.body)
        service.away = false
        page.open()
        assertEquals(there.rev, shelf.entries.value.single().rev)
        assertNull(shelf.problem.value)
    }

    @Test fun offlineEvictsTheOldestAndIgnoresOversizeAndNonDocumentItems() = runTest {
        val first = phone(store = MemoryStore(), remember = true)
        val shelf = first.session.offline
        shelf.turn(first, true)
        val original = first.open().state.value.document!!
        repeat(200) { shelf.keep(first, original.copy(id = "d$it")) }
        assertEquals(200, shelf.entries.value.size)
        assertNull(shelf.read(first, item("a").key))
        shelf.keep(first, original.copy(id = "job", kind = ResourceKind.JOB))
        shelf.keep(first, original.copy(id = "big", body = "a".repeat(16 * 1024 * 1024)))
        assertTrue(shelf.entries.value.none { it.id in setOf("big", "job") })
    }

    @Test fun sourcesFollowUniqueMovedQuotesButNeverPickAnAmbiguousParagraph() = runTest {
        val service = phone()
        val old = SourceLink(ResourceKind.DOC, "a", rev = 0, section = ReadingSection.BODY, paragraph = 0, quote = "第二段")
        val page = service.source(old)!!
        val jump = page.state.value.jump!!
        assertEquals(1, jump.row)
        page.followed(jump)
        there.rewrite("首段。\n\n第二段\n\n第二段")
        assertNull(service.source(old)!!.state.value.jump)
        assertNull(service.source(old.copy(state = "unavailable")))
    }

    private fun paragraph(text: String, at: Int = 1) = jsonOf(mapOf("section" to "body", "paragraph" to at, "note" to text))

    @Test fun changedParagraphRefusesToOverwriteAndDeletionPreservesOtherNotes() = runTest {
        there.notes = listOf(paragraph("旧"))
        val page = phone().open()
        val rev = page.state.value.document!!.rev
        val old = page.state.value.document!!.marks.single()
        there.notes = listOf(paragraph("电脑改的"), paragraph("别的", 2))
        there.readingVersion++
        assertNotNull(page.paragraphNotes.change(old, rev, "手机改的"))
        assertNotNull(page.paragraphNotes.change(old, rev, ""))
        val current = page.state.value.document!!.marks.first()
        service.losing += "reading_save"
        assertNull(page.paragraphNotes.change(current, rev, "新笔记"))
        assertEquals(listOf(paragraph("新笔记"), paragraph("别的", 2)), there.notes)
        assertNull(page.paragraphNotes.change(current.copy(note = "新笔记"), rev, ""))
        assertEquals(listOf(paragraph("别的", 2)), there.notes)
    }

    @Test fun earlierNotesMergeOnlyOnceEvenWhenAnAnswerIsLost() = runTest {
        service.base.abilities += "readingEarlier" to true
        service.earlier = listOf(mapOf("id" to "p1", "section" to "body", "paragraph" to 2, "note" to "旧稿", "places" to listOf(1)))
        there.notes = listOf(paragraph("新稿"))
        val page = phone().open()
        val manager = page.paragraphNotes
        assertNull(manager.load())
        val old = manager.earlier.value!!
        service.losing += "reading_save"
        assertNull(manager.restore(old.items.single(), old.rev, ReadingMark(ReadingSection.BODY, 1, "")))
        assertTrue(service.earlier.isEmpty())
        assertEquals(listOf(paragraph("新稿\n\n旧稿")), there.notes)
        assertEquals(1, service.operations.count { it == "reading_save" })
    }

    @Test fun noParagraphWritesForGuestsOrAnotherRevision() = runTest {
        there.notes = listOf(paragraph("原文"))
        val page = phone().open()
        val mark = page.state.value.document!!.marks.single()
        assertNotNull(page.paragraphNotes.change(mark, 999, "改写"))
        service.base.abilities += "role" to "guest"
        val guest = phone("guest").open()
        assertFalse(guest.paragraphNotes.writable)
        assertNotNull(guest.paragraphNotes.change(mark, there.rev, "改写"))
        assertFalse("reading_save" in service.operations)
    }

    @Test fun draftSurvivesRestartButNotARevocation() = runTest {
        there.notes = listOf(paragraph("原文"))
        val first = phone()
        val page = first.open()
        val mark = page.state.value.document!!.marks.single()
        page.paragraphNotes.keep(mark, there.rev, "草稿")
        first.store.flush()
        val after = phone()
        val again = after.open()
        assertEquals("草稿", again.paragraphNotes.draft(mark, there.rev))
        assertNull(again.paragraphNotes.draft(mark, there.rev + 1))
        after.store.dropQuotes(page.item.key)
        assertNull(again.paragraphNotes.draft(mark, there.rev))
    }

    @Test fun overlongMergeDoesNotSettleAnEarlierNote() = runTest {
        service.base.abilities += "readingEarlier" to true
        service.earlier = listOf(mapOf("id" to "p1", "section" to "body", "paragraph" to 2, "note" to "旧稿", "places" to listOf(1)))
        there.notes = listOf(paragraph("字".repeat(2000)))
        val manager = phone().open().paragraphNotes
        assertNull(manager.load())
        val old = manager.earlier.value!!
        assertNotNull(manager.restore(old.items.single(), old.rev, ReadingMark(ReadingSection.BODY, 1, "")))
        assertEquals(1, service.earlier.size)
        assertEquals(0, service.operations.count { it == "reading_save" })
    }

    @Test fun aPlaceKeepsTheNotesOnParagraphs() = runTest {
        there.notes = json.parseToJsonElement("""[{"section":"body","paragraph":1,"note":"网页批注"}]""").let { listOf((it as kotlinx.serialization.json.JsonArray)[0]) }
        val page = phone().open()
        assertEquals(listOf("网页批注"), page.state.value.document!!.marks.map { it.note })
        page.keepPlace(ReadingSection.BODY, 2)
        until { there.paragraph == 2 }
        assertEquals(1, there.notes.size)
        assertTrue("网页批注" in page.state.value.notesText)
    }

    @Test fun olderNotesWaitForAnAnswer() = runTest {
        ReadingStore(File(root, "one"), ReadingStore.Identity("team", "synthetic", "owner"), backgroundScope).run {
            change(item("a").key) { it.copy(reflection = "以前写的") }
            flush()
        }
        val connection = phone()
        val page = connection.open()
        assertTrue(connection.sync.asks && !connection.sync.isOn)
        assertEquals(0, there.version)
        connection.sync.turn(true)
        until { there.remark == "以前写的" }
        assertFalse(connection.sync.asks)
        connection.sync.turn(false)
        connection.set(ReadingFlag.STARRED, true, page.item.key)
        advanceTimeBy(100_000)
        assertFalse(there.starred)
    }

    @Test fun anExpiredDeviceKeepsItsNotesAndAWithdrawnOneNoQuotes() = runTest {
        for (isExpired in listOf(true, false)) {
            service.expired = false
            service.base.closed = null
            val store = MemoryStore()
            val name = if (isExpired) "expired" else "withdrawn"
            val connection = phone(name, store, remember = true)
            val page = connection.open()
            if (isExpired) page.highlight(listOf(1), 0, 3)
            settled(page)
            if (isExpired) service.expired = true else service.base.revoked += service.base.known
            connection.session.recheck()
            assertNull(connection.session.connection.value)
            assertEquals(isExpired, "到期。" in connection.session.notice.value!!)
            assertEquals(isExpired, store.load() != null)
            val words = File(root, name).listFiles()!!.single().readText()
            assertTrue(page.marks.isEmpty() || page.marks[0].id in words)
            assertEquals(isExpired, "第二段" in words)
        }
    }

    @Test fun oneArticleThatIsGoneDoesNotHoldTheOthers() = runTest {
        service.put("b", Article("乙", there.body))
        val connection = phone()
        val first = connection.open()
        val second = connection.open("b")
        service.away = true
        first.highlight(listOf(1), 0, 3)
        second.highlight(listOf(2), 0, 3)
        until { connection.sync.isCutOff }
        connection.store.flush()
        connection.sync.stop()
        service.away = false
        there.archived = true
        val again = phone()
        until { again.sync.waiting == 1 }
        assertEquals(1, service.articles.getValue("b").marks.size)
    }

    @Test fun aFullArticleStillLosesWhatWasTakenAway() = runTest {
        val page = phone().open()
        val old = page.highlight(listOf(0), 0, 3)!!
        settled(page)
        service.most = 1
        service.away = true
        page.removeHighlight(old)
        page.highlight(listOf(1), 0, 3)
        page.highlight(listOf(2), 0, 3)
        service.away = false
        page.open()
        until { there.marks.size == 1 && old !in there.marks && page.state.value.stuck.size == 1 }
        assertEquals(2, page.marks.size)
    }

    @Test fun marksWaitWhileTheAccountIsFull() = runTest {
        val page = phone().open()
        service.isFull = true
        page.highlight(listOf(0), 0, 3)
        until { page.connection.sync.problem.value?.contains("存储空间已满") == true }
        assertTrue(page.state.value.stuck.isEmpty() && page.waits)
        service.isFull = false
        page.open()
        settled(page)
        assertEquals(1, there.marks.size)
        assertNull(page.connection.sync.problem.value)
    }

    @Test fun aServiceThatWasSetBackGetsEverythingAgain() = runTest {
        for (isNoticed in listOf(false, true)) {
            there.version = 0
            there.fields.clear()
            there.marks = emptyMap()
            val page = phone("back$isNoticed").open()
            page.setReflection("读后感")
            page.connection.set(ReadingFlag.STARRED, true, page.item.key)
            page.highlight(listOf(1), 0, 3)
            settled(page)
            // Once by the lower number, and once because another device wrote until it was as high as before.
            if (isNoticed) { service.restored = "r1"; there.version += 5 } else there.version = 0
            there.fields.clear()
            there.marks = emptyMap()
            page.open()
            settled(page)
            assertEquals("读后感", page.state.value.record.reflection)
            assertEquals("读后感", there.remark)
            assertEquals(1, there.marks.size)
            assertTrue(there.starred)
        }
    }

    @Test fun wordsForAHighlightThatWasDeletedElsewhereAreKept() = runTest {
        val page = phone().open()
        val id = page.highlight(listOf(1), 0, 3)!!
        settled(page)
        there.marks = emptyMap()
        there.version += 1
        page.open()
        assertTrue(page.marks.isEmpty())
        page.setNote(id, "刚写的")
        settled(page)
        assertEquals(listOf("刚写的"), there.markNotes)
    }

    @Test fun aPlaceReadWithoutANetworkFollows() = runTest {
        val page = phone().open()
        service.away = true
        page.keepPlace(ReadingSection.BODY, 2)
        page.leave()
        assertEquals(0, there.paragraph)
        service.away = false
        page.connection.sync.resume()
        assertEquals(2, there.paragraph)
        assertFalse(page.connection.store.record(page.item.key).unsent)
    }

    @Test fun numbersOfAFormerTextDoNotCount() = runTest {
        val page = phone().open()
        for (place in listOf(1, 2, 1)) {
            page.keepPlace(ReadingSection.BODY, place)
            page.leave()
        }
        assertEquals(3, there.readingVersion)
        // The text was edited, which starts the count again, and another device read on.
        there.rewrite(there.body + "\n\n第四段")
        there.readingVersion = 1
        there.paragraph = 2
        page.open()
        assertEquals(2, page.place(ReadingSection.BODY))
        // Sharing gives another revision to the same text, whose count goes on.
        page.keepPlace(ReadingSection.BODY, 0)
        page.leave()
        there.rev += 1
        page.open()
        assertEquals(0, page.place(ReadingSection.BODY))
        assertEquals(2, page.connection.store.record(page.item.key).seen)
    }

    @Test fun aHighlightTakenAwayBeforeItWasSentStaysAway() = runTest {
        val page = phone().open()
        service.slowSaves = 3_000
        page.setReflection("先发出的")
        until { there.version == 1 }
        page.removeHighlight(page.highlight(listOf(1), 0, 3)!!)
        service.slowSaves = 0
        page.open()
        settled(page)
        assertTrue(there.marks.isEmpty())
    }

    @Test fun aReportKeepsNoWordsOnThisPhone() = runTest {
        service.base.abilities += "reports" to mapOf("version" to 1)
        val page = phone().open()
        page.highlight(listOf(1), 0, 3)
        assertEquals("第二段", page.marks[0].quote)
        settled(page)
        page.connection.store.flush()
        service.reports += "a"
        val again = phone().open()
        settled(again)
        assertEquals(1, again.marks.size)
        assertNull(again.marks[0].quote)
        assertEquals("第二段", again.state.value.spots.values.single().quote)
    }

    @Test fun aHighlightPutBackIsOnTheServiceAgain() = runTest {
        val page = phone().open()
        val id = page.highlight(listOf(1), 0, 3)!!
        page.setNote(id, "想法")
        settled(page)
        // At once, before the service heard of the removal.
        page.putBack(page.removeHighlight(id)!!)
        settled(page)
        assertTrue(page.connection.store.record(page.item.key).removed.isEmpty())
        // Later, when it is gone there.
        val old = page.removeHighlight(id)!!
        until { there.marks.isEmpty() }
        page.putBack(old)
        settled(page)
        assertEquals(listOf("想法"), there.markNotes)
    }

    @Test fun aServiceThatOnlyCallsItselfTheSameIsAskedAboutAgain() = runTest {
        val first = phone().open()
        first.setReflection("只给自己看")
        settled(first)
        first.connection.session.disconnect().join()
        there.remark = ""
        there.fields.clear()
        service.operations.clear()
        val other = phone(place = "ab")
        assertTrue(other.sync.asks && !other.sync.isOn)
        val page = other.open()
        advanceTimeBy(100_000)
        assertFalse(service.did("personal_patch", "personal_get", "reading_save"))
        assertEquals("只给自己看", page.state.value.record.reflection)
    }

    @Test fun aListAskedForLaterKnowsBetter() = runTest {
        val session = MobileSession(MemoryStore(), service, backgroundScope, StandardTestDispatcher(testScheduler), File(root, "one")) { NOW + testScheduler.currentTime / 1000 }
        session.open(FakeService.link())
        session.confirmPairing("合成手机", false)
        until { session.connection.value != null }
        val connection = session.connection.value!!
        val key = item("a").key
        connection.set(ReadingFlag.STARRED, true, key)
        connection.shelf.reload()
        // Not sent yet, so the list does not know it.
        assertEquals(true, connection.merged(connection.shelf.state.value.items.single()).starred)
        until { there.starred }
        advanceTimeBy(5_000)
        there.starred = false
        connection.shelf.reload()
        assertEquals(false, connection.merged(connection.shelf.state.value.items.single()).starred)
        assertNotNull(connection.shelf.state.value.items.single().starred)
    }

    @Test fun aFullArticleSaysWhyAHighlightStaysHere() = runTest {
        val page = phone().open()
        service.most = 0
        val id = page.highlight(listOf(1), 0, 3)!!
        until("refused") { id in page.state.value.stuck }
        assertTrue("500条" in page.connection.sync.problem.value!!)
    }

    @Test fun thePlaceInTheOtherDraftIsTakenOver() = runTest {
        service.summary = "小结一\n\n小结二\n\n小结三"
        there.fields["positions"] = json.parseToJsonElement("""{"summary":{"section":"summary","paragraph":2}}""")
        there.version += 1
        val page = phone().open()
        assertEquals(ReadingSection.BODY, page.state.value.section)
        assertEquals(2, page.place(ReadingSection.SUMMARY))
    }

    @Test fun aScreenThatClosesDoesNotHoldANoteBack() = runTest {
        val connection = phone()
        val page = connection.page(item("a"))
        service.slow = 1000
        val screen = launch { page.open() }
        runCurrent()
        advanceTimeBy(100)
        runCurrent()
        page.setReflection("刚写的")
        val leaving = launch { page.leave() }
        runCurrent()
        screen.cancel()
        until("sent") { there.remark == "刚写的" }
        leaving.cancel()
    }
}

private val kotlinx.serialization.json.JsonElement.jsonPrimitiveContent get() = (this as JsonPrimitive).content
