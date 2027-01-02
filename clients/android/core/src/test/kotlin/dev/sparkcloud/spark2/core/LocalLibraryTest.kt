package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.nio.file.Files
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The library of this phone, through the same pages and lists that the screens use. */
@OptIn(ExperimentalCoroutinesApi::class)
class LocalLibraryTest {
    private val root: File = Files.createTempDirectory("spark-library").toFile()
    private var time = NOW
    private var read: suspend (String) -> PageReader.Page = { throw PageReader.Offline() }
    private var fit = PictureFitter {
        if (it.size < 3) PictureFitter.Answer.Tiny else PictureFitter.Answer.Picture(it, "png")
    }
    private val web = mutableMapOf<String, ByteArray>()
    private val asked = mutableListOf<String>()

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.library() = LocalLibrary(root, StandardTestDispatcher(testScheduler)) { time }

    private fun TestScope.session(library: LocalLibrary = library(), service: FakeService = FakeService()) = MobileSession(
        MemoryStore(), service, backgroundScope, StandardTestDispatcher(testScheduler), File(root, "Service"),
        Standalone(library, { read(it) }, { address, _ -> asked += address; web[address] ?: throw IOException("gone") }, fit, { _, _, _ -> throw PageReader.Offline() })) { time }

    private fun TestScope.connection(library: LocalLibrary = library()): Connection = session(library).also { it.showLibrary() }.current.value!!

    private fun key(id: String) = ShelfItem.Key(ResourceKind.DOC, id)
    private suspend fun Connection.ids(filter: ShelfFilter = ShelfFilter(), query: String = "") =
        list(filter).run { reload(query); assertNull(state.value.problem); state.value.items.map { it.id } }

    private suspend fun refused(kind: LocalLibrary.Problem.Kind, run: suspend () -> Unit) {
        try { run() } catch (problem: LocalLibrary.Problem) { return assertEquals(kind, problem.kind) }
        fail("not refused: $kind")
    }

    @Test fun summariesAndRoundupsAreNotCountedAsUnread() = runTest {
        val library = library()
        val show = "示例节目"
        suspend fun put(id: String, category: String, source: String, role: String?) {
            library.receive(MacShare.Article(id, "t", "合成资料 $id", category, source, "", "正文",
                created = 400, updated = if (role == null) 400 else 500, role = role), emptyMap(), null)
        }
        put("one", "播客", show, null)
        put("round", "播客", show, "theme")
        put("sum", "播客", show, "overview")
        val host = connection(library)
        library.rules = { listOf(FoldRule("group", "示例分组", Where(source = show))) }
        val facets = host.client.facets()
        assertEquals(1, facets.lists?.unread)
        assertEquals(ShelfFacets.Count("播客", 3, 1), facets.categories.single())
        assertEquals(ShelfFacets.Count(show, 3, 1), facets.sources.single())
        assertEquals(ShelfFacets.Count("group", 3, 1), facets.groups.single())
        val unread = ShelfFilter(list = ShelfFilter.Collected.UNREAD)
        assertEquals(listOf("one"), host.ids(unread))
        assertEquals(listOf("one"), host.ids())
        assertEquals(1, library.tallies(emptyMap(), null)[show]?.unread)
        assertEquals(listOf("one"), library.unread(setOf(show), emptyMap(), null))
        val brief = host.client.brief(100)
        assertEquals(1, brief.total)
        assertEquals(1, brief.unread)
        assertEquals(listOf("one"), brief.items.map { it.id })
        assertEquals(listOf("one"), library.picks(emptyMap(), emptySet()).map { it.item.id })

        // Meeting index and theme pages stay in All, but are not unread talks.
        put("overview", "会议", "示例大会", "overview")
        put("index", "会议", "示例大会", "index")
        put("theme", "会议", "示例大会", "theme")
        val rows = host.client.shelf().items
        assertEquals(setOf("sum", "round", "overview"), rows.filter { it.overview == true }.map { it.id }.toSet())
        assertEquals(setOf("one", "index", "theme"), host.ids().toSet())
        assertEquals(listOf("one"), host.ids(unread))
        assertEquals(0, library.tallies(emptyMap(), null)["示例大会"]?.unread)
        assertEquals(1, (library.arrivals(0, 40, emptyMap(), null).single() as Arrival.Batch).count)
    }

    @Test fun serviceRolesApplyToGuestsAndLocalCopiesOnlyWhileJoined() = runTest {
        val library = library()
        val show = "合成节目"
        library.bring(LocalLibrary.Brought("合成专题", "正文", "播客", show, 500, emptyList(), "me"), "copy", null)
        val theme = ShelfItem(ResourceKind.DOC, "theme", "合成专题", 1, 500, "播客", show, away = ShelfItem.Away.OWN, overview = true)
        val summary = theme.copy(id = "summary", title = show, number = 1)
        val episode = theme.copy(id = "episode", title = "合成单集", overview = null)
        val meld = Guests.Meld(mapOf("copy" to Guests.Twin(listOf(theme), emptyList(), null)),
            listOf(summary, episode).associate { Guests.name(it.key) to Guests.Alone(it, emptyList()) })
        val guests = Guests.Snapshot(meld, emptyMap(), true, 600)
        val client = ReadingClient(LocalLibrary.ROUTE, "local", library.transport({ emptyMap() }) { guests })
        assertEquals(1, client.facets().lists?.unread)
        assertEquals("episode", client.shelf(hideMediaSummaries = true).items.single().id)
        assertEquals(1, (library.arrivals(0, 40, emptyMap(), guests).single() as Arrival.Batch).count)
        val group = library.gathered("播客", emptyMap(), guests).single()
        assertEquals("summary", group.overview?.item?.id)
        assertEquals("copy", group.roundups.single().item.id)
        assertEquals("episode", group.talks.single().item.id)
        assertEquals("copy", library.gathered("播客", emptyMap(), null).single().talks.single().item.id)

        // A theme of a meeting with a copy here is no news either.
        library.bring(LocalLibrary.Brought("合成议题汇总", "正文", "会议", "示例大会", 500, emptyList(), "me"), "pages", null)
        val pages = theme.copy(id = "pages", title = "合成议题汇总", category = "会议", source = "示例大会")
        val both = Guests.Snapshot(Guests.Meld(mapOf("pages" to Guests.Twin(listOf(pages), emptyList(), null)), emptyMap()), emptyMap(), true, 600)
        val host = ReadingClient(LocalLibrary.ROUTE, "local", library.transport({ emptyMap() }) { both })
        assertEquals(true, host.shelf().items.single { it.id == "pages" }.overview)
    }

    @Test fun allShelfLeavesSummaryOnlyLibraryAvailableToSearchAndCategories() = runTest {
        val library = library()
        library.bring(LocalLibrary.Brought("大会总结：论坛", "正文", "会议", "", 500, emptyList(), "me"), "a", null)
        library.bring(LocalLibrary.Brought("早茶", "## 节目总结", "播客", "早茶", 499, emptyList(), "me"), "b", null)
        val host = connection(library)
        assertTrue(host.ids().isEmpty())
        assertFalse(host.shelf.state.value.hasMore)
        assertEquals(listOf("a"), host.ids(ShelfFilter(category = "会议")))
        assertEquals(listOf("b"), host.ids(query = "早茶"))
        assertTrue(host.ids().isEmpty())
        assertEquals(listOf("a", "b"), host.client.shelf().items.map { it.id })
    }

