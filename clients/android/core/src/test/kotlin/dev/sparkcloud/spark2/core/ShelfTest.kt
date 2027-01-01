package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.time.LocalDateTime
import java.time.ZoneId
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Sorting, days, search, folding and what is done with many rows at once. The cases are those of `ShelfTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class ShelfTest {
    private val root: File = Files.createTempDirectory("spark-shelf").toFile()
    private val feed = Feed("F1", "合成周刊", "信息", address = "https://example.org/feed", added = NOW, start = 5)
    private val other = Feed("F2", "另一个", "信息", address = "https://example.net/feed", added = NOW, start = 5)

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.library() = LocalLibrary(root, StandardTestDispatcher(testScheduler)) { NOW }

    private fun TestScope.session(library: LocalLibrary) = MobileSession(
        MemoryStore(), FakeService(), backgroundScope, StandardTestDispatcher(testScheduler), File(root, "Service"),
        Standalone(library, { throw PageReader.Offline() }, { _, _ -> throw IOException("gone") }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { NOW }.also { it.showLibrary() }

    private fun TestScope.connection(library: LocalLibrary) = session(library).current.value!!

    private suspend fun LocalLibrary.add(title: String, text: String = "正文。", published: Long? = null, at: Long = 1_000_000, of: Feed = feed, author: String = "", audio: String = "") =
        take(FeedItem(title, text = text, key = title, author = author, audio = audio, published = published), of, at)!!

    private val ShelfList.now get() = state.value
    private val ShelfList.items get() = state.value.items
    private val ShelfList.titles get() = items.map { it.title }

    @Test fun everyOrderGoesOnOverItsPages() = runTest {
        val library = library()
        repeat(230) { library.add("文章 $it", published = 5_000_000L - it * 10, at = 1_000_000L + it / 3) }
        val connection = connection(library)
        val list = connection.shelf
        list.reload()
        // Every third was read, so that the parts of 「未读优先」 end within pages.
        val read = list.items.filterIndexed { index, _ -> index % 3 == 0 }.onEach { connection.set(ReadingFlag.READ, true, it.key) }.map { it.id }.toSet()
        for (order in ShelfOrder.entries) {
            list.reload(order = order)
            while (list.now.hasMore) list.loadMore()
            val rows = list.items
            assertTrue(rows.map { it.id }.toSet().size == 230 && rows.size == 230 && list.now.order == order)
            when (order) {
                ShelfOrder.NEWEST -> assertEquals(rows.sortedByDescending { it.updated }, rows)
                ShelfOrder.OLDEST -> assertEquals(rows.sortedBy { it.updated }, rows)
                ShelfOrder.PUBLISHED -> assertEquals(rows.sortedByDescending { it.published }, rows)
                ShelfOrder.NAME -> assertEquals(listOf("文章 0", "文章 1", "文章 2", "文章 229"), list.titles.take(3) + list.titles.last())
                ShelfOrder.UNREAD -> assertEquals(rows.sortedWith(compareBy<ShelfItem> { it.id in read }.thenByDescending { it.updated }), rows)
            }
        }
    }

    @Test fun threeArticlesAreChosenByWhatWasDoneBefore() {
        fun article(id: String, source: String, read: Boolean = false, starred: Boolean = false, isReady: Boolean = true, opened: Long? = null) =
            Picks.Article(id, "信息", source, 100, isReady, LocalLibrary.State(read = read, starred = starred, opened = opened))
        assertTrue(Picks(emptyList()).choose().isEmpty())
        val chosen = Picks(listOf(article("a1", "甲", read = true, starred = true, opened = 50), article("a2", "甲"), article("a3", "甲"), article("a4", "甲", isReady = false),
                                  article("b1", "乙", read = true, opened = 60), article("b2", "乙"), article("c1", "丙"))).choose()
        // Two by taste, each of another source, and one from what was never read.
        assertEquals(listOf("a2" to "给这个来源加过星标", "b2" to "常读这个来源", "c1" to "还没有读过这个来源"), chosen)
        // One source alone still fills the three.
        assertEquals(listOf("a", "b", "c"), Picks(listOf("a", "b", "c", "d").map { article(it, "甲") }).choose().map { it.first })
    }

    @Test fun theChoiceStaysUntilOthersAreAskedFor() = runTest {
        val library = library()
        repeat(5) { library.add("文章 $it", at = 1_000_000L + it) }
        val connection = connection(library)
        connection.pick()
        val first = connection.picks.value!!.map { it.item }
        assertEquals(3, first.size)
        connection.pick()
        assertEquals(first.map { it.id }, connection.picks.value!!.map { it.item.id })
        connection.pick(others = true)
        assertTrue(connection.picks.value!!.isNotEmpty() && connection.picks.value!!.none { one -> one.item.id in first.map { it.id } })
        // The rest is used up, so it begins anew.
        connection.pick(others = true)
        assertEquals(3, connection.picks.value!!.size)
        val gone = connection.picks.value!!.first().item
        assertNull(connection.setArchived(gone.id, true))
        assertTrue(connection.picks.value!!.none { it.item.id == gone.id })
        assertEquals(4, connection.facets.state.value.value?.categories?.first()?.unread ?: 4)
    }

    @Test fun aChangeDuringTheFirstAnswerIsNotLost() = runTest {
        val connection = connection(library())
        // The list has asked and still waits when an article arrives.
        launch(start = CoroutineStart.UNDISPATCHED) { connection.shelf.reload() }
        launch(start = CoroutineStart.UNDISPATCHED) { connection.facets.load() }
        assertTrue(connection.shelf.now.loading && !connection.shelf.now.loaded)
        val library = connection.library!!
        library.add("刚到的")
        connection.refreshLists()
        assertEquals(listOf("刚到的"), connection.shelf.titles)
        assertTrue(connection.facets.state.value.value != null && !connection.facets.state.value.loading)
    }

    @Test fun namesGoBySoundAndUnknownDatesByArrival() = runTest {
        val library = library()
        library.add("张三", published = 50, at = 300)
        library.add("阿里", at = 200)
        library.add("北京", published = 250, at = 100)
        val list = connection(library).shelf
        list.reload(order = ShelfOrder.NAME)
        assertEquals(listOf("阿里", "北京", "张三"), list.titles)
        assertFalse(list.now.hasDays)
        list.reload(order = ShelfOrder.PUBLISHED)
        assertEquals(listOf("北京", "阿里", "张三"), list.titles)
        assertEquals(listOf(250L, 200L, 50L), list.items.map(list.now::moment))
    }

    @Test fun namesOfAnyDigitsCanBeSorted() {
        val parts = listOf("1", "2", "10", "２", "１０", "²", "①", "a", "A", "阿", " ", "-")
        val order = NameOrder()
        val names = parts.flatMap { a -> parts.map { a + it } } + parts
        for (one in names) for (two in names) {
            assertEquals(Integer.signum(order.compare(one, two)), -Integer.signum(order.compare(two, one)))
            if (one[0] in '0'..'9' && two[0] !in '0'..'9') assertTrue(order.compare(one, two) < 0)
        }
        assertTrue(order.compare("Apple 1", "apple 2") < 0 && order.compare("第2期", "第10期") < 0)
    }

    @Test fun aServiceIsNeverAskedForAnotherOrder() = runTest {
        val service = FakeService()
        service.shelfPages["|"] = page()
        val list = connect(service).connection.value!!.shelf
        list.reload(order = ShelfOrder.NAME)
        val calls = service.calls.filter { it.operation == "shelf" }
        assertTrue(list.now.order == ShelfOrder.NEWEST && calls.size == 1 && "order" !in calls[0].body)
    }

    @Test fun rowsStandUnderDaysAndThenMonths() {
        val zone = ZoneId.of("Asia/Shanghai")
        fun moment(year: Int, month: Int, day: Int, hour: Int) = LocalDateTime.of(year, month, day, hour, 0).atZone(zone).toEpochSecond()
        val now = java.time.Instant.ofEpochSecond(moment(2026, 12, 3, 9))
        val items = listOf(moment(2026, 12, 3, 8), moment(2026, 12, 3, 0), moment(2026, 12, 2, 23), moment(2026, 11, 27, 0), moment(2026, 11, 26, 23), moment(2026, 11, 1, 0), moment(2025, 11, 1, 0))
            .mapIndexed { place, at -> ShelfItem(ResourceKind.DOC, "$place", "", 1, at) }
        val days = ShelfDays.of(items, now, zone) { it.updated }
        assertEquals(listOf("今天，12月3日 周四", "昨天，12月2日 周三", "11月27日 周五", "2026年11月", "2025年11月"), days.map { it.title })
        assertEquals(listOf(2, 1, 1, 2, 1), days.map { it.items.size })
        assertEquals(5, days.map { it.id }.toSet().size)
        assertEquals(listOf(1, 2, 1, 1, 2), ShelfDays.of(items.reversed(), now, zone) { it.updated }.map { it.items.size })
    }

    @Test fun aSearchFindsTextsAndNotesAndOpensThere() = runTest {
        val library = library()
        val body = library.add("一", "开头。\n\n这里说到**量子**计算机。\n\n再说一次量子计算机。", at = 500)
        val noted = library.add("二", "一段被划线的话。", at = 400)
        val thought = library.add("三", at = 300)
        val named = library.add("量子 计算机入门", at = 100)
        library.add("五", "没有关系。", at = 600)
        val connection = connection(library)
        val list = connection.shelf
        fun page(id: String) = connection.page(ShelfItem.Key(ResourceKind.DOC, id))
        list.reload()
        val second = page(noted)!!
        second.open()
        val mark = second.highlight(listOf(0), 0, 4)!!
        second.setNote(mark, "想到量子计算机")
        page(thought)!!.setReflection("量子计算机还很远")

        list.reload("量子计算机")
        assertEquals(listOf(body, noted, thought), list.items.map { it.id })
        val hits = list.items.map { list.now.hits.getValue(it.key) }
        assertEquals(listOf(ShelfHit.Place.BODY, ShelfHit.Place.NOTE, ShelfHit.Place.REFLECTION), hits.map { it.place })
        // Marks inside the words do not hide them.
        assertTrue(hits[0].excerpt == "这里说到量子计算机。" && hits[1].mark == mark && !list.now.isCut)
        list.reload("量子")
        assertEquals(named to 4, list.items.first().id to list.items.size)

        // It opens where the words stand, also when the page was open before.
        second.seek("量子计算机", hits[1])
        assertEquals(0, second.state.value.run { jump?.let { rows.getValue(it.section)[it.row].block } })
        // A highlight is found without any words, as 「往期划线」 does it.
        second.followed(second.state.value.jump!!)
        second.seek("", ShelfHit(noted, ShelfHit.Place.QUOTE, "", mark))
        assertEquals(0, second.state.value.run { jump?.let { rows.getValue(it.section)[it.row].block } })
        val first = page(body)!!
        first.seek("量子计算机", hits[0])
        first.open()
        val open = first.state.value
        assertEquals("这里说到**量子**计算机。", (open.blocks.getValue(open.section)[open.rows.getValue(open.section)[open.jump!!.row].block].kind as ArticleBlock.Kind.Paragraph).text)
        val third = page(thought)!!
        third.open()
        assertFalse(third.state.value.asksNotes)
        third.seek("量子计算机", hits[2])
        assertTrue(third.state.value.asksNotes)
        third.openedNotes()
        assertFalse(third.state.value.asksNotes)
    }

    @Test fun marksLinesLinksAndWidthDoNotHideWords() = runTest {
        val library = library()
        library.add("一", "用 ＧＰＴ－５ 写的 Résumé。\n\n[苹果](https://example.com/a_b)公司的 long\nline 在这里。\n\n```\nlet answer = 42\n```\n\n> foo\n> bar well-known\n\nNew\u00a0York one<br>two\n\n[wiki](<https://example.org/A_(b)>) end")
        val connection = connection(library)
        val list = connection.shelf
        for (words in listOf("gpt-5", "ＧＰＴ-5", "résumé", "写的", "苹果公司", "long line", "long  line", "foo bar", "well-known", "bar well-", "New York", "one two", "wiki end", "answer = 42")) {
            list.reload(words)
            assertEquals(words, 1 to 1, list.items.size to list.now.hits.size)
        }
        val page = connection.page(list.items[0])
        page.seek("answer = 42", list.now.hits.values.first())
        page.open()
        val open = page.state.value
        assertEquals("let answer = 42", (open.blocks.getValue(open.section)[open.rows.getValue(open.section)[open.jump!!.row].block].kind as ArticleBlock.Kind.Code).text)
        list.reload("gpt-6")
        assertTrue(list.items.isEmpty() && list.now.problem == null)
    }

    @Test(timeout = 20_000) fun textsMadeToTakeForEverDoNot() {
        val spaces = " ".repeat(100_000)
        assertEquals("林一", ArticleFacts.of("作者：a${spaces}b\n作者：林一").author)
        FeedReader.author("@(<name>".repeat(200_000))
        assertNull(SearchWords("没有").excerptOfArticle("](".repeat(200_000)))
    }

    /** A page that arrives reloads the lists, also while the words of a person are on their way. */
    @Test fun aRefreshKeepsWhatWasAskedFor() = runTest {
        val library = library()
        library.add("苹果", at = 200)
        library.add("北京", at = 100)
        val connection = connection(library)
        val list = connection.shelf
        list.reload()
        val search = launch { list.reload("苹果") }
        testScheduler.runCurrent()
        connection.refreshLists()
        search.join()
        assertTrue(list.now.query == "苹果" && list.titles == listOf("苹果"))
        val given = launch { list.reload("北京", order = ShelfOrder.NAME) }
        given.cancel()
        given.join()
        list.reload()
        assertEquals("苹果" to ShelfOrder.NEWEST, list.now.query to list.now.order)
        list.reload("", order = ShelfOrder.NAME)
        assertEquals(listOf("北京", "苹果"), list.titles)
        connection.refreshLists()
        assertEquals(ShelfOrder.NAME, list.now.order)
    }

    @Test fun todayStaysByDayWhateverTheShelfIsSortedBy() = runTest {
        val library = library()
        library.add("乙", at = System.currentTimeMillis() / 1000)
        val today = connection(library).today
        today.reload(order = ShelfOrder.NAME)
        assertTrue(today.now.order == ShelfOrder.NEWEST && today.now.hasDays && today.items.size == 1)
    }

    @Test fun aCommonWordKeepsTheFirstHundredFiftyInTheChosenOrder() = runTest {
        val library = library()
        repeat(150) { library.add("文章 $it", "常见的词。", at = 1000L - it) }
        val list = connection(library).shelf
        list.reload("常见")
        assertEquals(150, list.items.size)
        assertFalse(list.now.isCut)
        assertFalse(list.now.hasMore)

        library.add("文章 150", "常见的词。", at = 850L)
        list.reload("常见")
        assertEquals((0..149).map { "文章 $it" }, list.titles)
        assertTrue(list.now.isCut)
        assertFalse(list.now.hasMore)

        for (i in 151..159) library.add("文章 $i", "常见的词。", at = 1000L - i)
        for (order in listOf(ShelfOrder.NEWEST, ShelfOrder.OLDEST)) {
            list.reload("常见", order = order)
            val expected = if (order == ShelfOrder.NEWEST) 0..149 else 159 downTo 10
            assertEquals(expected.map { "文章 $it" }, list.titles)
            assertTrue(list.now.isCut)
            assertFalse(list.now.hasMore)
        }

        // A title match outranks body-only matches even across the cutoff.
        library.add("常见标题", at = 500)
        for (order in listOf(ShelfOrder.NEWEST, ShelfOrder.OLDEST)) {
            list.reload("常见", order = order)
            val bodyMatches = if (order == ShelfOrder.NEWEST) 0..148 else 159 downTo 11
            assertEquals(listOf("常见标题") + bodyMatches.map { "文章 $it" }, list.titles)
            assertTrue(list.now.isCut)
            assertFalse(list.now.hasMore)
        }
    }

    @Test fun wordsInAnAddressAreFoundWithoutAnExcerpt() = runTest {
        val library = library()
        library.add("一", "见[这里](<https://example.com/hidden-name>)。")
        val list = connection(library).shelf
        list.reload("hidden-name")
        assertTrue(list.items.size == 1 && list.now.hits.isEmpty())
    }

    @Test fun aFilterNarrowsASearch() = runTest {
        val library = library()
        library.add("一", "相同的词")
        library.add("二", "相同的词", of = other)
        val list = connection(library).list(ShelfFilter(source = "另一个"))
        list.reload("相同")
        assertEquals(listOf("二"), list.titles)
    }

    @Test fun anArticleNamesItsAuthorAndDate() = runTest {
        val library = library()
        val id = library.add("一", published = 1_796_100_000, author = "林一")
        library.add("二", author = "合成周刊")
        val connection = connection(library)
        connection.shelf.reload()
        assertEquals(setOf("林一", null), connection.shelf.items.map { it.author }.toSet())
        val page = connection.page(connection.shelf.items.first { it.id == id })
        page.open()
        val now = page.state.value
        assertTrue(now.document?.author == "林一" && now.document?.published == 1_796_100_000L && now.facts.author == "林一")
        assertTrue(" · 作者：林一" in now.document!!.body)
    }

    @Test fun aFeedNamesTheAuthor() {
        for ((mark, author) in listOf("<dc:creator>林一</dc:creator>" to "林一", "<author>me@example.org (Lin Yi)</author>" to "Lin Yi", "<author>me@example.org</author>" to "", "<itunes:author>某台</itunes:author>" to "某台",
                                      "<author><name>林一</name><uri>https://example.org</uri></author>" to "林一")) {
            val feed = "<rss xmlns:dc='d' xmlns:itunes='i'><channel><title>站</title><item><title>一</title><link>https://example.org/1</link>$mark</item></channel></rss>"
            assertEquals(author, FeedReader.read(feed.toByteArray(), "https://example.org/feed".toHttpUrl())!!.items.first().author)
        }
    }

    @Test fun severalArticlesGoIntoTheTrashTogether() = runTest {
        val library = library()
        for (name in listOf("一", "二", "三")) library.add(name)
        val connection = connection(library)
        connection.shelf.reload()
        assertNull(connection.archive(connection.shelf.items.filter { it.title != "二" }))
        assertEquals(listOf("二"), connection.shelf.titles)
        assertEquals(setOf("一", "三"), connection.trash().map { it.title }.toSet())
        val missing = listOf("x", "y").map { ShelfItem(ResourceKind.DOC, it, "", 1, 1) }
        assertTrue(connection.archive(missing + connection.shelf.items)!!.startsWith("有2篇没有移动。"))
        assertTrue(connection.shelf.items.isEmpty())
    }

    @Test fun aRowIsSharedByItsPageOrAsOwnText() = runTest {
        val library = library()
        val plain = library.collect(Clip("一", text = "自己写的。"))
        val theirs = library.add("三", "别人写的简介", audio = "https://example.org/a.mp3")
        val linked = library.take(FeedItem("二", "https://example.org/2", "正文"), feed, NOW)
        val connection = connection(library)
        connection.shelf.reload()
        suspend fun share(id: String?) = connection.share(connection.shelf.items.first { it.id == id })
        assertEquals("https://example.org/2", (share(linked) as Connection.Shared.Page).address)
        val own = share(plain) as Connection.Shared.Text
        assertEquals("一" to "自己写的。", own.title to own.text)
        // The notes of a podcast without a page are the publisher's.
        assertEquals("这篇没有原网页，不能分享。", (share(theirs) as Connection.Shared.Problem).words)
    }

    @Test fun aServiceGivesOutOnlyThePage() = runTest {
        val service = FakeService()
        service.shelfPages["|"] = page(row("a"), row("b"))
        service.documents["a"] = document("a", "原网页：https://example.org/a\n\n别人写的")
        service.documents["b"] = document("b", "别人写的")
        val connection = connect(service).connection.value!!
        connection.shelf.reload()
        assertEquals("https://example.org/a", (connection.share(connection.shelf.items[0]) as Connection.Shared.Page).address)
        assertTrue(connection.share(connection.shelf.items[1]) is Connection.Shared.Problem)
    }

    @Test fun aTextThatIsLostDoesNotHoldUpASearch() = runTest {
        val library = library()
        library.add("一", "苹果", at = 200)
        val lost = library.add("二", "苹果", at = 100)
        val list = connection(library).shelf
        File(root, "Documents/$lost").listFiles()!!.filter { it.name.startsWith("body-") }.forEach { it.delete() }
        list.reload("苹果")
        assertTrue(list.titles == listOf("一") && list.now.problem == null)
    }

    @Test fun subscriptionsCountWhatIsUnread() = runTest {
        val library = library()
        repeat(3) { library.add("一 $it", at = 100L + it) }
        library.add("二", at = 900, of = other)
        val session = session(library)
        val connection = session.current.value!!
        connection.shelf.reload()
        connection.set(ReadingFlag.READ, true, connection.shelf.items.first { it.title == "一 1" }.key)
        session.subscriptions!!.count()
        val now = session.subscriptions!!.state.value
        assertEquals(LocalLibrary.Tally(3, 2, 102), now.tally(feed))
        assertEquals(listOf("另一个", "合成周刊"), now.sorted(listOf(feed, other), Subscriptions.Order.NEWEST).map { it.title })
        assertEquals(listOf("合成周刊", "另一个"), now.sorted(listOf(other, feed), Subscriptions.Order.UNREAD).map { it.title })
        assertEquals(2, now.unread(listOf(feed, feed.copy(id = "F3"))))
    }

    @Test fun aFoldedSourceIsOneRowAndStaysSo() {
        val items = listOf("a" to "甲", "b" to "乙", "c" to "甲", "d" to "").map { (id, source) -> ShelfItem(ResourceKind.DOC, id, id, 1, 1, source = source) }
        val file = File(root, "a.json")
        val folded = FoldedSources(file)
        assertEquals(4, folded.fold(items).size)
        folded.set("甲", true)
        assertEquals(listOf("a", "b", "d"), folded.fold(items).map { it.id })
        assertEquals(listOf(true, false, true, false), items.map(folded::holds))
        folded.set("", true)
        assertEquals(setOf("甲"), FoldedSources(file).names.value)
    }
}
