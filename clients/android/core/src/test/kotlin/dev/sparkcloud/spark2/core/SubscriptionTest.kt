package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.time.Instant
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Subscriptions that the phone reads by itself. Nothing here goes to a network. The cases are those of `SubscriptionTests.swift`. */
@OptIn(ExperimentalCoroutinesApi::class)
class SubscriptionTest {
    private val root: File = Files.createTempDirectory("spark-feeds").toFile()
    private var time = NOW
    private val web = mutableMapOf<String, String>()
    private val broken = mutableMapOf<String, IOException>()
    private val detours = mutableMapOf<String, String>()
    private val marks = mutableMapOf<String, String>()
    private val visits = mutableListOf<String>()
    /** How long every source takes to answer. */
    private var wait = 0L
    private val load = FeedSource.Load { address, _, mark ->
        visits += address
        delay(wait)
        broken[address]?.let { throw it }
        WebLoader.Answer(web[address]?.toByteArray() ?: throw WebLoader.Refused(404), detours[address] ?: address, detours[address] ?: address, marks[address].also { if (it != null && it == mark) throw WebLoader.Refused(304) })
    }

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.session() = MobileSession(
        MemoryStore(), FakeService(), backgroundScope, StandardTestDispatcher(testScheduler), File(root, "Reading"),
        Standalone(LocalLibrary(File(root, "Local"), StandardTestDispatcher(testScheduler)) { time }, { throw PageReader.Offline() }, { _, _ -> throw IOException("gone") },
                   { PictureFitter.Answer.Missing }, load)) { time }

    private fun TestScope.opened() = session().also { it.showLibrary() }
    private val MobileSession.feeds get() = subscriptions!!
    private val Subscriptions.now get() = state.value
    private suspend fun MobileSession.items() = current.value!!.shelf.run { reload(); assertNull(state.value.problem); state.value.items }
    private suspend fun MobileSession.titles() = items().map { it.title }
    private suspend fun Subscriptions.take(address: String, title: String = "", kind: String = "信息", start: Int = 5) = assertTrue(add(look(address), title, kind, "", start))

    private suspend fun refused(run: suspend () -> Unit): String {
        try { run() } catch (refused: Subscriptions.Refused) { return refused.words }
        throw AssertionError("not refused")
    }

    private fun rss(items: List<Pair<String, Int>>, text: String = LONG) =
        """<?xml version="1.0"?><rss xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><title>海边 &amp;amp; 书房</title><image><title>图</title></image>""" +
            items.joinToString("") { (name, day) -> "<item><title>$name</title><link>https://example.com/$name</link><guid>$name</guid><pubDate>${"%02d".format(day)} Dec 2026 08:00:00 +0000</pubDate><content:encoded><![CDATA[<p>$text</p>]]></content:encoded></item>" } +
            "</channel></rss>"

    private suspend fun MobileSession.subscribed(start: Int = 2): Subscriptions {
        web[FEED] = rss(listOf("c" to 3, "b" to 2, "a" to 1))
        val offer = feeds.look("example.com/feed")
        assertEquals("海边 & 书房" to "信息", offer.title to offer.kind)
        assertEquals(listOf("c", "b", "a"), offer.recent)
        assertTrue(feeds.add(offer, offer.title, offer.kind, "", start))
        return feeds
    }

    @Test fun editedItemMustBeSelectedAgainEvenIfTheFeedReusesItsKey() {
        val original = FeedItem(key = "one", title = "第一次记录", text = "🧪".repeat(161))
        val choice = Subscriptions.Candidate("feed", original)
        val edited = original.copy(text = "改后的记录")
        assertEquals(choice.stamp, edited.stamp)
        assertFalse(choice.matches(edited))
        assertFalse(choice == Subscriptions.Candidate("feed", edited))
        assertEquals("🧪".repeat(160) + "…", choice.preview)
    }

    @Test fun stagedChecksNeverCollectWithoutConfirmation() = runTest {
        val first = opened()
        first.feeds.requireSelection()
        val feeds = first.subscribed()
        assertTrue(first.titles().isEmpty())
        val choices = feeds.candidates(feeds.now.feeds.single())
        assertEquals(listOf("c", "b"), choices.map { it.title })
        val session = opened()
        val restored = session.feeds
        restored.requireSelection()
        restored.open()
        assertEquals(choices, restored.candidates(restored.now.feeds.single()))
        val receipt = restored.collectSelected(setOf(choices.last()))
        assertEquals("b", receipt.single().title)
        assertEquals(session.items().single().id, receipt.single().id)
        assertTrue(restored.collectSelected(setOf(choices.last())).isEmpty())
        assertEquals(0, restored.confirm(setOf(choices.last())))
        assertEquals(listOf("b"), session.titles())
        val source = restored.now.feeds.single()
        restored.change(source.id, source.title, source.kind, "", false, paused = true)
        val before = visits.size
        restored.check()
        assertEquals(before, visits.size)
        restored.change(source.id, source.title, source.kind, "", false, paused = false)
        web[FEED] = rss(listOf("d" to 4, "c" to 3, "b" to 2))
        restored.check()
        assertEquals(setOf("d", "c"), restored.candidates(restored.now.feeds.single()).map { it.title }.toSet())
        restored.skip(choices.toSet())
        restored.check()
        assertEquals(listOf("d"), restored.candidates(restored.now.feeds.single()).map { it.title })
        assertEquals(listOf("b"), session.titles())
        restored.remove(source.id)
        assertEquals(0, restored.confirm(choices.toSet()))
        assertEquals(listOf("b"), session.titles())
        restored.take(FEED)
        assertFalse(restored.candidates(restored.now.feeds.single()).any { it.title == "b" })
    }