    @Test fun allShelfSkipsMediaSummariesBeforePaging() = runTest {
        val library = library()
        suspend fun put(id: String, title: String, category: String, body: String, updated: Long) {
            library.bring(LocalLibrary.Brought(title, body, category, "论坛", updated, emptyList(), "me"), id, null)
        }
        put("show", "论坛", "播客", "## 节目总结", 500)
        put("meeting", "大会总结 论坛", "会议", "大会内容", 499)
        put("episode", "论坛 12 期", "播客", "## 节目总结", 498)
        put("talk", "讨论总结", "会议", "发言", 497)
        put("clip", "大会总结", "剪藏", "文章", 496)
        repeat(98) { put("doc$it", "论文 $it", "论文", "正文", it.toLong() + 1) }
        val host = connection(library)
        val first = host.ids()
        assertEquals(100, first.size)
        assertEquals(listOf("episode", "talk", "clip"), first.take(3))
        host.shelf.loadMore()
        assertEquals(first + "doc0", host.shelf.state.value.items.map { it.id })
        assertNull(host.shelf.state.value.next)
        assertEquals(setOf("show", "episode"), host.ids(ShelfFilter(category = "播客")).toSet())
        assertEquals(setOf("meeting", "talk"), host.ids(ShelfFilter(category = "会议")).toSet())
        assertEquals(setOf("meeting", "clip"), host.ids(query = "大会总结").toSet())
    }

    @Test fun paperCountsIgnoreFormatButKeepTheSourceAndExcludeOtherCategories() = runTest {
        val library = library()
        val pdf = NamedFile("first.PDF", "%PDF-1.4 sample".toByteArray())
        library.collect(Clip("带附件论文", files = listOf(pdf)))
        library.bring(LocalLibrary.Brought("文字论文", "文字", "论文", "甲", 800, emptyList(), "me"), "text", null)
        library.bring(LocalLibrary.Brought("普通文章", "正文", "剪藏", "甲", 900, emptyList(), "me"), "clip", null)
        val host = connection(library)
        val papers = ShelfFilter(category = "论文", paperFormat = ShelfFilter.PaperFormat.TEXT)
        assertEquals(2 to 1, host.paperCounts(papers))
        assertEquals(1 to 0, host.paperCounts(papers.copy(source = "甲")))
        assertEquals(1, host.ids(papers).size)
        assertEquals(1, host.ids(papers.copy(paperFormat = ShelfFilter.PaperFormat.PDF)).size)
    }

    @Test fun paperCountsUseTheDisplayedGuestVersion() = runTest {
        val library = library()
        val row = ShelfItem(ResourceKind.DOC, "visitor", "访客论文", 1, 800,
            category = "论文", pdfName = "visitor.pdf", away = ShelfItem.Away.OWN)
        val meld = Guests.Meld(guests = mapOf(Guests.name(row.key) to Guests.Alone(row, emptyList())))
        val guests = Guests.Snapshot(meld, emptyMap(), true, 800)
        val scope = ShelfFilter(category = "论文")
        assertEquals(1 to 1, library.paperCounts(scope, emptyMap(), guests))
        assertEquals(1, library.browsingOptions(emptyMap(), guests, scope.copy(paperFormat = ShelfFilter.PaperFormat.PDF)).count)
        assertEquals(0 to 0, library.paperCounts(scope, emptyMap(), null))
    }

    @Test fun independentPdfRetainsOriginalWhenRenamed() = runTest {
        val library = library()
        val pdf = NamedFile("source.pdf", "%PDF-1.4\nfirst".toByteArray())
        val rename = NamedFile("renamed.pdf", pdf.data)
        val id = library.collect(Clip("资料原文", files = listOf(pdf)))
        assertEquals(id, library.existingPaper(rename)?.id)
        assertEquals("source.pdf", library.existingPaper(rename)?.pdfName)
        assertEquals(id, library.collect(Clip("另一标题", files = listOf(rename))))
        assertEquals("资料原文", library.item(id)?.title)
        refused(LocalLibrary.Problem.Kind.DUPLICATE) {
            library.collect(Clip("资料原文", remark = "这段备注不能丢", files = listOf(rename)))
        }
        val other = NamedFile("source.pdf", "%PDF-1.4\nsecond".toByteArray())
        assertNull(library.existingPaper(other))
        assertTrue(id != library.collect(Clip("另一份", files = listOf(other))))
        assertNull(library.existingPaper(NamedFile("empty.pdf", byteArrayOf())))
    }

    @Test fun aPictureThatWasTakenOutDoesNotComeInAgain() = runTest {
        val library = library()
        val data = "合成图片".toByteArray()
        val digest = fingerprint(data)
        val id = library.collect(Clip("甲", text = "![](attachments/a.png)\n\n正文", files = listOf(NamedFile("a.png", data))), keepBody = true)
        val removed = library.removePicture(id, "attachments/a.png")!!
        assertEquals(setOf(digest), library.removedPictures.known())

        val next = library.collect(Clip("乙", "https://news.example/b", "![](图片-1.png)\n\n正文",
            files = listOf(NamedFile("图片-1.png", data)), placedPictures = setOf("图片-1.png")))
        assertTrue(library.entry(next)!!.files.isEmpty())
        assertFalse("图片-1.png" in library.content(next).body)
        assertTrue("正文" in library.content(next).body)

        val shared = library.collect(Clip("丙", files = listOf(NamedFile("分享.png", data))))
        assertArrayEquals(data, library.file(shared, "分享.png"))
        assertTrue("![[分享.png]]" in library.content(shared).body)
        val again = library.removePicture(shared, "分享.png")!!
        assertTrue(library.restorePicture(again))
        assertEquals(setOf(digest), library.removedPictures.known())
        assertTrue(library.restorePicture(removed))
        assertTrue(library.removedPictures.known().isEmpty())
        library.removedPictures.keepMac(listOf(digest))
        assertEquals(setOf(digest), library.removedPictures.known())
    }

    @Test fun undoForgetsOnlyTheNewWebAddress() = runTest {
        val library = library()
        val address = "https://images.example/banner.png?a=1&b=2"
        val encoded = "https://images.example/%62anner.png?a=1&amp;b=2"
        val original = "正文\n\n![]($encoded)"
        val digest = fingerprint("另一张图".toByteArray())
        library.removedPictures.add(digest)
        val first = library.collect(Clip("甲", text = original))
        val second = library.collect(Clip("乙", text = original))
        val removed = library.removePicture(first, encoded)!!
        assertEquals(setOf(digest, address), library.removedPictures.known())
        assertTrue(PictureRemoval.references(library.content(first).body).isEmpty())
        val again = library.removePicture(second, address)!!
        assertTrue(library.restorePicture(again))
        assertEquals(setOf(digest, address), library.removedPictures.known())
        assertTrue(library.restorePicture(removed))
        assertEquals(original, library.content(first).body)
        assertEquals(setOf(digest), library.removedPictures.known())
    }

