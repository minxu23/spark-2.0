package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.SyncedService.Article
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The page 「云端」 and what is downloaded from it. The cases follow `CloudTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class CloudTest {
    private val root: File = Files.createTempDirectory("spark-cloud").toFile()
    private val service = SyncedService()

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.session(): MobileSession {
        val here = StandardTestDispatcher(testScheduler)
        service.base.abilities = service.base.abilities + ("library" to mapOf("version" to 1, "labels" to true, "filters" to true, "lists" to true, "brief" to false, "visits" to true, "sizes" to true))
        return MobileSession(MemoryStore(), service, backgroundScope, here, File(root, "Reading"),
                             Standalone(LocalLibrary(File(root, "Local"), here) { NOW }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() },
                                        { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { NOW + testScheduler.currentTime / 1000 }.also { it.showLibrary() }
    }

    private fun TestScope.connect(session: MobileSession): Connection {
        session.open(FakeService.link())
        session.confirmPairing("合成手机", false)
        until("connected") { session.connection.value != null }
        session.librarySync.value!!.turn(false)
        val local = session.current.value!!
        until("first list") { local.guests?.state?.value?.last != null }
        return local
    }

    private suspend fun Connection.shelf(): CloudShelf { refreshLists(); return cloud()!! }

    private fun TestScope.wait(sync: LibrarySync) = until("downloaded") { sync.downloads.value.download?.isOver == true || sync.downloads.value.problem != null }

    private fun talk(id: String, title: String, updated: Long = 100, track: String? = null) =
        service.put(id, Article(title, "讲了什么", category = "会议", source = "某大会", updated = updated, track = track))

    @Test fun whatCameTogetherStandsInOneRow() = runTest {
        talk("t1", "第一场", 300, "网络")
        talk("t2", "第二场", 200, "电力")
        service.put("one", Article("一篇论文", "正文", category = "论文", source = "某刊", updated = 250))
        service.put("report", Article("服务的报告", "引文", category = "报告"))
        service.put("given", Article("别人的", "正文", owner = "friend", shared = true))
        val session = session()
        val local = connect(session)
        val shelf = local.shelf()
        assertTrue(shelf.new.isEmpty())
        assertEquals(listOf("某大会" to 2, "" to 1), shelf.earlier.map { it.name to it.issues })
        assertEquals("网络、电力", shelf.earlier[0].about)
        assertEquals(3, shelf.count(null))
        assertEquals(1, shelf.rows(CloudBatch.Sort.ARTICLE).second.size)
        assertEquals(3, local.guests!!.tally.all)
    }

    @Test fun whatCameSinceTheLastVisitStandsApart() = runTest {
        service.visited = 150
        talk("t1", "新的一场", 300)
        talk("t2", "旧的一场", 100)
        val local = connect(session())
        until("tally") { local.guests!!.tally.new == 1 }
        val shelf = local.shelf()
        assertEquals(listOf(1), shelf.new.map { it.issues })
        assertEquals(listOf(1), shelf.earlier.map { it.issues })
    }

    @Test fun theChosenArticlesAndEpisodesComeToThePhone() = runTest {
        service.put("paper", Article("一篇论文", "正文", category = "论文", source = "某刊", size = 6))
        service.summary = "说了三件事"
        service.put("show", Article("第一期", "整理出来的话", category = "播客", source = "某节目", kind = "job", video = "abcdefghijk", link = "https://www.youtube.com/watch?v=abcdefghijk"))
        val session = session()
        val local = connect(session)
        val sync = session.librarySync.value!!
        val items = local.shelf().earlier.flatMap { it.items }
        assertEquals(2, items.size)
        sync.take(items)
        wait(sync)
        assertEquals(2, sync.downloads.value.download!!.done)
        val episode = session.library!!.whole("episode-show")!!
        assertEquals("原网页：https://www.youtube.com/watch?v=abcdefghijk\n\n## 小结\n\n说了三件事\n\n## 整理稿\n\n整理出来的话", episode.body)
        assertNotNull(session.library!!.entry("paper"))
        // Sync is off, so nothing went to the service.
        assertFalse(service.did("put", "archive", "personal_patch"))
        // Both are here now, so none of them can be chosen again.
        assertTrue(local.shelf().earlier.flatMap { it.items }.none(LibrarySync::canTake))
        sync.closeDownload()
        assertNull(sync.downloads.value.download)
    }

    @Test fun anEpisodeWithNoAddressIsKnownAgainAndBelongsToNoService() = runTest {
        service.summary = "说了三件事"
        service.put("show", Article("第一期", "整理出来的话", category = "播客", source = "某节目", kind = "job"))
        val session = session()
        val local = connect(session)
        val sync = session.librarySync.value!!
        sync.take(local.shelf().earlier.flatMap { it.items })
        wait(sync)
        val here = local.shelf().earlier.flatMap { it.items }
        assertEquals(1 to false, here.size to here.any(LibrarySync::canTake))
        assertEquals(emptySet<String>(), session.library!!.accounts(listOf("episode-show"), emptyMap()))
    }

    @Test fun whatTheServiceDoesNotGiveIsSaidAndTheRestComes() = runTest {
        service.put("gone", Article("没有了", "正文"))
        service.put("here", Article("还在", "正文"))
        val session = session()
        val local = connect(session)
        val items = local.shelf().earlier.flatMap { it.items }
        service.articles.remove("gone")
        val sync = session.librarySync.value!!
        sync.take(items)
        wait(sync)
        val download = sync.downloads.value.download!!
        assertEquals(1 to listOf("doc/gone"), download.done to download.failed)
    }

    @Test fun aDownloadWaitsForTheServiceAndGoesOn() = runTest {
        service.put("a", Article("甲", "正文"))
        val session = session()
        val local = connect(session)
        val items = local.shelf().earlier.flatMap { it.items }
        val sync = session.librarySync.value!!
        service.away = true
        sync.take(items)
        until("stands") { sync.downloads.value.problem != null }
        assertEquals("连不上服务，连上后接着下载。", sync.downloads.value.problem)
        assertTrue(File(root, "Local/Sync").listFiles()!!.any { it.name.endsWith(".downloads") })
        service.away = false
        sync.retryDownload()
        wait(sync)
        assertEquals(1, sync.downloads.value.download!!.done)
        assertFalse(File(root, "Local/Sync").listFiles()!!.any { it.name.endsWith(".downloads") })
    }
}
