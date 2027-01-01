package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.nio.file.Files
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Papers, PDFs, Xiaohongshu, X and WeChat, after `SitePageTests.swift`. Everything comes from made pages. */
@OptIn(ExperimentalCoroutinesApi::class)
class SitePageTest {
    private val root: File = System.getenv("SPARK_TEST_VAULT")?.let { Files.createTempDirectory(File(it).toPath(), "spark-pages-") }
        ?.toFile() ?: Files.createTempDirectory("spark-pages").toFile()

    /** What the web answers. A number refuses, and an address that is not here is unknown. */
    private val web = mutableMapOf<String, Any>()
    private val asked = mutableListOf<String>()
    /** The pages of the only PDF. Null is a damaged one. */
    private var pdf: List<String>? = emptyList()
    private var isOffline = false
    private var delay = 0L
    private var read: suspend (String) -> PageReader.Page = { throw PageReader.Refused("读不出来。") }

    private val tools = object : SiteTools {
        override suspend fun load(address: String, limit: Long, onlyStart: Boolean): ByteArray {
            asked += address
            if (isOffline) throw PageReader.Offline()
            return when (val answer = web[address]) { is String -> answer.toByteArray(); is Int -> throw WebLoader.Refused(answer); else -> throw WebLoader.Refused(404) }
        }

        override suspend fun look(address: String, hosts: List<String>, script: String): SiteTools.Look {
            asked += address
            throw PageReader.Refused("要验证。")
        }

        override fun open(pdf: ByteArray): PdfPages? = this@SitePageTest.pdf?.let { pages ->
            object : PdfPages {
                override val count = pages.size
                override val title = ""
                override fun words(page: Int): String { if (delay > 0) Thread.sleep(delay); return pages[page] }
                override fun close() {}
            }
        }
    }
    private val reader = PageReader { asked += it; read(it) }

    @After fun clean() { root.deleteRecursively() }

    private fun <T> refused(run: () -> T): String {
        try { run() } catch (refused: PageReader.Refused) { return refused.message!! }
        throw AssertionError("was not refused")
    }

    // Addresses

    @Test fun knowsWhichPagesNeedTheirOwnReader() {
        fun x(address: String) = (SitePages.site(address) as? SitePages.Site.X)?.id
        assertEquals("20", x("https://x.com/a/status/20"))
        assertEquals("21", x("https://mobile.twitter.com/a/statuses/21/photo/1"))
        for (other in listOf("https://x.com/a", "https://notx.com/a/status/20", "https://x.com.evil.org/a/status/20", "https://myxhslink.com/o/abc", "https://mp.weixin.qq.com/cgi-bin/home")) assertNull(SitePages.site(other))
        assertEquals(RedNote, SitePages.site("https://xhslink.com/o/abc"))
        assertEquals(RedNote, SitePages.site("https://www.xiaohongshu.com/explore/1"))
        assertEquals(WeChatPage, SitePages.site("https://mp.weixin.qq.com/s/abc"))
        assertEquals(WeChatPage, SitePages.site("https://mp.weixin.qq.com/s?__biz=1"))
        fun paper(address: String) = Paper.arxiv(address.toHttpUrl())
        assertEquals("1706.03762", paper("https://arxiv.org/abs/1706.03762v5"))
        assertEquals("1706.03762", paper("https://arxiv.org/pdf/1706.03762.pdf"))
        assertEquals("cs.CL/0501001", paper("https://arxiv.org/abs/cs.CL/0501001"))
        assertNull(paper("https://arxiv.org/list/cs.CL/recent"))
        assertNull(paper("https://example.org/abs/1706.03762"))
        assertTrue("FxTwitter" in SitePages.notice("https://x.com/a/status/20")!!)
        assertNull(SitePages.notice("https://example.org/a"))
        assertNull(SitePages.notice(null))
    }

    @Test fun oneThingUnderTwoAddressesIsKnown() {
        assertEquals(WebAddress.identity("https://arxiv.org/abs/1706.03762"), WebAddress.identity("https://arxiv.org/pdf/1706.03762v2.pdf"))
        assertEquals(WebAddress.identity("https://x.com/a/status/20?s=46"), WebAddress.identity("https://twitter.com/i/status/20"))
        assertNotEquals(WebAddress.identity("https://x.com/a/status/20"), WebAddress.identity("https://x.com/a/status/21"))
    }