    @Test fun subscriptionPicturesAreFilteredOnArrivalAndWhenThePageIsRead() = runTest {
        val library = library()
        val feed = Feed("F", "合成订阅", "信息", address = "https://news.example/feed", added = NOW, start = 5)
        library.removedPictures.keepMac(listOf("https://images.example/banner.png?a=1&b=2"))
        val ad = "https://ad.${AdPictures.networks.first()}/x.gif"
        val text = "开头。\n\n![](https://images.example/banner.png?a=1&amp;b=2)\n\n" +
            "[![]($ad)](https://news.example/buy)\n\n![](https://images.example/chart.png)"
        val expected = "开头。\n\n![](https://images.example/chart.png)"
        val whole = library.take(FeedItem("甲", text = text), feed, NOW)!!
        assertEquals(expected, library.content(whole).body)

        val link = "https://news.example/story"
        val partial = library.accept(FeedItem("乙", link, text, isWhole = false), feed, NOW)!!.id
        library.missed(partial, "未读到")
        val fallback = library.content(partial).body
        assertTrue(fallback.endsWith(expected))
        assertFalse("banner.png" in fallback || ad in fallback)
        library.tryAgain(partial)
        library.arrived(partial, "乙", "全文。\n\n$text")
        val body = library.content(partial).body
        assertTrue(body.endsWith("全文。\n\n$expected"))
        assertFalse("banner.png" in body || ad in body)
    }

    @Test fun manualCollectionNeverRequestsARemovedAddress() = runTest {
        val library = library()
        val kept = "https://images.example/chart.png"
        library.removedPictures.add("https://images.example/banner.png?a=1&b=2")
        web[kept] = byteArrayOf(1, 2, 3)
        read = { PageReader.Page("合成页", "正文\n\n![](https://images.example/banner.png?a=1&amp;b=2)\n\n![图表]($kept)") }
        val connection = connection(library)
        val id = connection.collect(Clip("合成页", "https://news.example/story"))
        connection.clipper!!.settled()
        assertEquals(listOf(kept), asked)
        val body = library.content(id).body
        assertFalse("banner.png" in body)
        assertTrue("![图表]" in body)
        assertEquals(1, library.entry(id)!!.files.size)
    }

    @Test fun anUnwritableListDoesNotPreventRemovalOrUndo() = runTest {
        val library = library()
        val file = NamedFile("图.png", byteArrayOf(1, 2))
        val id = library.collect(Clip("合成图文", files = listOf(file)))
        File(root, ".removed-pictures.json").mkdir()
        val removed = library.removePicture(id, file.name)!!
        assertTrue(library.entry(id)!!.files.isEmpty())
        assertTrue(library.restorePicture(removed))
        assertArrayEquals(file.data, library.file(id, file.name))
    }

    @Test fun newPagesCompareBothOriginalAndFittedPictures() = runTest {
        val library = library()
        val first = "https://a.example/first.png"
        val second = "https://a.example/second.png"
        val third = "https://a.example/third.png"
        web[first] = byteArrayOf(1, 2, 3)
        web[second] = byteArrayOf(4, 5, 6)
        web[third] = byteArrayOf(7, 8, 9)
        fit = PictureFitter { PictureFitter.Answer.Picture(it.copyOf(2), "png") }
        library.removedPictures.add(fingerprint(web.getValue(first)))
        library.removedPictures.keepMac(listOf(fingerprint(byteArrayOf(4, 5))))
        read = { PageReader.Page("合成页", "正文\n\n![甲]($first)\n\n![乙]($second)\n\n![丙]($third)") }
        val connection = connection(library)
        val id = connection.collect(Clip("合成页", "https://a.example/story"))
        connection.clipper!!.settled()
        val body = library.content(id).body
        assertFalse("甲" in body || "乙" in body)
        assertTrue("![丙]" in body)
        assertArrayEquals(byteArrayOf(7, 8), library.file(id, library.entry(id)!!.files.single().name))

        val existing = PagePictures({ _, _ -> web.getValue(first) }, fit)
            .take("![]($first)", emptyList(), isNew = false, unwanted = library.removedPictures.known())
        assertArrayEquals(byteArrayOf(1, 2), existing.files.single().data)
    }

    @Test fun cleaningLeavesBothListsAndOnlyTheNewestLocalDigestsStay() = runTest {
        val library = library()
        val previous = (1..2000).map { fingerprint(it.toString().toByteArray()) }
        File(root, ".removed-pictures.json").writeText(previous.joinToString(",", "[", "]") { "\"$it\"" })
        val latest = fingerprint("新图".toByteArray())
        library.removedPictures.add(latest)
        library.removedPictures.keepMac(listOf(previous.first()))
        library.clean(emptyList(), remains = true)
        assertEquals(previous.toSet() + latest, library.removedPictures.known())
        library.removedPictures.keepMac(emptyList())
        assertEquals(previous.drop(1).toSet() + latest, library.removedPictures.known())
    }

    @Test fun removingAndRestoringAPictureKeepsTheOriginalFilesAndMetadata() = runTest {
        val library = library()
        val files = listOf(NamedFile("图.png", byteArrayOf(1, 2)), NamedFile("b.png", byteArrayOf(3)))
        val body = "第一段。\n\n[![](attachments/%E5%9B%BE.png)](next)\n\n第二段。\n\n![[b.png]]"
        val id = library.collect(Clip("合成图文", text = body, files = files), keepBody = true)
        val original = library.entry(id)!!
        time += 60
        val removed = library.removePicture(id, "attachments/图.png")!!
        assertTrue(library.isHeldBack(id))
        assertEquals("第一段。\n\n第二段。\n\n![[b.png]]", library.content(id).body)
        assertEquals(original.copy(rev = 2, files = original.files.drop(1), isEdited = true), library.entry(id))
        assertTrue(library.restorePicture(removed))
        assertFalse(library.isHeldBack(id))
        assertEquals(original.copy(rev = 3, isEdited = true), library.entry(id))
        assertEquals(body, library.content(id).body)
        assertArrayEquals(files.first().data, library.file(id, "图.png"))
    }

    @Test fun removingAPictureKeepsTheSummaryAndTranslation() = runTest {
        val library = library()
        val id = library.collect(Clip("合成双语文章", text = "A sample sentence.\n\n> 合成译文。\n\n![](a.png)\n\n末段。"))
        val entry = library.finish(id, "合成摘要。", "简述", "合成模型")!!
        val before = library.content(id).body
        val removed = library.removePicture(id, "a.png")!!
        val after = library.content(id).body
        assertEquals(before.replace("![](a.png)\n\n", ""), after)
        assertTrue("> 合成译文。" in after)
        assertEquals("合成摘要。", LocalLibrary.parts(after, File(root, "Documents/$id")).made)
        assertEquals(entry.copy(rev = entry.rev + 1, isEdited = true), library.entry(id))
        assertTrue(library.restorePicture(removed))
        assertEquals(before, library.content(id).body)
    }

