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

    @Test fun introductionsAreLocalAndAliasesPreserveAnnotatedCopies() = runTest {
        val lib = library()
        lib.put("a", "A", "正文", "会议", "别名", 100)
        lib.put("b", "A", "正文", "会议", "大会", 150)
        lib.put("c", "C", "正文", "会议", "2024年会", 300)
        lib.put("d", "D", "正文", "会议", "未知", 400)
        lib.put("e", "E", "正文", "播客", "别名", 500)
        lib.importIntroductions { """{"会议":{"大会":{"开始":"2025-02-01","会期":"2月1日","地点":"北京","重点":"演讲"},"2024年会":{"会期":"3月"}},
            "合并":{"别名":"中间","中间":"大会"},"节目":{"别名":{"介绍":"访谈。","近期话题":"科学。"}}}""".byteInputStream() }
        val own = mapOf("a" to LocalLibrary.State(reflection = "批注"), "b" to LocalLibrary.State(starred = true))
        val groups = lib.gathered("会议", own, null)
        assertEquals(listOf("大会","2024年会","未知"), groups.map { it.name })
        val group = groups.first()
        assertEquals("北京", group.introduction.place)
        assertEquals("2025年2月1日", group.introduction.date(group.name, 2026))
        assertEquals(setOf("中间","别名"), group.aliases)
        assertEquals("a", group.talks.single().item.id)
        assertEquals(true, group.talks.single().item.starred)
        val both = own + ("b" to LocalLibrary.State(more = 2))
        assertEquals(2, lib.gathered("会议", both, null).first().talks.size)
        val show = lib.gathered("播客", emptyMap(), null).single()
        assertEquals("别名", show.name)
        assertEquals(true, show.showDescriptions(NOW).first().startsWith("访谈。科学。"))
        lib.put("another", "A", "不同正文", "会议", "别名", 500)
        assertEquals(3, lib.gathered("会议", own, null).first().talks.size)
    }

    @Test fun badInputDoesNotReplaceGoodIntroductions() = runTest {
        val lib = library()
        lib.put("a", "标题", "正文", "会议", "大会", 100)
        val good = """{"会议":{"大会":{"介绍":"保留"}}}"""
        lib.importIntroductions { good.byteInputStream() }
        for (bytes in listOf("{}".toByteArray(), "{".toByteArray(), byteArrayOf(-1), ByteArray(1024 * 1024 + 1),
                """{"合并":{"A":"B","B":"A"}}""".toByteArray(), """{"会议":{"大会":{"介绍":3}}}""".toByteArray())) {
            try {
                lib.importIntroductions { bytes.inputStream() }
                org.junit.Assert.fail()
            } catch (_: IllegalArgumentException) {
            } catch (_: java.io.IOException) {}
            assertEquals(good, File(root, Introductions.FILE).readText())
        }
        File(root, Introductions.FILE).writeText("{")
        assertEquals(Introduction(), lib.gathered("会议", emptyMap(), null).single().introduction)
    }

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

    @Test fun aSecondShowSummaryIsNoEpisode() {
        fun piece(id: String, title: String, at: Long, role: MeetingRole? = null) = Gatherings.Piece(
            ShelfItem(ResourceKind.DOC, id, title, 1, at, category = "播客", source = "示例节目"),
            null, if (role == null) 600 else 0, null, at, null, null, isSummary = role == MeetingRole.OVERVIEW, role = role)
        val group = Gatherings.make(listOf(
            piece("talk", "第一期", 400),
            piece("old", "示例节目", 1000, MeetingRole.OVERVIEW),
            piece("new", "示例节目", 2000, MeetingRole.OVERVIEW),
            piece("topic", "共同的问题", 3000, MeetingRole.THEME)
        ), "播客").single()
        assertEquals(listOf("talk"), group.talks.map { it.item.id })
        assertEquals(true, group.shorts.isEmpty())
        assertEquals("new", group.overview?.item?.id)
        assertEquals(listOf("old"), group.pages.map { it.item.id })
        assertEquals(listOf("topic"), group.roundups.map { it.item.id })
        assertEquals("talk", group.latest?.item?.id)
    }

    @Test fun whatTheMacSaysGoesBeforeNamesAndHeadings() = runTest {
        val library = library()
        suspend fun bring(id: String, title: String, category: String, source: String, track: String? = null, number: Int? = null, role: String? = null) =
            library.receive(MacShare.Article(id, "t", title, category, source, "", "正文。", created = 100, updated = 100, track = track, number = number, role = role), emptyMap(), null)
        bring("t", "一个演讲", "会议", "甲", "冷却", 1)
        bring("o", "甲的综述", "会议", "甲", role = "overview")
        bring("i", "冷却专题", "会议", "甲", "冷却", role = "index")
        val meeting = library.gathered("会议", emptyMap(), null).single()
        assertEquals(listOf("t"), meeting.talks.map { it.item.id })
        assertEquals("o", meeting.overview?.item?.id)
        assertEquals(listOf("i"), meeting.pages.map { it.item.id })
        bring("e", "一期", "播客", "乙")
        bring("s", "乙的综述", "播客", "乙", role = "overview")
        bring("r", "一个主题", "播客", "乙", role = "theme")
        val programme = library.gathered("播客", emptyMap(), null).single()
        assertEquals(listOf("e"), programme.talks.map { it.item.id })
        assertEquals("s", programme.overview?.item?.id)
        assertEquals(listOf("r"), programme.roundups.map { it.item.id })
        // Only the talk and the episode are news.
        assertEquals(2, library.arrivals(0, 40, emptyMap(), null).sumOf { (it as? Arrival.Batch)?.count ?: 1 })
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