    @Test fun anotherArticleIsNotTakenForThisOne() {
        val long = "https://mp.weixin.qq.com/s?__biz=A&mid=1&idx=1"
        val note = "https://www.xiaohongshu.com/explore/0123456789abcdef01234567"
        assertTrue(SitePages.isAnother("https://mp.weixin.qq.com/s/b", "https://mp.weixin.qq.com/s/a"))
        assertTrue(SitePages.isAnother("https://mp.weixin.qq.com/s?__biz=A&mid=2&idx=1", long))
        assertTrue(SitePages.isAnother(note.replace("0123", "3210"), note))
        assertFalse(SitePages.isAnother("$long&scene=1", long))
        assertFalse(SitePages.isAnother(long, "https://mp.weixin.qq.com/s/a"))
        assertFalse(SitePages.isAnother("$note?x=1", "https://www.xiaohongshu.com/discovery/item/0123456789abcdef01234567"))
        assertFalse(SitePages.isAnother(note, "https://xhslink.com/a/b"))
        assertTrue(SitePages.allows("https://mp.weixin.qq.com/s/a", WeChatPage.hosts))
        for (bad in listOf("https://mp.weixin.qq.com.evil.org/s/a", "http://mp.weixin.qq.com/s/a", "https://evil.org@mp.weixin.qq.com/s/a", "https://mp.weixin.qq.com:8443/s/a")) assertFalse(bad, SitePages.allows(bad, WeChatPage.hosts))
    }

    // X

    private fun post(words: String) = XPost.page("""{"tweet":$words}""", "20")

    @Test fun aPostKeepsItsWordsQuotePicturesAndFilm() {
        val page = post("""{"text":"第一行。\n第二行","created_timestamp":1142974214,"author":{"name":"某人"},"quote":{"text":"引用的话","author":{"name":"别人"}},
            "media":{"all":[{"type":"photo","url":"https://pbs.twimg.com/a.jpg"},{"type":"video","thumbnail_url":"https://pbs.twimg.com/b.jpg"}],"videos":[{"type":"video","duration":65.4}]}}""")
        assertEquals("第一行。", page.title)
        assertEquals(ArticleFacts("某人", 1_142_974_214), page.facts)
        assertEquals("第一行。\n\n第二行\n\n> 别人：\n>\n> 引用的话\n\n![](<https://pbs.twimg.com/a.jpg>)\n\n![](<https://pbs.twimg.com/b.jpg>)\n\n视频（1:05）：[在 X 上看](<https://x.com/i/status/20>)", page.text)
    }

    @Test fun aLongArticleOnXKeepsItsHeadings() {
        val page = post("""{"text":"","article":{"title":"题","cover_media":{"media_info":{"original_img_url":"https://pbs.twimg.com/c.jpg"}},"media_entities":[{"media_id":"7","media_info":{"original_img_url":"https://pbs.twimg.com/d.jpg"}}],
            "content":{"blocks":[{"type":"header-one","text":"一"},{"type":"unstyled","text":"段\n落"},{"type":"ordered-list-item","text":"甲"},{"type":"ordered-list-item","text":"乙"},{"type":"atomic","text":" ","entityRanges":[{"key":0}]}],
            "entityMap":[{"key":"0","value":{"data":{"mediaItems":[{"mediaId":"7"}]}}}]}}}""")
        assertEquals("题", page.title)
        assertEquals("![](<https://pbs.twimg.com/c.jpg>)\n\n## 一\n\n段 落\n\n1. 甲\n\n2. 乙\n\n![](<https://pbs.twimg.com/d.jpg>)", page.text)
    }

    @Test fun aPostThatIsGoneSaysSo() = runTest {
        web["https://api.fxtwitter.com/i/status/20"] = 404
        try { SitePages.read("https://x.com/a/status/20", tools); fail() } catch (refused: PageReader.Refused) { assertTrue("删除" in refused.message!!) }
        for (odd in listOf("""{"code":200}""", "[]", "nothing", """{"tweet":{"text":5,"media":[],"quote":"x"}}""")) refused { XPost.page(odd, "20") }
    }