    @Test fun aPlainLinkKeepsTheFileAndLaterEditingPreventsUndo() = runTest {
        val library = library()
        val body = "![[图.png]]\n\n进度 50%，[原图](attachments/%E5%9B%BE.png)"
        val file = NamedFile("图.png", byteArrayOf(4, 5))
        val id = library.collect(Clip("合成链接", text = body, files = listOf(file)), keepBody = true)
        val removed = library.removePicture(id, file.name)!!
        assertArrayEquals(file.data, library.file(id, file.name))
        assertTrue(library.restorePicture(removed))
        assertEquals(body, library.content(id).body)
        val page = connection(library).page(key(id))!!
        page.open()
        page.removePicture(file.name)
        library.save(id, library.content(id).rev, "合成链接", "后来写下的文字。")
        page.restorePicture()
        assertEquals("这篇之后又改过，不能撤销。", page.pictureNotice.value?.problem)
        assertEquals("后来写下的文字。", library.content(id).body)
        assertFalse(library.isHeldBack(id))
    }

    @Test fun failedPictureWritesKeepThePreviousUndo() = runTest {
        val library = library()
        val body = "正文。\n\n![](a.png)\n\n![](b.png)"
        val id = library.collect(Clip("合成插图", text = body))
        val page = connection(library).page(key(id))!!
        page.open()
        page.removePicture("a.png")
        val blocked = File(root, "Documents/$id/body-${library.content(id).rev + 1}.md")
        assertTrue(blocked.mkdir())
        page.removePicture("b.png")
        assertEquals("图片没有删掉，请检查剩余空间后重试。", page.pictureNotice.value?.problem)
        page.restorePicture()
        assertEquals("没有撤销成功，请重试。", page.pictureNotice.value?.problem)
        assertTrue(page.pictureNotice.value!!.canUndo)
        assertTrue(blocked.delete())
        page.restorePicture()
        assertEquals(body, library.content(id).body)
        assertNull(page.pictureNotice.value)
    }

    @Test fun highlightsFollowRepeatedParagraphsAndFootnotesInBothDirections() = runTest {
        val library = library()
        val body = "重复段落。\n\n![](a.png)\n\n重复段落。\n\n[^1]: 合成脚注"
        val id = library.collect(Clip("合成段落", text = body))
        val page = connection(library).page(key(id))!!
        page.open()
        val mark = page.highlight(listOf(2), 0, 2)!!
        val note = page.highlight(listOf(3), 0, 2)!!
        fun checkPlaces(index: Int) {
            val state = page.state.value
            assertEquals(listOf(index), state.spots.getValue(mark).path)
            assertEquals(listOf(index + 1), state.spots.getValue(note).path)
            assertEquals(index, state.highlights.single { it.id == mark }.paragraph)
            assertEquals(index + 1, state.highlights.single { it.id == note }.paragraph)
            assertEquals("合成脚注", state.footnote("1"))
        }
        page.removePicture("a.png")
        checkPlaces(1)
        page.restorePicture()
        checkPlaces(2)
        page.removePicture("a.png")
        page.leave()
        assertFalse(library.isHeldBack(id))
        assertNull(page.pictureNotice.value)
    }

    @Test fun onlyWhatNothingUsesCanBeTidiedAway() = runTest {
        val library = library()
        val connection = connection(library)
        fun file(name: String, size: Int) = NamedFile(name, ByteArray(size) { size.toByte() })
        val id = connection.collect(Clip("文章", text = "正文", files = listOf(file("图 1.png", 10), file("b.png", 20), file("spare.png", 30), file("论文.pdf", 40))))
        val other = connection.collect(Clip("另一篇", text = "正文", files = listOf(file("x.png", 50))))
        assertEquals(0, connection.unused()!!.pictures.size)
        // The person takes the pictures out of the texts.
        library.save(id, 1, "文章", "![](attachments/%E5%9B%BE%201.png) 和 `b.PNG`")
        library.save(other, 1, "另一篇", "正文")
        // Left by a change that never ended.
        val folder = File(root, "Documents/$id")
        File(folder, "body-99.md").writeText("旧的")
        File(folder, "files/" + "a".repeat(64)).writeBytes(ByteArray(7))
        val found = connection.unused()!!
        assertEquals(listOf("x.png" to true, "spare.png" to true), found.pictures.map { it.name to it.isRecent })
        assertEquals(2, found.remains)
        time += 90_000
        assertEquals(listOf(false, false), connection.unused()!!.pictures.map { it.isRecent })
        // One of them gets used again before the person has decided.
        library.save(other, 2, "另一篇", "正文 ![](attachments/x.png)")
        val (freed, words) = connection.clean(found.pictures, remains = true)
        assertEquals(30L + 7 + "旧的".toByteArray().size, freed)
        assertTrue(words!!.contains("1张"))
        val entry = library.entry(id)!!
        assertEquals(listOf("图 1.png", "b.png", "论文.pdf"), entry.files.map { it.name })
        assertEquals(3, entry.rev)
        assertEquals(setOf("entry.json", "body-3.md", "files"), folder.list()!!.toSet())
        assertEquals(3, File(folder, "files").list()!!.size)
        assertEquals(0, connection.unused()!!.let { it.pictures.size + it.remains })
    }

    @Test fun aNoteIsStoredReadAndFoundAgain() = runTest {
        val first = connection()
        val id = first.collect(Clip("想法", text = "第一段\n\n第二段 Hello"), later = true)
        first.store.flush()
        // As after a new start.
        val again = connection()
        assertEquals(listOf(id), again.ids())
        assertEquals(listOf(id), again.ids(query = "ｈｅｌｌｏ"))
        assertEquals(emptyList<String>(), again.ids(query = "没有"))
        assertEquals(listOf(id), again.ids(ShelfFilter(list = ShelfFilter.Collected.LATER)))
        val page = again.page(key(id))!!
        page.open()
        assertEquals("第一段\n\n第二段 Hello", page.state.value.document?.body)
        again.ids()
        assertEquals("随手记", again.list(ShelfFilter()).state.value.items.single().category)
        assertFalse(File(root, "Documents").listFiles()!!.any { it.name.startsWith(".") })
    }

    @Test fun theSameItemIsStoredOnceAndAChangedOneBesideIt() = runTest {
        val library = library()
        val id = library.collect(Clip("甲", text = "一", id = "item"))
        assertEquals(id, library.collect(Clip("甲", text = "一", id = "item")))
        val other = library.collect(Clip("甲", text = "二", id = "item"))
        assertNotEquals(id, other)
        assertEquals(other, library.collect(Clip("甲", text = "二", id = "item")))
        assertEquals(2, library.size().count)
    }

