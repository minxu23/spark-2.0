package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.LibrarySync.Held.Reason
import dev.sparkcloud.spark2.core.SyncedService.Article
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The library of the phone and the articles on a service. The cases follow `LibrarySyncTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class LibrarySyncTest {
    private val root: File = Files.createTempDirectory("spark-both").toFile()
    private val service = SyncedService()
    private val picture = "图".toByteArray()

    @After fun clean() { root.deleteRecursively() }

    private class Phone(val session: MobileSession, val sync: LibrarySync) {
        val library get() = session.library!!
        val local get() = session.openLibrary()!!
        val held get() = sync.state.value.held
        val problem get() = sync.state.value.problem

        suspend fun round(whole: Boolean = true) = sync.run(whole)
        suspend fun body(id: String) = library.whole(id)?.body
        suspend fun bodies(present: Boolean = false) = library.all().filter { !present || !it.archived }.map { body(it.id) }.toSet()
        fun record(id: String) = local.store.record(item(id).key)
        fun star(id: String, on: Boolean = true) = local.set(ReadingFlag.STARRED, on, item(id).key)
        suspend fun collect(title: String, text: String, files: List<NamedFile> = emptyList()) = library.collect(Clip(title, text = text, files = files))
        suspend fun edit(id: String, body: String) = library.save(id, library.entry(id)!!.rev, library.entry(id)!!.title, body)
        suspend fun delete(id: String) { library.setArchived(id, true); assertNull(local.deleteForever(id)) }
        fun leave() = session.disconnect()
    }

    private fun TestScope.connected(certificate: String = "0f", member: String = "owner"): Phone {
        val here = StandardTestDispatcher(testScheduler)
        service.base.abilities += "member" to member
        val session = MobileSession(MemoryStore(), service, backgroundScope, here, File(root, "Reading"),
                                    Standalone(LocalLibrary(File(root, "Local"), here) { NOW }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() },
                                               { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { NOW + testScheduler.currentTime / 1000 }
        session.open(FakeService.link(certificate = certificate.repeat(32)))
        session.confirmPairing("合成手机", false)
        until("connected") { session.connection.value != null }
        return Phone(session, session.librarySync.value!!)
    }

    private fun TestScope.start(phone: Phone) {
        phone.sync.turn(true)
        until("first round") { phone.sync.state.value.let { it.last != null && !it.isWorking } }
    }

    private fun TestScope.started() = connected().also { start(it) }
    private fun there(id: String) = service.articles.getValue(id)

    @Test fun nothingMovesBeforeThePersonAgrees() = runTest {
        service.put("far", Article("服务上的", "正文"))
        val phone = connected()
        phone.collect("手机上的", "正文")
        phone.round()
        assertTrue(phone.sync.asks && !phone.sync.state.value.isOn)
        assertEquals(1, service.articles.size)
        assertEquals(1, phone.library.all().size)
        phone.sync.turn(false)
        assertFalse(phone.sync.asks)
    }

    @Test fun bothSidesGetWhatTheOtherHas() = runTest {
        service.put("far", Article("服务上的", "正文 ![图](<attachments/a.png>)", category = "论文", source = "某刊", files = listOf(SyncedService.file("a.png", picture))))
        service.put("report", Article("报告", "引文", category = "报告"))
        val phone = connected()
        val id = phone.collect("手机上的", "想法", listOf(NamedFile("图.png", picture)))
        start(phone)
        assertEquals(listOf("手机上的", "随手记", "图.png"), there(id).let { listOf(it.title, it.category, it.files[0]["name"]) })
        val entry = phone.library.entry("far")!!
        assertEquals(listOf("论文", "某刊", 100L), listOf(entry.category, entry.source, entry.updated))
        assertArrayEquals(picture, phone.library.whole("far")!!.files[0].data)
        assertNull(phone.library.entry("report"))
        // A second round has nothing to do.
        service.operations.clear()
        phone.round()
        assertFalse(service.did("put", "read", "archive"))
        assertNull(phone.problem)
        assertTrue(phone.held.isEmpty())
    }

    @Test fun aChangeGoesThereByItself() = runTest {
        val phone = started()
        val id = phone.collect("甲", "一")
        until { id in service.articles }
        phone.edit(id, "二")
        phone.star(id)
        until { there(id).body == "二" && there(id).starred }
    }

    @Test fun theSideThatChangedCounts() = runTest {
        service.put("a", Article("甲", "旧"))
        service.put("b", Article("乙", "旧"))
        val phone = started()
        there("a").rewrite("服务改的")
        phone.edit("b", "手机改的")
        phone.round()
        assertEquals("服务改的", phone.body("a"))
        assertEquals("手机改的", there("b").body)
        assertEquals(2, phone.library.all().size)
    }

    @Test fun twoChangesAreBothKept() = runTest {
        service.put("a", Article("甲", "旧"))
        val phone = started()
        there("a").rewrite("服务改的")
        phone.edit("a", "手机改的")
        phone.round()
        val copy = phone.library.all().single { it.id != "a" }
        assertEquals("服务改的", phone.body("a"))
        assertEquals("手机改的", phone.body(copy.id))
        assertEquals("甲（手机上的改动）", copy.title)
        assertEquals("手机改的", there(copy.id).body)
        assertEquals("服务改的", there("a").body)
    }

    @Test fun sharedArticlesWaitForThePerson() = runTest {
        service.put("a", Article("甲", "旧", shared = true))
        val phone = started()
        phone.edit("a", "新")
        phone.round(false)
        assertEquals(listOf(Reason.SHARED), phone.held.map { it.reason })
        assertEquals("旧" to true, there("a").let { it.body to it.shared })
        phone.sync.allow(phone.held[0])
        assertTrue(phone.held.isEmpty())
        assertEquals("新", there("a").body)
    }

    /** Sharing gives the article a new number while its text stays. */
    @Test fun anArticleSharedMeanwhileIsNotOverwritten() = runTest {
        service.put("a", Article("甲", "旧"))
        val phone = started()
        there("a").run { shared = true; rev = 2 }
        phone.edit("a", "新")
        phone.round(false)
        assertEquals(listOf(Reason.SHARED), phone.held.map { it.reason })
        assertEquals("旧", there("a").body)
    }

    @Test fun theTrashIsSharedBothWays() = runTest {
        service.put("a", Article("甲", "一"))
        service.put("b", Article("乙", "二"))
        val phone = started()
        phone.library.setArchived("a", true)
        there("b").run { archived = true; rev = 2 }
        phone.round()
        assertTrue(there("a").archived)
        assertTrue(phone.library.entry("b")!!.archived)
        // One comes back on the service, the other is deleted here for good and stays away.
        there("b").run { archived = false; rev = 3 }
        phone.library.delete("a")
        phone.round()
        phone.round()
        assertFalse(phone.library.entry("b")!!.archived)
        assertNull(phone.library.entry("a"))
        assertTrue(there("a").archived)
    }

    @Test fun aLostReplyDoesNotStoreTwice() = runTest {
        val phone = connected()
        val id = phone.collect("手机上的", "想法")
        service.losing += "put"
        start(phone)
        assertEquals(1, service.articles.size)
        assertEquals(1, there(id).rev)
        assertEquals(1, phone.library.all().size)
        assertNull(phone.problem)
    }

    @Test fun aRefusedArticleDoesNotStopTheOthers() = runTest {
        service.refusesPut = 413
        service.put("far", Article("服务上的", "正文"))
        val phone = connected()
        val id = phone.collect("太大", "想法")
        start(phone)
        assertEquals(listOf(id), phone.held.map { it.id })
        assertNotNull(phone.library.entry("far"))
        assertNull(phone.problem)
    }

    @Test fun withoutANetworkEverythingWaits() = runTest {
        val phone = started()
        val id = phone.collect("手机上的", "想法")
        service.away = true
        phone.round()
        assertNotNull(phone.problem)
        service.away = false
        advanceTimeBy(61_000)
        until { id in service.articles }
        until { phone.problem == null }
    }

    @Test fun choicesGoBothWays() = runTest {
        service.put("a", Article("甲", "一", starred = true))
        service.put("b", Article("乙", "二"))
        val phone = started()
        assertEquals(true, phone.record("a").starred?.value)
        phone.star("b")
        phone.round(false)
        assertTrue(there("b").starred)
        phone.star("a", false)
        phone.round()
        assertFalse(there("a").starred)
    }

    /** A file that got lost is no wish to erase the notes on the service. */
    @Test fun lostNotesComeBackFromTheService() = runTest {
        val first = connected()
        val id = first.collect("甲", "正文")
        start(first)
        there(id).run { remark = "想法"; starred = true }
        first.round()
        assertEquals("想法", first.record(id).reflection)
        first.leave().join()
        assertTrue(File(root, "Local/Reading").deleteRecursively())
        val again = connected()
        until { again.sync.state.value.let { it.last != null && !it.isWorking } }
        again.round()
        assertEquals("想法", there(id).remark)
        assertTrue(there(id).starred)
        assertEquals("想法", again.record(id).reflection)
    }

    @Test fun highlightsAndNotesGoBothWays() = runTest {
        service.put("a", Article("甲", "第一段\n\n第二段"))
        val phone = started()
        val far = phone.session.connection.value!!.page(item("a")).also { it.open() }
        far.setNote(far.highlight(listOf(0), 0, 3)!!, "服务页面写的")
        until { there("a").markNotes == listOf("服务页面写的") }
        phone.round()
        val here = phone.local.page(item("a")).also { it.open() }
        assertEquals(listOf("服务页面写的"), here.state.value.record.highlights.map { it.note })
        assertEquals(1, here.state.value.spots.size)
        here.highlight(listOf(1), 0, 3)
        here.setNote(here.state.value.record.highlights.first { it.note.isNotEmpty() }.id, "手机改的")
        until { there("a").markNotes.toSet() == setOf("手机改的", "") }
        here.removeHighlight(here.state.value.record.highlights.first { it.note.isEmpty() }.id)
        until { there("a").marks.size == 1 }
    }

    @Test fun untouchedSubscriptionsStayHere() = runTest {
        val phone = connected()
        val feed = Feed("f", "某刊", "信息", address = "https://example.org/feed", added = NOW, start = 1)
        val id = phone.library.take(FeedItem("新文", "https://example.org/1", "正文"), feed, NOW)!!
        val other = phone.library.take(FeedItem("二", "https://example.org/2", "正文"), feed, NOW)!!
        start(phone)
        assertTrue(service.articles.isEmpty())
        phone.star(id)
        phone.round(false)
        assertTrue(there(id).starred)
        // Whoever changed one worked on it.
        phone.edit(other, "正文\n\n我补的")
        phone.round(false)
        assertEquals("正文\n\n我补的", there(other).body)
    }

    // Tags

    private fun tagged(title: String, vararg tags: String) = Article(title, "一").also { it.tags = tags.toList() }
    private fun Phone.tags(id: String) = record(id).tags
    private fun Phone.retag(id: String, change: (List<String>) -> List<String>) = local.retag(listOf(item(id).key), change)

    @Test fun tagsAreJoinedOneByOne() = runTest {
        service.put("a", tagged("甲", "旧的", "共同"))
        val phone = started()
        assertEquals(setOf("旧的", "共同"), phone.tags("a").toSet())
        phone.retag("a") { it - "旧的" + listOf("手机加的", "  手机加的 ", "长".repeat(90)) }
        there("a").tags = listOf("旧的", "共同", "网页加的")
        phone.round()
        val all = setOf("共同", "手机加的", "网页加的", "长".repeat(64))
        until { there("a").tags.toSet() == all }
        assertEquals(all, phone.tags("a").toSet())
        // Nothing is left to say.
        phone.round()
        service.operations.clear()
        phone.round()
        assertFalse(service.did("personal_patch"))
        phone.retag("a") { emptyList() }
        phone.round()
        until { there("a").tags.isEmpty() }
        assertTrue("tags" !in there("a").fields && phone.tags("a").isEmpty())
    }

    @Test fun tagsWrittenElsewhereArrive() = runTest {
        for (index in 0 until 30) service.put("a$index", tagged("甲$index", "网页"))
        val phone = started()
        until { phone.local.store.all.values.count { it.tags == listOf("网页") } == 30 }
        there("a3").tags = listOf("网页", "后来的")
        phone.round()
        assertEquals(listOf("网页", "后来的"), phone.tags("a3"))
    }

    /** The Spark before this one joined everything except the tags, and nothing changed since. */
    @Test fun tagsArriveAfterAnUpdateOfSpark() = runTest {
        service.put("a", Article("甲", "一", remark = "想法").also { it.tags = listOf("网页") })
        val first = started()
        for (store in listOf(first.local.store, first.session.connection.value!!.store)) store.change(item("a").key) { it.copy(tagged = null) }
        first.leave().join()
        val files = root.walk().filter { it.isFile && "\"tagged\":true" in it.readText() }.toList()
        assertEquals(1, files.size)
        files[0].writeText(files[0].readText().replace("\"tagged\":true", "\"tagged\":false").replace(",\"tags\":[\"网页\"]", ""))
        val again = connected()
        again.round()
        assertEquals(listOf("网页"), again.tags("a"))
        assertEquals(listOf("网页"), there("a").tags)
    }

    @Test fun tooManyTagsDoNotHoldBackTheStar() = runTest {
        service.put("a", tagged("甲", *Array(30) { "网页$it" }))
        val phone = connected()
        phone.retag("a") { List(30) { "手机$it" } }
        start(phone)
        phone.star("a")
        phone.round()
        until { there("a").starred }
        assertEquals(50, there("a").tags.size)
        assertEquals(50, phone.tags("a").size)
    }

    @Test fun tagsOfOneAccountDoNotGoToAnother() = runTest {
        val phone = connected()
        val id = phone.collect("甲", "自己的正文")
        start(phone)
        there(id).tags = listOf("公司的项目")
        phone.round()
        phone.retag(id) { it + "自己的" }
        phone.round()
        until { there(id).tags == listOf("公司的项目", "自己的") }
        assertEquals(1, phone.local.store.states().getValue(id).accounts.size)
        assertEquals(listOf("自己的"), phone.session.episodes!!.ownTags())
        // Taken away and put back, it is still theirs.
        phone.retag(id) { listOf("自己的") }
        phone.retag(id) { listOf("公司的项目") + it }
        assertEquals(listOf("自己的"), phone.session.episodes!!.ownTags())
        phone.round()
        // What a model said about an article of that account is about that account, too.
        service.put("theirs", Article("乙", "一"))
        phone.round()
        phone.retag("theirs") { listOf("并购项目") }
        assertEquals(listOf("自己的"), phone.session.episodes!!.ownTags())
        phone.leave().join()
        service.articles.clear()
        val other = connected(member = "someone")
        start(other)
        other.round()
        assertEquals(listOf("自己的"), there(id).tags)
        assertEquals(listOf("公司的项目", "自己的"), other.tags(id))
    }

    @Test fun tagsWithoutRoomHereStayOnTheService() = runTest {
        val phone = connected()
        val id = phone.collect("甲", "自己的正文")
        start(phone)
        there(id).tags = List(10) { "甲方$it" }
        phone.round()
        assertEquals(10, phone.tags(id).size)
        phone.leave().join()
        service.articles.clear()
        val other = connected(member = "someone")
        start(other)
        other.round()
        there(id).owner = "someone"
        val all = List(50) { "乙方$it" }
        there(id).tags = all
        repeat(3) { other.round(); there(id).version += 1 }
        assertEquals(50, other.tags(id).size)
        assertEquals(all.toSet(), there(id).tags.toSet())
    }

    /** The names of a workspace and a member are only what a service says about itself. */
    @Test fun aServiceThatOnlyCallsItselfTheSameIsAskedAboutAgain() = runTest {
        service.put("a", Article("甲", "一", starred = true, remark = "读后感"))
        val first = started()
        assertNotNull(first.library.entry("a")!!.origin)
        first.leave().join()
        assertNull(first.session.librarySync.value)
        service.articles.clear()
        service.operations.clear()
        val other = connected("ab")
        assertTrue(other.sync.asks && !other.sync.state.value.isOn)
        assertNull(other.session.connection.value!!.store.syncs.value)
        other.sync.resume()
        other.session.connection.value!!.sync.drain()
        assertFalse(service.did("put", "personal_patch", "read"))
        // Nor can it take anything away, once the person agreed.
        start(other)
        assertFalse(other.library.entry("a")!!.archived)
        assertEquals("读后感", other.record("a").reflection)
        // The one that was agreed with needs no question.
        other.leave().join()
        assertTrue(connected("ab").sync.let { !it.asks && it.state.value.isOn })
    }

    /** The notes of one account must not reach another through an article that belongs to the phone. */
    @Test fun notesOfOneAccountDoNotGoToAnother() = runTest {
        val phone = connected()
        val id = phone.collect("甲", "自己的正文")
        start(phone)
        there(id).remark = "只给公司看"
        phone.round()
        assertEquals("只给公司看", phone.record(id).reflection)
        phone.leave().join()
        service.articles.clear()
        val other = connected(member = "someone")
        // The fake lists every article as one of the owner, so only the sending matters here.
        start(other)
        other.round()
        assertEquals("自己的正文", there(id).body)
        assertEquals("", there(id).remark)
        assertEquals("只给公司看", other.record(id).reflection)
        // What the person writes there anew is their own.
        val page = other.local.page(item(id)).also { it.open() }
        page.setReflection("")
        page.setReflection("我自己的")
        other.round()
        assertEquals("我自己的", there(id).remark)
    }

    @Test fun aCopyOfAnotherAccountsTextStaysWithIt() = runTest {
        service.put("a", Article("甲", "公司的"))
        val phone = started()
        phone.local.editor("a")!!.run { open(); change(body = "公司的，我改过"); saveCopy() }
        assertNotNull(phone.library.all().single { it.id != "a" }.origin)
        phone.leave().join()
        service.articles.clear()
        val other = connected(member = "someone")
        start(other)
        other.round()
        assertTrue(service.articles.isEmpty())
    }

    @Test fun aTextOfAnotherAccountStaysAwayFromAPairedArticle() = runTest {
        val phone = connected()
        val id = phone.collect("手机上的", "想法")
        start(phone)
        assertNull(phone.library.entry(id)!!.origin)
        // Another account was connected meanwhile and brought its own text.
        phone.library.bring(LocalLibrary.Brought("手机上的", "另一个账号的", "", "", null, emptyList(), "other"), id, 1)
        phone.star(id)
        phone.round()
        assertEquals("想法" to false, there(id).let { it.body to it.starred })
        assertEquals(listOf(id), phone.held.map { it.id })
        phone.library.setArchived(id, true)
        phone.round()
        assertFalse(there(id).archived)
    }

    // Nothing gets lost

    @Test fun aDeletedArticleThatComesBackKeepsItsNotes() = runTest {
        service.put("a", Article("甲", "一", starred = true, remark = "读后感"))
        val phone = started()
        phone.delete("a")
        phone.round()
        assertTrue(there("a").archived)
        there("a").run { archived = false; rev = 3 }
        phone.round()
        assertEquals("读后感" to true, there("a").let { it.remark to it.starred })
        there("a").rewrite("二")
        phone.round()
        assertEquals("二", phone.body("a"))
        assertEquals("读后感", there("a").remark)
        assertEquals("读后感", phone.record("a").reflection)
    }

    @Test fun anArticleThatCannotBeReadIsNotDeletedElsewhere() = runTest {
        service.put("a", Article("甲", "一"))
        service.put("b", Article("乙", "二"))
        started().leave().join()
        File(root, "Local/Documents/a/entry.json").writeText("坏")
        val again = connected()
        again.round()
        assertFalse(there("a").archived)
        // Changed there, it still cannot be put here, and the other one goes on.
        there("a").rewrite("新")
        there("b").rewrite("新")
        again.round()
        assertEquals(listOf("a"), again.held.map { it.id })
        assertNull(again.problem)
        assertEquals("新", again.body("b"))
    }

    @Test fun deletingASharedArticleHereDoesNotEndTheSharing() = runTest {
        service.put("a", Article("甲", "一", shared = true))
        val phone = started()
        phone.delete("a")
        phone.round()
        assertTrue(there("a").shared)
        assertEquals(listOf("甲" to Reason.SHARED_AND_DELETED), phone.held.map { it.title to it.reason })
        phone.sync.allow(phone.held[0])
        assertTrue(there("a").archived)
        assertTrue(phone.held.isEmpty())
    }

    /** The consent was for the sharing that the person saw. */
    @Test fun anOldConsentDoesNotEndALaterSharing() = runTest {
        service.put("a", Article("甲", "旧", shared = true))
        val phone = started()
        phone.edit("a", "新")
        phone.round(false)
        val seen = phone.held[0]
        service.away = true
        phone.sync.allow(seen)
        service.away = false
        there("a").rev = 2
        phone.round()
        assertTrue(there("a").shared)
        phone.sync.allow(seen)
        assertTrue(there("a").shared)
        phone.sync.allow(phone.held[0])
        assertEquals("新", there("a").body)
    }

    @Test fun aChangeInTheTrashIsKept() = runTest {
        service.put("a", Article("甲", "旧"))
        val phone = started()
        phone.edit("a", "手机改的")
        phone.library.setArchived("a", true)
        there("a").rewrite("服务改的")
        phone.round()
        assertEquals(setOf("手机改的", "服务改的"), phone.bodies())
    }

    /** The same on a short round as on a full one. */
    @Test fun aChangeToWhatWentIntoTheTrashThereIsKept() = runTest {
        val phone = started()
        for (whole in listOf(false, true)) {
            val name = "a$whole"
            service.put(name, Article("甲$whole", "旧"))
            phone.round()
            phone.edit(name, "手机改的$whole")
            there(name).run { archived = true; rev = 2 }
            phone.round(whole)
            assertTrue(there(name).archived && phone.library.entry(name)!!.archived)
            assertTrue(service.articles.values.any { !it.archived && it.body == "手机改的$whole" })
        }
    }

    @Test fun attachmentsThatChangedComeAndGo() = runTest {
        service.put("a", Article("甲", "一"))
        val phone = connected()
        val id = phone.library.collect(Clip("网页", text = "![图](<https://a.example/1.png>)", files = listOf(NamedFile("附件.txt", "一".toByteArray()))))
        start(phone)
        there("a").run { files = listOf(SyncedService.file("a.png", picture)); rev = 2 }
        assertNotNull(phone.library.illustrate(id, phone.library.entry(id)!!.rev, "![图](<图片-1.png>)", listOf(NamedFile("图片-1.png", picture))))
        phone.round()
        assertArrayEquals(picture, phone.library.whole("a")!!.files.single().data)
        assertEquals(setOf("附件.txt", "图片-1.png"), there(id).files.map { it["name"] }.toSet())
        // Both sides agree, so nothing more goes there and no copy appears.
        service.operations.clear()
        phone.round()
        assertFalse(service.did("put"))
        assertEquals(2, phone.library.all().size)
    }

    /** The numbers go on from the backup, so the same one may stand for another text. */
    @Test fun afterABackupBothTextsAreKept() = runTest {
        service.put("a", Article("甲", "新的", rev = 5, remark = "新的感想", files = listOf(SyncedService.file("a.png", picture))))
        val phone = started()
        phone.round()
        service.restored = "one"
        service.put("a", Article("甲", "备份里的", rev = 5))
        phone.round(false)
        assertEquals(setOf("新的", "备份里的"), phone.bodies())
        assertEquals("新的感想", phone.record("a").reflection)
        val copy = phone.library.all().single { it.id != "a" }
        assertArrayEquals(picture, phone.library.whole(copy.id)!!.files.single().data)
        assertEquals(1, there(copy.id).files.size)
        phone.round()
        assertEquals(2, phone.library.all().size)
    }

    /** An article that could not be compared after the restore is compared later, not overwritten. */
    @Test fun anArticleMissedAfterABackupIsStillCompared() = runTest {
        service.put("a", Article("甲", "旧", rev = 5))
        service.put("b", Article("乙", "二"))
        val phone = started()
        service.restored = "one"
        service.corrupt = setOf("a")
        there("a").body = "备份里的"
        phone.round(false)
        service.corrupt = emptySet()
        phone.edit("a", "手机改的")
        phone.round(false)
        assertEquals("备份里的", there("a").body)
        assertEquals(setOf("手机改的", "备份里的", "二"), phone.bodies())
    }

    @Test fun anArticleThatTheBackupDoesNotHaveGoesThereAgain() = runTest {
        val phone = connected()
        val id = phone.collect("甲", "正文")
        start(phone)
        phone.library.setArchived(id, true)
        phone.round(false)
        assertTrue(there(id).archived)
        service.articles.remove(id)
        service.restored = "one"
        phone.round()
        phone.library.setArchived(id, false)
        phone.round(false)
        assertEquals("正文", there(id).body)
    }

    @Test fun theTrashOfABackupTakesNothingAway() = runTest {
        service.put("a", Article("甲", "新的", rev = 6))
        service.put("b", Article("乙", "二"))
        val phone = started()
        service.restored = "one"
        there("a").run { body = "旧的"; rev = 4; archived = true }
        phone.round()
        phone.round()
        assertTrue("新的" in phone.bodies(present = true))
    }

    @Test fun aDeletionSurvivesABackupAndASharing() = runTest {
        for (name in listOf("a", "b", "c")) service.put(name, Article("甲$name", name, rev = 3))
        val phone = started()
        phone.delete("a")
        service.restored = "one"
        phone.round(false)
        assertNull(phone.library.entry("a"))
        assertTrue(there("a").archived)
        // Its number may stand for another text by now, and that one could not be read.
        phone.delete("b")
        service.restored = "two"
        there("b").body = "另一篇"
        service.corrupt = setOf("b")
        phone.round(false)
        assertFalse(there("b").archived)
        // Only shared since.
        phone.round()
        phone.delete("c")
        there("c").run { shared = true; rev += 1 }
        phone.round()
        assertNull(phone.library.entry("c"))
        assertTrue(Reason.SHARED_AND_DELETED in phone.held.map { it.reason })
        assertTrue(there("c").shared)
    }

    @Test fun aTextChangedBeforeItWentIntoTheTrashComesBackWithIt() = runTest {
        service.put("a", Article("甲", "旧"))
        val phone = started()
        there("a").run { body = "服务改的"; archived = true; rev = 3 }
        phone.round()
        phone.library.setArchived("a", false)
        phone.round(false)
        assertFalse(there("a").archived)
        assertEquals("服务改的", phone.body("a"))
        assertEquals("服务改的", there("a").body)
    }

    @Test fun whatLiesInTheTrashThereIsNotSentAgainAndAgain() = runTest {
        val phone = connected()
        val id = phone.collect("手机上的", "想法")
        service.put(id, Article("手机上的", "别的", rev = 2, archived = true))
        start(phone)
        assertTrue(phone.library.entry(id)!!.archived)
        assertNotNull(service.articles[phone.library.all().first { !it.archived }.id])
        service.operations.clear()
        phone.round()
        assertFalse(service.did("put"))
    }

    /** Not compared since the restore, changed here and in the trash there. This must come to an end. */
    @Test fun anUncomparedArticleInTheTrashEndsTheRound() = runTest {
        service.put("a", Article("甲", "旧", rev = 5))
        val phone = started()
        service.restored = "one"
        service.corrupt = setOf("a")
        phone.round(false)
        service.corrupt = emptySet()
        there("a").run { archived = true; rev = 6 }
        phone.edit("a", "手机改的")
        service.operations.clear()
        phone.round(false)
        assertTrue(service.operations.size < 40)
        assertTrue(phone.library.entry("a")!!.archived)
        assertTrue(phone.library.all().any { !it.archived && it.title == "甲（手机上的改动）" })
    }

    // One article does not stop the others

    @Test fun aDamagedArticleOnTheServiceDoesNotStopTheOthers() = runTest {
        service.put("a", Article("甲", "一"))
        service.put("b", Article("乙", "二"))
        service.corrupt = setOf("a")
        val phone = connected()
        val id = phone.collect("手机上的", "想法")
        start(phone)
        assertNotNull(phone.library.entry("b"))
        assertNotNull(service.articles[id])
        assertEquals(listOf("a"), phone.held.map { it.id })
        assertNull(phone.problem)
    }

    @Test fun aMissingFileHereDoesNotStopTheOthers() = runTest {
        service.put("a", Article("甲", "一", files = listOf(SyncedService.file("a.png", picture))))
        val phone = connected()
        val bad = phone.collect("缺图", "想法", listOf(NamedFile("图.png", picture)))
        val good = phone.collect("完整", "想法")
        File(root, "Local/Documents/$bad/files").deleteRecursively()
        start(phone)
        assertNotNull(service.articles[good])
        assertNull(service.articles[bad])
        assertEquals(listOf(bad), phone.held.map { it.id })
        // One that goes into the trash there and was not changed here needs no copy, so its file is not asked for.
        File(root, "Local/Documents/a/files").deleteRecursively()
        there("a").run { archived = true; rev = 2 }
        service.put("b", Article("乙", "二"))
        phone.round()
        assertNotNull(phone.library.entry("b"))
        assertTrue(phone.library.entry("a")!!.archived)
    }

    @Test fun aFullAccountStopsTheSendingAlone() = runTest {
        service.isFull = true
        service.put("far", Article("服务上的", "正文"))
        val phone = connected()
        val ids = listOf("一", "二").map { phone.collect(it, "想法") }
        start(phone)
        assertNotNull(phone.library.entry("far"))
        assertEquals(1, service.operations.count { it == "put" })
        assertEquals("你的存储空间已满，请联系管理员提高上限。", phone.problem)
        assertTrue(phone.held.isEmpty())
        service.isFull = false
        phone.round(false)
        assertTrue(service.articles.keys.containsAll(ids))
        assertNull(phone.problem)
    }

    @Test fun anEditAfterALostReplyIsNoConflict() = runTest {
        for (isNew in listOf(true, false)) {
            service.articles.clear()
            root.deleteRecursively()
            val phone = connected()
            val id = phone.collect("甲", if (isNew) "一" else "零")
            if (!isNew) { start(phone); phone.edit(id, "一") }
            service.losing += "put"
            service.breaksOff = true
            if (isNew) { phone.sync.turn(true); until { phone.problem != null } } else phone.round(false)
            assertEquals("一", there(id).body)
            phone.edit(id, "二")
            service.away = false
            phone.round()
            phone.round(false)
            assertEquals("二", there(id).body)
            assertEquals(1, service.articles.size)
            assertEquals(1, phone.library.all().size)
            assertEquals("二", phone.body(id))
            phone.leave().join()
        }
    }

    /** The Mac takes back its change, and by chance has the text again that this phone sent long ago. */
    @Test fun anOldLostReplyDoesNotUndoALaterChange() = runTest {
        val phone = connected()
        val id = phone.collect("甲", "零")
        start(phone)
        phone.edit(id, "一")
        service.losing += "put"
        phone.round()
        for (text in listOf("二", "一")) {
            there(id).rewrite(text)
            phone.round()
            phone.round()
            assertEquals(text, there(id).body)
            assertEquals(text, phone.body(id))
        }
        assertEquals(1, phone.library.all().size)
    }

    @Test fun aLongChangeOnAWeakNetworkIsSentOnceInARound() = runTest {
        val phone = connected()
        val id = phone.collect("甲", "零")
        start(phone)
        phone.edit(id, "一")
        val new = phone.collect("乙", "正文")
        service.isWeak = true
        phone.round()
        assertEquals(2, service.uploads)
        assertNotNull(phone.problem)
        service.isWeak = false
        phone.round()
        assertEquals("一", there(id).body)
        assertNotNull(service.articles[new])
        assertNull(phone.problem)
    }

    @Test fun aLongArticleOnAWeakNetworkDoesNotStopTheOthers() = runTest {
        service.put("a", Article("甲", "长"))
        service.put("b", Article("乙", "二"))
        service.endless = setOf("a")
        val phone = connected()
        val id = phone.collect("丙", "三")
        start(phone)
        assertNotNull(phone.library.entry("b"))
        assertEquals("三", there(id).body)
        assertNotNull(phone.problem)
        service.endless = emptySet()
        // It tries again by itself.
        advanceTimeBy(130_000)
        until { !phone.sync.state.value.isWorking }
        assertNotNull(phone.library.entry("a"))
        assertNull(phone.problem)
    }

    @Test fun aStarFromElsewhereStaysWithoutAList() = runTest {
        val phone = connected()
        val id = phone.collect("甲", "正文")
        start(phone)
        there(id).starred = true
        phone.round()
        assertEquals(true, phone.record(id).starred?.value)
        phone.leave().join()
        val again = connected()
        again.round(false)
        assertEquals(true, again.record(id).starred?.value)
        assertTrue(there(id).starred)
    }

    @Test fun anArticleThatAnotherMemberHasGetsItsOwnName() = runTest {
        val phone = started()
        val id = phone.collect("甲", "一")
        service.taken = setOf(id)
        service.losing += "put"
        phone.round(false)
        phone.round(false)
        assertEquals(1, service.articles.size)
        assertFalse(id in service.articles)
        assertTrue(phone.held.isEmpty())
        phone.edit(id, "二")
        phone.round()
        assertEquals(listOf("二"), service.articles.values.map { it.body })
        assertEquals(1, phone.library.all().size)
    }

    @Test fun aNewerFileIsNeverReplaced() = runTest {
        val phone = started()
        phone.leave().join()
        val file = File(root, "Local/Sync").listFiles()!!.single { it.name.endsWith(".json") }
        file.writeText("""{"version":9}""")
        val again = connected()
        assertFalse(again.sync.asks || again.sync.state.value.isOn)
        again.sync.turn(true)
        assertNotNull(again.problem)
        assertEquals("""{"version":9}""", file.readText())
    }
}