    // Xiaohongshu

    private val note = "https://www.rednote.com/discovery/item/6b032d72000000001803883f".toHttpUrl()

    @Test fun aNoteIsReadOutOfItsScript() {
        val script = """window.__INITIAL_STATE__={"a":undefined,"noteData":{"data":{"noteData":{"title":"","desc":"第一句话说完了。后面\n#学习[话题]# undefined","type":"normal","time":1700000000000,"user":{"nickName":"作者"},"imageList":[{"url":"http://ci.xhscdn.com/1"},{"infoList":[{"imageScene":"WB_DFT","url":"https://ci.xhscdn.com/2"}]}]}}}}"""
        val page = RedNote.page(listOf(script, "", "", "", ""), note)
        assertEquals("第一句话说完了。", page.title)
        assertEquals(ArticleFacts("作者", 1_700_000_000), page.facts)
        assertEquals("第一句话说完了。后面\n\n#学习 undefined\n\n![](<https://ci.xhscdn.com/1>)\n\n![](<https://ci.xhscdn.com/2>)", page.text)
        // The note of the address is taken, and not the one beside it.
        val two = """window.__INITIAL_STATE__={"note":{"noteDetailMap":{"aaaaaaaaaaaaaaaaaaaaaaaa":{"note":{"title":"别的","desc":"别的"}},"6b032d72000000001803883f":{"note":{"title":"这一篇","desc":"正文"}}}}}"""
        assertEquals("这一篇", RedNote.page(listOf(two, "", "", ""), note).title)
    }

    @Test fun aNoteBehindALoginIsNotTakenForANote() {
        for (address in listOf("login?a=1", "404", "website-login/captcha", "")) refused { RedNote.page(listOf("", "小红书 - 你的生活指南", "描述", "website"), "https://www.xiaohongshu.com/$address".toHttpUrl()) }
    }

    // WeChat

    private val article = "https://mp.weixin.qq.com/s/abc".toHttpUrl()

    @Test fun aProofIsReportedAndNotAnswered() {
        assertTrue("验证" in refused { WeChatPage.page(listOf("", "", "", "", "", "", ""), "https://mp.weixin.qq.com/mp/wappoc_appmsgcaptcha?a=1".toHttpUrl()) })
        assertTrue("验证" in refused { WeChatPage.page(listOf("", "", "", "", "", "", "环境异常 当前环境异常，完成验证后即可继续访问。"), article) })
        assertTrue("删除" in refused { WeChatPage.page(listOf("", "", "", "", "", "", "该内容已被发布者删除"), article) })
        val page = WeChatPage.page(listOf("", "<p>第一段。</p><p><img src=\"https://mmbiz.qpic.cn/1\"></p>", "题目", " 某号 ", "1700000000", "", ""), article)
        assertEquals("题目", page.title)
        assertEquals(ArticleFacts("某号", 1_700_000_000), page.facts)
        assertTrue("第一段。" in page.text && "https://mmbiz.qpic.cn/1" in page.text)
    }

    /** Spark would fetch a picture that the text names. */
    @Test fun wordsNameNoPictures() = runTest {
        val trap = "Look ![](https://tracker.example/open.png) <!-- here"
        pdf = listOf("$trap\n$LONG")
        assertTrue("! [](https://tracker.example/open.png) < !-- here" in Paper.words(PDF, tools).text)
        assertEquals("作者：< !-- me", ArticleFacts("<!-- me").line)
        assertFalse("<!--" in post("""{"text":"a","quote":{"text":"b","author":{"name":"<!-- she"}}}""").text)
        assertEquals("Look ! [](https://tracker.example/open.png) < !-- here", post("""{"text":"$trap"}""").text)
        assertFalse("![]" in RedNote.page(listOf("", "题", trap, ""), note).text)
        val hidden = "!\\x26lt;b\\x26gt;[a](https://evil.example/x.png)"
        assertFalse("![a]" in WeChatPage.page(listOf("", "<p></p>", "题", "", "", hidden, "", "https://mmbiz.qpic.cn/a"), article).text)
    }