    @Test fun limitsAndNames() = runTest {
        val library = library()
        refused(LocalLibrary.Problem.Kind.EMPTY) { library.collect(Clip("空", text = " \n")) }
        refused(LocalLibrary.Problem.Kind.TOO_LARGE) { library.collect(Clip("大", files = listOf(NamedFile("a", ByteArray(LocalLibrary.MOST_BYTES + 1))))) }
        refused(LocalLibrary.Problem.Kind.TOO_MANY) { library.collect(Clip("多", files = List(33) { NamedFile("a", ByteArray(1)) })) }
        assertEquals(listOf("etcpasswd", "图.png", "图2.png", "文件"), LocalLibrary.safeNames(listOf("../etc/passwd", "图.png", "图.png", "..")))
        val connection = connection(library)
        val id = connection.collect(Clip("图", files = listOf(NamedFile("../图.png", byteArrayOf(1, 2, 3)))))
        val page = connection.page(key(id))!!
        page.open()
        page.loadPictures()
        assertArrayEquals(byteArrayOf(1, 2, 3), page.state.value.files["图.png"])
    }

    @Test fun aPageIsReadWithItsPictures() = runTest {
        web["https://a.example/1.png"] = byteArrayOf(1, 2, 3)
        web["https://a.example/dot.png"] = byteArrayOf(1)
        read = { PageReader.Page("真正的标题", "开头\n\n- ![甲](<https://a.example/1.png>)\n\n![](<https://a.example/dot.png>)\n\n![家](<https://192.168.1.1/x.png>)\n\n中间 ![甲](<https://a.example/1.png>) 图") }
        val connection = connection()
        val id = connection.collect(Clip("a.example", "https://a.example/story", remark = "为什么存"))
        val page = connection.page(key(id))!!
        page.open()
        until("text") { connection.clipper!!.states.value[id]?.step == Clipper.State.Step.READY && page.state.value.document?.rev == 2 }
        val body = page.state.value.document!!.body
        assertEquals("真正的标题", page.state.value.document!!.title)
        assertEquals("为什么存\n\n原网页：https://a.example/story\n\n开头\n\n![甲](<图片-1.png>)\n\n\n\n![家](<https://192.168.1.1/x.png>)\n\n中间  图\n\n![甲](<图片-1.png>)", body)
        assertEquals("https://a.example/story", page.state.value.original)
        // One picture lies at home, and nobody is asked for it by the loader of the app.
        assertNull(WebAddress.encrypted("https://192.168.1.1/x.png"))
        assertEquals("有1张图片没有取到，可以在浏览器里看。", connection.clipper!!.states.value[id]!!.pictures)
        connection.ids()
        assertEquals("为什么存 开头 中间  图", connection.list(ShelfFilter()).state.value.items.single().summary)

        web["https://192.168.1.1/x.png"] = byteArrayOf(4, 5, 6)
        connection.clipper!!.fetchPictures(id)
        assertTrue("![家](<图片-2.png>)" in page.state.value.document!!.body)
    }

    @Test fun missingPicturesRetryOnceAndManualDownloadStillWorks() = runTest {
        val library = library()
        val url = "https://a.example/image.png"
        val body = "合成正文\n\n![示例](<$url>)"
        val id = library.collect(Clip("测试剪藏", "https://a.example/item", body), keepBody = true)
        val connection = connection(library)
        val page = connection.page(key(id))!!
        page.open()
        assertTrue(page.hasWebPictures)
        val clipper = connection.clipper!!
        clipper.completePictures(id)
        assertEquals(listOf(url), asked)
        assertEquals(body, library.content(id).body)
        assertNull(clipper.states.value[id]?.pictures)
        web[url] = byteArrayOf(1, 2, 3)
        clipper.completePictures(id)
        assertEquals(listOf(url), asked)
        clipper.fetchPictures(id)
        assertEquals("合成正文\n\n![示例](<图片-1.png>)", library.content(id).body)
        assertFalse(page.hasWebPictures)
    }

    @Test fun automaticPicturesWaitForDraftWithoutUsingUpTheRetry() = runTest {
        val library = library()
        val url = "https://a.example/image.png"
        val body = "![示例](<$url>)"
        web[url] = byteArrayOf(1, 2, 3)
        val id = library.collect(Clip("合成剪藏", "https://a.example/item", body), keepBody = true)
        val connection = connection(library)
        val editor = connection.editor(id)!!
        editor.open()
        editor.change(body = "未保存的修改")
        assertTrue(editor.keep())

        val clipper = connection.clipper!!
        clipper.completePictures(id)
        assertTrue(asked.isEmpty())
        assertEquals(body, library.content(id).body)

        editor.discard()
        clipper.completePictures(id)
        assertEquals(listOf(url), asked)
        assertEquals("![示例](<图片-1.png>)", library.content(id).body)
    }

    @Test fun onlyOwnClipsCompletePicturesAutomatically() = runTest {
        val library = library()
        val url = "https://a.example/image.png"
        val body = "![示例](<$url>)"
        web[url] = byteArrayOf(1, 2, 3)
        val note = library.collect(Clip("本机笔记", text = body), keepBody = true)
        library.bring(LocalLibrary.Brought("导入剪藏", body, "剪藏", "", 100, emptyList(), "other"), "imported", null)
        val subscribed = "subscribed"
        library.make(LocalLibrary.Entry(id = subscribed, title = "订阅条目", rev = 1, created = 100, updated = 100, category = "剪藏", feed = "test"), body)
        val own = library.collect(Clip("本机剪藏", "https://a.example/item", body), keepBody = true)
        val clipper = connection(library).clipper!!
        for (id in listOf(note, "imported", subscribed)) clipper.completePictures(id)
        assertTrue(asked.isEmpty())
        clipper.completePictures(own)
        assertEquals(listOf(url), asked)
        assertEquals("![示例](<图片-1.png>)", library.content(own).body)
    }

    @Test fun whoWroteAPageStandsAboveIt() = runTest {
        val day = ArticleFacts.moment("2026-03-04")
        read = { PageReader.Page("题", "正文", ArticleFacts(ArticleFacts.name(" 甲  ·  乙 "), day)) }
        val connection = connection()
        val id = connection.collect(Clip("a.example", "https://a.example/story"))
        val page = connection.page(key(id))!!
        page.open()
        until("text") { page.state.value.document?.rev == 2 }
        assertEquals("发表于：2026-03-04 · 作者：甲 乙\n\n原网页：https://a.example/story\n\n正文", page.state.value.document!!.body)
        assertEquals(ArticleFacts("甲 乙", day), page.state.value.facts)
        assertEquals("https://a.example/story", page.state.value.original)
        connection.ids()
        assertEquals("正文", connection.list(ShelfFilter()).state.value.items.single().summary)
        assertEquals(ArticleFacts("Ann", null, 3723), ArticleFacts.of("---\nauthor: \"Ann\"\n时长：1:02:03\n---\n"))
        assertEquals("1:02:03", ArticleFacts.duration(3723))
        assertNull(ArticleFacts.name("https://a.example/ann"))
        assertNull(ArticleFacts.moment("2026-13-04"))
    }

