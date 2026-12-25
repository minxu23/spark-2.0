package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.SyncedService.Article
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The lists of this phone with what a connected service has. The rules are in `docs/产品规格/手机版新界面.md`. */
@OptIn(ExperimentalCoroutinesApi::class)
class GuestsTest {
    private val root: File = Files.createTempDirectory("spark-guests").toFile()
    private val service = SyncedService()

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.session(): MobileSession {
        val here = StandardTestDispatcher(testScheduler)
        return MobileSession(MemoryStore(), service, backgroundScope, here, File(root, "Reading"),
                             Standalone(LocalLibrary(File(root, "Local"), here) { NOW }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() },
                                        { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { NOW + testScheduler.currentTime / 1000 }.also { it.showLibrary() }
    }

    private fun TestScope.connect(session: MobileSession, syncs: Boolean = false): Connection {
        session.open(FakeService.link())
        session.confirmPairing("合成手机", false)
        until("connected") { session.connection.value != null }
        session.librarySync.value!!.turn(syncs)
        val local = session.current.value!!
        until("first list") { local.guests?.state?.value?.last != null && session.librarySync.value!!.state.value.let { !syncs || it.last != null && !it.isWorking } }
        return local
    }

    private suspend fun Connection.rows(filter: ShelfFilter = ShelfFilter()): List<ShelfItem> { refreshLists(); return list(filter).also { it.reload() }.state.value.items }
    private suspend fun Connection.titles(filter: ShelfFilter = ShelfFilter()) = rows(filter).map { it.title }.sorted()
    private suspend fun Connection.counts() = facets.let { it.load(); it.state.value.value!! }
    private fun List<ShelfItem>.one(title: String) = single { it.title == title }

    @Test fun whatOnlyTheServiceHasStandsInTheLists() = runTest {
        service.put("mine", Article("自己的", "正文", category = "论文", source = "某刊"))
        service.put("report", Article("服务的报告", "引文", category = "报告"))
        service.put("given", Article("别人的", "正文", category = "剪藏", owner = "friend", shared = true))
        val session = session()
        val local = session.current.value!!
        local.collect(Clip("手机上的", text = "想法"))
        assertEquals(listOf("手机上的"), local.titles())
        connect(session)
        val rows = local.rows()
        assertEquals(listOf(null, ShelfItem.Away.OWN, ShelfItem.Away.REPORT, ShelfItem.Away.SHARED), listOf("手机上的", "自己的", "服务的报告", "别人的").map { rows.one(it).away })
        assertEquals(listOf("别人的"), local.titles(ShelfFilter(list = ShelfFilter.Collected.SHARED)))
        assertEquals(listOf("服务的报告"), local.titles(ShelfFilter(category = "报告")))
        val counts = local.counts()
        assertEquals(listOf(4, 1, 4), listOf(counts.total, counts.lists!!.shared, counts.lists!!.unread))
        // Only the lists are joined.
        assertEquals(1, session.library!!.all().size)
        assertFalse(root.walk().filter { it.isFile }.any { "别人的" in it.readText() || "服务的报告" in it.readText() })
    }

    @Test fun everythingOfTheServiceLeavesWithTheConnection() = runTest {
        service.put("given", Article("别人的", "正文", owner = "friend", shared = true))
        val session = session()
        val local = connect(session)
        val key = local.rows().one("别人的").key
        assertFalse(local.isGone(key))
        val page = local.page(key)!!
        page.open()
        assertEquals("正文", page.state.value.document?.body)
        session.disconnect()
        // At once, and not after the next reading.
        assertTrue(local.shelf.state.value.items.isEmpty())
        assertTrue(local.isGone(key))
        assertNull(local.page(key))
        local.set(ReadingFlag.STARRED, true, key)
        assertTrue(local.store.all.isEmpty())
        assertTrue(local.titles().isEmpty())
    }

    @Test fun theSameArticleStandsThereOnce() = runTest {
        service.put("a", Article("同步过的", "正文"))
        service.put("b", Article("同一个网页", "正文", link = "http://example.com/x?utm_source=y", owner = "friend", shared = true))
        service.put("c", Article("第一期", "正文", category = "播客", link = "https://show.example/"))
        service.put("d", Article("第二期", "正文", category = "播客", link = "https://show.example/"))
        val session = session()
        val local = session.current.value!!
        local.collect(Clip("同一个网页", "https://example.com/x", text = "摘录"))
        connect(session, syncs = true)
        assertEquals(listOf("同一个网页", "同步过的", "第一期", "第二期"), local.titles().sorted())
        assertEquals(4, local.counts().total)
        assertNull(local.rows().one("同步过的").away)
        assertEquals(listOf("同一个网页"), local.titles(ShelfFilter(list = ShelfFilter.Collected.SHARED)))
    }

    @Test fun choicesOfBothSidesCountTogether() = runTest {
        service.put("a", Article("同一个网页", "正文", link = "https://example.com/x", starred = true))
        val session = session()
        val local = session.current.value!!
        val id = local.collect(Clip("同一个网页", "https://example.com/x", text = "摘录"))
        connect(session)
        val row = local.rows().one("同一个网页")
        assertTrue(row.starred == true && local.merged(row).starred == true)
        // Taken back on both sides, or the other one would bring it back.
        local.set(ReadingFlag.STARRED, false, row.key)
        assertFalse(local.merged(row).starred == true)
        until("sent") { !service.articles.getValue("a").starred }
        assertEquals(0, local.counts().lists!!.starred)
        local.set(ReadingFlag.READ, true, row.key)
        assertTrue(local.store.record(ShelfItem.Key(ResourceKind.DOC, id)).read?.value == true)
        until("read there") { service.articles.getValue("a").on("read") }
        assertEquals(0, local.counts().lists!!.unread)
    }

    @Test fun differentTextsOpenAtTheLaterOne() = runTest {
        val article = Article("同一个网页", "服务上的", link = "https://example.com/x", updated = NOW + 100, summary = "服务上的")
        service.put("a", article)
        val session = session()
        val local = session.current.value!!
        val id = local.collect(Clip("同一个网页", "https://example.com/x", text = "手机上的"))
        connect(session)
        val row = local.rows().single()
        assertEquals(ShelfItem.Away.VERSION, row.away)
        val versions = local.versions(row.key)
        assertEquals(listOf("手机上的版本", "Team 上的版本"), versions.map { it.title })
        assertEquals(listOf(ShelfItem.Key(ResourceKind.DOC, id), row.key), versions.map { it.key })
        assertEquals("服务上的", local.page(row.key)!!.also { it.open() }.state.value.document?.body)
        article.updated = 50
        local.refreshGuests()
        assertNull(local.rows().single().away)
        assertEquals(2, local.versions(ShelfItem.Key(ResourceKind.DOC, id)).size)
    }

    @Test fun whatWasTakenAwayHereDoesNotComeBack() = runTest {
        service.put("a", Article("甲", "正文"))
        val session = session()
        val local = connect(session, syncs = true)
        session.librarySync.value!!.turn(false)
        session.library!!.setArchived("a", true)
        assertTrue(local.titles().isEmpty())
        service.articles.getValue("a").rewrite("服务改过")
        local.refreshGuests()
        assertEquals(listOf("甲"), local.titles())
    }

    @Test fun aSearchAlsoFindsTextsOfTheService() = runTest {
        service.put("a", Article("标题", "说到望远镜"))
        service.put("b", Article("另一篇", "说到别的"))
        val session = session()
        val local = session.current.value!!
        local.collect(Clip("手机上的", text = "也说到望远镜"))
        connect(session)
        val list = local.search(ShelfFilter())
        list.reload("望远镜")
        assertEquals(setOf("手机上的", "标题"), list.state.value.items.map { it.title }.toSet())
        service.away = true
        list.reload("望远镜")
        assertEquals(listOf("手机上的"), list.state.value.items.map { it.title })
        assertTrue("Team" in list.state.value.problem!!)
    }

    @Test fun anArticleThatIsOpenedComesToThePhone() = runTest {
        val session = session()
        val local = connect(session, syncs = true)
        service.put("old", Article("很早的一篇", "正文", updated = 1))
        local.refreshGuests()
        val row = local.rows().single()
        assertEquals(ShelfItem.Away.OWN, row.away)
        local.page(row.key)!!.open()
        until("stored") { local.shelf.state.value.items.singleOrNull()?.away == null }
        assertEquals("正文", session.library!!.whole("old")?.body)
        // The page that is open stays the same one.
        assertFalse(local.isGone(row.key))
    }

    @Test fun reportsAndArticlesOfOthersNeverComeToThePhone() = runTest {
        service.put("report", Article("服务的报告", "引文", category = "报告"))
        service.reports += "report"
        service.put("given", Article("别人的", "正文", owner = "friend", shared = true))
        val session = session()
        val local = connect(session, syncs = true)
        for (row in local.rows()) local.page(row.key)!!.open()
        session.librarySync.value!!.run(whole = true)
        until { !session.librarySync.value!!.state.value.isWorking }
        assertTrue(session.library!!.all().isEmpty())
    }

    @Test fun picksAndTheLastArticleComeFromBothSides() = runTest {
        for (one in 1..3) service.put("g$one", Article("分享 $one", "一\n\n二\n\n三", owner = "friend", shared = true, updated = NOW - one))
        val session = session()
        val local = connect(session)
        local.pick()
        val picks = local.picks.value!!
        assertEquals(3, picks.size)
        assertEquals("最近分享给你", picks[0].reason)
        val page = local.page(picks[0].item.key)!!
        page.open()
        page.keepPlace(ReadingSection.BODY, 1)
        assertEquals(picks[0].item.key, local.resumed()?.key)
        assertEquals(listOf(picks[0].item.key), local.opened().map { it.key })
        session.disconnect()
        assertTrue(local.picks.value!!.isEmpty())
        assertNull(local.resumed())
    }
}