    // Papers

    @Test fun thePagesOfAPdfBecomeParagraphs() = runTest {
        pdf = listOf("apples", "pears", "plums", "figs").mapIndexed { place, name ->
            listOf("Journal of Tests, volume 7", "$name: $LONG", "its end, and contin-", "ues here with $name.", "A second paragraph tells more about $name.", "${place + 1}").joinToString("\n")
        } + "Journal of Tests, volume 7\nReferences\n[1] Somebody, something, somewhere, and a few words more.\n5"
        val text = Paper.words(PDF, tools).text
        assertFalse("Journal of Tests" in text)
        assertTrue(text, "almost to its end, and continues here with apples.\n\nA second paragraph" in text)
        assertTrue("## References" in text)
        val head = Paper.beforeReferences(text)
        assertTrue("Somebody" !in head && "about figs" in head)
        assertEquals("## References\n\n" + "正文。".repeat(200), Paper.beforeReferences("## References\n\n" + "正文。".repeat(200)))
        assertEquals("## 3.1 Encoder Stacks\n\n### 3D Models\n\n2Words", Paper.spaced("## 3.1Encoder Stacks\n\n### 3D Models\n\n2Words"))
        assertEquals("第一行接着第二行。\n\n新的一段这一行长一些才像正文。", Paper.paragraphs(listOf("第一行接着\n第二行。\n新的一段这一行长\n一些才像正文。")))
    }

    @Test fun onlyTheNumbersOfPagesAreTakenOffTheirEdges() {
        val clean = Paper.clean(List(4) { page -> "${page + 11} A Study of Tests\nRegion $page 120\nRegion $page 340\nTotal ${page * page * 17 + 3}" }).joinToString("\n")
        assertTrue("Study" !in clean && "Region 3 120" in clean && "Total 156" in clean)
        // Left and right pages, and a first one without either.
        val book = Paper.clean(List(9) { page -> (if (page == 0) "" else if (page % 2 == 1) "${page + 1} SOMEBODY AND OTHERS\n" else "TITLE OF THE STUDY ${page + 1}\n") + "words ${page * 7}\nmore\nand more\nof it ${page * page}" }).joinToString()
        assertFalse("SOMEBODY" in book || "TITLE" in book)
        assertEquals(6, Paper.clean((1..5).map { "Question $it\nwords ${it * 7}\nmore\nand more\nof it ${it * it}" }).joinToString().split("Question").size)
        assertFalse("Journal" in Paper.clean((1..4).map { "words ${it * 7}\nmore\nand more\nof it\nJournal - Page $it" }).joinToString())
    }

    @Test fun partsOfSignsBecomeTheSigns() {
        assertEquals("文字、两个人、长门、民", Paper.letters("⽂字、两个⼈、⻓⻔、⺠"))
        assertEquals("plain 〇", Paper.letters("plain 〇"))
    }

    @Test fun aPdfWithoutAnyNameInItsAddressIsReadToo() = runTest {
        val address = "https://example.com//"
        web[address] = String(PDF)
        pdf = listOf(LONG)
        assertTrue(Paper.hidden(address, tools)!!.title.isNotEmpty())
    }

    @Test fun aPdfThatCannotBeReadSaysWhy() = runTest {
        suspend fun reason(data: ByteArray = PDF) = try { Paper.words(data, tools, 200.milliseconds); "" } catch (refused: PageReader.Refused) { refused.message }
        pdf = listOf("", "")
        assertEquals(Paper.SCANNED, reason())
        assertEquals(Paper.LOCKED, reason("<html>".toByteArray()))
        pdf = null
        assertEquals(Paper.LOCKED, reason())
        pdf = List(1001) { "" }
        assertEquals(Paper.TOO_LONG, reason())
        // Nobody waits any more, so it ends after its page.
        pdf = List(50) { LONG }
        delay = 30
        assertEquals(Paper.TOO_SLOW, reason())
    }