    @Test fun withoutANetworkPagesWaitAndARefusalIsShown() = runTest {
        val connection = connection()
        val one = connection.collect(Clip("甲", "https://a.example/1"))
        val two = connection.collect(Clip("乙", "https://a.example/2"))
        until("offline") { connection.clipper!!.states.value.values.any { it.step == Clipper.State.Step.WAITING } }
        read = { if (it.endsWith("1")) throw PageReader.Refused("需要登录。") else PageReader.Page("乙页", "正文") }
        connection.clipper!!.run()
        until("both") { connection.clipper!!.states.value[one]?.step == Clipper.State.Step.FAILED && connection.clipper!!.states.value[two]?.step == Clipper.State.Step.READY }
        connection.ids()
        val rows = connection.list(ShelfFilter()).state.value.items.associateBy { it.id }
        assertEquals("没有取到正文：需要登录。", rows.getValue(one).summary)
        // The person named it, so the title of the page does not take its place.
        assertEquals("乙", rows.getValue(two).title)

        read = { PageReader.Page("甲页", "终于") }
        connection.clipper!!.retry(one)
        until("again") { connection.clipper!!.states.value[one]?.step == Clipper.State.Step.READY }
        assertTrue(library().content(one).body.endsWith("终于"))
    }

    @Test fun aPageThatArrivesDuringEditingIsNotOverwritten() = runTest {
        val gate = CompletableDeferred<Unit>()
        read = { gate.await(); PageReader.Page("页", "网页正文") }
        val connection = connection()
        val id = connection.collect(Clip("甲", "https://a.example/1"))
        val editor = connection.editor(id)!!
        editor.open()
        editor.change(body = "我改的")
        gate.complete(Unit)
        until("arrived") { connection.clipper!!.states.value[id]?.step == Clipper.State.Step.READY }
        editor.save()
        assertTrue(editor.state.value.conflict)
        editor.saveCopy()
        val copy = editor.state.value.saved!!
        assertNotEquals(id, copy)
        assertEquals("我改的", library().content(copy).body)
        assertTrue(library().content(id).body.endsWith("网页正文"))
    }

    @Test fun renameKeepsTheArticleInItsPlaceAndPreservesItsSummary() = runTest {
        val library = library()
        val original = "旧正文\r\n\r\n第二段"
        val entry = LocalLibrary.Entry(id = "older", title = "甲", rev = 1, created = time,
            updated = time, summary = "已有摘要")
        library.make(entry, original)
        val connection = connection(library)
        time += 60
        val newer = connection.collect(Clip("乙", text = "新文章"))
        assertEquals(listOf(newer, entry.id), connection.ids())

        time += 60
        val editor = connection.editor(entry.id)!!.apply { open() }
        editor.change(title = "新标题", body = SparkText.normalizeLineEndings(original))
        editor.save()
        assertEquals(entry.id, editor.state.value.saved)
        val reopened = library()
        val renamed = reopened.entry(entry.id)!!
        assertEquals(2, renamed.rev)
        assertEquals("新标题", renamed.title)
        assertEquals(entry.updated, renamed.updated)
        assertEquals(entry.summary, renamed.summary)
        assertEquals(original, reopened.content(entry.id).body)
        assertEquals(listOf(newer, entry.id), connection.ids())
        assertEquals(2, reopened.save(entry.id, entry.rev, renamed.title, original))
        refused(LocalLibrary.Problem.Kind.CHANGED) {
            reopened.save(entry.id, entry.rev, "过时标题", original)
        }

        time += 60
        assertEquals(3, reopened.save(entry.id, renamed.rev, renamed.title, "改写后的正文。"))
        val edited = reopened.entry(entry.id)!!
        assertEquals(time, edited.updated)
        assertEquals("改写后的正文。", edited.summary)
        assertEquals(listOf(entry.id, newer), connection(reopened).ids())
    }

    @Test fun unsavedWordsSurviveANewStart() = runTest {
        val connection = connection()
        val id = connection.collect(Clip("甲", text = "原文"))
        connection.editor(id)!!.run { open(); change(body = "改到一半"); assertTrue(keep()) }
        val again = connection().editor(id)!!
        again.open()
        assertTrue(again.state.value.resumed)
        assertEquals("改到一半", again.state.value.body)
        again.save()
        assertEquals(id, again.state.value.saved)
        val last = connection().editor(id)!!.apply { open() }
        assertFalse(last.state.value.resumed)
        assertEquals("改到一半", last.state.value.body)
        last.change(title = " ")
        last.save()
        assertEquals("请先写标题。", last.state.value.problem)
    }

    @Test fun theTrashKeepsNotesUntilAnArticleIsDeletedForGood() = runTest {
        val connection = connection()
        val id = connection.collect(Clip("甲", text = "一二三四"))
        connection.ids()
        val page = connection.page(key(id))!!
        page.open()
        val mark = page.highlight(listOf(0), 1, 3)!!
        page.setNote(mark, "记下")
        assertFalse(library().delete(id))
        assertNull(connection.setArchived(id, true))
        assertEquals(emptyList<String>(), connection.ids())
        assertEquals(listOf(id), connection.trash().map { it.id })
        assertNull(connection.setArchived(id, false))
        assertEquals(listOf(id), connection.ids())
        assertEquals("记下", connection.store.record(key(id)).highlights.single().note)
        connection.setArchived(id, true)
        assertNull(connection.deleteForever(id))
        assertFalse(connection.store.record(key(id)).hasNotes)
        assertEquals(0, connection.trash().size)
        assertTrue(File(root, "Documents").listFiles()!!.isEmpty())
    }

    @Test fun listsFacetsAndTheBriefFollowTheReadingState() = runTest {
        val connection = connection()
        val one = connection.collect(Clip("甲", text = "一"))
        time += 1
        val two = connection.collect(Clip("乙", "https://b.example/2", text = "摘下的话"))
        connection.facets.load()
        connection.set(ReadingFlag.STARRED, true, key(one))
        connection.set(ReadingFlag.READ, true, key(two))
        connection.facets.load()
        val facets = connection.facets.state.value.value!!
        assertEquals(listOf(ShelfFacets.Count("随手记", 1, 1), ShelfFacets.Count("剪藏", 1, 0)), facets.categories)
        assertEquals(listOf(ShelfFacets.Count("b.example", 1, 0)), facets.sources)
        assertEquals(ShelfFacets.Lists(1, 0, 1, 0), facets.lists)
        assertEquals(listOf(one), connection.ids(ShelfFilter(list = ShelfFilter.Collected.STARRED)))
        assertEquals(listOf(one), connection.ids(ShelfFilter(list = ShelfFilter.Collected.UNREAD)))
        assertEquals(listOf(two), connection.ids(ShelfFilter(category = "剪藏")))
        assertEquals(listOf(two), connection.ids(ShelfFilter(source = "b.example")))
        val brief = connection.client.brief(0)
        assertEquals(listOf(one) to 2, brief.items.map { it.id } to brief.total)
    }

