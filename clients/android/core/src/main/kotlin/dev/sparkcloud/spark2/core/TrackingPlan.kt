package dev.sparkcloud.spark2.core

import java.time.*
import java.time.temporal.TemporalAdjusters

/** The opening of Today evaluates the latest scheduled local window. RSS polling is independent. */
data class TrackingPlan(val frequency: String, val time: LocalTime, val weekday: DayOfWeek = DayOfWeek.MONDAY) {
    /** The previous day's check can be deferred past midnight. Resolve civil time
     * for each date independently so a DST gap does not shift subsequent days. */
    fun nextReminder(now: ZonedDateTime, start: LocalTime, end: LocalTime): ZonedDateTime? {
        if (frequency !in setOf("每日", "每周")) return null
        for (offset in -1L..8L) {
            val date = now.toLocalDate().plusDays(offset)
            if (frequency == "每周" && date.dayOfWeek != weekday) continue
            val planned = date.atTime(time).atZone(now.zone)
            val due = afterQuiet(planned, start, end)
            if (due.isAfter(now)) return due
        }
        return null
    }

    fun window(now: ZonedDateTime): Long? {
        if (frequency == "手动") return null
        val weekly = frequency == "每周"
        val day = if (weekly) now.toLocalDate().with(TemporalAdjusters.previousOrSame(weekday)) else now.toLocalDate()
        val start = day.atTime(time).atZone(now.zone)
        if (start <= now) return start.toEpochSecond()
        val previous = if (weekly) day.minusWeeks(1) else day.minusDays(1)
        return previous.atTime(time).atZone(now.zone).toEpochSecond()
    }
}

fun Feed.checkedSince(start: Long?, now: Long): Boolean =
    failure == null && checked != null && checked <= now && checked >= (start ?: 0) && (attempted ?: 0) <= checked

fun ResearchFile.State.hasNewEvidence(id: String, after: Int) =
    proofs("thesis", id).any { it.link.seq > after && it.material?.readable == true }

enum class ReviewSchedule(val label: String, private val days: Long?) {
    TOMORROW("明天", 1), WEEK("一周后", 7), EVIDENCE("收到新证据时", null);
    fun date(today: LocalDate) = days?.let { today.plusDays(it) }
}


fun quietAt(at: LocalTime, start: LocalTime, end: LocalTime): Boolean =
    if (start <= end) at >= start && at < end else at >= start || at < end


fun afterQuiet(moment: ZonedDateTime, start: LocalTime, end: LocalTime): ZonedDateTime {
    val local = moment.toLocalTime()
    if (!quietAt(local, start, end)) return moment
    val day = if (local >= start && start > end) moment.toLocalDate().plusDays(1) else moment.toLocalDate()
    val resolved = day.atTime(end).atZone(moment.zone)
    return if (resolved.isAfter(moment)) resolved else resolved.withLaterOffsetAtOverlap()
}