    @Test fun arXivTellsAboutThePaper() {
        val feed = """<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom" xmlns:a="http://arxiv.org/schemas/atom"><title>query</title><entry><id>http://arxiv.org/abs/1</id><title>Two&#10;  Lines</title><summary>What it says.</summary><published>2017-06-12T17:57:34Z</published><author><name>A B</name><a:affiliation>Uni</a:affiliation></author><author><name>C D</name></author></entry><entry><title>Another</title></entry></feed>"""
        assertEquals(Paper.Meta("Two Lines", listOf("A B", "C D"), "2017-06-12", "What it says."), Paper.metaOfFeed(feed.toByteArray()))
        assertNull(Paper.metaOfFeed("""<feed><entry><id>http://arxiv.org/api/errors#x</id><title>Error</title></entry></feed>""".toByteArray()))
        assertEquals(Paper.Meta("T", listOf("First Last"), "2017-06-12"), Paper.metaOfPage("""<meta name="citation_title" content="T"><meta name="citation_author" content="Last, First"><meta name="citation_date" content="2017/06/12">"""))
        assertEquals("A、B、C、D、E 等 6 人", Paper.line(listOf("A", "B", "C", "D", "E", "F")))
        assertEquals("1706.03762", Paper.stamp("Attention\narXiv:1706.03762v5 [cs.CL] 6 Dec 2017"))
        assertNull(Paper.stamp("as shown in arXiv:1706.03762 by others"))
    }

    @Test fun aPaperPrefersItsWebPageAndFallsBackToThePdfAndThenTheAbstract() = runTest {
        val api = "https://export.arxiv.org/api/query?id_list=2401.00001"
        val file = "https://arxiv.org/pdf/2401.00001"
        val address = "https://arxiv.org/abs/2401.00001"
        web[api] = """<feed xmlns="http://www.w3.org/2005/Atom"><entry><id>x</id><title>Name</title><summary>Short.</summary><published>2024-01-02</published></entry></feed>"""
        web[file] = String(PDF)
        pdf = listOf("$LONG\nthe end of the page, where it stops.")
        read = { PageReader.Page("", "# Name\n\n" + "Words of the page. ".repeat(200)) }
        val first = Paper.read(address, tools, reader)!!
        assertEquals(listOf("Name", "论文", "Name.pdf"), listOf(first.title, first.category, first.files.single().name))
        assertFalse("# Name" in first.text)
        read = { throw IOException("gone") }
        val second = Paper.read(address, tools, reader)!!
        assertTrue("the end of the page" in second.text && second.files.size == 1)
        assertFalse("没有存为附件" in first.text + second.text)
        web[file] = String(PDF) + " ".repeat(8 * 1024 * 1024)
        val large = Paper.read(address, tools, reader)!!
        assertTrue(large.files.isEmpty() && large.text.endsWith("> PDF 超过 8 MB，没有存为附件。"))
        web -= file
        val third = Paper.read(address, tools, reader)!!
        assertTrue("只存了 arXiv 上的摘要" in third.text && third.text.endsWith("Short.") && third.files.isEmpty())
        // It may be there in an hour, so the summary does not take its place for good.
        web[file] = 503
        try { Paper.read(address, tools, reader); fail() } catch (busy: PageReader.Busy) { assertTrue("503" in busy.message!!) }
        isOffline = true
        try { Paper.read(address, tools, reader); fail() } catch (_: PageReader.Offline) {}
    }

    @Test fun theGuideKeepsItsHeadingsBelowTheSection() {
        val guide = EpisodePrompt.parsePaper("TLDR: 一句话\nTAGS: 芯片，机器人\n说明一段。\n# 引言\n讲了什么。\n---\n## 摘要\n### 方法\n怎么做。")
        assertEquals("一句话", guide.tldr)
        assertEquals(listOf("芯片", "机器人"), guide.topics)
        assertEquals("说明一段。\n### 引言\n讲了什么。\n**摘要**\n### 方法\n怎么做。", guide.body)
        assertTrue("===" !in EpisodePrompt.paper("源", "题", "全文").replace("\"\"\"", "") && "全文" in EpisodePrompt.paper("源", "题", "全文"))
    }

    // On their way into the library