    @Test fun longListsComeInPagesAndSearchLooksIntoNotes() = runTest {
        val library = library()
        repeat(205) { library.collect(Clip("第${it}篇", text = "正文 $it", id = "n%03d".format(it))) }
        val connection = connection(library)
        val list = connection.list(ShelfFilter())
        list.reload()
        assertEquals(100, list.state.value.items.size)
        list.loadMore(); list.loadMore()
        assertEquals(205, list.state.value.items.map { it.id }.toSet().size)
        assertFalse(list.state.value.hasMore)
        // A new article does not send the person back to the first page.
        time += 5
        connection.collect(Clip("新", text = "新"))
        assertTrue(list.state.value.items.size >= 205)
        val page = connection.page(key("n007"))!!
        page.open()
        page.setReflection("独特的想法")
        assertEquals(listOf("n007"), connection.ids(query = "独特"))
        assertEquals("独特的想法", list.state.value.hits.values.single().excerpt)
    }

    @Test fun oneDamagedArticleHidesNoOther() = runTest {
        val library = library()
        val good = library.collect(Clip("好", text = "一"))
        val bad = library.collect(Clip("坏", text = "二"))
        val lost = library.collect(Clip("缺", text = "三"))
        File(root, "Documents/$bad/entry.json").writeText("{")
        File(root, "Documents/$lost/body-1.md").delete()
        File(root, "Documents/.new-x").mkdirs()
        val fresh = library()
        val connection = connection(fresh)
        assertEquals(setOf(good, lost), connection.ids().toSet())
        assertEquals(listOf(good), connection.ids(query = "一"))
        assertEquals(1, fresh.damaged)
        val page = connection.page(key(lost))!!
        page.open()
        assertEquals("这一篇在这台设备上的文件不完整。", page.state.value.problem)
        // It stays as it is, for a Spark that can read it.
        assertTrue(File(root, "Documents/$bad/entry.json").exists())
    }

    @Test fun aServiceAndTheLibraryStandBesideEachOther() = runTest {
        val service = FakeService()
        val session = session(service = service)
        session.showLibrary()
        val id = session.current.value!!.collect(Clip("自己的", text = "一"))
        service.state = "allowed"
        session.pair()
        until("connected") { session.connection.value != null }
        // The library stays on the screen, and shows what the service has too.
        val local = session.current.value!!
        assertTrue(local.isLocal && local.guests != null)
        assertFalse(session.connection.value!!.page(item("a")).canNote)
        assertEquals(listOf(id), local.ids())
        session.disconnect().join()
        assertNull(local.guests)
        assertEquals(listOf(id), session.current.value!!.ids())
        // The next start opens the library again.
        val next = session()
        next.resume()
        assertTrue(next.current.value!!.isLocal)
    }

    @Test fun aPageThatIsThereAlreadyIsNamed() = runTest {
        val connection = connection()
        connection.collect(Clip("甲", "https://example.com/a", text = "摘录"))
        assertEquals("甲", connection.known("http://example.com/a?utm_medium=y")?.title)
        assertNull(connection.known("https://example.com/b"))
        assertNotNull(connection.size())
    }

    @Test fun aWeakNetworkIsAskedAgainBeforeAPageCountsAsLost() = runTest {
        read = { throw IOException("timeout") }
        val connection = connection()
        val id = connection.collect(Clip("甲", "https://a.example/1"))
        val clipper = connection.clipper!!
        for (round in 1..2) {
            until("round $round") { clipper.states.value[id]?.step == Clipper.State.Step.WAITING }
            testScheduler.advanceUntilIdle()
            assertEquals(Clipper.State.Step.WAITING, clipper.states.value[id]?.step)
            clipper.run()
        }
        until("lost") { clipper.states.value[id]?.step == Clipper.State.Step.FAILED }
    }

    @Test fun aShareBeforeTheAppOpensLeavesTheLibraryOpen() = runTest {
        session().showLibrary()
        val session = session()
        session.openLibrary()!!.collect(Clip("分享", text = "正文"))
        assertNull(session.current.value)
        session.resume()
        assertTrue(session.current.value!!.isLocal)
    }

    @Test fun listsOfChoicesKnowThatTheyAreOld() = runTest {
        val connection = connection()
        val one = connection.collect(Clip("甲", text = "一"))
        val starred = connection.list(ShelfFilter(list = ShelfFilter.Collected.STARRED))
        starred.reload()
        assertFalse(starred.isStale)
        connection.set(ReadingFlag.STARRED, true, key(one))
        assertTrue(starred.isStale)
        starred.reload()
        assertFalse(starred.isStale)
        assertEquals(listOf(one), starred.state.value.items.map { it.id })
    }

    @Test fun aCopyKeepsThePicturesAndDeletingTakesTheDraft() = runTest {
        val connection = connection()
        val id = connection.collect(Clip("甲", text = "![](图.png)", files = listOf(NamedFile("图.png", byteArrayOf(1, 2, 3)))))
        val editor = connection.editor(id)!!
        editor.open()
        editor.change(title = "乙")
        editor.saveCopy()
        val copy = editor.state.value.saved!!
        assertNotEquals(id, copy)
        val page = connection.page(key(copy))!!
        page.open()
        page.loadPictures()
        assertArrayEquals(byteArrayOf(1, 2, 3), page.state.value.files["图.png"])

        val other = connection.editor(id)!!
        other.open()
        other.change(body = "没有保存")
        assertTrue(other.keep())
        assertEquals(1, File(root, "Drafts").listFiles()!!.size)
        assertNull(connection.setArchived(id, true))
        assertNull(connection.deleteForever(id))
        assertEquals(0, File(root, "Drafts").listFiles()!!.size)
        page.open()
        assertEquals("乙", page.state.value.document?.title)
    }

    @Test fun aJumpIsFollowedOnce() = runTest {
        val connection = connection()
        val id = connection.collect(Clip("甲", text = "# 一\n\n正文\n\n# 二"))
        val page = connection.page(key(id))!!
        page.open()
        page.go(ReadingSection.BODY, 2)
        page.followed(page.state.value.jump!!)
        assertNull(page.state.value.jump)
        assertEquals(2, page.place(ReadingSection.BODY))
    }

    @Test(timeout = 20_000) fun aHostilePageTakesNoLongerThanAnother() {
        val open = "![".repeat(300_000)
        assertEquals(0, PagePictures.references(open).size)
        assertEquals(0, PagePictures.references("$open](x").size)
        val many = "![a](https://a.example/1.png)\n".repeat(40_000)
        assertEquals(2000, PagePictures.references(many).size)
        PagePictures.apart(many)
        assertEquals("甲 乙", ArticleText.plain("甲 乙"))
        ArticleText.inline("*a ".repeat(3000) + "a* ".repeat(3000))
        val wide = "|a".repeat(3000) + "|\n" + "|---".repeat(3000) + "|\n|b|"
        assertTrue(ArticleBlock.parse(wide).single().kind is ArticleBlock.Kind.Table)
        val note = ArticleBlock.parse("[^1]: x\n" + "y\n".repeat(200_000)).single().kind as ArticleBlock.Kind.Footnote
        assertEquals(1 + 200_000 * 2, note.text.length)
    }

    @Test fun aPageThatEndsTheAppIsLeftAlone() = runTest {
        val library = library()
        val id = library.collect(Clip("甲", "https://a.example/1"))
        repeat(3) { assertTrue(library().begin(id)) }
        read = { PageReader.Page("页", "正文") }
        val connection = connection()
        until("left alone") { connection.clipper!!.states.value[id]?.step == Clipper.State.Step.FAILED }
        connection.clipper!!.retry(id)
        until("read") { connection.clipper!!.states.value[id]?.step == Clipper.State.Step.READY }
        assertEquals(0, library().entry(id)!!.page?.begun ?: 0)
    }

