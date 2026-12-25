package dev.sparkcloud.spark2.core

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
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

/** Highlights, notes, places and addresses. */
@OptIn(ExperimentalCoroutinesApi::class)
class NotesTest {
    private val root: File = Files.createTempDirectory("spark-notes").toFile()

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.connection(): Connection {
        val here = StandardTestDispatcher(testScheduler)
        return MobileSession(MemoryStore(), FakeService(), backgroundScope, here, null,
                             Standalone(LocalLibrary(root, here) { NOW }, { throw PageReader.Offline() }, { _, _ -> ByteArray(0) }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { NOW }
            .also { it.showLibrary() }.current.value!!
    }

    private suspend fun Connection.open(text: String, id: String = "doc"): ReaderPage {
        collect(Clip("题", text = text, id = id))
        list(ShelfFilter()).reload()
        return page(ShelfItem.Key(ResourceKind.DOC, id))!!.also { it.open() }
    }

    private suspend fun Connection.edit(body: String) = editor("doc")!!.run { open(); change(body = body); save(); assertNotNull(state.value.saved) }

    @Test fun wordsThatAreTooLongAreCutOnlyWhereSomethingWasPutIn() = runTest {
        assertEquals("一二😀三四", SparkText.fitting("一二😀😀😀三四", "一二三四", 5))
        assertEquals("一二三四", SparkText.fitting("一二三新四", "一二三四", 3))
        assertEquals("一三四", SparkText.fitting("一三四", "一二三四", 2))
        assertEquals("aab", SparkText.fitting("aaab", "ab", 3))
        assertEquals("一二", SparkText.fitting("一二三", "", 2))
        // Two devices wrote, and both texts were kept.
        val connection = connection()
        val page = connection.open("正文")
        val both = "甲".repeat(3000) + "乙".repeat(3000)
        connection.store.change(page.item.key) { it.copy(reflection = both) }
        page.refresh()
        page.setReflection("新" + both)
        assertEquals(both, page.state.value.record.reflection)
        page.setReflection(both.drop(1))
        assertEquals(both.drop(1), page.state.value.record.reflection)
    }

    @Test fun aHighlightCountsCharactersAndFollowsItsWords() = runTest {
        val connection = connection()
        val page = connection.open("开头。\n\n😀 **重点** 在这里。\n\n- 一\n- 二项")
        val mark = page.highlight(listOf(1), 2, 4)!!
        assertEquals("重点", page.state.value.spots.getValue(mark).quote)
        assertEquals(mark, page.highlight(listOf(1), 2, 4))
        val item = page.highlight(listOf(3), 0, 2)!!
        page.setNote(item, "写".repeat(3000))
        assertEquals(2000, page.state.value.highlights.last().note.length)
        assertNull(page.highlight(listOf(1), 4, 99))
        assertNull(page.highlight(listOf(9), 0, 1))

        connection.edit("新的开头。\n\n开头。\n\n前面加字 😀 **重点** 在这里。\n\n- 一\n- 二项")
        assertEquals(Spot(listOf(2), 7, 9, "重点"), page.state.value.spots[mark])
        // Words that stand in two places are not guessed.
        connection.edit("开头。\n\n重点和重点\n\n- 一\n- 二项")
        assertFalse(mark in page.state.value.spots)
        assertTrue(item in page.state.value.spots)
        assertEquals(listOf(item, mark), page.state.value.highlights.map { it.id })
        assertTrue("> 重点" in page.state.value.notesText)

        val gone = page.removeHighlight(item)!!
        assertFalse(item in page.state.value.spots)
        page.putBack(gone)
        assertTrue(item in page.state.value.spots)
    }

    @Test fun wordsOfSeveralParagraphsReadAsOneHighlight() = runTest {
        val page = connection().open("第一段。\n\n第二段。\n\n- 一\n- 二\n\n## 题\n\n题下一段。\n\n末段。")
        fun range(block: Int, start: Int, end: Int) = ReaderPage.Range(listOf(block), start, end)
        val ids = page.highlight(listOf(range(0, 2, 4), range(1, 0, 4), range(2, 0, 1)))
        assertEquals(3, ids.size)
        val one = page.state.value.joined.single()
        assertEquals(ids, one.ids)
        assertEquals("段。\n第二段。\n一", one.quote)
        // A heading ends it, and so does a note.
        val below = page.highlight(listOf(range(5, 0, 5), range(6, 0, 1)))
        assertEquals(listOf(ids, below), page.state.value.joined.map { it.ids })
        page.setNote(ids[1], "到这里")
        assertEquals(listOf(ids.take(2), ids.drop(2), below), page.state.value.joined.map { it.ids })
        page.setNote(ids[1], "")
        assertEquals(ids.take(2), page.state.value.joinedUpTo(ids[1])!!.ids)
        assertTrue("> 段。\n> 第二段。\n> 一" in page.state.value.notesText)
        // Words that end before the paragraph does stand alone.
        val gone = page.removeHighlights(ids)
        assertEquals(3, gone.size)
        val short = page.highlight(listOf(range(0, 0, 2), range(1, 0, 2)))
        assertEquals(3, page.state.value.joined.size)
        page.removeHighlights(short)
        gone.forEach(page::putBack)
        assertTrue(page.state.value.joined.any { it.ids == ids })
    }

    @Test fun aPageOfAFileIsKeptAndDoesNotCountAsReading() = runTest {
        val connection = connection()
        connection.collect(Clip("题", text = "字。", id = "doc", files = listOf(NamedFile("a.pdf", "%PDF".toByteArray()))))
        connection.list(ShelfFilter()).reload()
        val page = connection.page(ShelfItem.Key(ResourceKind.DOC, "doc"))!!.also { it.open() }
        page.keepPage("a.pdf", 3)
        assertEquals(0, page.page("a.pdf"))
        page.loadFiles()
        page.keepPage("a.pdf", 3)
        assertEquals(3, page.page("a.pdf"))
        assertNull(page.state.value.record.moved)
        connection.store.flush()
        val again = connection().also { it.list(ShelfFilter()).reload() }.page(ShelfItem.Key(ResourceKind.DOC, "doc"))!!
        again.open()
        again.loadFiles()
        assertEquals(3, again.page("a.pdf"))
    }

    @Test fun headingsAreListedInTheLanguageOfTheText() = runTest {
        val state = connection().open("# One\n\n> 一章\n\nHere.\n\n> 这里。\n\n## Two\n\n> 二节\n\nThere.\n\n> 那里。").state.value
        assertEquals(listOf("一章" to 1, "二节" to 5), state.outline(Bilingual.Language.CHINESE).map { it.title to it.block })
        assertEquals(listOf("One", "Two"), state.outline(Bilingual.Language.BOTH).map { it.title })
    }

    @Test fun aTranslationBetweenTwoParagraphsDoesNotPartThem() = runTest {
        val page = connection().open("One here.\n\n> 这里是一。\n\nTwo here.\n\n> 这里是二。")
        val originals = page.highlight(listOf(ReaderPage.Range(listOf(0), 0, 9), ReaderPage.Range(listOf(2), 0, 3)))
        assertEquals(listOf(originals), page.state.value.joined.map { it.ids })
        page.removeHighlights(originals)
        val chinese = page.highlight(listOf(ReaderPage.Range(listOf(1, 0), 2, 5), ReaderPage.Range(listOf(3, 0), 0, 2)))
        assertEquals(listOf(chinese), page.state.value.joined.map { it.ids })
    }

    @Test fun placesReturnAfterANewStartAndAnEdit() = runTest {
        val first = connection()
        val page = first.open((0 until 20).joinToString("\n\n") { "第 $it 段" })
        page.keepPlace(ReadingSection.BODY, 7)
        first.store.flush()
        val again = connection()
        val back = again.open((0 until 20).joinToString("\n\n") { "第 $it 段" })
        assertEquals(7, back.place(ReadingSection.BODY))
        again.edit("插入\n\n" + (0 until 20).joinToString("\n\n") { "第 $it 段" })
        assertEquals(8, back.place(ReadingSection.BODY))
        assertEquals(8, back.state.value.jump?.row)
        assertEquals("doc", again.resumed()?.id)
        back.reachedEnd()
        assertNull(again.resumed())
        // Taking it back is remembered, or the end of the text would set it again.
        again.set(ReadingFlag.READ, false, back.item.key)
        back.reachedEnd()
        assertEquals(false, again.store.record(back.item.key).read?.value)
    }

    @Test fun aFileOfANewerSparkIsLeftAlone() = runTest {
        val page = connection().open("一二三")
        page.setReflection("想法")
        val folder = File(root, "Reading")
        connection().store.flush()
        page.canNote
        val file = File(folder, ReadingStore.Identity("local", "local", "me").file)
        file.parentFile!!.mkdirs()
        file.writeText("""{"version":2,"records":{}}""")
        val store = connection().store
        assertNotNull(store.problem.value)
        assertFalse(store.change(page.item.key) { it.copy(reflection = "别的") })
        store.flush()
        assertEquals("""{"version":2,"records":{}}""", file.readText())
    }

    @Test fun sealsFindEveryPlace() {
        val text = "甲乙丙甲乙丁甲乙".points()
        assertEquals(listOf(0, 3, 6), PassageSeal.of("甲乙").places(text))
        assertEquals(emptyList<Int>(), PassageSeal.of("乙甲").places(text))
        // Written in two ways, the same to a reader.
        assertEquals(PassageSeal.of("é"), PassageSeal.of("e\u0301"))
    }

    @Test fun outlineFootnotesAndOrigin() = runTest {
        val page = connection().open("---\nurl: https://example.com/a\n---\n# 一\n\n**小标题。**\n\n**张三：**\n\n文[^1]\n\n[^1]: 注")
        val state = page.state.value
        assertEquals(listOf("一" to 1, "小标题" to 3), state.outline.map { it.title to it.level })
        assertEquals("注", state.footnote("1"))
        assertNull(state.footnote("2"))
        assertEquals("https://example.com/a", state.original)
        assertEquals("https://example.com/b", ReaderPage.original("原网页：https://example.com/b\n\n字"))
        assertNull(ReaderPage.original("字\n\n说到 https://example.com/b"))
    }

    @Test fun addressesInSharedText() {
        val found = LinkText.only("一篇好文 https://example.com/a?b=1，复制后打开看看")!!
        assertEquals("https://example.com/a?b=1" to "一篇好文 ，复制后打开看看", found.address to found.rest)
        assertEquals("https://example.com/a_(b)", LinkText.only("（见 https://example.com/a_(b)）")?.address)
        assertEquals("", LinkText.only("https://example.com/a")?.rest)
        assertNull(LinkText.only("两个 https://example.com/a 和 https://example.com/b"))
        assertNull(LinkText.only("说到 example.com 这个网站"))
        assertNull(LinkText.only("自己写的一段话，".repeat(40) + "https://example.com/a"))
        assertEquals("https://example.com/a", LinkText.typed(" example.com/a "))
        assertNull(LinkText.typed("说话"))
        assertNull(LinkText.typed("localhost"))
    }

    @Test fun onePageHasOneIdentity() {
        fun same(one: String, other: String) = WebAddress.identity(one) == WebAddress.identity(other)
        assertTrue(same("http://Example.com/a?utm_source=x&id=2#top", "https://example.com/a?id=2"))
        assertFalse(same("https://example.com/#/a", "https://example.com/#/b"))
        assertTrue(same("https://youtu.be/abcdefghijk?si=x", "https://www.youtube.com/watch?v=abcdefghijk"))
        assertNull(WebAddress.video("https://example.com/watch?v=abcdefghijk"))
    }

    @Test fun sparkNeverLooksAroundAtHome() {
        listOf("http://localhost/a", "https://127.0.0.1", "https://2130706433/", "https://0x7f.1/", "https://10.1.2.3", "https://172.20.1.1", "https://192.168.0.1",
               "https://169.254.1.1", "https://100.64.0.1", "https://[::1]/", "https://drucker.local", "https://nas", "https://user:pw@example.com", "ftp://example.com",
               "file:///etc/hosts").forEach { assertNull(it, WebAddress.encrypted(it)) }
        assertEquals("https://example.com/a", WebAddress.encrypted("http://example.com/a"))
        assertEquals("https://8.8.8.8/", WebAddress.encrypted("https://8.8.8.8/"))
        assertTrue(WebAddress.isSameSite("https://example.com/a", "https://www.example.com/b"))
        assertFalse(WebAddress.isSameSite("https://example.com/a", "https://example.com.evil.test/"))
        assertFalse(WebAddress.isSameSite("https://example.com/a", "http://example.com/a"))
        listOf("10.0.0.1", "127.0.0.1", "192.168.1.1", "fd00::1", "fe80::1", "::1", "0.0.0.0").forEach {
            assertTrue(it, WebAddress.isAtHome(java.net.InetAddress.getByName(it)))
        }
        // Some proxies on phones answer with these for every name.
        assertFalse(WebAddress.isAtHome(java.net.InetAddress.getByName("198.18.0.5")))
    }

    @Test fun picturesOfTheTextOnly() {
        val text = "前 ![甲](<https://a.example/1.png>) 后\n\n[![乙](<https://a.example/2.png>)](<https://a.example/big>)\n\n" +
            "`![码](https://a.example/3.png)` ![丙](https://a.example/4.png)\n\n```\n![码](<https://a.example/5.png>)\n```\n\n![自己的](attachments/图.png)"
        val found = PagePictures.references(text)
        assertEquals(listOf("https://a.example/1.png", "https://a.example/2.png", "https://a.example/4.png"), found.map { it.address })
        assertEquals("[![乙](<https://a.example/2.png>)](<https://a.example/big>)", text.substring(found[1].range))
        assertTrue(found[1].isAlone && !found[0].isAlone)
    }

    @Test fun aNoteThatIsBeingWrittenIsKept() {
        NoteDraft(root).set("# 半句\n后面")
        assertEquals("# 半句\n后面", NoteDraft(root).text)
        assertEquals("半句", NoteDraft.title(NoteDraft(root).text))
        NoteDraft(root).set("")
        assertEquals("", NoteDraft(root).text)
    }
}