    private fun TestScope.connection(library: LocalLibrary): Connection = MobileSession(MemoryStore(), FakeService(), backgroundScope, StandardTestDispatcher(testScheduler), File(root, "Service"),
        Standalone(library, reader, { _, _ -> throw IOException("gone") }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() }, tools = tools)) { NOW }.also { it.showLibrary() }.current.value!!
    private fun TestScope.library() = LocalLibrary(File(root, "Local"), StandardTestDispatcher(testScheduler)) { NOW }
    /** A PDF is read on a thread of its own, in the time of this computer. */
    private fun TestScope.soon(what: String, condition: () -> Boolean) {
        repeat(200) {
            runCurrent()
            if (condition()) return
            advanceTimeBy(100)
            Thread.sleep(5)
        }
        fail("never happened: $what")
    }
    private fun Clipper.step(id: String) = states.value[id]?.step

    @Test fun aPdfAloneBecomesAPaper() = runTest {
        val library = library()
        val connection = connection(library)
        pdf = listOf("$LONG\nthe end of the page.")
        val id = connection.collect(Clip("my_paper.pdf", files = listOf(NamedFile("my_paper.pdf", PDF))))
        soon("words") { connection.clipper!!.step(id) == Clipper.State.Step.READY }
        val body = library.content(id).body
        assertTrue(body, "the end of the page." in body && "![[my_paper.pdf]]" in body && LocalLibrary.UNREAD !in body)
        val entry = library.entry(id)!!
        assertEquals(listOf("my paper", "论文", 1, null), listOf(entry.title, entry.category, entry.files.size, entry.page))
        assertEquals(emptyList<String>(), asked)

        // Beside words it belongs to a note.
        val note = connection.collect(Clip("记", text = "看这份", files = listOf(NamedFile("a.pdf", PDF))))
        assertEquals(listOf("随手记", null), library.entry(note)!!.let { listOf(it.category, it.page) })

        pdf = listOf("")
        assertEquals(id, connection.collect(Clip("a.pdf", files = listOf(NamedFile("a.pdf", PDF)))))
        val scannedFile = NamedFile("a.pdf", "%PDF-1.4 scanned".toByteArray())
        val scanId = connection.collect(Clip("a.pdf", files = listOf(scannedFile)))
        assertNotEquals(id, scanId)
        assertNotEquals(note, scanId)
        soon("scan") { connection.clipper!!.states.value[scanId]?.reason == Paper.SCANNED }
        assertEquals("a.pdf", library.entry(scanId)!!.files.single().name)
        assertTrue(scannedFile.data.contentEquals(library.file(scanId, "a.pdf")))
        assertTrue(PDF.contentEquals(library.file(note, "a.pdf")))
        assertTrue(PDF.contentEquals(library.file(id, "my_paper.pdf")))
        assertEquals(body, library.content(id).body)
    }

    @Test fun aPaperFromTheWebBringsItsFileAndIsReadWithoutItsReferences() = runTest {
        val library = library()
        val connection = connection(library)
        web["https://arxiv.org/pdf/2401.00001"] = String(PDF)
        read = { PageReader.Page("", "Words of the page. ".repeat(200) + "\n\n## References\n\n[1] Others.") }
        val id = connection.collect(Clip("arxiv.org", "https://arxiv.org/abs/2401.00001"))
        soon("paper") { connection.clipper!!.step(id) == Clipper.State.Step.READY }
        val entry = library.entry(id)!!
        assertEquals(listOf("arXiv 2401.00001", "论文", "arXiv 2401.00001.pdf"), listOf(entry.title, entry.category, entry.files.single().name))
        assertTrue(library.material(id)!!.isPaper && library.readable(id)!!.isPaper)
    }

    @Test fun aBusySiteIsAskedAgainAndTheReasonIsShown() = runTest {
        val clipper = connection(library()).run {
            web["https://example.org/a.pdf"] = 503
            clipper!!.also { collect(Clip("a", "https://example.org/a.pdf")) }
        }
        fun state() = clipper.states.value.values.single()
        soon("first") { asked.size == 1 && state().step == Clipper.State.Step.WAITING }
        clipper.run()
        soon("second") { asked.size == 2 && state().step == Clipper.State.Step.WAITING }
        clipper.run()
        soon("third") { state().step == Clipper.State.Step.FAILED }
        assertEquals("网站暂时没有给出 PDF（503），过一会儿再试。", state().reason)
    }

    @Test fun aPdfUnderAnOrdinaryAddressIsFound() = runTest {
        val library = library()
        val connection = connection(library)
        pdf = listOf("$LONG\nthe end.")
        web["https://example.org/download?id=1"] = String(PDF)
        web["https://example.org/page"] = "<html>"
        val id = connection.collect(Clip("例", "https://example.org/download?id=1"))
        val page = connection.collect(Clip("例", "https://example.org/page"))
        soon("both") { connection.clipper!!.step(id) == Clipper.State.Step.READY && connection.clipper!!.step(page) == Clipper.State.Step.FAILED }
        assertEquals("论文", library.entry(id)!!.category)
        assertEquals("读不出来。", connection.clipper!!.states.value[page]!!.reason)
    }

    @Test fun aPageThatThePersonOpenedIsReadAsItStands() = runTest {
        val library = library()
        val clipper = connection(library).clipper!!
        val address = "https://mp.weixin.qq.com/s/abc"
        val id = clipper.let { library.collect(Clip("mp.weixin.qq.com", address)).also { _ -> it.run() } }
        soon("refused") { clipper.states.value[id]?.reason == "要验证。" }
        assertEquals(address, clipper.proof("http://mp.weixin.qq.com/s/abc"))
        assertNull(clipper.proof("https://example.org/a"))
        assertNull(clipper.proof("https://x.com/a/status/20"))
        fun shown(html: String, body: String, at: String = address): suspend (String) -> SiteTools.Look = { SiteTools.Look(listOf("", html, "题目", "", "", "", body), at) }
        val whole = shown("<p>验证以后的正文。</p>", "")
        // One that is still at its proof, or that went to another site, changes nothing.
        assertTrue("验证" in clipper.read(id, shown("", "环境异常"))!!)
        assertNotNull(clipper.read(id, shown("<p>正文</p>", "", "https://example.org/s/abc")))
        assertTrue("另一篇" in clipper.read(id, shown("<p>正文</p>", "", "https://mp.weixin.qq.com/s/other"))!!)
        assertEquals("没有读到正文，等网页显示完再试。", clipper.read(id) { throw IOException("busy") })
        assertEquals(Clipper.State.Step.FAILED, clipper.step(id))
        assertNull(clipper.read(id, whole))
        assertEquals(Clipper.State.Step.READY, clipper.step(id))
        assertTrue("验证以后的正文。" in library.content(id).body)
        assertEquals("题目", library.entry(id)!!.title)
        // It no longer waits for a text.
        assertNotNull(clipper.read(id, whole))
    }

    /** A subscription must not lead Spark through a list of such pages by itself. */
    @Test fun suchPagesOfASubscriptionWaitUntilTheyAreOpened() = runTest {
        val library = library()
        val clipper = connection(library).clipper!!
        val feed = Feed("f", "源", "信息", address = "https://example.org/feed", start = 5, added = NOW)
        pdf = listOf("$LONG\nthe end.")
        read = { PageReader.Page("题", "正文。") }
        web["https://example.org/a.pdf"] = String(PDF)
        web["https://api.fxtwitter.com/i/status/20"] = """{"tweet":{"text":"一条"}}"""
        val (x, chat, paper, plain) = listOf("https://x.com/a/status/20", "https://mp.weixin.qq.com/s/abc", "https://example.org/a.pdf", "https://example.org/plain").map { library.take(FeedItem(title = it, link = it, isWhole = false), feed, NOW)!! }
        clipper.run()
        soon("plain") { clipper.step(plain) == Clipper.State.Step.READY }
        assertEquals(listOf("https://example.org/plain"), asked)
        clipper.look(chat)
        soon("chat") { clipper.step(chat) == Clipper.State.Step.FAILED }
        // Another company learns of a post, so the person is told before that.
        clipper.look(x)
        clipper.look(paper)
        soon("paper") { clipper.step(paper) == Clipper.State.Step.READY }
        assertEquals(Clipper.State.Step.WAITING, clipper.step(x))
        assertFalse(asked.any { "fxtwitter" in it })
        // It keeps the category of its subscription, and is still read as the paper it is.
        assertTrue(library.material(paper)!!.run { category == "信息" && isPaper })
        clipper.retry(x)
        soon("post") { clipper.step(x) == Clipper.State.Step.READY }
        assertTrue("一条" in library.content(x).body)
    }

    private companion object {
        val PDF = "%PDF-1.4 made".toByteArray()
        const val LONG = "This sentence of the paper is long enough to fill a line of the page almost to"
    }

    @Test fun snapshotSurvivesSiteChangeRestartAndOfflineReading() = runTest {
        val address = "https://example.org/a"
        val image = "https://example.org/one.png"
        val bytes = byteArrayOf(3, 4, 5)
        val library = library()
        val connection = connection(library)
        val id = connection.collect(Clip("A", address, text = "分享时的 A", remark = "备注"))
        read = { PageReader.Page("B", "替换后的 B") }
        connection.clipper!!.settled()
        assertTrue(asked.isEmpty())
        val duplicate = runCatching { connection.collect(Clip("再次分享", address)) }.exceptionOrNull()
        assertTrue(duplicate is LocalLibrary.Problem)
        val requests = mutableListOf<String>()
        val worker = Clipper(library, reader, { url, _ -> requests += url; bytes }, { PictureFitter.Answer.Picture(it, "png") },
            tools, backgroundScope, StandardTestDispatcher(testScheduler)) {}
        val original = LocalLibrary.Original(id, library.content(id).rev, address)
        val page = PageReader.Page("标题", "## 结构\n\n> 引用\n\n![图](<$image>)\n\n图注\n\n![同址](<$address>)\n\n![临时](<$image?token=sample>)")
        worker.version(original, page) { true }
        assertEquals(listOf(image), requests)
        val saved = library.all().single { it.id != id }
        isOffline = true
        read = { throw PageReader.Offline() }
        val reopened = library()
        connection(reopened).clipper!!.settled()
        repeat(2) {
            assertTrue("分享时的 A" in reopened.content(id).body)
            val body = reopened.content(saved.id).body
            assertTrue(listOf("## 结构", "> 引用", "图注", "图片未保存").all { it in body })
            assertFalse("token=" in body)
            assertTrue(bytes.contentEquals(reopened.file(saved.id, saved.files.single().name)))
        }
        assertTrue(asked.isEmpty())
        reopened.save(id, original.rev, "已编辑", "新内容")
        val fresh = connection(reopened).clipper!!
        assertTrue(runCatching { fresh.version(original, PageReader.Page("A", "过期")) { true } }.exceptionOrNull() is LocalLibrary.Problem)
        assertEquals("新内容", reopened.content(id).body)
        assertEquals(2, reopened.all().size)
    }

    @Test fun selectionDoesNotBlockFullTextAndNavigationRevokesPreview() = runTest {
        val url = "https://example.org/story"
        val local = library()
        val phone = connection(local)
        val excerpt = phone.collect(Clip("选文", url, "只选了一段", selection = true))
        assertNull(local.known(url))
        assertTrue(asked.isEmpty())
        read = { PageReader.Page("正文", "这是全文") }
        val full = phone.collect(Clip("完整网页", url))
        val worker = phone.clipper!!
        worker.settled()
        assertEquals(listOf(url), asked)
        assertEquals(full, local.known(url)?.id)
        assertTrue("只选了一段" in local.content(excerpt).body)
        val original = LocalLibrary.Original(full, local.content(full).rev, url)
        var checks = 0
        val failure = runCatching { worker.version(original, PageReader.Page("新版", "内容")) { ++checks == 1 } }
        assertTrue(failure.exceptionOrNull() is LocalLibrary.Problem)
        assertEquals(2, local.all().size)
        assertFalse(WebAddress.imageAllowed(url + "?utm_source=a", url))
        assertFalse(WebAddress.imageAllowed("https://example.org/chart#id=1&token=x", url))
        assertFalse(WebAddress.imageAllowed("https://example.org/chart?%74oken=x", url))
    }
}