    @Test fun leavingSparkWhileAPageIsReadIsNoCrash() = runTest {
        val library = library()
        val id = library.collect(Clip("甲", "https://a.example/1"))
        val isFree = CompletableDeferred<Unit>()
        read = { isFree.await(); PageReader.Page("页", "正文") }
        val connection = connection(library)
        until("reading") { connection.clipper!!.states.value[id]?.step == Clipper.State.Step.READING }
        while (library.entry(id)?.page?.begun != 1) delay(1)
        connection.clipper!!.leave()
        assertEquals(0, library.entry(id)!!.page!!.begun)
        isFree.complete(Unit)
        until("read") { connection.clipper!!.states.value[id]?.step == Clipper.State.Step.READY }
    }

    @Test fun aLongParagraphComesInPartsAndKeepsItsPlace() = runTest {
        val connection = connection()
        val line = "这是小说里的一行😀。"
        val id = connection.collect(Clip("小说", text = List(2000) { "$it$line" }.joinToString("\n")))
        val page = connection.page(key(id))!!
        page.open()
        val lines = page.state.value.lines
        assertTrue(lines.size > 10)
        val whole = (page.state.value.current.single().kind as ArticleBlock.Kind.Paragraph).text
        assertEquals(whole.codePointCount(0, whole.length), lines.last().part!!.end)
        val part = lines[5].part!!
        val mark = page.highlight(listOf(0), part.start + 1, part.start + 4)!!
        assertEquals(part.text.text.points().text(1, 4), page.state.value.spots.getValue(mark).quote)
        assertEquals(1, page.state.value.marks(listOf(0), part).single().spot.start)
        assertEquals(0, page.state.value.marks(listOf(0), lines[6].part!!).size)
        page.keepPlace(ReadingSection.BODY, 7)
        connection.store.flush()
        val again = connection().page(key(id))!!
        again.open()
        assertEquals(7, again.place(ReadingSection.BODY))
        again.go(ReadingSection.BODY, 0, part.start + 1)
        assertEquals(5, again.state.value.jump!!.row)
    }

    @Test fun aDraftThatCannotBeReadIsNotThrownAway() = runTest {
        val connection = connection()
        val id = connection.collect(Clip("甲", text = "一"))
        val drafts = File(root, "Drafts").also { it.mkdirs() }
        File(drafts, "$id.json").writeText("{\"newer\":1}")
        val editor = connection.editor(id)!!
        editor.open()
        assertTrue(editor.state.value.ready)
        assertTrue(editor.keep())
        assertEquals("{\"newer\":1}", File(drafts, "$id.json.kept").readText())
    }

    @Test fun aMarkAcrossTheCutOfALongParagraphStaysInsideItsText() = runTest {
        val connection = connection()
        val first = "甲".repeat(2489) + "从这里开始划线到"
        val id = connection.collect(Clip("长", text = "$first\n下一行" + "乙".repeat(390)))
        val page = connection.page(key(id))!!
        page.open()
        assertEquals(1, page.state.value.lines.size)
        val mark = page.highlight(listOf(0), 2490, 2501)!!
        val editor = connection.editor(id)!!
        editor.open()
        editor.change(body = editor.state.value.body + "丙".repeat(400))
        editor.save()
        until("cut") { page.state.value.lines.size > 1 }
        val state = page.state.value
        assertTrue(mark in state.spots)
        for (line in state.lines) for (found in state.marks(listOf(0), line.part!!)) assertTrue(found.spot.end <= line.part!!.text.text.points().size)
        assertEquals(2, state.lines.count { state.marks(listOf(0), it.part!!).isNotEmpty() })
    }

    @Test fun aPlaceInALongTextRightBelowAHeadingIsKept() = runTest {
        val connection = connection()
        val id = connection.collect(Clip("小说", text = "# 第一章\n" + "这是一行。".repeat(3000)))
        val page = connection.page(key(id))!!
        page.open()
        page.keepPlace(ReadingSection.BODY, 5)
        connection.store.flush()
        val again = connection().page(key(id))!!
        again.open()
        assertEquals(5, again.place(ReadingSection.BODY))
    }

    @Test fun aSearchThatWasTakenBackDoesNotReturn() = runTest {
        val connection = connection()
        connection.collect(Clip("甲", text = "一"))
        val list = connection.shelf
        list.reload("")
        val search = launch(start = CoroutineStart.UNDISPATCHED) { list.reload("zzz") }
        search.cancel()
        search.join()
        connection.collect(Clip("乙", text = "二"))
        assertEquals(2, list.state.value.items.size)
        assertTrue(list.answers(""))
    }

    @Test fun aGuessedTitleGivesWayToThePage() = runTest {
        read = { PageReader.Page("原题", "作者： 林一\n\n日期： 2024年12月20日\n\n正文。") }
        val library = library()
        val connection = connection(library)
        val said = connection.collect(Clip("看看这篇", "https://a.example/1", isGuess = true))
        val own = connection.collect(Clip("我的标题", "https://a.example/2"))
        testScheduler.runCurrent()
        assertEquals("原题" to "我的标题", library.item(said)!!.title to library.item(own)!!.title)
        assertTrue(library.content(said).body.startsWith("看看这篇\n\n发表于：2024-12-20 · 作者：林一\n\n原网页："))
        assertEquals("林一", library.item(said)!!.author)
        assertNull(ArticleFacts.ofPage("报名截止日期：2025-01-10\n\n日期：2099-01-01").published)
        assertNull(ArticleFacts.ofPage("正文里说：作者很多。\n\n第二段").author)
    }

    @Test(timeout = 20_000) fun onePictureThatIsNamedThousandsOfTimesIsQuick() = runTest {
        val pictures = PagePictures({ _, _ -> byteArrayOf(1) }, { PictureFitter.Answer.Picture(it, "png") })
        val few = pictures.take("前![a](https://a.example/1.png)中![b](https://a.example/2.png)后\n第二行\n\n> 引![c](https://a.example/1.png)文\n\n尾", emptyList(), isNew = true)
        assertEquals("前中后\n第二行\n\n![a](<图片-1.png>)\n\n![b](<图片-2.png>)\n\n> 引文\n> \n> ![c](<图片-1.png>)\n\n尾", few.text)
        val many = "x![a](https://a.example/1.png)".repeat(1999) + "\n" + "y\n".repeat(500_000)
        assertEquals(1, pictures.take(many, emptyList(), isNew = true).files.size)
        val rest = pictures.take((1..36).joinToString("\n\n") { "![a](https://a.example/$it.png)" }, emptyList(), isNew = true)
        assertTrue(rest.files.size == 24 && "还有12张没有存" in rest.note!!)
        assertTrue(ReaderPage.parts(ArticleText("字".repeat(8_000_000), emptyList())).size > 1000)
    }
}
