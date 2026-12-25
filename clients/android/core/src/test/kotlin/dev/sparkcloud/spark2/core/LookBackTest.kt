package dev.sparkcloud.spark2.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the page 「复盘」 counts. */
class LookBackTest {
    private val hour = 3_600L
    private fun mark(daysAgo: Int, words: String? = "划下的话", note: String = "") = (NOW - daysAgo * 86_400L - hour).let {
        Highlight(section = ReadingSection.BODY, paragraph = 0, leaf = 0, start = 0, seal = PassageSeal.of("划下的话".points(), 0, 4), quote = words, note = note, created = it, updated = it)
    }
    private fun read(id: String, marks: List<Highlight>, vararg tags: String, opened: Long? = null) =
        LookBack.Companion.Read(ShelfItem.Key(ResourceKind.DOC, id), id, opened, marks, tags.toList(), marks.isNotEmpty())
    private fun look(all: List<LookBack.Companion.Read>, wrong: Map<String, Long> = emptyMap(), now: Long = NOW) = LookBack.of(all, wrong, 0, 0, now)

    @Test fun theTopicOfTheWeekNeedsMoreThanThreeHighlights() {
        assertNull(look(listOf(read("a", List(3) { mark(1) }, "甲"))).top)
        // Those of an earlier week do not help.
        assertNull(look(listOf(read("a", List(3) { mark(1) } + List(9) { mark(8) }, "甲"))).top)
        val top = look(listOf(read("a", List(3) { mark(1) }, "甲", "乙"), read("b", listOf(mark(0), mark(9)), "乙"))).top!!
        assertEquals("乙", top.name)
        assertEquals(listOf("b", "a", "a", "a"), top.quotes.map { it.article.id })
        assertNull(look(listOf(read("a", List(5) { mark(1) }))).top)
    }

    @Test fun aTopicThatDidNotFitStaysAwayForAWeek() {
        val all = listOf(read("a", List(5) { mark(1) }, "甲"))
        assertNull(look(all, mapOf("甲" to NOW - 6 * 86_400L)).top)
        assertEquals("甲", look(all, mapOf("甲" to NOW - 7 * 86_400L)).top?.name)
        assertEquals("甲", look(all, mapOf("乙" to NOW)).top?.name)
    }

    @Test fun earlierHighlightsComeFirstAndKeepTheirOrderForADay() {
        val all = listOf(read("a", List(6) { mark(1) } + List(6) { mark(30) } + mark(40, null), opened = NOW - hour), read("b", emptyList(), opened = NOW - 8 * 86_400L))
        val found = look(all)
        assertEquals(12, found.quotes.size)
        assertTrue(found.quotes.take(6).all { it.created < NOW - 7 * 86_400L })
        assertEquals(found.quotes, look(all).quotes)
        assertEquals(listOf(1, 6, 1, 13), listOf(found.read, found.marked, found.noted, found.marks))
        val written = read("c", listOf(mark(1, note = "想到的")))
        assertEquals(1, look(all + written).remarked)
    }

    @Test fun aRowSaysOnlyWhatIsThere() {
        assertEquals("2 处划线，1 篇读后感", Jottings(2, 0, 1).toString())
        assertEquals("", Jottings(0, 0, 0).toString())
    }
}
