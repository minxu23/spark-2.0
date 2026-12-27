package dev.sparkcloud.spark2.core

import java.io.File
import java.time.ZoneId
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class MeetingsTest {
    @get:Rule val folder = TemporaryFolder()
    private val root: File by lazy { folder.newFolder("library") }
    private val zone = ZoneId.of("Asia/Shanghai")
    private fun TestScope.library() = LocalLibrary(root, StandardTestDispatcher(testScheduler)) { 1_800_000_000 }

    private suspend fun LocalLibrary.put(id: String, title: String, body: String, category: String, source: String, updated: Long, track: String? = null, number: Int? = null) =
        bring(LocalLibrary.Brought(title, body, category, source, updated, emptyList(), "me", track, number), id, null)

    @Test fun aMeetingKeepsItsSummaryApartAndListsItsTalksByNumber() = runTest {
        val library = library()
        library.put("a", "Cooling at scale | 2026 OCP Summit", "正文", "会议", "2026 OCP Summit", 300, track = "散热", number = 2)
        library.put("b", "Opening presented by Ann | 2026 OCP Summit", "正文", "会议", "2026 OCP Summit", 200, track = "主会场", number = 1)
        library.put("c", "Liquid loops", "正文", "会议", "2026 OCP Summit", 250, track = "散热", number = 3)
        library.put("s", "大会总结 2026 OCP Summit", "# 大会总结\n\n## 大会概览\n\n重点是**散热**。其他的话。", "会议", "2026 OCP Summit", 400)
        val meeting = library.gathered("会议", emptyMap(), null).single()
        assertEquals(listOf("Opening", "Cooling at scale", "Liquid loops"), meeting.talks.map { it.title })
        assertEquals("presented by Ann", meeting.talks[0].by)
        assertEquals("s", meeting.overview?.item?.id)
        assertEquals(listOf("散热", "主会场"), meeting.tracks.map { it.first })
        assertEquals(listOf("收录3个议题。重点是散热。", "收录3个议题。"), meeting.meetingWords())
        assertEquals(listOf("Liquid loops"), meeting.found("liquid").map { it.title })
    }

    @Test fun aProgrammeKeepsShortsAndRoundupsApartFromItsEpisodes() = runTest {
        val library = library()
        val show = "All-In"
        library.put("e1", "Episode one", "原网页：https://www.youtube.com/watch?v=aaaaaaaaaaa\n\n正文", "播客", show, 1_788_000_000)
        library.put("e2", "Episode two", "正文", "播客", show, 1_789_000_000)
        library.put("short", "A short one", "原网页：https://www.youtube.com/shorts/bbbbbbbbbbb\n\n正文", "播客", show, 1_787_000_000)
        library.put("round", "AI 的成本", "<!-- summit2md -->\n\n### 主题综述\n\n几期节目都谈到。", "播客", show, 1_790_000_000)
        library.put("all", "All-In 节目总结", "# 节目总结\n\n介绍。", "播客", show, 1_790_000_000)
        val programme = library.gathered("播客", emptyMap(), null).single()
        assertEquals(listOf("e2", "e1"), programme.talks.map { it.item.id })
        assertEquals(listOf("short"), programme.shorts.map { it.item.id })
        assertEquals(listOf("round"), programme.roundups.map { it.item.id })
        assertEquals("all", programme.overview?.item?.id)
        assertEquals(MeetingRole.THEME, programme.roundups[0].role)
        // Neither a summary nor a roundup is news.
        val news = library.arrivals(0, 40, emptyMap(), null)
        assertEquals(3, (news.single() as Arrival.Batch).count)
    }

    @Test fun aSummaryIsFoundAlsoWhereTheFolderCannotBearTheName() = runTest {
        val library = library()
        library.put("e1", "Episode one", "正文", "播客", "合成节目 The Show", 1_788_000_000)
        library.put("sum", "合成节目: The Show", "# 合成节目: The Show\n\n## 节目总结\n\n合成。", "播客", "合成节目 The Show", 1_790_000_000)
        val programme = library.gathered("播客", emptyMap(), null).single()
        assertEquals(listOf("e1"), programme.talks.map { it.item.id })
        assertEquals("sum", programme.overview?.item?.id)
    }

    @Test fun wordsOfTimeAndPatterns() {
        assertEquals("9月3日", Gatherings.day(1_788_400_000, zone))
        assertEquals("", Gatherings.length(0))
        assertEquals("21分钟", Gatherings.length(1250))
        assertEquals(9, Gatherings.pattern("2026 OCP Global Summit", emptyList()))
        assertEquals(2, Gatherings.pattern("某会", listOf("电网一", "储能二", "电力三", "别的")))
        assertEquals("", Gatherings.focus("没有标题的正文。"))
        assertNull(Gatherings.heading("正文"))
    }
}
