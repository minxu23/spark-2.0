package dev.sparkcloud.spark2.core

import org.junit.Assert.*
import org.junit.Test

class MediaIndexTest {
    @Test fun foldersAndEditions() {
        val source = MediaSource("OCP", "2026")
        assertEquals(source, MediaSource.of("OCP（2026年）", true))
        assertEquals(source, MediaSource.of("2026 OCP", true))
        assertEquals(source, MediaSource.of("", true, "local:会议/2026年/OCP/speech/abc.md"))
        assertEquals(source, MediaSource.of("会议/OCP/2026/transcripts", true))
        assertEquals(MediaSource("年度20267"), MediaSource.of("年度20267", true))
        assertEquals(MediaSource("播客101"), MediaSource.of("播客/播客101", false))
        assertEquals(MediaSource("未标注会议"), MediaSource.of("", true))
    }

    private fun piece(id: String, source: String, at: Long) = Gatherings.Piece(
        ShelfItem(ResourceKind.DOC, id, id, 1, at, category = "会议", source = source),
        null, 0, null, at, null, null, false)

    @Test fun editionsStayApartAndOldRecordsDoNotInventProgress() {
        val groups = Gatherings.make(listOf(piece("a", "OCP 2025", 10), piece("b", "2025 OCP", 20),
            piece("c", "OCP 2026", 30)), "会议")
        assertEquals(2, groups.size)
        val data = MediaIndex(groups + groups)
        assertEquals(listOf("c","b","a"), data.rows.map { it.talk.item.id })
        assertEquals(listOf("2026","2025"), data.sources.map { it.media.year })
        assertFalse(data.lead { null }!!.resumed)
        val section = ReadingSection.BODY
        val old = ReadingRecord(moved = 1L, section = section, places = mapOf(section to ReadingPlace(3, PassageSeal.of("正文"))))
        val lead = data.lead { if (it.id == "b") old else old.copy(moved = 5L, read = LocalFlag(true)) }!!
        assertEquals("b", lead.row.talk.item.id)
        assertNull(lead.percent)
        assertEquals(39, data.lead { old.copy(part = .39f) }!!.percent)
        assertFalse(data.lead { old.copy(places = emptyMap()) }!!.resumed)
    }

    @Test fun aLargeShelfRetainsTheUnlabelledSourceAndTheLastRow() {
        val rows = (0..200).map { piece("id$it", if (it < 200) "NeurIPS 2026" else "", 1000L - it) }
        val data = MediaIndex(Gatherings.make(rows, "会议"))
        assertEquals(201, data.rows.size)
        assertEquals(listOf("NeurIPS 2026", "未标注会议"), data.sources.map { it.media.title })
        assertNull(MediaIndex(emptyList()).lead { null })
    }

    @Test fun pastOverviewsAreNotTalks() {
        val group = Gatherings.make(listOf(piece("old","OCP",1), piece("latest","OCP",2)).map { it.copy(isSummary = true) }, "会议").single()
        assertTrue(group.general.isEmpty())
        assertTrue(group.talks.isEmpty())
        assertEquals("latest", group.overview?.item?.id)
        assertEquals("old", group.previousOverviews.single().item.id)
        assertEquals("A talk.", Gatherings.focus("## Conference Overview\n> 引文\nA talk. More."))
    }
}