    /** An older version kept new items back until they were chosen. */
    @Test fun whatWaitedGoesToTheShelfOnce() = runTest {
        val first = opened()
        first.feeds.requireSelection()
        val feeds = first.subscribed()
        val source = feeds.now.feeds.single()
        assertEquals(2, feeds.candidates(source).size)
        // Also without network, when nothing is checked by itself, and for a source that is paused.
        feeds.setAutomatic(false)
        feeds.change(source.id, source.title, source.kind, "", false, paused = true)
        val before = visits.size
        val session = opened()
        session.feeds.checkIfDue()
        assertEquals(listOf("c", "b"), session.titles())
        assertEquals(before, visits.size)
        assertTrue(session.feeds.candidates(session.feeds.now.feeds.single()).isEmpty())
        assertEquals("收到2篇新内容。", session.feeds.now.result)
        // Nothing comes twice, and what is new comes at once.
        session.feeds.change(source.id, source.title, source.kind, "", false, paused = false)
        web[FEED] = rss(listOf("d" to 4, "c" to 3, "b" to 2, "a" to 1))
        session.feeds.check()
        assertEquals(listOf("d", "c", "b"), session.titles())
        assertTrue(session.feeds.candidates(session.feeds.now.feeds.single()).isEmpty())
    }

    @Test fun theLatestComeFirstAndOnlyNewOnesAfterwards() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        assertEquals(listOf("c", "b"), session.titles())
        assertEquals(2, feeds.now.unread())
        feeds.check()
        assertEquals(listOf("c", "b"), session.titles())
        assertEquals("没有新内容。", feeds.now.result)
        web[FEED] = rss(listOf("d" to 4, "c" to 3, "b" to 2, "a" to 1))
        feeds.check()
        assertEquals(listOf("d", "c", "b"), session.titles())
        assertTrue(feeds.now.result == "收到1篇新内容。" && feeds.now.progress == null)
        val item = session.items().first()
        assertTrue(item.category == "信息" && item.source == "海边 & 书房" && item.summary!!.startsWith("这是正文里的一句话。"))
    }

    @Test fun aShowThatMovesBringsNothingTwice() = runTest {
        val session = opened()
        fun show(host: String) = "<rss><channel><title>电台</title>" + listOf(3, 2, 1).joinToString("") {
            "<item><title>第${it}期</title><guid>$host$it</guid><pubDate>0$it Dec 2026 08:00:00 +0000</pubDate><enclosure url=\"https://$host/$it.mp3\" type=\"audio/mpeg\"/></item>"
        } + "</channel></rss>"
        web[FEED] = show("one.example")
        session.feeds.take(FEED, "电台", "播客", 3)
        web[FEED] = show("two.example")
        session.feeds.check()
        assertEquals(3 to "没有新内容。", session.titles().size to session.feeds.now.result)
    }

    @Test fun smallMistakesInAFeedAreForgiven() {
        fun item(name: String, more: String = "") = "<item><title>$name$more</title><link>https://example.com/$name</link></item>"
        val found = read("\n<?xml version=\"1.0\"?><rss><channel><title>x</title>" + item("a") + item("b", "&nbsp;&hellip;&amp;\u000B") + item("c") + "</channel></rss>")!!
        assertTrue(found.items.size == 3 && found.items[1].title.endsWith("…&"))
    }

    @Test fun addressesAtHomeAreNotAsked() {
        for (address in listOf("http://192.168.1.1/a", "https://localhost./a", "https://2130706433/a", "https://0x7f.1/a", "https://100.64.1.1/a", "https://router/a", "https://nas.lan/a", "https://[::1]/a", "https://10.0.0.1/a", "file:///etc/hosts"))
            assertNull(address, FeedSource.address(address))
        assertEquals("https://example.com/a", FeedSource.address("http://example.com/a"))
        assertTrue(FeedSource.address("https://8.8.8.8/a") != null && FeedSource.address("https://100.200.1.1/a") != null)
    }

    @Test fun entitiesInAnyEncodingAreRefused() {
        val text = """<?xml version="1.0" encoding="UTF-16"?><!DOCTYPE rss [<!ENTITY a "aaaaaaaa"><!ENTITY b "&a;&a;&a;">]><rss><channel><title>x</title><item><title>&b;</title><link>https://example.com/1</link></item></channel></rss>"""
        assertNull(FeedReader.read(text.toByteArray(Charsets.UTF_16), FEED.toHttpUrl()))
    }

    /** The list without dates reaches further back than the feed. */
    @Test fun theListOfAChannelBringsOnlyWhatIsNewer() = runTest {
        val session = opened()
        val feed = "https://www.youtube.com/feeds/videos.xml?channel_id=UC" + "a".repeat(22)
        web[feed] = "<feed xmlns:yt=\"y\"><title>频道</title>" + listOf("b", "a").joinToString("") {
            "<entry><id>yt:video:$it</id><yt:videoId>$it</yt:videoId><title>$it</title><link href=\"https://www.youtube.com/watch?v=$it\"/><published>2026-12-01T08:00:00+00:00</published></entry>"
        } + "</feed>"
        session.feeds.take(feed, "频道", "播客", 1)
        broken[feed] = WebLoader.Refused(500)
        web[BROWSE] = "{\"contents\":[" + listOf("new", "b", "old1", "old2").joinToString(",") { video(it, it) } + "]}"
        session.feeds.check()
        assertEquals(setOf("b", "new"), session.titles().toSet())
    }

    private fun video(id: String, title: String) =
        """{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"$id","metadata":{"lockupMetadataViewModel":{"title":{"content":"$title"}}}}}"""

    @Test fun aHugeOldListIsReadQuickly() = runTest(timeout = 2.minutes) {
        val session = opened()
        val feeds = session.subscribed()
        web[FEED] = "<rss><channel><title>t</title>" + (0 until 20_000).joinToString("") { "<item><title>o$it</title><link>https://example.com/o$it</link><guid>o$it</guid><pubDate>01 Jan 2020 08:00:00 +0000</pubDate></item>" } + "</channel></rss>"
        val start = System.nanoTime()
        feeds.check()
        val took = (System.nanoTime() - start) / 1_000_000
        assertTrue("$took ms", took < 20_000)
        assertEquals(listOf("c", "b"), session.titles())
    }

    @Test fun aDeletedArticleAndAnOldOneDoNotComeBack() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        val connection = session.current.value!!
        val item = session.items().first()
        assertNull(connection.setArchived(item.id, true))
        assertNull(connection.deleteForever(item.id))
        web[FEED] = web[FEED]!!.replace("<guid>", "<guid>x")
        feeds.check()
        assertEquals(listOf("b"), session.titles())
    }

    @Test fun aDateThatIsStillToComeHidesNothing() = runTest {
        val session = opened()
        web[FEED] = rss(listOf("预告" to 31)).replace("31 Dec 2026", "31 Dec 2099")
        session.feeds.take(FEED, start = 1)
        web[FEED] = rss(listOf("新的" to 1)).replace("01 Dec 2026", "15 Jan 2027")
        session.feeds.check()
        assertTrue("新的" in session.titles())
    }

    @Test fun aRestartKeepsTheSubscriptions() = runTest {
        opened().subscribed()
        val second = opened()
        assertTrue(second.feeds.open())
        assertEquals(listOf("海边 & 书房"), second.feeds.now.feeds.map { it.title })
        second.feeds.check()
        assertEquals(listOf("c", "b"), second.titles())
        assertEquals("已经订阅了「海边 & 书房」。", refused { second.feeds.look(FEED) })
    }

    @Test fun aDamagedFileHidesNoOther() = runTest {
        opened().subscribed()
        File(root, "Local/Feeds/X.json").writeText("{")
        val feeds = session().feeds
        assertTrue(feeds.open())
        assertEquals(1 to 1, feeds.now.feeds.size to feeds.now.damaged)
    }

    @Test fun aFailureStaysWithItsSourceAndNoNetworkIsNoFailure() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        broken[FEED] = PageReader.Offline()
        feeds.check()
        assertTrue(feeds.now.failed.isEmpty() && feeds.now.result == "没有网络，连上后再检查。")
        broken.clear()
        web.clear()
        feeds.check()
        assertEquals("地址已经失效（404）。", feeds.now.failed.single().failure)
        assertEquals("没有打开「海边 & 书房」。", feeds.now.result)
        assertEquals(2, session.titles().size)
        web[FEED] = rss(listOf("c" to 3))
        feeds.check()
        assertTrue(feeds.now.failed.isEmpty())
    }

    @Test fun aCheckOfAllAsksTheOthersAfterARoundForSome() = runTest {
        val feeds = opened().subscribed()
        web["https://example.org/feed"] = rss(listOf("x" to 1))
        feeds.take("https://example.org/feed", "另一个", start = 1)
        val first = feeds.now.feeds.first { it.title == "海边 & 书房" }
        visits.clear()
        wait = 1000
        // Neither round is over when the other wish comes.
        val some = launch { feeds.check(setOf(first.id)) }
        val all = launch { feeds.check() }
        val again = launch { feeds.check() }
        some.join(); all.join(); again.join()
        assertEquals(1, visits.count { it == "https://example.org/feed" })
        assertEquals(1, visits.count { it == FEED })
    }

    @Test fun aRoundCanBeStopped() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        web[FEED] = rss(listOf("d" to 4))
        wait = 1000
        val round = launch { feeds.check() }
        testScheduler.advanceTimeBy(500)
        while (feeds.now.progress == null) delay(1)
        feeds.stop()
        round.join()
        assertTrue(feeds.now.result == "已停止。" && feeds.now.progress == null)
        feeds.check()
        assertEquals(3, session.titles().size)
    }

    @Test fun aRoundThatIsStoppedBeforeItBeginsLeavesNothingBehind() = runTest {
        val feeds = opened().subscribed()
        visits.clear()
        val round = launch(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) { feeds.check() }
        feeds.stop()
        round.join()
        feeds.check(setOf(feeds.now.feeds.single().id))
        assertEquals(1, visits.size)
    }

    @Test fun aNameThatCouldNotBeStoredIsNotShown() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        val id = feeds.now.feeds.single().id
        val folder = File(root, "Local/Feeds")
        val file = File(folder, "$id.json")
        val old = file.readText()
        file.delete()
        // A folder of that name cannot be written over.
        File(file, "x").mkdirs()
        feeds.change(id, "新名", "信息", "", false)
        assertEquals("海边 & 书房", feeds.now.feeds.single().title)
        assertNotNull(feeds.now.problem)
        file.deleteRecursively()
        file.writeText(old)
        feeds.change(id, "新名", "信息", "", false)
        assertTrue(session.items().all { it.source == "新名" })
    }

    @Test fun openingSparkDoesNotAskANewSourceTwice() = runTest {
        val session = opened()
        web[FEED] = rss(listOf("a" to 1))
        val offer = session.feeds.look(FEED)
        // While the first articles are still being written.
        val added = async { session.feeds.add(offer, "", "信息", "", 1) }
        val checked = launch { session.feeds.checkIfDue() }
        assertTrue(added.await())
        checked.join()
        assertEquals(1, visits.size)
    }

    @Test fun theTextOfTheFeedStaysWhenItsPageCannotBeRead() = runTest {
        val library = LocalLibrary(File(root, "Other"), StandardTestDispatcher(testScheduler)) { time }
        val text = "订阅源给的一段文字。".repeat(30)
        val feed = Feed("F", "站", "信息", address = FEED, added = NOW, start = 5)
        val id = library.take(FeedItem("a", "https://example.com/a", text, isWhole = false, key = "a"), feed, NOW)!!
        assertEquals(listOf(id), library.waiting().map { it.id })
        assertFalse(text in library.content(id).body)
        library.missed(id, "打不开")
        val kept = library.content(id).body
        assertTrue(text in kept && LocalLibrary.PLACEHOLDER !in kept)
        // The page still takes its place later, and that makes the article no newer.
        time += 50
        library.tryAgain(id)
        library.arrived(id, "", "整篇")
        val whole = library.content(id).body
        assertTrue(whole.endsWith("整篇") && text !in whole)
        assertEquals(NOW, library.item(id)!!.updated)
    }

    @Test fun whatTheLastRoundBroughtIsSaidAfterARestart() = runTest {
        val first = opened().subscribed()
        val feeds = session().feeds
        assertTrue(feeds.open())
        assertEquals(first.now.result, feeds.now.result)
        assertNotNull(feeds.now.result)
    }

    @Test fun aPageNamesItsFeed() = runTest {
        web["https://example.com/"] = """<html><head><link rel="alternate" type="application/rss+xml" title="Comments" href="/comments/feed"><link href='/feed' type='application/rss+xml' rel='alternate'></head></html>"""
        web[FEED] = rss(listOf("a" to 1))
        val found = FeedSource(load).find("https://example.com/")
        assertEquals(FEED to 1, found.address to found.items.size)
        web["https://example.org/"] = "<html></html>"
        try { FeedSource(load).find("https://example.org/"); fail() } catch (_: FeedSource.Failure) {}
    }

    @Test fun episodesKeepTheirNotes() {
        val item = read("""<rss xmlns:itunes="i"><channel><title>节目</title><item><title>第一期</title><guid>1</guid><itunes:duration>1:02:03</itunes:duration>
            <enclosure url="https://cdn.example.com/1.mp3?a=1" type="audio/mpeg"/><description>嘉宾介绍</description></item></channel></rss>""")!!.items.first()
        assertTrue(item.isEpisode && item.isWhole && item.seconds == 3723 && item.audio == "https://cdn.example.com/1.mp3?a=1" && item.text == "嘉宾介绍")
    }

    @Test fun aVideoFeedNamesItsVideos() {
        val read = read("""<feed xmlns:yt="u" xmlns:media="m"><title>频道</title><link rel="self" href="https://www.youtube.com/x"/><entry><id>yt:video:abc</id><yt:videoId>abc</yt:videoId><title>短片</title>
            <link rel="alternate" href="https://www.youtube.com/shorts/abc"/><published>2026-12-20T08:00:00+00:00</published><updated>2026-12-21T08:00:00+00:00</updated>
            <media:group><media:title>短片</media:title><media:description>第一行""" + "\n" + """第二行</media:description></media:group></entry><entry><id>yt:video:p</id><yt:videoId>p</yt:videoId><title>[Private video]</title></entry></feed>""")!!
        assertEquals("频道" to 1, read.title to read.items.size)
        val item = read.items[0]
        assertTrue(item.video == "abc" && item.isShort)
        assertEquals("第一行\n\n第二行", item.text)
        assertEquals(Instant.parse("2026-12-20T08:00:00Z").epochSecond, item.published)
    }

    @Test fun aChannelIsReadFromItsListWhileYouTubeAnswersForNoFeed() = runTest {
        val id = "UC" + "a".repeat(22)
        val feeds = opened().feeds
        broken["https://www.youtube.com/feeds/videos.xml?channel_id=$id"] = WebLoader.Refused(503)
        web[BROWSE] = """{"metadata":{"playlistMetadataRenderer":{"title":"Uploads from 频道"}},"contents":[""" + video("abc", "一期") + "," + video("p", "[Private video]") + "]}"
        val offer = feeds.look("https://www.youtube.com/channel/$id")
        assertTrue(offer.title == "频道" && offer.kind == "播客" && offer.recent == listOf("一期"))
        // A channel that is gone stays an error.
        web.clear()
        refused { feeds.look("https://www.youtube.com/channel/$id") }
    }

    /** Many shows name their own page as the address of every episode. */
    @Test fun episodesWithTheSameAddressAllComeIn() = runTest {
        fun show(days: List<Int>) = "<rss><channel><title>节目</title>" + days.joinToString("") {
            "<item><title>第${it}期</title><link>https://example.com/show</link><guid>e$it</guid><pubDate>0$it Dec 2026 08:00:00 +0000</pubDate><enclosure url=\"https://example.com/$it.mp3\" type=\"audio/mpeg\"/></item>"
        } + "</channel></rss>"
        val session = opened()
        web[FEED] = show(listOf(3, 2, 1))
        session.feeds.take(FEED, kind = "播客")
        assertEquals(listOf("第3期", "第2期", "第1期"), session.titles())
        // Also when only one is left in the feed.
        web[FEED] = show(listOf(4))
        session.feeds.check()
        assertEquals("第4期", session.titles().first())
        // Subscribing once more brings none of them twice.
        session.feeds.remove(session.feeds.now.feeds.single().id)
        session.feeds.take(FEED, kind = "播客")
        assertEquals(4, session.titles().size)
    }

    @Test fun aFileThatIsNoFeedIsRefused() {
        assertNull(read("<html><body/></html>"))
        assertNull(read("<!DOCTYPE a [<!ENTITY b \"c\">]><rss/>"))
        // What came before a mistake counts.
        assertEquals(1, read("<rss><channel><item><title>a</title><guid>1</guid></item><item><title>b & c")?.items?.size)
    }

    @Test(timeout = 60_000) fun hostileMarksCostLittleTimeAndSpace() {
        for (piece in listOf("<a ", "<a \"", "<!--", "<a href='x'>", "<b>", "<blockquote>a<br>", "<ul><li>a", "<<<<", "&")) {
            val text = piece.repeat(300_000 / piece.length)
            assertTrue(FeedText.markdown("<p>$text", null).length < 20_000_000)
            FeedSource.named(text.replace("<a ", "<link "), "https://example.com".toHttpUrl())
        }
        // Nothing is lost behind a mark that is never closed.
        assertTrue("后" in FeedText.markdown("<p>前</p><p class=it's>中</p><p>后</p>", null))
        assertTrue("后" in FeedText.markdown("<p>前</p><!-- 中 <p>后</p>", null))
        assertEquals("前", FeedText.markdown("<p>前</p><!-- 中 -->", null))
        assertEquals("一 < 二\n\n三", FeedText.markdown("<p>一 < 二</p><p>三</p>", null))
    }

    @Test fun marksBecomeMarkdown() {
        val base = "https://example.com/a/".toHttpUrl()
        assertEquals("## 题\n\n一 **粗** 和[链接](<https://example.com/a/b?x=1&y=2>)。\n\n- 甲\n- 乙",
                     FeedText.markdown("<h2>题</h2><p>一 <b>粗 </b>和<a href=\"b?x=1&amp;y=2\">链接</a>。</p><ul><li><p>甲</p></li><li>乙</li></ul>", base))
        assertEquals("> 一\n>\n> 二\n\n```\na\n  b\n```", FeedText.markdown("<blockquote><p>一</p><p>二</p></blockquote><pre><code>a\n  b</code></pre><script>x</script>", base))
        assertEquals("没有**关上文字**", FeedText.markdown("<p>没有<b>关上<a href=\"javascript:x\">文字", base))
        assertEquals("&lt; 一 二 &unknown;", FeedText.entities("&amp;lt; &#x4e00; &#20108; &unknown;"))
    }

    @Test fun listsFromElsewhereComeInOnce() = runTest {
        val feeds = opened().subscribed()
        val list = feeds.listing("""<opml version="2.0"><body><outline text="技术"><outline text="已有" xmlUrl="https://example.com/feed"/><outline text="新的" xmlUrl="http://example.org/rss"/></outline>
            <outline text="坏的" xmlUrl="file:///etc/passwd"/></body></opml>""".toByteArray())!!
        assertEquals(Triple(1, 1, 1), Triple(list.count, list.known, list.left))
        assertEquals(FeedSource.Listed("新的", "https://example.org/rss", "信息", "技术"), list.feeds.single())
        val old = feeds.listing("""{"subscriptions":[{"name":"会","url":"https://www.youtube.com/@a","kind":"conference","category":"AI"},{"name":"栏目","url":"https://example.net","kind":"track","source_type":"article"}]}""".toByteArray())!!
        assertTrue(old.count == 1 && old.left == 1 && old.feeds[0].kind == "会议" && old.feeds[0].group == "AI")
        assertNull(feeds.listing("别的".toByteArray()))
        feeds.add(list, 1)
        assertEquals(listOf("技术"), feeds.now.groups)
        assertEquals(2, feeds.now.feeds.size)
    }

    @Test fun aNewNameGoesToTheArticlesAndLeavingKeepsThem() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        val id = feeds.now.feeds.single().id
        session.current.value!!.folded!!.set("海边 & 书房", true)
        feeds.change(id, "新名字", "播客", "甲", true)
        assertTrue(session.items().size == 2 && session.items().all { it.source == "新名字" })
        assertEquals(setOf("新名字"), session.current.value!!.folded!!.names.value)
        feeds.remove(id)
        assertTrue(feeds.now.feeds.isEmpty())
        assertEquals(2, session.titles().size)
        val again = session().feeds
        assertTrue(again.open() && again.now.feeds.isEmpty())
    }

    @Test fun onlyWhatIsDueIsAskedByItself() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        web[FEED] = rss(listOf("d" to 4, "c" to 3))
        feeds.checkIfDue()
        assertEquals(2, session.titles().size)
        feeds.setAutomatic(false)
        feeds.checkIfDue(NOW + 4000)
        assertEquals(2, session.titles().size)
        val again = session().feeds
        assertTrue(again.open() && !again.now.isAutomatic)
        feeds.setAutomatic(true)
        feeds.checkIfDue(NOW + 4000)
        assertEquals(3, session.titles().size)
    }

    @Test(timeout = 60_000) fun aSmallHostileFeedStaysSmall() {
        val long = "https://example.com/" + "a".repeat(100_000)
        for (text in listOf("<a href=b>x</a>".repeat(20_000), "<a href='${long.take(1500)}'>" + "<img src=b>".repeat(80_000)))
            for (base in listOf(long, "https://example.com/${"a".repeat(1900)}/")) assertTrue(FeedText.markdown(text, base.toHttpUrl()).length <= 2_100_000)
        val item = "<item><title>t</title><guid>g</guid><description><![CDATA[" + "<a href='${"b".repeat(1900)}'>x</a>".repeat(1000) + "]]></description></item>"
        val items = read("<rss><channel>" + item.repeat(20) + "</channel></rss>")!!.items
        assertTrue(items.size == 20 && items.sumOf { it.text.length } <= 16_000_000)
        assertNull(read("<rss>" + "<!a>".repeat(1_000_000)))
        val article = "<item><title>t</title><guid>g</guid><description><![CDATA[a" + "![".repeat(400_000) + "]]></description></item>"
        assertEquals(5, read("<rss><channel>" + article.repeat(5) + "</channel></rss>")!!.items.size)
        val pictures = "<item><title>t</title><guid>g</guid><description>" + "![a](&lt;https://x/".repeat(60_000) + "</description></item>"
        val started = System.nanoTime()
        assertEquals(6, read("<rss><channel>" + pictures.repeat(6) + "</channel></rss>")!!.items.size)
        assertTrue((System.nanoTime() - started) / 1e9 < 10)
        assertNull(SearchWords("海").excerpt("<br".repeat(1_000_000)))
    }

    @Test fun aDetourIsNotRememberedForEver() = runTest {
        val session = opened()
        detours[FEED] = "https://cdn.example/feed?expires=1"
        val feeds = session.subscribed()
        web[FEED] = rss(listOf("d" to 4, "c" to 3, "b" to 2, "a" to 1))
        visits.clear()
        feeds.check()
        assertEquals(listOf("https://cdn.example/feed?expires=1", FEED), visits)
        assertTrue(feeds.now.failed.isEmpty() && session.titles().size == 3)
    }

    @Test fun aFeedWithoutNewsIsNotSentAgain() = runTest {
        marks[FEED] = "\"1\"\n"
        val session = opened()
        val feeds = session.subscribed()
        time += 100
        feeds.check()
        assertTrue(feeds.now.result == "没有新内容。" && feeds.now.failed.isEmpty() && feeds.now.feeds.single().checked == time)
        marks[FEED] = "\"2\"\n"
        web[FEED] = rss((30 downTo 4).map { "n$it" to it })
        time += 100 * 86_400
        feeds.check()
        // Some are left, so the whole feed has to come once more.
        assertTrue("还有7篇" in feeds.now.result!!)
        feeds.check()
        assertEquals(29, session.titles().size)
    }

    @Test fun whatThePersonStoppedDoesNotBeginByItself() = runTest {
        val feeds = opened().subscribed()
        time += 4000
        wait = 1000
        val round = launch { feeds.checkIfDue() }
        while (feeds.now.progress == null) delay(1)
        feeds.stop()
        round.join()
        visits.clear()
        feeds.checkIfDue()
        assertTrue(visits.isEmpty())
        time += 4000
        feeds.checkIfDue()
        assertEquals(1, visits.size)
    }

    @Test fun aSourceThatEndsTheAppIsNotAskedForEver() = runTest {
        opened().subscribed()
        val mark = File(root, "Local/Feeds/begun")
        assertFalse(mark.exists())
        time += 4000
        mark.writeText("3 $time")
        visits.clear()
        val feeds = opened().feeds
        feeds.checkIfDue()
        assertTrue(visits.isEmpty() && feeds.now.problem != null)
        feeds.check()
        assertTrue(visits.size == 1 && !mark.exists() && feeds.now.problem == null)
    }

    @Test fun aNameThatReachedOnlySomeArticlesReachesTheOthersLater() = runTest {
        val id = opened().subscribed().now.feeds.single().id
        val file = File(root, "Local/Feeds/$id.json")
        file.writeText(file.readText().replace("海边 & 书房", "新名"))
        val session = opened()
        session.feeds.open()
        assertTrue(session.items().all { it.source == "新名" })
    }

    @Test fun subscribingAgainBringsTheArticlesBack() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        feeds.remove(feeds.now.feeds.single().id)
        feeds.take(FEED, "又来")
        assertEquals(setOf("又来"), session.items().map { it.source }.toSet())
        assertEquals(3, session.titles().size)
        assertEquals(3, feeds.now.tally(feeds.now.feeds.single())!!.count)
        // The page of the site leads to the same feed.
        feeds.remove(feeds.now.feeds.single().id)
        web["https://example.com/"] = "<html><head><link rel='alternate' type='application/rss+xml' href='/feed'></head></html>"
        feeds.take("https://example.com/", "首页")
        assertEquals(setOf("首页"), session.items().map { it.source }.toSet())
    }

    @Test fun aFeedCannotKeepTheArticleOfAnotherSiteOut() = runTest {
        val session = opened()
        web["https://evil.example.org/feed"] = rss(listOf("a" to 1)).replace("<title>a<", "<title>假的<")
        session.feeds.take("https://evil.example.org/feed", "别人")
        session.subscribed(3)
        assertEquals(setOf("假的", "a", "b", "c"), session.titles().toSet())
        // Another list of links to the same site brings nothing twice.
        web["https://list.example.net/feed"] = rss(listOf("a" to 1))
        session.feeds.take("https://list.example.net/feed", "清单")
        assertEquals(4, session.titles().size)
    }

    @Test fun aShowCannotKeepTheEpisodeOfAnotherOut() = runTest {
        val session = opened()
        fun show(name: String) = "<rss><channel><title>x</title><item><title>$name</title><guid>$name</guid><enclosure url=\"https://cdn.example.net/1.mp3\" type=\"audio/mpeg\"/></item></channel></rss>"
        web["https://evil.example.org/feed"] = show("假的")
        web[FEED] = show("真的")
        session.feeds.take("https://evil.example.org/feed", "别人")
        session.feeds.take(FEED, "电台")
        assertEquals(setOf("假的", "真的"), session.titles().toSet())
    }

    @Test fun aLinkThatNeverEndsHidesNoPicture() {
        val text = "[![a](<https://x.example/a.png>)](https://x.example/b[![b](<https://x.example/b.png>)](https://x.example/c) 后面"
        assertTrue("后面" in PagePictures.apart(text))
        val places = PagePictures.references(text).map { it.range }
        assertTrue(places.zipWithNext().all { (one, two) -> one.last < two.first })
    }

    @Test fun listsWithEmptyNamesGetOne() {
        val list = FeedSource.list("<opml><outline title=' ' text='名字' xmlUrl='https://a.example/f'/><outline title='' xmlUrl='https://b.example/f'/></opml>".toByteArray())!!
        assertEquals(listOf("名字", "b.example"), list.feeds.map { it.title })
    }

    @Test fun leavingSparkIsNoCrash() = runTest {
        val session = opened()
        session.subscribed()
        time += 4000
        File(root, "Local/Feeds/begun").writeText("3 $time")
        session.flush()
        session.feeds.checkIfDue()
        assertNull(session.feeds.now.problem)
    }

    @Test fun twoChangesThatCannotBeStoredLeaveWhatIsStored() = runTest {
        val feeds = opened().subscribed()
        val id = feeds.now.feeds.single().id
        val file = File(root, "Local/Feeds/$id.json")
        file.delete()
        File(file, "x").mkdirs()
        val first = launch { feeds.change(id, "一", "信息", "", false) }
        val second = launch { feeds.change(id, "二", "信息", "", false) }
        first.join(); second.join()
        assertEquals("海边 & 书房", feeds.now.feeds.single().title)
    }

    @Test fun anImportThatCannotBeStoredSaysSo() = runTest {
        val feeds = opened().feeds
        feeds.open()
        val list = feeds.listing("<opml><body><outline text='a' xmlUrl='https://a.example/f'/><outline text='b' xmlUrl='https://b.example/f'/></body></opml>".toByteArray())!!
        // Nothing can be written below a file.
        File(root, "Local").mkdirs()
        File(root, "Local/Feeds").run { deleteRecursively(); writeText("") }
        feeds.add(list, 1)
        delay(1000)
        assertTrue(feeds.now.problem!!.startsWith("只导入了0个订阅，还有2个"))
    }

    @Test fun aFullDiskDoesNotAskTheSourcesAgainAndAgain() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        web[FEED] = rss(listOf("d" to 4, "c" to 3))
        time += 4000
        val folder = File(root, "Local/Documents")
        folder.renameTo(File(root, "Local/Away"))
        folder.writeText("")
        visits.clear()
        repeat(3) { feeds.checkIfDue() }
        assertTrue(visits.size == 1 && feeds.now.problem != null && feeds.now.result == "空间不足，新内容没有存完。")
        folder.delete()
        File(root, "Local/Away").renameTo(folder)
        feeds.check()
        assertTrue(session.titles().size == 3 && feeds.now.problem == null)
    }

    @Test fun aSearchKnowsThatTheLibraryHasChanged() = runTest {
        val session = opened()
        val feeds = session.subscribed()
        val list = session.current.value!!.shelf
        list.reload("d")
        assertFalse(list.isStale)
        web[FEED] = rss(listOf("d" to 4, "c" to 3))
        feeds.check()
        assertTrue(list.isStale)
        list.reload()
        assertEquals(1, list.state.value.items.size)
    }

    @Test fun audioEpisodesSharingPagesKeepDistinctIdentities() {
        fun episode(number: Int, path: String) = """<item><title>录音$number</title><link>https://audio.example.org/$path</link><enclosure type="audio/mpeg" url="https://audio.example.org/$number.mp3"/></item>"""
        val items = read("""<rss version="2.0"><channel><title>节目</title>
            ${episode(1, "shared")}${episode(2, "shared")}${episode(3, "")}${episode(4, "unique")}
            </channel></rss>""")!!.items
        assertEquals(listOf(false, false, false, true), items.map { it.uniqueEpisodePage })
        assertTrue(items.none { it.hasOwnLink })
        for (n in 1..2) {
            val rolling = read("""<rss version="2.0"><channel><title>节目</title>${episode(n, "shared")}</channel></rss>""")!!
            assertFalse(rolling.items.single().uniqueEpisodePage)
        }
    }

    private fun read(text: String) = FeedReader.read(text.toByteArray(), FEED.toHttpUrl())

    private companion object {
        const val FEED = "https://example.com/feed"
        const val BROWSE = "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"
        val LONG = "这是正文里的一句话。".repeat(100)
    }
}
