package dev.sparkcloud.spark2.core

import org.junit.Assert.*
import org.junit.Test

class MediaIndexTest {
    @Test fun summaryAfterANumberWithOrWithoutASpace() {
        for (title in listOf("合成2 节目总结", "合成2节目总结")) {
            assertTrue(mediaOverviewTitle("播客", title, null))
        }
        assertFalse(mediaOverviewTitle("播客", "关于节目总结", null))
    }

    @Test fun foldersAndEditions() {
        val meeting = MediaSource("合成大会", "2026")
        assertEquals("合成大会2026", meeting.title)
        for (title in listOf("合成大会 2026", "合成大会2026", "合成大会 2026 年")) {
            assertEquals(meeting, MediaSource.of(title, true))
        }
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
        val data = MediaIndex(groups + groups, meeting = true)
        assertEquals(listOf("c","b","a"), data.rows.map { it.talk.item.id })
        assertEquals(listOf("2026","2025"), data.sources.map { it.media.year })
        assertFalse(data.lead { null }!!.resumed)
        val section = ReadingSection.BODY
        val old = ReadingRecord(moved = 1L, section = section, places = mapOf(section to ReadingPlace(3, PassageSeal.of("正文"))))
        val lead = data.lead { if (it.id == "b") old else old.copy(moved = 5L, read = LocalFlag(true)) }!!
        assertEquals("b", lead.row.talk.item.id)
        assertNull(lead.percent)
        // Timestamps are in whole seconds. Restoring the store may reverse its iteration order.
        val reversed = data.rows.asReversed().asSequence().map { it.talk.key }
        assertEquals("c", data.lead(reversed) { old }!!.row.talk.item.id)
        assertEquals(39, data.lead { old.copy(part = .39f) }!!.percent)
        assertFalse(data.lead { old.copy(places = emptyMap()) }!!.resumed)
    }

    @Test fun aLargeShelfRetainsTheUnlabelledSourceAndTheLastRow() {
        val rows = (0..200).map { piece("id$it", if (it < 200) "NeurIPS 2026" else "", 1000L - it) }
        val data = MediaIndex(Gatherings.make(rows, "会议"), meeting = true)
        assertEquals(201, data.rows.size)
        assertEquals(listOf("NeurIPS 2026", "未标注会议"), data.sources.map { it.media.title })
        assertNull(MediaIndex(emptyList(), meeting = true).lead { null })
    }

    @Test fun onlyRegularEpisodesLeadButReadingABriefCanResume() {
        fun talk(id: String, date: Long, edit: Long) = Talk(piece(id, "show", date).item, id, moment = date, updated = edit)
        val brief = talk("brief", 20, 30).copy(isShort = true)
        val show = Gathering("show", listOf(talk("old", 1, 12), talk("new", 2, 5)),
            shorts = listOf(brief), overview = talk("summary", 25, 40), roundups = listOf(talk("roundup", 31, 41)))
        val data = MediaIndex(listOf(show), meeting = false)
        assertEquals(listOf("new", "old"), data.rows.map { it.talk.title })
        assertEquals("new", data.lead { null }!!.row.talk.title)
        assertEquals("old", MediaIndex(listOf(show), meeting = true).rows.first().talk.title)
        val briefsOnly = MediaIndex(listOf(show.copy(talks = emptyList())), meeting = false)
        assertEquals(1, briefsOnly.sources.size)
        assertNull(briefsOnly.lead { null })
        val section = ReadingSection.BODY
        val progress = ReadingRecord(moved = 5L, section = section, places = mapOf(section to ReadingPlace(1, PassageSeal.of("正文"))))
        assertEquals(brief, briefsOnly.lead { progress }!!.row.talk)
    }

    @Test fun archiveSeparatesTheLeadAndKeepsBriefsInTimeOrder() {
        fun talk(id: String, date: Long, edit: Long) = Talk(piece(id, "show", date).item, id, moment = date, updated = edit)
        val a = Gathering("A", listOf(talk("first", 8, 9)), shorts = listOf(talk("brief", 9, 10).copy(isShort = true)))
        val b = Gathering("B", listOf(talk("other", 5, 11)), roundups = listOf(talk("theme", 20, 21)))
        val archive = MediaArchive(listOf(a, b), meeting = false)
        assertEquals(3, archive.total)
        assertEquals(a, archive.latestShow)
        assertEquals(listOf(b), archive.bySource)
        assertEquals(listOf("brief", "other"), archive.timeline.map { it.title })
        val meetings = MediaArchive(listOf(a, b), meeting = true)
        assertEquals(listOf(a, b), meetings.bySource)
        assertEquals(listOf(b, a), meetings.byUpdate)
    }

    @Test fun sparseHistoryOnALargeShelfOnlyChecksVisitedRows() {
        val pieces = (1..10000).map { piece("id$it", "会议", it.toLong()) }
        val index = MediaIndex(Gatherings.make(pieces, "会议"), true)
        val last = index.rows.last().talk
        val body = ReadingSection.BODY
        var checks = 0
        val lead = index.lead(sequenceOf(last.key)) {
            checks++
            ReadingRecord(moved = 12, section = body, places = mapOf(body to ReadingPlace(1, PassageSeal.of("正文"))))
        }
        assertEquals(1, checks)
        assertEquals(last, lead?.row?.talk)
        assertEquals(24, index.recommendations(last.key, null).size)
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
