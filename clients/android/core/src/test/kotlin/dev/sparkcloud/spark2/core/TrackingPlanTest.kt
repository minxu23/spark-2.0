package dev.sparkcloud.spark2.core

import java.time.*
import org.junit.Assert.*
import org.junit.Test

class TrackingPlanTest {
    private val morning = LocalTime.of(7, 30)
    private val monday = ZonedDateTime.parse("2026-12-28T07:30:00+08:00[Asia/Shanghai]")

    @Test fun manualAndScheduledWindowsUseLocalTime() {
        assertNull(TrackingPlan("手动", morning).window(monday))
        val daily = TrackingPlan("每日", morning)
        assertEquals(monday.minusDays(1).toEpochSecond(), daily.window(monday.minusSeconds(1)))
        assertEquals(monday.toEpochSecond(), daily.window(monday))
        val weekly = TrackingPlan("每周", morning)
        assertEquals(monday.minusWeeks(1).toEpochSecond(), weekly.window(monday.minusMinutes(1)))
        assertEquals(monday.toEpochSecond(), weekly.window(monday.plusDays(6)))
    }

    @Test fun missingFailedAndFutureChecksAreNotQuiet() {
        val t = monday.toEpochSecond()
        val feed = Feed("test", "test", "信息", address = "https://example.org", added = 1, start = 5, checked = t)
        assertTrue(feed.checkedSince(t, t))
        assertFalse(feed.checkedSince(t + 1, t + 1))
        assertFalse(feed.copy(failure = "暂时不可用").checkedSince(t, t))
        assertFalse(feed.copy(attempted = t + 1).checkedSince(t, t + 1))
        assertFalse(feed.copy(checked = null).checkedSince(t, t))
        assertFalse(feed.checkedSince(null, t - 1))
    }

    @Test fun waitingForEvidenceDoesNotCreateAFakeDate() {
        val today = monday.toLocalDate()
        assertNull(ReviewSchedule.EVIDENCE.date(today))
        assertEquals(today.plusDays(7), ReviewSchedule.WEEK.date(today))
        assertEquals(today.plusDays(1), ReviewSchedule.TOMORROW.date(today))
    }

    @Test fun localRemindersRespectQuietHoursAndMonday() {
        val start = LocalTime.of(22, 0)
        val end = LocalTime.of(7, 0)
        assertTrue(quietAt(start, start, end))
        assertFalse(quietAt(end, start, end))
        assertFalse(quietAt(start, start, start))
        assertNull(TrackingPlan("手动", morning).nextReminder(monday, start, end))
        val night = TrackingPlan("每周", LocalTime.of(23, 30))
        val wake = monday.plusDays(1).withHour(7).withMinute(0)
        assertEquals(wake, night.nextReminder(monday, start, end))
        assertEquals(wake, night.nextReminder(wake.minusHours(3), start, end))
        assertEquals(wake.plusWeeks(1), night.nextReminder(wake, start, end))
        assertEquals(monday.plusDays(1), TrackingPlan("每日", morning).nextReminder(monday, start, end))
        assertEquals(monday.withHour(12).withMinute(0), TrackingPlan("每日", morning)
            .nextReminder(monday, end, LocalTime.NOON))
    }

    @Test fun skippedClockHourDoesNotDriftTomorrow() {
        val day = ZonedDateTime.parse("2026-03-08T01:59:00-08:00[America/Los_Angeles]")
        val plan = TrackingPlan("每日", LocalTime.of(2, 30))
        val due = plan.nextReminder(day, LocalTime.NOON, LocalTime.NOON)!!
        assertEquals(day.minusDays(1).withHour(2).withMinute(30).toEpochSecond(), plan.window(day))
        val weekly = plan.copy(frequency = "每周", weekday = DayOfWeek.SUNDAY)
        assertEquals(day.minusWeeks(1).withHour(2).withMinute(30).toEpochSecond(), weekly.window(day))
        assertEquals(3, due.hour)
        assertEquals(2, plan.nextReminder(due, LocalTime.NOON, LocalTime.NOON)!!.hour)
    }

    @Test fun weekdayAndLateDeliveryShareCivilTime() {
        val weekly = TrackingPlan("每周", morning, DayOfWeek.WEDNESDAY)
        val night = LocalTime.of(22, 0)
        val wake = LocalTime.of(7, 0)
        assertEquals(monday.plusDays(2), weekly.nextReminder(monday, night, wake))
        assertEquals(monday.minusDays(5).toEpochSecond(), weekly.window(monday))
        val late = monday.withHour(22).withMinute(5)
        assertEquals(monday.plusDays(1).withHour(7).withMinute(0), afterQuiet(late, night, wake))
    }
}
